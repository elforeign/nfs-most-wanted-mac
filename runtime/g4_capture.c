// MW Snd diagnostics. Guest callbacks are serialized by the guest lock. A host
// writer owns the files and drains a bounded queue without taking that lock.
#include "host.h"
#include "funcs.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <time.h>
#ifdef NFS_JOC_LIVE
#include "../media/joc/underrun_trace.h"
uint32_t joc_snd_output(void);
static _Thread_local uint64_t stage_ticks;
#endif

#define VOICE_TABLE 0x009C21F4u
#define RENDER_TABLE 0x009C2520u
#define RENDER_SIZE 0x5Cu
#define VOICE_SIZE 0x90u
#define MAX_SLOTS 256
#define MAX_GRAPHS 1024
#define MAX_FRAMES 256
#define CHANNELS 6
#define FX_BUSES 4
#define RING_SIZE 4096
#define PCM_BYTES (MAX_FRAMES * CHANNELS * 2)

enum { VOICE_OPEN = 1, VOICE_CLOSE, VOICE_DRY, VOICE_RAMP, RAMP_DUE, PCM_WRITE, TRACE_ERROR,
       MIX_START, WET_FLAT, WET_RAMP, MIX_PCM, VOICE_SPATIAL, BIND_ERROR, HEAD_PCM };
enum { PLAYER_GINSU = 1, SIREN, PLAYER_GINSU_SECONDARY, PLAYER_BANK, OPPONENT_ENGINE,
       COP_ENGINE, TRAFFIC_ENGINE, ROTOR, COLLISION_STITCH, COLLISION_SCRAPE, WORLD_OBJECT, OTHER_ENGINE };
enum { POSE_VALID = 1, VELOCITY_VALID = 2 };

typedef struct {
    uint64_t frame;
    uint32_t type, handle, generation, emitter, instance, player;
    uint32_t slot, family, codec, azimuth, frames, bytes;
    uint32_t dsp, stage[5];
    float position[3], listener[3];
    float dry_from[CHANNELS], dry_to[CHANNELS], fx_from[FX_BUSES], fx_to[FX_BUSES];
} Trace;
_Static_assert(sizeof(Trace) == 184, "trace file header layout");

typedef struct { Trace trace; uint8_t data[PCM_BYTES]; } Entry;
typedef struct {
    float position[3], velocity[3];
    unsigned flags;
} Pose;
typedef struct {
    uint32_t family, emitter, object, origin;
    Pose pose;
} Source;
typedef struct { Source owner; uint32_t instance, player, graph; } Allocation;
typedef struct Voice Voice;
struct Voice {
    uint32_t handle, generation, instance, player, root, codec, graph;
    Source owner;
    uint64_t next_spatial;
};
typedef struct { uint32_t block, instance, generation; Source owner; } Graph;
typedef struct { uint32_t key, id; } Car;
typedef struct { uint32_t wrapper; Source owner; } Stitch;

static Voice voices[MAX_SLOTS];
static Graph graphs[MAX_GRAPHS];
static unsigned graph_count;
static Car cars[MAX_SLOTS];
static Stitch stitches[MAX_SLOTS];
static _Thread_local Allocation allocation;
static _Thread_local Source stitch_owner;
static _Thread_local uint32_t ginsu_object, aems_block;
static uint32_t next_generation, next_emitter, next_graph;
static uint64_t source_frame, game_pcm_frame;
static _Thread_local uint64_t stop_frame;
static _Thread_local int stop_frame_valid;
int g4_capture_active, g4_pcm_active;
static int mutated, capture_mix;
static Entry *queue;
static _Atomic uint64_t produced, consumed, dropped;
static _Atomic int stopping, write_error;
static pthread_t writer;
static FILE *trace_file, *pcm_file, *headphone_file;

static void write_status(int complete) {
    char path[1024];
    int n = snprintf(path, sizeof path, "%s/g4_status.txt", diag_dir);
    if (n < 0 || (size_t)n >= sizeof path) return;
    FILE *summary = fopen(path, "w");
    if (!summary) return;
    fprintf(summary, "records=%llu drops=%llu io_error=%d complete=%d\n",
            (unsigned long long)atomic_load(&consumed), (unsigned long long)atomic_load(&dropped),
            atomic_load(&write_error), complete);
    fclose(summary);
}

static void enqueue(const Trace *trace, const void *data) {
    if (!queue) return;
    if (atomic_load_explicit(&stopping, memory_order_relaxed) ||
        atomic_load_explicit(&write_error, memory_order_relaxed)) return;
    uint64_t put = atomic_load_explicit(&produced, memory_order_relaxed);
    if (put - atomic_load_explicit(&consumed, memory_order_acquire) == RING_SIZE) {
        atomic_fetch_add_explicit(&dropped, 1, memory_order_relaxed);
        return;
    }
    Entry *entry = &queue[put % RING_SIZE];
    entry->trace = *trace;
    if (trace->bytes) memcpy(entry->data, data, trace->bytes);
    atomic_store_explicit(&produced, put + 1, memory_order_release);
}

