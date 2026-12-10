// Offline execution of the translated MW refill, mixer, gain ramp and PCM
// converter. The two fixture DSP chains supply fixed buffers at the game ABI.
#include "g4_capture.c"
#ifdef NFS_JOC_LIVE
// This isolated guest fixture has no DirectSound device or diagnostic session.
uint32_t joc_snd_output(void) { return 0; }
uint64_t joc_trace_stamp(void) { return 0; }
void joc_trace_emit(JocTraceEvent event, uint32_t output, uint64_t start, uint64_t end,
                    uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {}
#endif
#include "g4_test_guest.inc"

uint8_t *G;
const char *diag_dir;
int diag_on;
static unsigned motion_checks, motion_starts, motion_fallbacks;
static HeadPose *motion_fixture;

void diag_event(const char *fmt, ...) {
    if (!strncmp(fmt, "g4 head tracking:", sizeof "g4 head tracking:" - 1)) ++motion_fallbacks;
}
uint64_t host_ticks(void) { return 0; }

const char *g4_head_motion_prepare(void) {
    ++motion_checks;
    const char *fixture = getenv("G4_TEST_MOTION");
    if (fixture && !strcmp(fixture, "scripted")) return NULL;
    return fixture && !strcmp(fixture, "denied") ? "motion permission unavailable" : "no motion-capable headphones";
}

void g4_head_motion_start(HeadPose *feed) {
    ++motion_starts;
    motion_fixture = feed;
}

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "line %d: %s\n", __LINE__, #x); exit(1); } } while (0)

enum {
    RENDERS = 0xC00000, HANDLES = 0xC10000, SCRATCH = 0xC20000, PLANES = 0xC30000,
    INT_PLANES = 0xC40000, PCM = 0xC50000, MIX_PTR = 0xC60000, DSP = 0xC70000,
    STACK = 0xE00000, TEST_DSP = 0xDEAD01, TEST_WET = 0xDEAD02, BLOCKS = 8
};

// These services are outside the render proof. The fixture sets the refill
// budget, leaves other Snd clients idle, and never terminates a DSP in render.
void f_0081BB18(Cpu *c) { c->esp += 4; }
void f_0081BB45(Cpu *c) { c->esp += 4; }
void f_0081E228(Cpu *c) { c->esp += 4; }
void f_008230F4(Cpu *c) { (void)c; abort(); }
void f_004CA010_orig(Cpu *c) { (void)c; }
void f_004F10E0_orig(Cpu *c) { (void)c; }
void guest_divide_error(Cpu *c, uint32_t at) { (void)c; (void)at; abort(); }

static unsigned rendered[2];
static float samples[2][BLOCKS * MAX_FRAMES];

static void fixture_wet(Cpu *c) {
    unsigned frames = arg(c, 0);
    CHECK(frames == MAX_FRAMES);
    for (unsigned i = 0; i < frames; ++i)
        MF32(SCRATCH + i * 4) = (float)((int)((i * 53) % 773) - 386);
    Cpu pan = {.esp = STACK + 0x2000, .cw = c->cw};
    MF32(pan.esp) = .25f;
    MF32(pan.esp + 4) = .75f;
    M32(pan.esp + 8) = SCRATCH;
    M32(pan.esp + 12) = PLANES;
    if (capture_mix) g4_wet_accumulate(&pan, 1);
    pan.esp -= 4;
    f_0082279F(&pan);
    M32(pan.esp) = frames - 16;
    M32(pan.esp + 8) = SCRATCH + 64;
    M32(pan.esp + 12) = PLANES + 64;
    if (capture_mix) g4_wet_accumulate(&pan, 0);
    pan.esp -= 4;
    f_008251F0(&pan);
    // The same pointers with count zero exercise the retail short-block edge.
    M32(pan.esp) = 0;
    if (capture_mix) g4_wet_accumulate(&pan, 0);
    pan.esp -= 4;
    f_008251F0(&pan);
    c->esp += 4;
}

void dispatch(Cpu *c, uint32_t target) {
    if (target == 0x008251F0u) { f_008251F0(c); return; }
    if (target == 0x00825957u) { f_00825957_orig(c); return; }
    if (target == TEST_WET) { fixture_wet(c); return; }
    CHECK(target == TEST_DSP);
    unsigned slot = (arg(c, 0) - DSP) / 0x10;
    unsigned count = arg(c, 1);
    CHECK(slot < 2 && count <= MAX_FRAMES && arg(c, 3) == SCRATCH);
    for (unsigned n = 0; n < count; ++n) {
        unsigned frame = rendered[slot]++;
        CHECK(frame < BLOCKS * MAX_FRAMES);
        MF32(SCRATCH + n * 4) = samples[slot][frame];
    }
    c->eax = count;
    c->esp += 4;
}

static void setup(void) {
    M8(0x009C2318u) = 2;
    M8(0x009C2319u) = CHANNELS;
    M8(0x009C231Au) = 1;
    M8(0x009C205Fu) = 5;
    M8(0x009C2060u) = 1;
    M32(0x00925E90u) = 6;
    M32(0x009C2428u) = INT_PLANES;
    M32(0x009C23F4u) = SCRATCH;
    M32(0x009C2524u) = 0x008251F0u;
    M32(VOICE_TABLE) = HANDLES;
    M32(RENDER_TABLE) = RENDERS;
    M32(0x009C218Cu) = 2;
    M32(MIX_PTR) = PCM;
    for (unsigned ch = 0; ch < CHANNELS; ++ch) {
        uint32_t converter = DSP + 0x100 + ch * 0x10;
        M32(0x009C2448u + ch * 4) = converter;
        M32(converter) = 0x00825957u;
        M32(0x009C2410u + ch * 4) = PLANES + ch * 0x1000;
    }
    for (unsigned slot = 0; slot < 2; ++slot) {
        uint32_t record = RENDERS + slot * RENDER_SIZE, root = HANDLES + slot * VOICE_SIZE;
        uint32_t chain = DSP + slot * 0x10, handle = 0x100u | slot;
        M8(record) = 2;
        M32(record + 0x40) = chain;
        M32(chain) = TEST_DSP;
        M32(root) = handle;
        M16(root + 4) = slot;
        M16(root + 0x1C) = 0x1234;
        M8(root + 0x23) = 1;
        M8(root + 0x6D) = 1;
        voices[slot] = (Voice){.handle = handle, .root = slot, .generation = slot + 1,
                               .owner = {.family = slot + 1}};
    }
}

static void render(FILE *out, int mode) {
    refill = mode == 2 ? g4_mutant_refill :
             mode == 1 || mode == 3 || mode >= 5 ? g4_0082049E : f_0082049E_orig;
    for (unsigned block = 0; block < BLOCKS; ++block) {
        if (motion_fixture) {
            static HeadCenter center;
            double half_angle = block * (-.7853981633974483 / (BLOCKS - 1));
            HeadQuaternion sample = {.z = sin(half_angle), .w = cos(half_angle)};
            head_pose_publish(motion_fixture, head_motion_relative(&center, sample, block * .02));
        }
        for (unsigned slot = 0; slot < 2; ++slot) {
            uint32_t record = RENDERS + slot * RENDER_SIZE;
            M8(record + 1) = slot == block % 2;
            for (unsigned ch = 0; ch < CHANNELS; ++ch) {
                MF32(record + 4 + ch * 4) = .125f;
                MF32(record + 0x1C + ch * 4) = (ch + slot + 1) * .125f;
            }
        }
        Cpu cpu = {.esp = STACK, .cw = 0x37F};
        M32(STACK + 4) = MIX_PTR;
        M32(STACK + 8) = MAX_FRAMES;
        M32(0x009C22BCu) = MAX_FRAMES;
        f_0082049E(&cpu);
        CHECK(cpu.esp == STACK + 4 && cpu.top == 0);
        CHECK(rendered[0] == (block + 1) * MAX_FRAMES && rendered[0] == rendered[1]);
        CHECK(fwrite(G + PCM, PCM_BYTES, 1, out) == 1);
        if (capture_mix) g4_pcm_write(PCM, PCM_BYTES);
    }
    CHECK(!fclose(out));
}

static void verify_records(int mode) {
    uint64_t count = atomic_load(&produced);
    if (!mode) { CHECK(!count && !source_frame); return; }
    unsigned due = 0, ramps = 0, dry = 0;
    for (unsigned block = 0; block < BLOCKS; ++block) {
        unsigned covered[2] = {0, 0};
        while (due + ramps + dry < count) {
            Trace *t = &queue[due + ramps + dry].trace;
            if (t->frame >= (block + 1) * MAX_FRAMES) break;
            CHECK(t->slot < 2 && t->handle == (0x100u | t->slot) && t->generation == t->slot + 1);
            CHECK(t->azimuth == 0x1234);
            if (t->type == RAMP_DUE) { ++due; continue; }
            CHECK(t->bytes == t->frames * sizeof(float));
            CHECK(t->frame == block * MAX_FRAMES + covered[t->slot]);
            covered[t->slot] += t->frames;
            if (t->type == VOICE_RAMP) { CHECK(t->frames == 16); ++ramps; }
            else { CHECK(t->type == VOICE_DRY); ++dry; }
        }
        CHECK(covered[0] == MAX_FRAMES && covered[1] == MAX_FRAMES);
    }
    CHECK(due == BLOCKS && ramps == BLOCKS && dry == 2 * BLOCKS && !atomic_load(&dropped));
    CHECK(source_frame == BLOCKS * MAX_FRAMES && mutated == (mode == 2));
    printf("equal-bearing frames=%u ramps=%u/%u\n", BLOCKS * MAX_FRAMES, ramps, due);
}

static void verify_emitter_binding(void) {
    const uint32_t block = 0xC80000, instance = 0xCA0000, car = 0xCB1000;
    const uint32_t heli = 0xCC0000, controller = 0xCC1000, state = 0xCC2000, members = 0xCC3000;
    g4_aems_create(block, instance);
    g4_aems_create(block + 0x100, instance + 0x100);
    uint32_t old_generation = graphs[0].generation;
    bind_handle(0x100, (Source){0}, &graphs[0], 0xCA1000);
    bind_handle(0x101, (Source){0}, &graphs[1], 0xCA1100);
    Source cop = {.object = 0xCB0000, .family = COP_ENGINE, .origin = car, .emitter = car_id(car),
                  .pose = {.position = {0, 10, 0}, .flags = POSE_VALID}};
    attach_instance(instance, cop);
    CHECK(voices[0].owner.emitter && !voices[1].owner.emitter);
    M32(heli + 0x5C) = controller;
    M32(controller + 0x28) = state;
    M8(state + 0x94) = 1;
    MF32(controller + 0x34) = 10;
    MF32(controller + 0x54) = 7;
    M32(heli + 0x58) = members;
    M32(members) = instance + 0x100;
    g4_capture_vehicle(3, heli);
    CHECK(voices[1].owner.emitter && voices[0].owner.emitter != voices[1].owner.emitter);
    CHECK(voices[0].owner.family == COP_ENGINE && voices[1].owner.family == ROTOR);
    CHECK(voices[1].owner.pose.position[1] == 10 && voices[1].owner.pose.velocity[1] == 7);
    forget_graph(block);
    g4_aems_create(block, instance);
    const uint32_t fountain = 0xCD0000, fountain_ctl = 0xCD1000, fountain_members = 0xCD2000;
    M32(fountain + 0x28) = fountain_members;
    M32(fountain_members) = instance;
    M32(fountain + 0x40) = fountain_ctl;
    M32(fountain_ctl + 0x28) = fountain_ctl + 0x60;
    MF32(fountain_ctl + 0x64) = 10;
    g4_capture_active = 1;
    f_004F10E0(&(Cpu){.ecx = fountain});
    CHECK(graphs[0].owner.family == WORLD_OBJECT && graphs[0].owner.pose.position[1] == 10);
    CHECK(graphs[0].owner.pose.flags == (POSE_VALID | VELOCITY_VALID));
    CHECK(graphs[0].generation != old_generation);
    CHECK(graphs[0].owner.emitter != voices[0].owner.emitter && voices[0].graph == old_generation);
    bind_handle(0x200, cop, NULL, 0);
    CHECK(voices[0].handle == 0x100 && voices[0].graph == old_generation);
    CHECK(car_id(car) == cop.emitter);
    f_004CA010(&(Cpu){.ecx = car});
    CHECK(car_id(car) != cop.emitter);
    printf("emitter identity PASS (equal bearings, rotor and ambience poses, delayed binding and lifetime reuse)\n");
}

// Feed recorded controls and DSP returns through the same translated kernels
// and channel interleave. The game's PCM is only used as the reference.
static void replay_call(Cpu *c, void (*fn)(Cpu *), const uint32_t *argv, unsigned count) {
    c->esp = STACK;
    memcpy(G + STACK + 4, argv, count * sizeof *argv);
    fn(c);
    CHECK(c->esp == STACK + 4 && c->top == 0);
}

static void replay_accumulate(Cpu *c, uint32_t kernel, unsigned channel, unsigned offset, unsigned frames,
                              int ramp, float from, float to) {
    uint32_t dst = PLANES + channel * 0x1000 + offset * sizeof(float);
    uint32_t a, b;
    memcpy(&a, &from, sizeof a);
    memcpy(&b, &to, sizeof b);
    if (ramp) {
        const uint32_t args[] = {a, b, SCRATCH, dst};
        replay_call(c, f_0082279F, args, 4);
    } else {
        const uint32_t args[] = {frames, b, SCRATCH, dst};
        CHECK(kernel == 0x008251F0u);
        replay_call(c, f_008251F0, args, 4);
    }
}

static void replay_begin(Cpu *c, const Trace *block) {
    *c = (Cpu){.cw = block->codec};
    for (unsigned ch = 0; ch < CHANNELS; ++ch) {
        uint32_t plane = PLANES + ch * 0x1000;
        memset(G + plane, 0, MAX_FRAMES * sizeof(float));
        if (block->dry_from[ch] != 0) {
            MF32(MIX_PTR) = block->dry_from[ch];
            const uint32_t args[] = {MIX_PTR, plane};
            replay_call(c, f_008226B4, args, 2);
        }
    }
}

static void replay_finish(Cpu *c, const Trace *block) {
    for (unsigned ch = 0; ch < CHANNELS; ++ch) {
        float filter = ch < 3 ? block->position[ch] : block->listener[ch - 3];
        if (filter || block->dry_to[ch] != 0x00825957u) {
            fprintf(stderr, "unreplayed master chain at frame %llu plane %u: filter %08x converter %08x\n",
                    (unsigned long long)block->frame, ch, (unsigned)filter, (unsigned)block->dry_to[ch]);
            exit(1);
        }
        uint32_t dst = INT_PLANES + ch * block->frames * 2;
        const uint32_t args[] = {DSP, block->frames, PLANES + ch * 0x1000, dst, 0};
        replay_call(c, f_00825957_orig, args, 5);
    }
    const uint8_t order[] = {4, 1, 0, 5, 3, 2}; // 00823459..0082346D
    memcpy(G + MIX_PTR, order, sizeof order);
    const uint32_t args[] = {block->frames, CHANNELS, MIX_PTR, INT_PLANES, PCM};
    replay_call(c, f_00825C0B, args, 5);
}

// G4_REPLAY_LIVE=1: each positioned dry block first runs the production NFS_G4_OBJECTS=on path
// (g4_live_dry/g4_live_restore) on a render record holding the captured gains; EA then mixes
// the gains that path left visible. Off and On replays of one capture are sample matched.
static int replay_live;
static uint64_t replay_routed;
static void replay_objects(Trace *t, uint64_t chunk, int ramp) {
    uint32_t record = RENDERS + t->slot * RENDER_SIZE, root = HANDLES + t->slot * VOICE_SIZE;
    for (unsigned ch = 0; ch < CHANNELS; ++ch) {
        MF32(record + 4 + ch * 4) = t->dry_from[ch];
        MF32(record + 0x1C + ch * 4) = t->dry_to[ch];
    }
    M32(root) = t->handle;
    M16(root + 0x1C) = (uint16_t)t->azimuth;
    if (voices[t->slot].generation != t->generation)
        voices[t->slot] = (Voice){.generation = t->generation, .handle = t->handle, .root = t->slot,
                                  .owner = {.emitter = t->emitter, .pose = {.flags = POSE_VALID}}};
#ifdef NFS_JOC_LIVE
    if (atmos.enabled) {
        voices[t->slot].owner.family = t->family;
        memcpy(voices[t->slot].owner.pose.position, t->position, sizeof t->position);
        memcpy(G + 0x00914430u, t->listener, sizeof t->listener);
    }
#endif
    source_frame = chunk;
    Cpu lc = {.esi = record, .eax = t->frames, .ebx = (uint32_t)(t->frame - chunk)};
    uint64_t before = live_routed + live_omitted;
    g4_live_dry(&lc, ramp);
    replay_routed += live_routed + live_omitted != before;
    for (unsigned ch = 0; ch < CHANNELS; ++ch) {
        t->dry_from[ch] = MF32(record + 4 + ch * 4);
        t->dry_to[ch] = MF32(record + 0x1C + ch * 4);
    }
    g4_live_restore(&lc);
}

static void replay_mix(const char *trace_path, const char *native_path, const char *output_path) {
    replay_live = getenv("G4_REPLAY_LIVE") != NULL;
#ifdef NFS_JOC_LIVE
    const char *joc_path = getenv("G4_REPLAY_JOC");
    FILE *joc = joc_path ? fopen(joc_path, "wb") : NULL;
    CHECK(!joc_path || joc);
    if (joc) atmos.enabled = replay_live = true;
    uint64_t begin = 0, limit = UINT64_MAX;
    const char *extent = getenv("G4_REPLAY_EXTENT");
    if (extent) CHECK(sscanf(extent, "%llu:%llu", &begin, &limit) == 2 && begin < limit);
    atmos.epoch = begin;
#endif
    if (replay_live) {
        live_mode = LIVE_ON;
        M8(0x009C2319u) = CHANNELS;
        M32(VOICE_TABLE) = HANDLES;
        M32(0x009C218Cu) = MAX_SLOTS;
        M32(RENDER_TABLE) = RENDERS;
        M32(0x009C23F4u) = SCRATCH;
        for (unsigned ch = 0; ch < CHANNELS; ++ch) M32(0x009C2410u + ch * 4) = PLANES + ch * 0x1000;
    }
    FILE *trace = fopen(trace_path, "rb"), *native = fopen(native_path, "wb"), *out = fopen(output_path, "wb");
    char format[8];
    CHECK(trace && native && out && fread(format, 1, sizeof format, trace) == sizeof format);
    CHECK(!memcmp(format, "G4NULL01", sizeof format));
    uint64_t frames = 0, committed = 0, dry = 0, ramps = 0, wet = 0, declick = 0, race = 0, records = 0;
    unsigned truncated = 0;
    Trace block = {0}, t;
    Cpu c;
    Entry entry;
    size_t n;
    while ((n = fread(&t, 1, sizeof t, trace))) {
        CHECK(n != sizeof t || t.bytes <= sizeof entry.data);
        if (n != sizeof t || (t.type != PCM_WRITE && fread(entry.data, 1, t.bytes, trace) != t.bytes)) {
            truncated = 1;
            break;
        }
        ++records;
        switch (t.type) {
        case TRACE_ERROR:
            fprintf(stderr, "trace error at frame %llu site %08x slot %u\n",
                    (unsigned long long)t.frame, t.dsp, t.slot);
            exit(1);
        case MIX_START:
            CHECK(!block.frames && frames == t.frame && t.frames && t.frames <= MAX_FRAMES && !t.bytes);
            block = t;
            for (unsigned ch = 0; ch < CHANNELS; ++ch) declick += block.dry_from[ch] != 0;
            replay_begin(&c, &block);
#ifdef NFS_JOC_LIVE
            if (joc) {
                bool direct = true;
                for (unsigned ch = 0; direct && ch < CHANNELS; ++ch)
                    direct = block.dry_to[ch] == 0x00825957u && !(ch < 3 ? block.position[ch] : block.listener[ch - 3]);
                atmos_begin(block.frames, direct);
            }
#endif
            break;
        case VOICE_DRY:
        case VOICE_RAMP:
        case WET_FLAT:
        case WET_RAMP: {
            int is_wet = t.type == WET_FLAT || t.type == WET_RAMP;
            int ramp = t.type == VOICE_RAMP || t.type == WET_RAMP;
            unsigned samples = ramp ? 16 : t.frames;
            CHECK(block.frames && t.frame >= frames && t.frame - frames + samples <= block.frames);
            CHECK(samples && t.bytes == samples * sizeof(float));
            memcpy(G + SCRATCH, entry.data, t.bytes);
            if (is_wet) {
                CHECK(t.slot < CHANNELS);
                ++wet;
                replay_accumulate(&c, t.dsp, t.slot, (unsigned)(t.frame - frames), samples, ramp,
                                  t.dry_from[0], t.dry_to[0]);
            } else {
                dry += !ramp;
                ramps += ramp;
                if (replay_live && t.emitter && t.generation) replay_objects(&t, frames, ramp);
                for (unsigned ch = 0; ch < CHANNELS; ++ch) {
                    float from = t.dry_from[ch], to = t.dry_to[ch];
                    if ((ramp && from != to) || to != 0)
                        replay_accumulate(&c, block.dsp, ch, (unsigned)(t.frame - frames), samples,
                                          ramp && from != to, from, to);
                }
            }
            break;
        }
        case MIX_PCM:
            CHECK(t.frames == block.frames && t.frame == frames && t.bytes == t.frames * 2 * CHANNELS);
            replay_finish(&c, &block);
#ifdef NFS_JOC_LIVE
            if (joc) {
                JocLiveSample samples[MAX_FRAMES];
                source_frame = frames;
                atmos_finish(PCM, t.frames);
                g4_atmos_commit(G + PCM, t.frames, samples);
                uint64_t first = frames > begin ? frames : begin;
                uint64_t last = frames + t.frames < limit ? frames + t.frames : limit;
                if (last > first) {
                    unsigned offset = (unsigned)(first - frames), n = (unsigned)(last - first);
                    CHECK(fwrite(samples + offset, sizeof samples[0], n, joc) == n);
                    CHECK(fwrite(G + PCM + offset * 2 * CHANNELS, 2 * CHANNELS, n, out) == n);
                    CHECK(fwrite(entry.data + offset * 2 * CHANNELS, 2 * CHANNELS, n, native) == n);
                }
            } else
#endif
            {
                CHECK(fwrite(G + PCM, 1, t.bytes, out) == t.bytes);
                CHECK(fwrite(entry.data, 1, t.bytes, native) == t.bytes);
            }
            frames += t.frames;
            if (block.player == 6) race += t.frames;
            block.frames = 0;
            break;
        case PCM_WRITE:
            CHECK(committed == t.frame && t.bytes == t.frames * CHANNELS * 2);
            committed += t.frames;
            break;
        case VOICE_OPEN:
#ifdef NFS_JOC_LIVE
            if (joc) {
                if (t.slot < MAX_SLOTS) voices[t.slot].generation = 0;
                break;
            }
            // Fall through for the PCM-only replay.
#endif
        case VOICE_CLOSE:
#ifdef NFS_JOC_LIVE
            if (joc && t.slot < MAX_SLOTS) voices[t.slot].generation = 0;
#endif
        case RAMP_DUE:
        case VOICE_SPATIAL:
        case BIND_ERROR:
            CHECK(!t.bytes);
            break;
        default:
            CHECK(0 && "unknown trace record");
        }
#ifdef NFS_JOC_LIVE
        if (joc && frames >= limit) break;
#endif
    }
#ifdef NFS_JOC_LIVE
    if (joc) CHECK(!fclose(joc));
#endif
    CHECK(!ferror(trace) && !fclose(trace) && !fclose(native) && !fclose(out));
    CHECK(frames && dry);
    printf("rendered=%llu race=%llu committed_markers=%llu records=%llu dry=%llu ramps=%llu wet=%llu declick_planes=%llu truncated_tail=%u unfinished_chunk=%u\n",
           (unsigned long long)frames, (unsigned long long)race, (unsigned long long)committed,
           (unsigned long long)records, (unsigned long long)dry, (unsigned long long)ramps,
           (unsigned long long)wet, (unsigned long long)declick, truncated, block.frames != 0);
    if (replay_live)
        printf("live routed_blocks=%llu voices=%llu routed_frames=%llu clock_breaks=%llu max_drift_frames=%llu\n",
               (unsigned long long)replay_routed, (unsigned long long)live_voices, (unsigned long long)live_routed,
               (unsigned long long)live_breaks, (unsigned long long)live_drift_max);
}

int main(int argc, char **argv) {
    CHECK(argc >= 4 && argc <= 6);
    FILE *image = fopen(argv[1], "rb");
    G = calloc(1, 0x1000000);
    CHECK(image && G && fread(G, 0x1000000, 1, image) == 1);
    fclose(image);
    if (argc == 6 && !strcmp(argv[2], "--null")) {
        // The replay's six planes and temporary DSP scratch live in this image.
        replay_mix(argv[3], argv[4], argv[5]);
        free(G);
        return 0;
    }
    CHECK(argc == 4 || argc == 5);
    int mode = atoi(argv[3]);
    FILE *out = mode == 3 ? tmpfile() : fopen(argv[2], "wb");
    queue = calloc(RING_SIZE, sizeof *queue);
    CHECK(out && queue);
    if (argc == 5) {
        FILE *input = fopen(argv[4], "rb");
        CHECK(input && fread(samples, sizeof samples, 1, input) == 1 && fgetc(input) == EOF);
        fclose(input);
    } else {
        for (unsigned slot = 0; slot < 2; ++slot)
            for (unsigned frame = 0; frame < BLOCKS * MAX_FRAMES; ++frame)
                samples[slot][frame] = (float)((int)((frame * (slot + 3)) % 821) - 410);
    }
    setup();
    if (mode >= 3) {
        capture_mix = mode == 3;
        diag_dir = argv[2];
        M32(0x009C2320u) = TEST_WET;
        MF32(0x009C242Cu) = 239.0f;
    }
    if (capture_mix) {
        trace_file = open_in_diag("g4_voices.bin");
        pcm_file = open_in_diag("g4_pcm.s16le");
        CHECK(trace_file && pcm_file && fwrite("G4NULL01", 8, 1, trace_file) == 1);
    }
    if (mode >= 5) {
        // Live objects (g4_live_test.py): 5 all unrouted, 6 routed. Bearings 25.6 and 270 degrees.
        if (mode <= 6) live_mode = mode == 5 ? LIVE_UNROUTED : LIVE_ON;
        g4_capture_active = 1;
        for (unsigned slot = 0; slot < 2; ++slot) {
            voices[slot].owner.emitter = slot + 1;
            voices[slot].owner.pose.flags = POSE_VALID;
            M16(HANDLES + slot * VOICE_SIZE + 0x1C) = slot ? 0xC000 : 0x1234;
        }
    }
    if (mode >= 7) M16(0x009C2046u) = 44100;
    render(out, mode);
    if (mode == 3) {
        atomic_store(&stopping, 1);
        write_trace(NULL);
        CHECK(!fclose(trace_file) && !fclose(pcm_file));
        write_status(1);
    } else if (mode >= 8 && headphones) {
        printf("headphone_frames=%llu objects=%u drift=%llu\n",
               (unsigned long long)headphone_live_frames, headphones->most_objects,
               (unsigned long long)headphones->drift);
    } else if (mode >= 5) {
        printf("routed=%llu unrouted=%llu breaks=%llu drift=%llu\n", (unsigned long long)live_routed,
               (unsigned long long)live_unrouted, (unsigned long long)live_breaks,
               (unsigned long long)live_drift_max);
    } else if (mode == 4) verify_records(0);
    else verify_records(mode);
    if (mode >= 7)
        printf("motion_checks=%u motion_starts=%u motion_fallbacks=%u\n", motion_checks, motion_starts, motion_fallbacks);
    if (!mode) verify_emitter_binding();
    free(queue);
    free(G);
    return 0;
}
