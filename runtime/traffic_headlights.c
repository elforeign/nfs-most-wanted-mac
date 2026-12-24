// Night road glow ahead of the other cars (On by default, NFS_TRAFFIC_HEADLIGHTS=0 turns it off; needs NFS_DAYNIGHT=on).
// The lamp pass consumes these cars. Retail still owns the wet reflection draw.
#include "host.h"
#include "daynight.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

enum {
    FLOW = 0x00925E90u,
    CONNECTIONS = 0x009B37CCu, CONNECTION_COUNT = 0x009B37D4u,   // RenderVehicleFlares 00750B00's car vector
    PLAYERS = 0x0092D87Cu, PLAYER_COUNT = 0x0092D884u,           // local players (00425200)
    QUAD_COLOUR = 0x00903524u,
};
#define NOSE 2.5f

static int enabled(void) {
    static int on = -1;
    if (on < 0) {
        const char *e = getenv("NFS_TRAFFIC_HEADLIGHTS");
        on = !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    }
    return on;
}

// World ID of the first local player's car (IPlayer+1C slot 0, GetSimable +4, GetWorldID +70); 0 if none.
static uint32_t player_world_id(const Cpu *in) {
    uint32_t list = M32(PLAYERS), count = M32(PLAYER_COUNT), player = 0;
    if (!list || !count || count > 8) return 0;
    for (unsigned i = 0; i < count && !player; ++i) {
        uint32_t p = M32(list + 4 * i);
        if (p && !M32(p + 0x1c)) player = p;
    }
    if (!player) return 0;
    Cpu c = *in;
    c.ecx = player;
    uint32_t sim = call_guest(&c, M32(M32(player) + 4), 0, NULL);
    if (!sim) return 0;
    c.ecx = sim;
    return call_guest(&c, M32(M32(sim) + 0x70), 0, NULL);
}

uint64_t diag_current_frame(void);
int postfx_look_variant(const char *v);   // BOOT_DIAG_LOOK_AB `trafficoff`: the same held frame without traffic light

extern uint64_t frame_serial;
static uint64_t beam_frame;
static unsigned beam_count;
static float beams[256][8]; // origin, strength, unit forward, padding

// Track WorldID, never the vector slot. A rejected car may still have a
// valid transform. Keep the fading cone attached to that transform.
typedef struct {
    uint32_t id;
    float beam[8], gain, ground, offset, height;
    int valid, used;
} Track;
static Track history[2][256];
static unsigned bank, tracked;
static float last_time;
static uint32_t ids[256];
static const char *reason[256];
static unsigned rejected;
static uint32_t rejected_id[256];
static const char *reject[256];

// Same-pose diagnostic controls. Never feed a held redraw back into history.
static float original[256][8], previous[256][8], prior_original[256][8], proxy[1][8];
static unsigned originals, priors, proxies;
static int event[256], inspect, replay;

int postfx_look_listed(const char *v);
static FILE *trace_file(void) {
    static int init;
    static FILE *file;
    if (!init) {
        init = 1;
        if (diag_dir && getenv("BOOT_DIAG_TRAFFIC_BEAMS")) {
            char path[1024];
            snprintf(path, sizeof path, "%s/traffic.tsv", diag_dir);
            file = fopen(path, "w");
            if (file) fprintf(file, "frame\tsim\tid\treason\trange\tdepth\tgain\tx\ty\tz\tdx\tdy\tdz\n");
        }
    }
    return file;
}

void traffic_beam_trace(unsigned i, const float *v, const char *selection, const float *view) {
    if (!inspect || replay || beam_frame!=frame_serial) return;
    FILE *f = trace_file();
    unsigned long long frame = frame_serial;
    float sim = MF32(0x009885D8u);
    if (!v) {
        fprintf(f,"%llu\t%.5f\t0\tframe\n",frame,sim);
        if (proxies) {
            const float *b = proxy[0];
            float p[3], axis[3];
            for (int k=0;k<3;++k) {
                p[k]=b[0]*view[k]+b[1]*view[4+k]+b[2]*view[8+k]+view[12+k];
                axis[k]=b[4]*view[k]+b[5]*view[4+k]+b[6]*view[8+k];
            }
            fprintf(f,"%llu\t%.5f\t0\tproxy_view\t0\t0\t%.4f\t%.5f\t%.5f\t%.5f\t%.5f\t%.5f\t%.5f\n",
                    frame,sim,b[3],p[0],p[1],p[2],axis[0],axis[1],axis[2]);
        }
        for (unsigned j=0;j<rejected;++j)
            fprintf(f,"%llu\t%.5f\t%u\t%s\n",frame,sim,rejected_id[j],reject[j]);
        if (frame%30==0) fflush(f);
        return;
    }
    const float *b = beams[i];
    if (sim>1 && !selection && event[i] && v[2] > -24 && v[2] < 50 && fabsf(v[0]) < 35 &&
        postfx_look_listed("trafficold")) {
        diag_shot_request(diag_current_frame()+1);
        fprintf(f,"%llu\t%.5f\t%u\t%s\t%.3f\t%.3f\t%.5f\t%.4f\t%.4f\t%.4f\t%.5f\t%.5f\t%.5f\n",
                frame,sim,ids[i],history[bank][i].valid ? "start_view" : "stop_view",
                sqrtf(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]),v[2],previous[i][3],
                v[0],v[1],v[2],v[4],v[5],v[6]);
    }
    fprintf(f,"%llu\t%.5f\t%u\t%s\t%.3f\t%.3f\t%.5f\t%.4f\t%.4f\t%.4f\t%.5f\t%.5f\t%.5f\n",
            frame,sim,ids[i],selection ? selection : reason[i],sqrtf(v[0]*v[0]+v[1]*v[1]+v[2]*v[2]),v[2],v[3],
            b[0],b[1],b[2],b[4],b[5],b[6]);
}