static void *write_trace(void *unused) {
    (void)unused;
    uint64_t get = 0, last_report = 0;
    for (;;) {
        int last = atomic_load_explicit(&stopping, memory_order_acquire);
        uint64_t end = atomic_load_explicit(&produced, memory_order_acquire);
        while (get < end) {
            const Entry *entry = &queue[get % RING_SIZE];
            const Trace *trace = &entry->trace;
            int pcm = trace->type == PCM_WRITE;
            int headphone = trace->type == HEAD_PCM;
            size_t record_size = sizeof *trace + (pcm ? 0 : trace->bytes);
            if ((trace_file && !headphone && fwrite(entry, record_size, 1, trace_file) != 1) ||
                (pcm && fwrite(entry->data, 1, trace->bytes, pcm_file) != trace->bytes) ||
                (headphone && fwrite(entry->data, 1, trace->bytes, headphone_file) != trace->bytes)) {
                atomic_store_explicit(&write_error, 1, memory_order_relaxed);
                write_status(0);
                return NULL;
            }
            atomic_store_explicit(&consumed, ++get, memory_order_release);
        }
        uint64_t now = host_ticks();
        if (now - last_report >= 1000000000ull) {
            last_report = now;
            if ((trace_file && fflush(trace_file)) || (pcm_file && fflush(pcm_file)) ||
                (headphone_file && fflush(headphone_file))) {
                atomic_store_explicit(&write_error, 1, memory_order_relaxed);
                write_status(0);
                return NULL;
            }
            write_status(0);
        }
        if (last) return NULL;
        nanosleep(&(struct timespec){.tv_nsec = 5000000}, NULL);
    }
}

static void finish_capture(void) {
    atomic_store_explicit(&stopping, 1, memory_order_release);
    pthread_join(writer, NULL);
    int failed = atomic_load(&write_error);
    if (trace_file) failed |= fclose(trace_file) != 0;
    if (pcm_file) failed |= fclose(pcm_file) != 0;
    if (headphone_file) failed |= fclose(headphone_file) != 0;
    atomic_store(&write_error, failed);
    write_status(1);
    // The process is exiting. A guest callback may still hold a queue entry.
}

static FILE *open_in_diag(const char *name) {
    char path[1024];
    int n = snprintf(path, sizeof path, "%s/%s", diag_dir, name);
    return n >= 0 && (size_t)n < sizeof path ? fopen(path, "wb") : NULL;
}

static void g4_voice_return(Cpu *c, int ramp);
static void g4_live_stop(Cpu *c, void (*stop)(Cpu *), const Voice *voice);
static void g4_ramp_due(Cpu *c);
static void g4_mix_start(Cpu *c);
static void headphone_render(unsigned frames);
static void g4_wet_accumulate(Cpu *c, int ramp);
static void g4_chunk_pcm(Cpu *c, uint32_t frames, uint32_t pcm);
static void g4_chunk_end(Cpu *c, uint32_t frames);
static void g4_aems_create(uint32_t block, uint32_t instance);
static void g4_aems_dispatch(Cpu *c, uint32_t target);
static void g4_mutant_refill(Cpu *c);
static void g4_live_restore(Cpu *c);
#include "g4_capture.inc"

static void (*refill)(Cpu *) = f_0082049E_orig;

void g4_capture_init(void) {
    const char *capture = getenv("BOOT_DIAG_G4_CAPTURE"), *pcm = getenv("BOOT_DIAG_G4_PCM");
    int mix = capture && !strcmp(capture, "null");
    int observe = mix || (capture && !strcmp(capture, "1"));
    int mutation = pcm && !strcmp(pcm, "mutant");
    int save_pcm = mix || (pcm && (!strcmp(pcm, "1") || mutation));
    if (!observe && !save_pcm) return;
    const char *sink = getenv("NFS_AUDIO");
    if (!sink || strcmp(sink, "null")) {
        diag_event("g4 capture requires NFS_AUDIO=null");
        return;
    }
    if (mutation && (!observe || mix)) {
        diag_event("g4 PCM mutant requires BOOT_DIAG_G4_CAPTURE=1");
        return;
    }
    trace_file = observe ? open_in_diag("g4_voices.bin") : NULL;
    pcm_file = save_pcm ? open_in_diag("g4_pcm.s16le") : NULL;
    const char *head = mix ? getenv("NFS_G4_BINAURAL") : NULL;
    headphone_file = head && !strcmp(head, "on") ? open_in_diag("g4_headphones.f32le") : NULL;
    queue = calloc(RING_SIZE, sizeof *queue);
    if ((observe && (!trace_file || fwrite(mix ? "G4NULL01" : "G4TRACE1", 8, 1, trace_file) != 1)) ||
        (save_pcm && !pcm_file) || !queue || pthread_create(&writer, NULL, write_trace, NULL)) {
        if (trace_file) fclose(trace_file);
        if (pcm_file) fclose(pcm_file);
        if (headphone_file) fclose(headphone_file);
        headphone_file = NULL;
        free(queue);
        queue = NULL;
        diag_event("g4 capture could not start");
        return;
    }
    atexit(finish_capture);
    g4_pcm_active = save_pcm;
    g4_capture_active = observe;
    capture_mix = mix;
    if (mix) {
        extern void (*reverbfade_render)(Cpu *);
        reverbfade_render = g4_00820DA3;
    }
    if (observe) refill = mutation ? g4_mutant_refill : g4_0082049E;
}