static void refuse(uint32_t car, const char *reason) {
    if (inspect && rejected < 256) {
        rejected_id[rejected] = car ? M32(car+0x30) : 0;
        reject[rejected++] = reason;
    }
}

const float (*traffic_headlights_current(unsigned *count))[8] {
    *count = beam_frame == frame_serial ? beam_count : 0;
    return beams;
}

static Track *find_track(uint32_t id) {
    for (unsigned i=0; i<tracked; ++i)
        if (history[bank][i].id == id) return &history[bank][i];
    return NULL;
}

// Ease the first few percent where the display response is steepest,
// and arrive at full output with zero slope. Preserve both endpoints.
static float envelope(float x) {
    return x*x*(2-x*x);
}

static void emit(Track t, const Track *old, float step, float strength, const char *why) {
    if (beam_count == 256) return;
    float before = old ? old->gain : 0;
    t.gain = t.valid ? fminf(1,before+step) : fmaxf(0,before-step);
    if (!t.valid && !t.gain) return;
    unsigned i = beam_count++;
    t.beam[3] = strength*envelope(t.gain);
    t.used = 0;
    history[1-bank][i] = t;
    memcpy(beams[i],t.beam,sizeof t.beam);
    if (inspect) {
        ids[i] = t.id;
        reason[i] = why;
        event[i] = t.valid != (old && old->valid);
        memcpy(previous[i],t.beam,sizeof t.beam);
        previous[i][3] = strength*envelope(before);
        if (old && old->valid) {
            memcpy(prior_original[priors],t.beam,sizeof t.beam);
            prior_original[priors][2] = t.valid ? original[originals-1][2] :
                old->ground+.65f+(old->beam[2]-old->height-old->offset-.65f);
            prior_original[priors++][3] = strength;
        }
    }
}

static void held(const float src[][8], unsigned n) {
    memcpy(beams,src,n*sizeof beams[0]);
    beam_count = n;
}