static int pointer(uint32_t addr) { return addr >= 0x10000 && addr < 0x7fff0000; }

static uint32_t voice_record(uint32_t root) {
    if (root >= MAX_SLOTS || root >= M32(0x009C218Cu) || !M32(VOICE_TABLE)) return 0;
    return M32(VOICE_TABLE) + root * VOICE_SIZE;
}

static uint32_t field_ptr(uint32_t object, unsigned offset) {
    uint32_t value = pointer(object) ? M32(object + offset) : 0;
    return pointer(value) ? value : 0;
}

static Pose read_pose(uint32_t position, uint32_t velocity) {
    Pose pose = {0};
    if (pointer(position)) {
        memcpy(pose.position, G + position, sizeof pose.position);
        if (isfinite(pose.position[0]) && isfinite(pose.position[1]) && isfinite(pose.position[2]))
            pose.flags |= POSE_VALID;
    }
    if (pointer(velocity)) {
        memcpy(pose.velocity, G + velocity, sizeof pose.velocity);
        if (isfinite(pose.velocity[0]) && isfinite(pose.velocity[1]) && isfinite(pose.velocity[2]))
            pose.flags |= VELOCITY_VALID;
    }
    return pose;
}

static uint32_t car_id(uint32_t car) {
    Car *free_car = NULL;
    for (unsigned i = 0; i < MAX_SLOTS; ++i) {
        if (cars[i].key == car) return cars[i].id;
        if (!cars[i].key && !free_car) free_car = &cars[i];
    }
    if (!free_car) return 0;
    *free_car = (Car){.key = car, .id = ++next_emitter};
    return free_car->id;
}

static Source car_source(uint32_t object, unsigned family, unsigned layer) {
    uint32_t car = field_ptr(field_ptr(object, 0x14), 0x34);
    Source owner = {.object = object, .origin = car, .family = family};
    if (!car) return owner;
    unsigned context = M32(car + 0x228);
    if (!family) {
        // SoundRacer, SoundCop and the three SoundTraffic contexts.
        static const unsigned engine[] = {PLAYER_BANK, OPPONENT_ENGINE, COP_ENGINE, TRAFFIC_ENGINE,
                                          OTHER_ENGINE, TRAFFIC_ENGINE, TRAFFIC_ENGINE};
        owner.family = context < sizeof engine / sizeof *engine ? engine[context] : OTHER_ENGINE;
        if (layer && !context) owner.family = layer == 1 ? PLAYER_GINSU : PLAYER_GINSU_SECONDARY;
    }
    owner.emitter = car_id(car);
    owner.pose = read_pose(car + 0x40, car + 0x50);
    return owner;
}

static Trace event(unsigned type, unsigned slot, uint64_t frame) {
    Voice *voice = &voices[slot];
    Source *owner = &voice->owner;
    uint32_t root = voice->generation ? voice_record(voice->root) : 0;
    Trace trace = {.type = type, .frame = frame, .slot = slot, .handle = voice->handle,
                   .generation = voice->generation, .emitter = owner->pose.flags & POSE_VALID ? owner->emitter : 0,
                   .instance = voice->instance, .player = voice->player, .family = owner->family, .codec = voice->codec};
    if (root && M32(root) == voice->handle) trace.azimuth = M16(root + 0x1C);
    memcpy(trace.position, owner->pose.position, sizeof trace.position);
    memcpy(trace.listener, G + 0x00914430u, sizeof trace.listener);
    return trace;
}

static void close_voice(unsigned slot, uint64_t frame) {
    if (!voices[slot].generation) return;
    Trace trace = event(VOICE_CLOSE, slot, frame);
    enqueue(&trace, NULL);
    voices[slot] = (Voice){0};
}

static void binding_error(unsigned slot, unsigned family, uint32_t site) {
    Trace trace = {.type = BIND_ERROR, .frame = source_frame, .slot = slot, .family = family, .dsp = site};
    enqueue(&trace, NULL);
}

void f_00823691(Cpu *c) {
    if (!g4_capture_active) { f_00823691_orig(c); return; }
    uint32_t platform = arg(c, 0), params = arg(c, 1);
    unsigned root = M16(params + 2), codec = M8(params + 5);
    f_00823691_orig(c);
    uint32_t record = voice_record(root);
    unsigned count = M8(platform);
    for (unsigned child = 0; child < count && child < CHANNELS; ++child) {
        unsigned slot = M16(platform + 4 + child * 2);
        if (slot >= MAX_SLOTS) continue;
        if (voices[slot].generation) {
            binding_error(slot, voices[slot].owner.family, 0x00823691);
            close_voice(slot, source_frame);
        }
        if (!capture_mix && !allocation.owner.family && !allocation.graph) continue;
        if (!record || !M8(record + 0x6D) || (M32(record) & 255u) != root ||
            (int32_t)M32(record) < 0 || M16(record + 4 + child * 2) != slot) {
            binding_error(slot, allocation.owner.family, 0x00823691);
            continue;
        }
        voices[slot] = (Voice){.generation = ++next_generation, .handle = M32(record), .root = root,
                               .codec = codec, .owner = allocation.owner, .graph = allocation.graph,
                               .instance = allocation.instance, .player = allocation.player};
        Trace trace = event(VOICE_OPEN, slot, source_frame);
        enqueue(&trace, NULL);
    }
}

void f_00822E1A(Cpu *c) {
    Voice closing = {0};
    if (g4_capture_active) {
        unsigned slot = arg(c, 0);
        if (slot < MAX_SLOTS) {
            closing = voices[slot];
            close_voice(slot, stop_frame_valid ? stop_frame : source_frame);
        }
        stop_frame_valid = 0;
    }
    g4_live_stop(c, f_00822E1A_orig, &closing);
}

// Ginsu's two synthesis objects occupy +0x58 and +0x70 on the same car actor.
void f_004EDFD0(Cpu *c) {
    if (!g4_capture_active) { f_004EDFD0_orig(c); return; }
    uint32_t saved = ginsu_object;
    ginsu_object = c->ecx;
    f_004EDFD0_orig(c);
    ginsu_object = saved;
}

void f_004CA010(Cpu *c) {
    if (g4_capture_active) {
        for (unsigned i = 0; i < MAX_SLOTS; ++i) {
            if (cars[i].key != c->ecx) continue;
            cars[i] = (Car){0};
            break;
        }
    }
    f_004CA010_orig(c);
}

void f_004E8CA0(Cpu *c) {
    if (!g4_capture_active) { f_004E8CA0_orig(c); return; }
    Allocation saved = allocation;
    unsigned layer = ginsu_object && M32(ginsu_object + 0x70) == c->ecx ? 2 : 1;
    allocation = (Allocation){.owner = car_source(ginsu_object, 0, layer), .instance = c->ecx};
    if (!allocation.owner.family) allocation.owner.family = OTHER_ENGINE;
    f_004E8CA0_orig(c);
    allocation = saved;
}

static void set_owner(unsigned slot, Source owner) {
    Voice *voice = &voices[slot];
    if (voice->owner.emitter && owner.emitter != voice->owner.emitter) {
        binding_error(slot, voice->owner.family, owner.object);
        return;
    }
    voice->owner = owner;
}

static void bind_handle(uint32_t handle, Source owner, const Graph *graph, uint32_t player) {
    uint32_t root = voice_record(handle & 255u);
    if ((int32_t)handle < 0 || !root || M32(root) != handle || !M8(root + 0x6D)) return;
    unsigned channels = M8(root + 0x23);
    for (unsigned child = 0; child < channels && child < CHANNELS; ++child) {
        unsigned slot = M16(root + 4 + child * 2);
        if (slot >= MAX_SLOTS || !voices[slot].generation || voices[slot].handle != handle) continue;
        Voice *voice = &voices[slot];
        if (graph) {
            if ((voice->graph && voice->graph != graph->generation) || (voice->player && voice->player != player)) {
                binding_error(slot, voice->owner.family, 0x0081A451);
                continue;
            }
            voice->graph = graph->generation;
            voice->instance = graph->instance;
            voice->player = player;
        }
        if (owner.family) set_owner(slot, owner);
    }
}

static void ginsu_position(uint32_t object, unsigned layers) {
    for (unsigned layer = 0; layer < layers; ++layer) {
        Source owner = car_source(object, 0, layer + 1);
        bind_handle(M32(object + 0x68 + layer * 0x18), owner, NULL, 0);
    }
}

void f_004EE820(Cpu *c) {
    uint32_t object = c->ecx;
    if (g4_capture_active) ginsu_position(object, 1);
    f_004EE820_orig(c);
}

void f_004EEA00(Cpu *c) {
    uint32_t object = c->ecx;
    if (g4_capture_active) ginsu_position(object, 2);
    f_004EEA00_orig(c);
}

static Graph *find_graph(uint32_t block) {
    if (!block) return NULL;
    for (unsigned i = 0; i < graph_count; ++i)
        if (graphs[i].block == block) return &graphs[i];
    return NULL;
}