// Called after RenderVehicleFlares(view, reflexion, type) returned.
void traffic_headlights_draw(const Cpu *in, uint32_t view, uint32_t reflexion, uint32_t type) {
    if (!view || M32(view + 4) != 1 || reflexion || type) return;
    extern int daynight_grid_lamps(int);
    daynight_grid_lamps(0);
    if (!enabled() || M32(FLOW) != 6) return;
    uint64_t preceding = beam_frame;
    beam_frame = frame_serial;
    beam_count = rejected = 0;
    inspect = diag_on && trace_file();
    replay = 1;
    if (diag_on) {
        if (postfx_look_variant("trafficoff") || postfx_look_variant("beamnone")) return;
        if (inspect) {
            if (postfx_look_variant("trafficnew") || postfx_look_variant("trafficrepeat") ||
                postfx_look_variant("wallold") || postfx_look_variant("wallnew")) {
                for (unsigned i=0;i<tracked;++i) memcpy(beams[i],history[bank][i].beam,sizeof beams[i]);
                beam_count = tracked;
                return;
            }
            if (postfx_look_variant("trafficold")) return held(original,originals);
            if (postfx_look_variant("trafficprev")) return held(previous,tracked);
            if (postfx_look_variant("oldprev")) return held(prior_original,priors);
            if (postfx_look_variant("beamproxy")) return held(proxy,proxies);
        }
    }
    replay = 0;
    if (!(daynight_headlight_scale() > 1)) return;               // clock off, or day
    float level = daynight_lamp_level();
    if (!(level > 0)) return;
    uint32_t cars = M32(CONNECTIONS), n = M32(CONNECTION_COUNT);
    if (!cars || n > 256) n = 0;
    float now = MF32(0x009885D8u);
    int reset = !preceding || preceding+1 != frame_serial || now < last_time || now-last_time > .5f;
    if (reset) tracked = 0;
    float step = reset ? 1 : fminf(.04f,fmaxf(0,(now-last_time)/.3f));
    last_time = now;
    originals = priors = proxies = 0;
    static uint32_t matrix;
    if (!matrix) matrix = galloc(0x40);
    uint32_t player = player_world_id(in), colour = M32(QUAD_COLOUR);
    uint32_t alpha = (uint32_t)lroundf((colour >> 24) * fminf(level, 1));
    unsigned seen = 0;
    for (unsigned i = 0; i < n; ++i) {
        uint32_t car = M32(cars + 4 * i), info;
        // The same admission as 00750B00: a live, drawn car with render info.
        if (!car || G[car + 0x60] || M32(car + 0x28) != 3 || !(info = M32(car + 0x44))) { refuse(car,"inactive"); continue; }
        ++seen;
        uint32_t id = M32(car+0x30);
        int own = player && id == player;
        Track *old = find_track(id);
        if (own) {
            if (old) old->used = 1;
            refuse(car,"player");
            if (!inspect) continue;
        }
        if ((M32(info + 0x1624) & 3) == 3) { // both broken, including any fading copy
            for (unsigned j=0;j<tracked;++j)
                if (history[bank][j].id==id) history[bank][j].used=1;
            refuse(car,"damage");
            continue;
        }
        Cpu c = *in;
        c.ecx = car;
        uint32_t a[] = { matrix };
        call_guest(&c, M32(M32(car) + 0x18), 1, a);              // car-to-world matrix, as 00750B00 fetches it
        float ground = MF32(info + 0x1178);   // road height under the car
        float height = MF32(matrix+0x38);
        float x = MF32(matrix), y = MF32(matrix + 4), z = MF32(matrix + 8);
        float len = sqrtf(x*x + y*y + z*z);
        if (!isfinite(height) || !isfinite(len) || len < 1e-5f || !isfinite(MF32(matrix+48)) || !isfinite(MF32(matrix+52))) { refuse(car,"pose"); continue; }
        float nose = MF32(info + 0xA0);
        if (!(nose > NOSE && nose < NOSE + 10)) nose = NOSE;
        Track t = {.id=id, .ground=ground, .height=height, .valid=isfinite(ground) && fabsf(height-ground)<1.5f};
        for (int k=0; k<3; ++k) {
            t.beam[4+k] = MF32(matrix+4*k)/len;
            t.beam[k] = MF32(matrix+48+4*k) + nose*t.beam[4+k];
        }
        float raw_z = ground + .65f + nose*t.beam[6];
        if (inspect && t.valid) {
            if (own) proxies=1;
            float *raw = own ? proxy[0] : original[originals++];
            memcpy(raw,t.beam,sizeof t.beam);
            raw[2] = raw_z;
            raw[3] = alpha/64.f;
        }
        if (own) continue;
        if (old) {
            float dx=t.beam[0]-old->beam[0], dy=t.beam[1]-old->beam[1];
            if (dx*dx+dy*dy > 100) old=NULL; // relocated, fade the old pool independently
            else old->used=1;
        }
        if (!t.valid && !old) { refuse(car,"height"); continue; }
        // The cached road plane can freeze outside the view and refresh a
        // metre away. Follow chassis motion until the offset converges.
        t.offset = ground-height;
        if (old && (!t.valid || (ground==old->ground && height!=old->height))) t.offset=old->offset;
        else if (old && fabsf(t.offset-old->offset)>.025f)
            t.offset=old->offset+copysignf(.025f,t.offset-old->offset);
        t.beam[2] = t.offset==ground-height ? raw_z : height+t.offset+.65f+nose*t.beam[6];
        emit(t,old,step,alpha/64.f,t.valid ? "draw" : "height");
    }
    for (unsigned i=0;i<tracked;++i) {
        Track *old=&history[bank][i];
        if (old->used || !old->gain) continue;
        Track t=*old;
        t.valid=0;
        emit(t,old,step,alpha/64.f,"missing");
    }
    bank=1-bank;
    tracked=beam_count;
    if (diag_on) {
        static uint64_t logged = UINT64_MAX;
        uint64_t frame = diag_current_frame();
        if (frame != logged && frame % 60 == 0) {
            logged = frame;
            diag_event("traffic_headlights: frame=%llu cars=%u drawn=%u level=%.4f alpha=%u",
                       (unsigned long long)frame, seen, beam_count, (double)level, alpha);
        }
    }
}