// The constructor passes the Csis instance separately from the state block.
// A block is unique until its destroy callback releases it.
static void g4_aems_create(uint32_t block, uint32_t instance) {
    Graph *graph = find_graph(block);
    if (graph) binding_error(MAX_SLOTS, graph->owner.family, 0x0081A86B);
    for (unsigned i = 0; !graph && i < graph_count; ++i)
        if (!graphs[i].block) graph = &graphs[i];
    if (!graph && graph_count < MAX_GRAPHS) graph = &graphs[graph_count++];
    if (!graph) {
        binding_error(MAX_SLOTS, stitch_owner.family, 0x0081A86B);
        return;
    }
    *graph = (Graph){.block = block, .instance = instance, .generation = ++next_graph, .owner = stitch_owner};
}

static void forget_graph(uint32_t block) {
    Graph *graph = find_graph(block);
    if (graph) *graph = (Graph){0};
}

void f_008196E8(Cpu *c) {
    if (g4_capture_active && M32(arg(c, 0) + 0xC)) forget_graph(M32(arg(c, 0) + 4));
    f_008196E8_orig(c);
}

static void attach_instance(uint32_t instance, Source owner) {
    if (!instance) return;
    for (unsigned i = 0; i < graph_count; ++i) {
        Graph *graph = &graphs[i];
        if (!graph->block || graph->instance != instance) continue;
        if (graph->owner.family && (graph->owner.object != owner.object || graph->owner.family != owner.family)) {
            binding_error(MAX_SLOTS, owner.family, instance);
            continue;
        }
        if (!owner.emitter && (owner.family == ROTOR || owner.family == COLLISION_SCRAPE || owner.family == WORLD_OBJECT))
            owner.emitter = graph->owner.emitter ? graph->owner.emitter : ++next_emitter;
        graph->owner = owner;
        for (unsigned slot = 0; slot < MAX_SLOTS; ++slot)
            if (voices[slot].graph == graph->generation) set_owner(slot, owner);
    }
}

static uint32_t csis_instance(uint32_t object, unsigned member_offset) {
    return field_ptr(field_ptr(object, member_offset), 0);
}

// The existing positional-audio hooks supply the object before its pan is
// reduced to a bearing. Use the Csis instance and never join by that bearing.
void g4_capture_vehicle(unsigned category, uint32_t object) {
    if (category == 3) {
        uint32_t controller = field_ptr(object, 0x5C);
        uint32_t heli = field_ptr(controller, 0x28);
        if (!heli || M8(heli + 0x94) != 1) return;
        Source owner = {.family = ROTOR, .object = object, .pose = read_pose(controller + 0x30, controller + 0x50)};
        attach_instance(csis_instance(object, 0x58), owner);
        return;
    }
    unsigned family = category == 1 ? TRAFFIC_ENGINE : category == 2 ? SIREN : 0;
    Source owner = car_source(object, family, 0);
    attach_instance(csis_instance(object, 0x28), owner);
    if (category == 0) attach_instance(csis_instance(object, 0x30), owner);
}

void f_004F10E0(Cpu *c) {
    uint32_t object = c->ecx;
    f_004F10E0_orig(c);
    if (!g4_capture_active) return;
    uint32_t controller = field_ptr(object, 0x40);
    uint32_t velocity = field_ptr(controller, 0x30);
    Source owner = {.family = WORLD_OBJECT, .object = object,
                    .pose = read_pose(field_ptr(controller, 0x28), velocity)};
    if (!velocity) owner.pose.flags |= VELOCITY_VALID;
    attach_instance(csis_instance(object, 0x28), owner);
}

static void collision_scrape(uint32_t object) {
    Source owner = {.family = COLLISION_SCRAPE, .object = object,
                    .pose = read_pose(object + 0x70, 0)};
    attach_instance(csis_instance(object, 0x38), owner);
}

void f_004EF360(Cpu *c) {
    uint32_t object = c->ecx;
    f_004EF360_orig(c);
    if (!g4_capture_active) return;
    uint32_t wrapper = field_ptr(object, 0x30);
    if (!wrapper) {
        collision_scrape(object);
        return;
    }
    for (unsigned i = 0; i < MAX_SLOTS; ++i) {
        if (stitches[i].wrapper) continue;
        // The stationary impact uses controller 0. Scrape uses the moving
        // controller 1, which UpdateParams refreshes from event +0xA0.
        Pose impact = read_pose(object + 0x60, 0);
        impact.flags |= VELOCITY_VALID;
        stitches[i] = (Stitch){.wrapper = wrapper,
            .owner = {.family = COLLISION_STITCH, .object = object, .emitter = ++next_emitter,
                      .pose = impact}};
        return;
    }
    binding_error(MAX_SLOTS, COLLISION_STITCH, 0x004EF360);
}

void f_004EF7F0(Cpu *c) {
    uint32_t object = c->ecx;
    if (g4_capture_active) collision_scrape(object);
    f_004EF7F0_orig(c);
}

void f_004CCE50(Cpu *c) {
    if (g4_capture_active) {
        for (unsigned i = 0; i < MAX_SLOTS; ++i) {
            if (stitches[i].wrapper != c->ecx) continue;
            stitches[i] = (Stitch){0};
            break;
        }
    }
    f_004CCE50_orig(c);
}

void f_004C7A00(Cpu *c) {
    if (!g4_capture_active) { f_004C7A00_orig(c); return; }
    // cSTICH_PlayBack::Update calls Play(sample, wrapper + 4) after dequeue.
    const uint32_t wrapper = arg(c, 0) - 4;
    Source saved = stitch_owner;
    stitch_owner = (Source){0};
    for (unsigned i = 0; i < MAX_SLOTS; ++i) {
        if (stitches[i].wrapper != wrapper) continue;
        stitch_owner = stitches[i].owner;
        break;
    }
    f_004C7A00_orig(c);
    stitch_owner = saved;
}

static void g4_aems_dispatch(Cpu *c, uint32_t target) {
    uint32_t saved = aems_block;
    aems_block = arg(c, 0) - 0x18;
    dispatch(c, target);
    aems_block = saved;
}

void f_0081A86B(Cpu *c) {
    if (g4_capture_active) g4_0081A86B(c);
    else f_0081A86B_orig(c);
}

void f_0081F98A(Cpu *c) {
    if (g4_capture_active) g4_0081F98A(c);
    else f_0081F98A_orig(c);
}

void f_0081A330(Cpu *c) {
    Graph *graph = g4_capture_active ? find_graph(aems_block) : NULL;
    if (!graph) { f_0081A330_orig(c); return; }
    Allocation saved = allocation;
    allocation = (Allocation){.owner = graph->owner, .instance = graph->instance,
                              .player = arg(c, 0), .graph = graph->generation};
    f_0081A330_orig(c);
    allocation = saved;
}

void f_0081A451(Cpu *c) {
    Graph *graph = g4_capture_active ? find_graph(aems_block) : NULL;
    if (graph) {
        uint32_t player = arg(c, 0);
        bind_handle(M32(player + 8), graph->owner, graph, player);
    }
    f_0081A451_orig(c);
}

static unsigned render_slot(uint32_t render) {
    uint32_t offset = render - M32(RENDER_TABLE);
    return offset % RENDER_SIZE ? MAX_SLOTS : offset / RENDER_SIZE;
}

static void g4_ramp_due(Cpu *c) {
    unsigned slot = render_slot(c->esi);
    if (slot >= MAX_SLOTS || !voices[slot].generation) return;
    Trace trace = event(RAMP_DUE, slot, source_frame);
    enqueue(&trace, NULL);
}

static void spatial_sample(const Trace *dry, uint32_t render) {
    Voice *voice = &voices[dry->slot];
    if (!dry->emitter || dry->frame < voice->next_spatial || M32(0x00925E90u) != 6) return;
    voice->next_spatial = dry->frame + 1024;
    Trace info = *dry;
    info.type = VOICE_SPATIAL;
    info.bytes = 0;
    info.dsp = voice->owner.origin ? voice->owner.origin : voice->owner.object;
    info.stage[0] = voice->owner.pose.flags;
    uint32_t filter = M32(render + 0x54), highpass = M32(render + 0x58);
    info.stage[1] = filter != 0;
    info.stage[2] = M16(0x009C2046u);
    info.stage[3] = highpass != 0;
    memcpy(info.dry_from, voice->owner.pose.velocity, 3 * sizeof(float));
    memcpy(info.dry_from + 3, G + 0x00914540u, 3 * sizeof(float));
    float power = 0;
    for (unsigned i = 0; i < CHANNELS - 1; ++i) power += dry->dry_to[i] * dry->dry_to[i];
    uint32_t root = voice_record(voice->root);
    int current = root && M32(root) == voice->handle;
    info.dry_to[0] = sqrtf(power);
    info.dry_to[1] = current ? M16(root + 0x8E) / 4096.0f : NAN;
    // 00824F3A writes alpha = 2 * requested cutoff / output rate.
    info.dry_to[2] = (filter ? MF32(filter + 0x24) : 1) * (info.stage[2] * 0.5f);
    info.dry_to[3] = highpass ? MF32(highpass + 0x50) * (info.stage[2] * 0.5f) : 0;
    info.dry_to[4] = current ? M16(root + 0x8C) / 4096.0f : NAN;
    enqueue(&info, NULL);
}

static void g4_voice_observe(Cpu *c, int ramp) {
    unsigned slot = render_slot(c->esi);
    unsigned offset = ramp ? 0 : c->ebx;
    stop_frame_valid = (int32_t)c->eax < 0 && !ramp;
    stop_frame = source_frame + offset;
    if (slot >= MAX_SLOTS || (!capture_mix && !voices[slot].generation) ||
        ((int32_t)c->eax <= 0 && (capture_mix || !ramp))) return;
    unsigned frames = (int32_t)c->eax > 0 ? c->eax : 0;
    uint32_t samples = M32(0x009C23F4u);
    if (offset > MAX_FRAMES || frames > MAX_FRAMES - offset || (ramp && frames > 16) || !pointer(samples)) {
        Trace trace = event(TRACE_ERROR, slot, source_frame);
        enqueue(&trace, NULL);
        return;
    }
    Trace trace = event(ramp ? VOICE_RAMP : VOICE_DRY, slot, source_frame + offset);
    trace.frames = frames;
    // The native ramp reads 16 samples even when the DSP reports a shorter positive result.
    trace.bytes = (capture_mix && ramp ? 16 : frames) * sizeof(float);
    trace.dsp = M32(c->esi + 0x40);
    for (unsigned i = 0; i < 5; ++i) {
        uint32_t stage = M32(c->esi + 0x48 + 4 * i);
        if (pointer(stage)) trace.stage[i] = M32(stage);
    }
    unsigned channels = M8(0x009C2319u);
    for (unsigned i = 0; i < channels && i < CHANNELS; ++i) {
        trace.dry_to[i] = MF32(c->esi + 0x1C + i * 4);
        trace.dry_from[i] = ramp ? MF32(c->esi + 4 + i * 4) : trace.dry_to[i];
    }
    unsigned buses = M32(0x0090BD18u);
    uint32_t fx_from = M32(c->esi + 0x34), fx_to = M32(c->esi + 0x38);
    for (unsigned i = 0; i < buses && i < FX_BUSES; ++i) {
        trace.fx_to[i] = MF32(fx_to + i * 4);
        trace.fx_from[i] = ramp ? MF32(fx_from + i * 4) : trace.fx_to[i];
    }
    enqueue(&trace, G + samples);
    if (frames) spatial_sample(&trace, c->esi);
}

#ifdef NFS_JOC_LIVE
#include "../media/joc/g4_atmos.h"
#endif
#include "g4_live.h"
#include "g4_headphone_live.h"

void g4_headphone_prepare(void) {
    static bool checked;
    if (checked) return;
    checked = true;
#ifdef NFS_JOC_LIVE
    if (joc_live_requested()) return;
#endif
    headphone_init();
}

static void g4_voice_return(Cpu *c, int ramp) {
    g4_voice_observe(c, ramp);
#ifdef NFS_JOC_LIVE
    uint64_t stamp = atmos.enabled ? joc_trace_stamp() : 0;
#endif
    g4_live_dry(c, ramp);
#ifdef NFS_JOC_LIVE
    if (stamp) stage_ticks += joc_trace_stamp() - stamp;
#endif
    headphone_voice(c, ramp);
}
static void g4_mix_error(uint32_t site) {
    Trace trace = {.frame = source_frame, .type = TRACE_ERROR, .dsp = site};
    enqueue(&trace, NULL);
}

static void g4_mix_start(Cpu *c) {
    unsigned frames = M32(c->ebp + 12);
    if (headphones) headphone_begin(frames);
#ifdef NFS_JOC_LIVE
    if (atmos.enabled) {
        uint64_t stamp = joc_trace_stamp();
        bool direct = M8(0x009C2319u) == CHANNELS && M8(0x009C231Au) && M16(0x009C2046u) == JOC_SOURCE_RATE;
        for (unsigned ch = 0; direct && ch < CHANNELS; ++ch) {
            uint32_t master = M32(0x009C2448u + ch * 4);
            direct = master && M32(master) == 0x00825957u &&
                     !M32(master + 8) && !M32(0x009C2460u + ch * 4);
        }
        atmos_begin(frames, direct);
        if (stamp) stage_ticks += joc_trace_stamp() - stamp;
    }
#endif
    if (!capture_mix) return;
    if (M8(0x009C2319u) != CHANNELS || !M8(0x009C231Au) || !frames || frames > MAX_FRAMES) {
        g4_mix_error(0x00823151u);
        return;
    }
    Trace trace = {.type = MIX_START, .frame = source_frame, .frames = frames,
                   .dsp = M32(0x009C2524u), .codec = c->cw, .player = M32(0x00925E90u)};
    for (unsigned ch = 0; ch < CHANNELS; ++ch) {
        uint32_t master = M32(0x009C2448u + ch * 4);
        uint32_t filter = M32(0x009C2460u + ch * 4);
        uint32_t child = master ? M32(master + 8) : 0;
        trace.dry_from[ch] = MF32(0x009C242Cu + ch * 4);
        trace.dry_to[ch] = master ? M32(master) : 0;
        // These are guest function addresses, exactly representable as float.
        if (ch < 3) trace.position[ch] = filter ? M32(filter) : (child ? M32(child) : 0);
        else trace.listener[ch - 3] = filter ? M32(filter) : (child ? M32(child) : 0);
    }
    enqueue(&trace, NULL);
}

// The FX DSP has already produced a mono return. Save the input to its pan
// operation, before it touches a master plane, with the original gain(s).
static void g4_wet_accumulate(Cpu *c, int ramp) {
    unsigned frames = ramp ? 16 : M32(c->esp);
    uint32_t samples = M32(c->esp + 8), out = M32(c->esp + 12);
    uint32_t kernel = ramp ? 0x0082279Fu : M32(0x009C2524u);
    // At the end of a 16-frame wet ramp, the x87 kernel can be called
    // with count zero. It still processes the four samples before its pointers.
    unsigned back = !frames && kernel == 0x008251F0u ? 4 : 0;
    if ((!frames && !back) || frames > MAX_FRAMES || !pointer(samples - back * sizeof(float))) {
        g4_mix_error(ramp ? 0x0082279Fu : 0x00820DA3u);
        return;
    }
    for (unsigned ch = 0; ch < CHANNELS; ++ch) {
        uint32_t plane = M32(0x009C2410u + 4 * ch), offset = out - plane;
        if (offset != 0 && offset != 16 * sizeof(float)) continue;
        if (back && !offset) break;
        Trace trace = {.type = ramp ? WET_RAMP : WET_FLAT, .frame = source_frame + offset / sizeof(float) - back,
                       .slot = ch, .frames = frames + back, .bytes = (frames + back) * sizeof(float),
                       .dsp = kernel};
        trace.dry_from[0] = MF32(c->esp);
        trace.dry_to[0] = MF32(c->esp + 4);
        enqueue(&trace, G + samples - back * sizeof(float));
        return;
    }
    g4_mix_error(0x00820DA3u);
}

static void g4_chunk_pcm(Cpu *c, uint32_t frames, uint32_t pcm) {
    if (capture_mix) {
        if (M8(0x009C2319u) == CHANNELS && frames && frames <= MAX_FRAMES && pointer(pcm)) {
            Trace trace = {.type = MIX_PCM, .frame = source_frame, .frames = frames,
                           .bytes = frames * CHANNELS * 2, .dsp = pcm};
            enqueue(&trace, headphone_active && headphone_frames == frames ? (const void *)headphone_reference : G + pcm);
        } else g4_mix_error(0x00823485u);
    }
#ifdef NFS_JOC_LIVE
    if (M8(0x009C2319u) == CHANNELS && pointer(pcm)) {
        uint64_t stamp = atmos.enabled ? joc_trace_stamp() : 0;
        atmos_finish(pcm, frames);
        if (stamp) stage_ticks += joc_trace_stamp() - stamp;
    }
#endif
    headphone_active = false;
    g4_chunk_end(c, frames);
}

static void g4_chunk_end(Cpu *c, uint32_t frames) {
    (void)c;
    stop_frame_valid = 0;
    source_frame += frames;
    live_chunks += live_mode != LIVE_OFF;
    live_tick();
}

static void g4_mutant_refill(Cpu *c) {
    if (mutated || M32(0x00925E90u) != 6 || M8(0x009C2319u) != CHANNELS) {
        g4_0082049E(c);
        return;
    }
    uint32_t pcm = M32(arg(c, 0)), frames = arg(c, 1);
    g4_0082049E(c);
    if (pointer(pcm) && frames) {
        M16(pcm) ^= 1;
        mutated = 1;
    }
}

void f_0082049E(Cpu *c) {
    static int live_checked;
    if (!live_checked) {
        live_checked = 1;
        g4_live_init();
#ifdef NFS_JOC_LIVE
        if (!atmos.enabled)
#endif
            g4_headphone_prepare();
        if (headphones) live_mode = LIVE_OFF;
    }
#ifdef NFS_JOC_LIVE
    uint64_t stamp = M32(c->esp) == 0x00820A85u ? joc_trace_stamp() : 0;
    unsigned frames = stamp ? arg(c, 1) : 0;
    if (stamp) stage_ticks = 0;
#endif
    refill(c);
#ifdef NFS_JOC_LIVE
    if (stamp) {
        uint64_t end = joc_trace_stamp();
        uint32_t id = joc_snd_output();
        JOC_AT(GUEST_MIX, id, stamp, end, frames, 0, 0, 0, 0, 0);
        if (atmos.enabled) JOC_AT(STAGE, id, stamp, end, frames, stage_ticks, 0, 0, 0, 0);
    }
#endif
}

void g4_pcm_write(uint32_t p, uint32_t bytes) {
    if (!bytes) return;
    if (!pointer(p) || bytes % (CHANNELS * 2)) {
        Trace trace = {.frame = source_frame, .type = TRACE_ERROR};
        enqueue(&trace, NULL);
        return;
    }
    while (bytes) {
        uint32_t size = bytes < PCM_BYTES ? bytes : PCM_BYTES;
        uint32_t frames = size / (2 * CHANNELS);
        Trace trace = {.type = PCM_WRITE, .frame = game_pcm_frame, .frames = frames, .bytes = size};
        enqueue(&trace, G + p);
        game_pcm_frame += frames;
        p += size;
        bytes -= size;
    }
}
