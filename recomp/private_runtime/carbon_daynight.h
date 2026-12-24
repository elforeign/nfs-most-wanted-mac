/* Optional daylight for native world effects; all original fog/alpha survives. */
#include "host.h"
#include "daynight.h"
#include "daynight_clock.h"
#include "lighting_colour.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include "carbon_daynight_shader.h"
#include "carbon_water.h"
#if __has_include("carbon_worldreflect_shader.inc")
#include "carbon_worldreflect_shader.inc"
#define CARBON_WORLDREFLECT 1
#else
#define CARBON_WORLDREFLECT 0
static uint32_t *carbon_worldreflect_shader_variant(const uint32_t *original,
    uint32_t count, const uint32_t *current, uint32_t current_count, uint32_t *patched_count, int twilight) {
    (void)twilight; (void)original; (void)count; (void)current; (void)current_count; (void)patched_count;
    return NULL;
}
#endif

/* Resolve the shared pure functions once when enabled. This keeps Off linkable
 * while the shared integration has not selected its math unit for this image. */
#include <dlfcn.h>
static double (*carbon_dn_wrap)(double);
static void (*carbon_dn_sample)(double, float, float, DaynightSample *);
static void (*carbon_dn_mix)(DaynightRecord *, const DaynightRecord *, float);
static void (*carbon_dn_night_record)(DaynightRecord *);
static void (*carbon_dn_step)(DaynightClock *, const DaynightClockInput *,
                              DaynightMode, double, double, double, DaynightClockOutput *);
static void (*carbon_dn_menu_policy)(DaynightMode *, double *);
extern int diag_on;
extern void diag_event(const char *, ...);
extern uint64_t diag_current_frame(void);

static int carbon_dn_configured, carbon_dn_enabled, carbon_dn_fixed;
static uint64_t carbon_dn_isolate_moon_frame;
static double carbon_dn_fixed_hour;
static DaynightClock carbon_dn_policy;
static int carbon_dn_in_prologue;
static struct {
    uint32_t object;
    double hour;
    float phase, weight;
    int ready, blended;
    DaynightSample sample;
    DaynightRecord record;
    float sun_ratio, ambient_ratio, moon;
} carbon_dn_clock;

static int carbon_dn_on(void) {
    if (carbon_dn_configured) return carbon_dn_enabled;
    carbon_dn_configured = 1;
    const char *setting = getenv("NFS_DAYNIGHT");
    carbon_dn_enabled = lighting_mode_d65() || !(setting && (!strcmp(setting,"0") || !strcasecmp(setting,"off")));
    if (!carbon_dn_enabled) return 0;
    setting = diag_on && lighting_mode_d65() ? getenv("NFS_TEST_DAYNIGHT_MOON_ONLY") : NULL;
    if (setting && *setting) {
        char *end;
        unsigned long long frame = strtoull(setting,&end,10);
        if (!*end) carbon_dn_isolate_moon_frame = frame;
    }
    carbon_dn_wrap = (double (*)(double))dlsym(RTLD_DEFAULT,"daynight_wrap");
    carbon_dn_sample = (void (*)(double,float,float,DaynightSample *))dlsym(RTLD_DEFAULT,"daynight_sample");
    carbon_dn_mix = (void (*)(DaynightRecord *,const DaynightRecord *,float))dlsym(RTLD_DEFAULT,"daynight_mix");
    carbon_dn_night_record = (void (*)(DaynightRecord *))dlsym(RTLD_DEFAULT,"daynight_night_record");
    carbon_dn_step = (void (*)(DaynightClock *,const DaynightClockInput *,DaynightMode,
                              double,double,double,DaynightClockOutput *))dlsym(RTLD_DEFAULT,"daynight_clock_step");
    carbon_dn_menu_policy = (void (*)(DaynightMode *, double *))dlsym(RTLD_DEFAULT,"lighting_mode_clock");
    if (!carbon_dn_wrap || !carbon_dn_sample || !carbon_dn_mix || !carbon_dn_night_record || !carbon_dn_step) {
        fprintf(stderr,"NFS_DAYNIGHT: shared daylight math is not linked for this image\n");
        exit(2);
    }
    setting = getenv("NFS_TEST_DAYNIGHT_HOUR");
    if (setting && *setting) {
        char *end;
        double hour = strtod(setting,&end);
        if (!*end && isfinite(hour) && hour >= 0 && hour <= 24) {
            carbon_dn_fixed = 1;
            carbon_dn_fixed_hour = carbon_dn_wrap(hour);
        }
    }
    return 1;
}

static float carbon_dn_float(uint32_t address) {
    float value;
    memcpy(&value, gptr(address), sizeof value);
    return value;
}
static void carbon_dn_write(uint32_t address, float value) {
    memcpy(G + address, &value, sizeof value);
}

static double carbon_dn_number(const char *key, double fallback, double min, double max) {
    const char *text = getenv(key);
    if (!text || !*text) return fallback;
    char *end;
    double value = strtod(text, &end);
    return end != text && !*end && isfinite(value) && value >= min && value <= max ? value : fallback;
}

#include "carbon_daynight_sky.h"

/* NFS_DAYNIGHT_TREES (On unless 0/off): converted source trees (material word
 * 00060000) take the source tree day contract; Off keeps every program unchanged. */
static int carbon_dn_trees_on(void) {
    static int configured, enabled;
    if (configured) return enabled;
    configured = 1;
    const char *setting = getenv("NFS_DAYNIGHT_TREES");
    enabled = carbon_dn_on() && !(setting && (!strcmp(setting,"0") || !strcasecmp(setting,"off")));
    return enabled;
}

#include "carbon_daynight_grade.h"

/* The moon follows the clock unless explicitly turned off (Neutral D65 always moves it). */
static int carbon_dn_moon_on(void) {
    const char *setting = getenv("NFS_CARBON_MOON_ORBIT");
    return lighting_mode_d65() || !setting ||
        (strcmp(setting,"0") && strcasecmp(setting,"off"));
}

/* Submission is synchronous for this image. The caller temporarily substitutes
 * these tokens only while compiling; cache identities and Off tokens survive. */
uint32_t *carbon_daynight_shader(const uint32_t *tokens, uint32_t count, uint32_t *patched_count) {
    uint32_t *facade = carbon_facade_shader_variant(tokens,count,patched_count);
    if (facade) return facade;
    if (carbon_dn_grade_on()) {
        uint32_t *grade = carbon_dn_grade_variant(tokens,count,patched_count);
        if (grade) return grade;
    }
    carbon_dn_sky_compiled(tokens,count);
    uint32_t *variant = NULL;
    uint32_t variant_count = count;
    if (carbon_dn_on()) variant = carbon_dn_world_variant(tokens,count,&variant_count,carbon_dn_trees_on());
    uint32_t *reflect = carbon_worldreflect_shader_variant(tokens,count,
        variant ? variant : tokens,variant_count,patched_count,carbon_daylight_enabled());
    if (reflect) { free(variant); return reflect; }
    if (variant) { *patched_count=variant_count; return variant; }
    if (!carbon_dn_on()) return NULL;
    uint32_t *sky = carbon_dn_sky_variant(tokens,count,patched_count);
    return sky && carbon_dn_moon_on() ? carbon_dn_moon_variant(sky,patched_count) : sky;
}

/* The draw selector has already matched the paired VS before requesting
 * this variant. Recheck the exact native PS at the translation boundary. */
char *carbon_daynight_water_shader(const uint32_t *tokens, uint32_t count,
                                  unsigned variant, const char *translated) {
    if (count != 388 || tokens[0] != 0xffff0200u ||
        carbon_dn_shader_key(tokens,count) != CARBON_WATER_PS) return NULL;
    return carbon_water_source(translated,variant);
}

static struct {
    CarbonWaterConstants constants;
    uint32_t frame, view, solid;
    int ready;
} carbon_water_draw_state;

int carbon_shadow_light(float position[4], float direct[4], float ambient[3]);

unsigned carbon_water_capture_mode(int *enabled) {
    *enabled = carbon_water_enabled();
    unsigned diagnostic = carbon_water_diagnostic(diag_on);
    if (!diag_on) return diagnostic;
    if (postfx_look_variant("watermask")) return CARBON_WATER_MASK;
    if (postfx_look_variant("waterplanar")) return CARBON_WATER_PLANAR;
    if (postfx_look_variant("wateron") || postfx_look_variant("water18on") ||
        postfx_look_variant("water00on")) *enabled = 1;
    return diagnostic;
}

static int carbon_water_capture_active(void) {
    int enabled;
    unsigned diagnostic = carbon_water_capture_mode(&enabled);
    return enabled || diagnostic;
}

static float carbon_water_linear(float v) {
    v = fmaxf(0,v);
    return v <= .04045f ? v / 12.92f : powf((v + .055f) / 1.055f,2.4f);
}

/* 0073E3B0 sets the native WATER PCA ticker, weights and planar handle first.
 * Scope the extra constants to the same guest view and frame. */
void carbon_water_setup(Cpu *c, void (*original)(Cpu *)) {
    original(c);
    if (!carbon_water_capture_active()) return;
    CarbonWaterConstants *w = &carbon_water_draw_state.constants;
    carbon_water_draw_state.ready = 0;
    uint32_t view = M32(0x00AB08F4u), tod = M32(0x00B77F34u);
    unsigned index = view ? M32(view+4) : 32;
    if (index >= 32 || !tod || !carbon_shadow_light(w->sun,w->direct,w->ambient)) return;
    carbon_water_draw_state.view = view;
    carbon_water_draw_state.frame = M32(0x00AB0A78u);
    float night = carbon_daynight_night();
    w->options[3] = night;
    w->sky[3] = carbon_daylight_weight();
    uint32_t weather = M32(0x00B4AF7Cu + index*0x80u);
    w->options[2] = weather ? fminf(1,fmaxf(0,carbon_dn_float(weather+0x28c))) : 0;
    w->animation[0] = carbon_dn_float(0x00B4CFA8u);

    // Use the live dome and horizon inputs with the clock's night palette.
    DaynightRecord night_sky;
    carbon_dn_night_record(&night_sky);
    float sky[3], haze[3];
    memcpy(sky,gptr(tod+0x70),sizeof sky);
    memcpy(haze,gptr(tod+0x80),sizeof haze);
    if (lighting_mode_d65()) {
        uint32_t fog = M32(0x00B4295Cu);
        if (fog) memcpy(haze,gptr(fog),sizeof haze);
        lighting_colour_d65(haze);
        lighting_colour_d65(night_sky.sky);
        lighting_colour_d65(night_sky.haze);
    }
    for (unsigned i=0; i<3; ++i) {
        w->sky[i] = (1-night)*carbon_water_linear(sky[i]) +
                    night*carbon_water_linear(night_sky.sky[i]);
        w->haze[i] = (1-night)*carbon_water_linear(haze[i]) +
                     night*carbon_water_linear(night_sky.haze[i]);
    }
    carbon_water_draw_state.ready = 1;
}

/* Deterministic diagnostic weather for matched stills. The native weather
 * integrator still drives its own wetness, particles and render constants. */
void carbon_water_weather(Cpu *c, void (*original)(Cpu *)) {
    static int force = -2;
    if (force == -2) {
        const char *value = diag_on ? getenv("BOOT_DIAG_WATER_WEATHER") : NULL;
        force = value && !strcmp(value,"dry") ? 0 : value && !strcmp(value,"rain") ? 1 : -1;
    }
    if (force < 0 || M32(0x00A99BBCu) != 6) {
        original(c);
        return;
    }
    x87_push(c,force);
    c->esp += 4;
}

/* 00727930 queues the solid header at draw+24 and its world matrix at +30.
 * The solid's archive key is at +10. Transform vectors with the 3x3 only. */
static int carbon_water_mesh_draw(Cpu *c, void (*original)(Cpu *)) {
    if (M32(c->ecx+4) != 26 || !carbon_water_capture_active()) return 0;
    uint32_t draw = M32(c->esp+16);
    uint32_t solid_ptr = draw ? M32(draw+0x24) : 0;
    if (!solid_ptr) return 0;
    uint32_t matrix = M32(draw+0x30);
    CarbonWaterConstants *w = &carbon_water_draw_state.constants;
    for (unsigned axis=0; axis<3; ++axis) {
        for (unsigned local=0; local<3; ++local) {
            float x = matrix ? carbon_dn_float(matrix+16*local+4*axis) : (axis == local);
            if (!isfinite(x)) return 0;
            w->basis[axis][local] = x;
        }
    }
    carbon_water_draw_state.solid = M32(solid_ptr+0x10);
    original(c);
    carbon_water_draw_state.solid = 0;
    return 1;
}

uint32_t carbon_water_inputs(CarbonWaterConstants *out, int *ready) {
    *ready = carbon_water_draw_state.solid && carbon_water_draw_state.ready &&
        carbon_water_draw_state.frame == M32(0x00AB0A78u) &&
        carbon_water_draw_state.view == M32(0x00AB08F4u);
    if (*ready) *out = carbon_water_draw_state.constants;
    return carbon_water_draw_state.solid;
}

/* Day weight of the converted-material paths. Zero with the clock absent,
 * unready or at night: tagged draws then keep the native result, exactly as
 * native materials do (their baked colour weight is the same night value). */
static float carbon_compat_day(void) {
    if (!carbon_dn_on() || M32(0x00A99BBCu) != 6 ||
        !carbon_dn_clock.ready || !carbon_dn_clock.blended) return 0;
    return fminf(1,fmaxf(0,1-carbon_dn_clock.sample.night));
}

typedef enum {
    CARBON_PAVEMENT_NONE,
    CARBON_PAVEMENT_PALMONT,
    CARBON_PAVEMENT_ROCKPORT_DECK,
    CARBON_PAVEMENT_ROCKPORT_APPROACH
} CarbonLinkPavement;

/* The Palmont copies borrow native pavement. At Rockport, both sides
 * share the wet reflection taper and the deck mirrors the headlight. */
static CarbonLinkPavement carbon_dn_link_pavement(Cpu *c, uint32_t mesh, uint32_t device, uint32_t vt,
                                                 float params[10][4], float beam[3][4]) {
    const char *setting = getenv("NFS_DAYNIGHT");
    if (setting && (!strcmp(setting,"0") || !strcasecmp(setting,"off"))) return CARBON_PAVEMENT_NONE;
    const char *overlay = getenv("NFS_CARBON_TRACK_OVERLAY");
    if (!carbon_dn_on() || !carbon_dn_clock.ready || !carbon_dn_clock.blended ||
        M32(0x00A99BBCu) != 6 || M32(0x00B77E84u) != 12349 || !overlay || !*overlay) return CARBON_PAVEMENT_NONE;
    Cpu work = *c; work.esp -= 128;
    uint32_t get[] = {device,244,work.esp,3};
    call_guest(&work,M32(vt+95*4),4,get);
    if ((int32_t)work.eax < 0) return CARBON_PAVEMENT_NONE;
    float columns[3][4], center[3] = {0}, world[3];
    memcpy(columns,G+work.esp,sizeof columns);
    const float night=carbon_dn_clock.sample.night;
    const float rockport_x=2470.972f, rockport_y=-1919.7721f;
    int deck=columns[0][3]==2489.125f && columns[1][3]==-1913.25f && columns[2][3]==25.75f;
    /* The clipped approach strips share Rockport's translation. Cull their
     * other draws with the bounds before applying the pixel-space taper. */
    int approach=columns[0][3]==-1728 && columns[1][3]==-5056 && columns[2][3]==0 &&
        carbon_dn_float(mesh)+columns[0][3]<=rockport_x+24 &&
        carbon_dn_float(mesh+12)+columns[0][3]>=rockport_x-24 &&
        carbon_dn_float(mesh+4)+columns[1][3]<=rockport_y+24 &&
        carbon_dn_float(mesh+16)+columns[1][3]>=rockport_y-24;
    if (night>0 && (deck || approach)) {
        const float rockport[3][4]={{1.28832821f,-.62461606f,0,-4382.54342f},
                                    {.940688134f,.339272508f,-.2f,1.6f},
                                    {-.339272508f,.940688134f,17,
                                     .339272508f*rockport_x-.940688134f*rockport_y}};
        memcpy(beam,rockport,sizeof rockport);
        params[3][3]=night;
        return deck ? CARBON_PAVEMENT_ROCKPORT_DECK : CARBON_PAVEMENT_ROCKPORT_APPROACH;
    }
    for (unsigned k=0;k<3;++k)
        center[k] = .5f*(carbon_dn_float(mesh+4*k)+carbon_dn_float(mesh+12+4*k));
    for (unsigned k=0;k<3;++k) {
        world[k] = columns[k][3];
        for (unsigned j=0;j<3;++j) world[k] += center[j]*columns[k][j];
    }
    float x=world[0]-3167.139648f, y=world[1]+1668.689331f;
    float station=-.940688134f*x-.339272508f*y;
    float lateral=-.339272508f*x+.940688134f*y;
    if (!isfinite(station) || !isfinite(lateral) || station<0 || station>72 || fabsf(lateral)>24) return CARBON_PAVEMENT_NONE;
    /* GetTextureInfo(hash, no fallback, loaded only), then the native platform
     * device texture. Resolve each draw: streamed texture ownership can change. */
    const uint32_t hashes[] = {0x44709798u,0x447097A2u};
    uint32_t textures[2];
    for (unsigned k=0;k<2;++k) {
        uint32_t args[] = {hashes[k],0,0};
        work=*c; work.esp-=128;
        uint32_t info=call_guest(&work,0x0055CFD0u,3,args);
        uint32_t platform=info?M32(info):0;
        textures[k]=platform?M32(platform+0x10):0;
        if (!textures[k]) return CARBON_PAVEMENT_NONE;
    }
    /* Native road UV planes decoded at the cut. Render XYZ is (physics Z,
     * -physics X, physics Y). Bake is 2*RGB^1.3, interpolated across the road;
     * its fit error on the driving strip is < .007 before texture modulation. */
    const float uv[2][4] = {{-.238289869f,-.0758737883f,0,627.087607f},
                             {-.00792183805f,.0241367245f,0,63.6162905f}};
    memcpy(params[5],uv,sizeof uv);
    params[7][0]=.940688134f/40;
    params[7][1]=.339272508f/40;
    params[7][3]=(52-.940688134f*3167.139648f+.339272508f*1668.689331f)/40;
    const float intercept[] = {-.495846168f,-1.00837095f,-1.42282442f};
    const float slope[] = {-.429221617f,-.772634768f,-1.05848273f};
    memcpy(params[3],intercept,sizeof intercept);
    memcpy(params[8],slope,sizeof slope);
    /* The adjacent half-road changes to a nearly flat bake at the centre.
     * Do not extrapolate the approach's falling slope across that half. */
    params[8][3]=-1.75475f;
    params[3][3]=night;
    params[4][3]=1.3f;
    if (night>0) {
        /* c18 is the oblique cut in render XY. c19 carries the road
         * axis and the 3–8 m taper used at both mouths. */
        const float dx=-.940688134f, dy=-.339272508f;
        const float x=dx+.0378f*dy, y=dy-.0378f*dx;
        const float palmont[2][4]={{x,y,0,-8.13f-x*3167.139648f+y*1668.689331f},
                                   {dx,dy,-.2f,1.6f}};
        memcpy(beam,palmont,sizeof palmont);
    }
    if (lighting_mode_d65()) {
        const float luma[] = {.2126f,.7152f,.0722f};
        float a=0,b=0;
        for (unsigned k=0;k<3;++k) { a+=intercept[k]*luma[k]; b+=slope[k]*luma[k]; }
        for (unsigned k=0;k<3;++k) { params[3][k]=a; params[8][k]=b; params[9][k]=luma[k]; }
        params[9][3]=1;
    }
    for (unsigned k=0;k<2;++k) {
        work=*c; work.esp-=128;
        uint32_t bind[]={device,7+k,textures[k]};
        call_guest(&work,M32(vt+65*4),3,bind);
        const uint32_t states[][2]={{1,1},{2,1},{5,2},{6,3},{7,2},{10,16}};
        for (unsigned j=0;j<sizeof states/sizeof *states;++j) {
            uint32_t args[]={device,7+k,states[j][0],states[j][1]};
            call_guest(&work,M32(vt+69*4),4,args);
        }
    }
    return CARBON_PAVEMENT_PALMONT;
}

/* Native effect 1: source texture handles are already resolved in draw+0C
 * (normal) and draw+14 (specular), from material bytes +19 and +1B. The
 * native techniques omit source specular. Bind it on reserved samplers;
 * native CommitChanges declares no s5/s6 and no c21..25/c31/c248. */
static int carbon_reflect_draw(Cpu *c, void (*original)(Cpu *)) {
    uint32_t draw=M32(c->esp+16), mesh=draw?M32(draw+0x1c):0;
    if (!mesh || (M32(mesh+0x30)&0xffffu)!=1 || M32(c->ecx+4)!=1) return 0;
    float day=CARBON_WORLDREFLECT && M32(mesh+0x30)==0x00010001u ? carbon_compat_day() : 0;
    uint32_t device=M32(0x00AB0ABCu), vt=device?M32(device):0;
    if (vt) {
        float params[10][4]={{0,0,0,4},{0},{0},{0},{2,-1,11,0},{0},{0},{0},{0},{0}};
        float beam[3][4]={{0}};
        CarbonLinkPavement link=M32(mesh+0x30)==0x00010001u ?
            carbon_dn_link_pavement(c,mesh,device,vt,params,beam) : CARBON_PAVEMENT_NONE;
        int pavement=link==CARBON_PAVEMENT_PALMONT;
        int deck=link==CARBON_PAVEMENT_ROCKPORT_DECK;
        int rockport=deck || link==CARBON_PAVEMENT_ROCKPORT_APPROACH;
        int mirror=deck || (pavement && params[3][3]>0);
        /* SetWorld retained c244..246 even when the effect omitted cmWorldMat.
         * Classification belongs to this material, independent of placement,
         * clock and day weight. Reset on native reflective draws too. */
        float road[4]={0,0,0,M32(mesh+0x30)==0x00010001u ? 1.f : 0.f};
        Cpu road_upload=*c; road_upload.esp-=sizeof road;
        memcpy(G+road_upload.esp,road,sizeof road);
        uint32_t road_args[]={device,247,road_upload.esp,1};
        call_guest(&road_upload,M32(vt+94*4),4,road_args);
        /* c31 selects the Rockport wet taper, source transport, Rockport
         * beam mirror and Palmont pavement, respectively. */
        float selector[4]={rockport?1.f:0.f,day,deck?1.f:0.f,pavement?1.f:0.f};
        // The native cone disappears at zero lamp level. Fade the isolated
        // contribution during twilight so the last lit frame is continuous.
        if (!day && !pavement && !rockport && carbon_dn_clock.sample.night>0)
            selector[1]=-carbon_daylight_weight();
        Cpu upload=*c; upload.esp-=192;
        memcpy(G+upload.esp,selector,16);
        uint32_t select[]={device,31,upload.esp,1};
        call_guest(&upload,M32(vt+109*4),4,select);
        if (day>0 || pavement || rockport) {
            uint32_t tod=M32(0x00B77F34u);
            const DaynightRecord *record = &carbon_dn_clock.record;
            for (int k=0; k<3; ++k) {
                params[0][k] = record->ambient[k] * record->ambient[3];
                params[1][k] = record->diffuse[k] * carbon_dn_clock.weight;
                params[2][k] = record->specular[k] * carbon_dn_clock.weight;
            }
            /* Match the native dryroad/raining_on_road selector (00748B50).
             * A650E0 is a render-pass brightness, unrelated to weather. */
            uint32_t active=M32(0x00AB08F4u);
            uint32_t view=active?M32(0x00B4AF7Cu+M32(active+4)*0x80u):0;
            params[2][3]=view?fminf(1,fmaxf(0,carbon_dn_float(view+0x28c))):0;
            if (rockport) {
                /* The deck's baked diffuse needs a 1.22 gain at the cut.
                 * Limit projected reflection peaks on both sides as the
                 * sampled reflection changes with the camera. */
                float rain=params[2][3];
                params[3][0]=deck?.22f:0;
                params[3][1]=4*rain*(1-rain);
                params[3][2]=.035f;
            }
            if (mirror || rockport) {
                memcpy(G+upload.esp,beam,sizeof beam);
                uint32_t beam_args[]={device,18,upload.esp,rockport?3u:2u};
                call_guest(&upload,M32(vt+109*4),4,beam_args);
            }
            unsigned count=pavement?10:5;
            memcpy(G+upload.esp,params,count*sizeof params[0]);
            uint32_t pa[]={device,21,upload.esp,count};
            call_guest(&upload,M32(vt+109*4),4,pa);
            float light[4]={0,0,1,0};
            if(tod) memcpy(light,G+tod+0x160,12);
            memcpy(G+upload.esp,light,16);
            uint32_t va[]={device,248,upload.esp,1};
            call_guest(&upload,M32(vt+94*4),4,va);
            for(unsigned sampler=5;sampler<=6;++sampler) {
                uint32_t ta[]={device,sampler,M32(draw+(sampler==5?0x14:0xc))};
                call_guest(&upload,M32(vt+65*4),3,ta);
                /* Source UVs repeat, with the same maximum-quality filtering. */
                for(unsigned state=1;state<=10;++state) {
                    if(state==4 || state==9) continue;
                    uint32_t value=state<=3?1:state==5?2:state==6?3:state==7?2:state==10?16:0;
                    uint32_t sa[]={device,sampler,state,value};
                    call_guest(&upload,M32(vt+69*4),4,sa);
                }
            }
        }
    }
    original(c);return 1;
}

/* 0071ECB0(effect, vertex count, first index, triangles, draw): the final
 * indexed mesh draw, after native effect/world/material setup. draw+1C is
 * the 144-byte material, whose +30 low ushort is the native effect ID.
 * CommitChanges only uploads the program's declared constants, below these
 * reserved registers. Reset both blend weights on every draw, including native. */
/* Source tree leaves (lightmaterial treeleaves: floor .13, scale 1.2, wrap
 * .24) under the live world light; the source x2 is folded in.
 * VS c250/c251 are set only around tagged draws, so every other draw sees
 * c251.w = 0 and keeps the native day colour. */
static int carbon_tree_draw(Cpu *c, void (*original)(Cpu *)) {
    uint32_t draw=M32(c->esp+16), mesh=draw?M32(draw+0x1c):0;
    if (!mesh || M32(mesh+0x30)!=0x00060000u || M32(c->ecx+4)!=0 ||
        !carbon_dn_trees_on() || carbon_compat_day()<=0) return 0;
    uint32_t device=M32(0x00AB0ABCu), vt=device?M32(device):0;
    if (!vt) return 0;
    float tree[2][4]={{0,0,0,1},{0,0,0,.24f}};
    const DaynightRecord *record = &carbon_dn_clock.record;
    for (int k=0; k<3; ++k) {
        tree[0][k] = 2 * 1.2f * record->diffuse[k];
        tree[1][k] = 2 * .13f * record->ambient[k] * record->ambient[3];
    }
    float none[2][4]={{0},{0}};
    Cpu upload=*c; upload.esp-=64;
    memcpy(G+upload.esp,tree,sizeof tree);
    memcpy(G+upload.esp+32,none,sizeof none);
    uint32_t on[]={device,250,upload.esp,2}, off[]={device,250,upload.esp+32,2};
    call_guest(&upload,M32(vt+94*4),4,on);
    original(c);
    upload=*c; upload.esp-=64;
    memcpy(G+upload.esp,none,sizeof none);
    off[2]=upload.esp;
    call_guest(&upload,M32(vt+94*4),4,off);
    return 1;
}

#if __has_include("carbon_c3fog.h")
#include "carbon_c3fog.h"
#endif

/* 500 lux indoors vs 100 klux on a wall of equal reflectance gives
 * .005 linear, about .061 encoded. Scale only the interior contribution. */
#define CARBON_INTERIOR_GAIN .061f

/* Effects 4 and 5 also draw cars. Road signs, posts and backs use
 * a view-dependent RGB range of 7 on top of cvDiffuseMin. Fade
 * that extra RGB with daylight, keeping the rig, texture and alpha.
 * 0071ECB0 commits the effect immediately before the indexed draw. */
static int carbon_sign_draw(Cpu *c, void (*original)(Cpu *)) {
    uint32_t fx=M32(c->ecx+4);
    if (fx!=4 && fx!=5) return 0;
    uint32_t draw=M32(c->esp+16), texture=draw?M32(draw+4):0;
    if (!texture || M8(texture+88)<4 || memcmp(G+texture+89,"SGN_",4)) return 0;
    float day=carbon_daylight_weight();
    if (day<=0) return 0;
    uint32_t effect=M32(c->ecx+0x44), vt=effect?M32(effect):0;
    uint32_t range=M32(c->ecx+0x70+0x2e*0x28); // cvDiffuseRange
    if (!vt || !range) return 0;
    Cpu work=*c;
    work.esp-=32;
    uint32_t args[]={effect,range,work.esp};
    if (call_guest(&work,M32(vt+0x8c),3,args)) return 0;
    float rgb[4], saved[4];
    memcpy(rgb,G+args[2],sizeof rgb);
    memcpy(saved,rgb,sizeof saved);
    if (rgb[0]!=7 || rgb[1]!=7 || rgb[2]!=7) return 0;
    for (int k=0;k<3;++k) rgb[k]*=1-day;
    memcpy(G+args[2]+16,rgb,sizeof rgb);
    uint32_t set[]={effect,range,args[2]+16};
    if (call_guest(&work,M32(vt+0x88),3,set)) return 0;
    original(c);
    memcpy(G+args[2],saved,sizeof saved);
    call_guest(&work,M32(vt+0x88),3,args);
    call_guest(&work,M32(vt+0x104),1,&effect);
    return 1;
}

/* 00727930 stores diffuse TextureInfo at draw+4. Restrict the change to
 * lit window cards in native WORLD, leaving signs and race overlays alone. */
static int carbon_window_draw(Cpu *c, void (*original)(Cpu *)) {
    if (M32(c->ecx+4) != 0 || !carbon_daylight_enabled()) return 0;
    uint32_t draw=M32(c->esp+16), texture=draw?M32(draw+4):0;
    if (!texture) return 0;
    switch (M32(texture+12)) {
        case 0x2e116747u: // ARC_WINDOW_STOREINTERIOR_01_D
        case 0x730e0405u: // ARC_GLASS_HERITAGEINTERIOR_01_D
        case 0x6a05d5e8u: // ARC_STUCCO_LITWINDOW_01_D
        case 0xaa9f304du: // ARC_WINDOWS_LIT_04_D
        case 0x1afb43f0u: // ARC_WINDOWS_LITUP_02_D
        case 0xb9597d42u: case 0xb9598183u: case 0xb95985c4u: // ARC_WINDOWS_LIGHTED_01..03_D
            break;
        default: return 0;
    }
    float day=carbon_daylight_weight();
    if (day<=0) return 0;
    uint32_t device=M32(0x00AB0ABCu), vt=device?M32(device):0;
    if (!vt) return 0;
    Cpu upload=*c; upload.esp-=64;
    uint32_t restore[]={device,241,upload.esp,2};
    call_guest(&upload,M32(vt+95*4),4,restore);
    if ((int32_t)upload.eax<0) return 0;
    float dim[2][4];
    memcpy(dim,G+restore[2],sizeof dim);
    float gain=1-day*(1-CARBON_INTERIOR_GAIN);
    for (unsigned i=0;i<2;++i) for(unsigned k=0;k<3;++k) dim[i][k]*=gain;
    memcpy(G+restore[2]+32,dim,sizeof dim);
    uint32_t set[]={device,241,restore[2]+32,2};
    call_guest(&upload,M32(vt+94*4),4,set);
    original(c);
    call_guest(&upload,M32(vt+94*4),4,restore);
    return 1;
}

void carbon_facade_draw(Cpu *c, void (*original)(Cpu *)) {
    if (carbon_water_mesh_draw(c,original)) return;
    if (carbon_reflect_draw(c,original)) return;
#if __has_include("carbon_c3fog.h")
    if (carbon_c3fog_draw(c,original)) return;
#endif
    if (carbon_sign_draw(c,original)) return;
    if (carbon_window_draw(c,original)) return;
    if (carbon_tree_draw(c,original)) return;
    uint32_t draw = M32(c->esp+16), mesh = draw ? M32(draw+0x1c) : 0;
    if (!mesh || (M32(mesh+0x30) & 0xffffu) != 25 || M32(c->ecx+4) != 25) {
        original(c);
        return;
    }
    float day = M32(mesh+0x30) == 0x00050019u ? carbon_compat_day() : 0;
    float vertex[4] = {0,0,0,day};
    if (day > 0) {
        const DaynightRecord *record = &carbon_dn_clock.record;
        for (int k=0; k<3; ++k)
            vertex[k] = 2 * record->ambient[k] * record->ambient[3];
    }
    // Reflective storefronts also use this interior behind native glass.
    // Dim the vertex diffuse and retain the original pixel reflection.
    uint32_t texture=M32(draw+4);
    if (M32(mesh+0x30)==25 && texture && M32(texture+12)==0x2e116747u) {
        vertex[3]=carbon_daylight_weight();
        for (int k=0;k<3;++k) vertex[k]=2*CARBON_INTERIOR_GAIN;
    }
    float pixel[4] = {day,0,0,0};
    uint32_t device = M32(0x00AB0ABCu), vt = device ? M32(device) : 0;
    if (vt) {
        Cpu upload = *c;
        upload.esp -= 32;
        memcpy(G+upload.esp,vertex,16);
        memcpy(G+upload.esp+16,pixel,16);
        uint32_t va[] = {device,243,upload.esp,1};
        uint32_t pa[] = {device,31,upload.esp+16,1};
        call_guest(&upload,M32(vt+94*4),4,va);
        call_guest(&upload,M32(vt+109*4),4,pa);
    }
    original(c);
}

static int carbon_dn_cross_prologue(uint32_t event) {
    uint32_t attrs = event ? M32(event+4) : 0;
    /* 00613890 reads the cached native race-name hash. "1.cross" is the
     * opening chase in race_bin_santafe, with retail night scenery. */
    if (!attrs || M32(attrs+0x14) != 0x99c27e3bu) return 0;
    const char *overlay = getenv("NFS_CARBON_TRACK_OVERLAY");
    return overlay && *overlay;
}

static void carbon_dn_drive(uint32_t tod, int refresh) {
    DaynightClockInput input = {0};
    DaynightClockOutput output = {0};
    if (carbon_dn_clock.object != tod)
        carbon_dn_clock.blended = 0;
    carbon_dn_clock.object = tod;
    /* 00647720 sets +6A14 for a race; 00641310 clears it for roaming.
     * 0064BAF0 checks +6A18 == 3 for Career. The shared input uses 2 for Career.
     * 0075CE00 reads simulation +24 (4 is paused). */
    uint32_t race = M32(0x00A98284u), sim = M32(0x00B4CFE0u);
    input.active = 1;
    input.dt = refresh ? 0 : carbon_dn_float(0x00A99A5Cu);
    input.phase = carbon_dn_float(tod+8);
    input.azimuth = carbon_dn_float(tod+0xc);
    input.tilt = carbon_dn_float(tod+0x10);
    uint32_t event = race ? M32(race+0x6a1c) : 0;
    input.career = race && M32(race+0x6a18) == 3 ? 2 : 0;
    int prologue = input.career && carbon_dn_cross_prologue(event);
    input.race = prologue || (race && M32(race+0x6a14) != 0);
    input.race_id = input.race ? event : 0;
    input.paused = refresh || (sim && M32(sim+0x24) == 4);
    input.override = carbon_dn_fixed;
    input.override_hour = carbon_dn_fixed_hour;
    if (diag_on && (postfx_look_variant("water18warm") ||
        postfx_look_variant("water18off") || postfx_look_variant("water18on"))) {
        input.override = 1;
        input.override_hour = 18;
    }
    if (diag_on && (postfx_look_variant("water00warm") ||
        postfx_look_variant("water00off") || postfx_look_variant("water00on"))) {
        input.override = 1;
        input.override_hour = 0;
    }
    const char *mode_text = getenv("NFS_DAYNIGHT_MODE");
    DaynightMode mode = mode_text && !strcasecmp(mode_text,"cycle") ? DAYNIGHT_CYCLE :
                        mode_text && !strcasecmp(mode_text,"fixed") ? DAYNIGHT_FIXED : DAYNIGHT_GAME;
    double hour = carbon_dn_number("NFS_DAYNIGHT_HOUR",12,0,24);
    if (carbon_dn_menu_policy) carbon_dn_menu_policy(&mode, &hour);
    double rate = carbon_dn_number("NFS_TEST_DAYNIGHT_RATE",DAYNIGHT_SECONDS_PER_HOUR,.000001,1e9);
    double start = carbon_dn_number("NFS_TEST_DAYNIGHT_START",NAN,0,24);
    if (prologue && !carbon_dn_in_prologue) {
        /* Seed the roam hour as well as the held race hour, even if an
         * earlier scene has already initialized the process clock. */
        if (!isfinite(start)) start = 0;
        carbon_dn_policy.ready = carbon_dn_policy.in_race = carbon_dn_policy.phase_valid = 0;
    }
    carbon_dn_in_prologue = prologue;
    DaynightMode policy = prologue && mode == DAYNIGHT_GAME ? DAYNIGHT_CYCLE : mode;
    carbon_dn_step(&carbon_dn_policy,&input,policy,hour,rate,start,&output);
    carbon_dn_clock.hour = output.hour;
    carbon_dn_clock.weight = output.weight;
    carbon_dn_clock.ready = 1;
    if (diag_on && input.dt == 0 &&
        (postfx_look_variant("wateroff") || postfx_look_variant("wateron") || postfx_look_variant("watermask") ||
         postfx_look_variant("waterplanar") || postfx_look_variant("water18off") ||
         postfx_look_variant("water18on") || postfx_look_variant("water00off") ||
         postfx_look_variant("water00on"))) {
        diag_event("water_capture: hour=%.3f sim=%.6f camera=%.6f,%.6f,%.6f",
            output.hour,carbon_dn_float(0x00B4CFD8u),
            carbon_dn_float(0x00B70720u),carbon_dn_float(0x00B70724u),carbon_dn_float(0x00B70728u));
    }
    if (diag_on && !refresh) {
        static uint64_t last;
        static double sum_dt;
        static unsigned long long frames;
        ++frames;
        if (isfinite(input.dt) && input.dt > 0) sum_dt += input.dt;
        uint64_t now = host_ticks();
        if (!last || now-last >= 1000000000ull) {
            last = now;
            diag_event("carbon_daynight_clock: T=%.9f mode=%s race=%d career=%d paused=%d held=%d sum_dt=%.9f frames=%llu wall=%.6f",
                output.hour,mode == DAYNIGHT_CYCLE ? "Cycle" : mode == DAYNIGHT_FIXED ? "Fixed" : "Game",
                input.race,input.career,input.paused,input.race || input.paused || input.override || mode == DAYNIGHT_FIXED,
                sum_dt,frames,now*1e-9);
        }
    }
    carbon_dn_sample(carbon_dn_clock.hour,carbon_dn_float(tod+0xc),carbon_dn_float(tod+0x10),&carbon_dn_clock.sample);
    DaynightSample *sample = &carbon_dn_clock.sample;
    carbon_dn_clock.phase = sample->phase;
    carbon_dn_write(tod+8,sample->phase);
    M32(tod+4) = 1;
    /* This image's direction/position are at +160/+150, not +180/+170. */
    memcpy(G+tod+0x160,sample->light,sizeof sample->light);
    carbon_dn_write(tod+0x16c,0);
    for (int k=0;k<3;++k) carbon_dn_write(tod+0x150+4*k,sample->light[k]*100000);
    carbon_dn_write(tod+0x15c,1);
}

void carbon_daynight_advance(Cpu *c, void (*original)(Cpu *)) {
    if (!carbon_dn_on()) { original(c); return; }
    uint32_t tod = c->ecx;
    if (!tod || M32(0x00A99BBCu) != 6) {
        DaynightClockInput input = {0};
        DaynightClockOutput output = {0};
        carbon_dn_in_prologue = 0;
        carbon_dn_step(&carbon_dn_policy,&input,DAYNIGHT_GAME,12,DAYNIGHT_SECONDS_PER_HOUR,NAN,&output);
        carbon_dn_clock.ready = carbon_dn_clock.blended = 0;
        original(c);
        return;
    }
    carbon_dn_drive(tod, 0);
    c->esp += 4;
}

DaynightClock *carbon_lighting_clock_state(uint32_t *world) {
    uint32_t tod = M32(0x00B77F34u);
    *world = carbon_dn_clock.ready && carbon_dn_clock.object == tod &&
        M32(0x00A99BBCu) == 6 ? tod : 0;
    return &carbon_dn_policy;
}

void carbon_lighting_clock_sample(uint32_t world, float phase) {
    if (!world) return;
    carbon_dn_write(world + 8, phase);
    carbon_dn_drive(world, 1);
}

void carbon_daynight_set(Cpu *c, void (*original)(Cpu *)) {
    original(c); /* Native setter consumes ST(0), not a stack float. */
    if (carbon_dn_on()) carbon_dn_clock.ready = carbon_dn_clock.blended = 0;
}

/* Rebuild only world RGB from the same quartet, weather and low-sun weights
 * as 007F12A0/007F0C00. The generated overlay is the shared selected data;
 * never patch guest layouts, which also feed cars, sky and fog. */
static void carbon_dn_world_record(uint32_t tod, DaynightRecord *record) {
#include "gen/attrib_light_data.inc"
    const uint32_t keys[4] = {0x3DCFA673u,0xB902CFADu,0x59C373C3u,0xD835D0C8u};
    uint32_t base = M32(0x00A65394u) ? 0xc0 : 0x100;
    float fields[4][3][4];
    const char *setting = getenv("NFS_LIGHT_DATA");
    int x360 = !(setting && !strcasecmp(setting,"pc"));
    for (unsigned r=0; r<4; ++r) {
        uint32_t layout = M32(tod+base+16*r+4);
        if (!layout) return; /* No collection during an incomplete load. */
        for (unsigned f=0; f<3; ++f) {
            unsigned off = f==0 ? 0x10 : f==1 ? 0x20 : 0;
            memcpy(fields[r][f],gptr(layout+off),16);
            if (x360 && base==0xc0) {
                for (unsigned j=0; j<sizeof k_light_patch/sizeof *k_light_patch; ++j)
                    if (k_light_patch[j].cls==0x399ED882u &&
                        k_light_patch[j].key==keys[r] && k_light_patch[j].off==off)
                        memcpy(fields[r][f],k_light_patch[j].data,16);
            }
        }
    }
    float weather = carbon_dn_float(tod+0x140), high = carbon_dn_float(tod+0x144);
    float *out[3] = {record->diffuse,record->ambient,record->specular};
    for (unsigned f=0; f<3; ++f) for (unsigned k=0; k<3; ++k) {
        float a = fields[0][f][k] + weather*(fields[2][f][k]-fields[0][f][k]);
        float b = fields[1][f][k] + weather*(fields[3][f][k]-fields[1][f][k]);
        out[f][k] = b + high*(a-b);
    }
}

/* NFS_WORLD_LIGHTING=original (Most Wanted's Original, parsed as lighting.c
 * does): keep the authored quartet colours, as Most Wanted's Original world
 * setters do. Unset or neutral keeps the Neutral transform below. */
static int carbon_dn_retail_mw(void) {
    static int selected = -1;
    if (selected < 0) {
        const char *e = getenv("NFS_WORLD_LIGHTING");
        selected = e && (!strcasecmp(e,"original") || !strcasecmp(e,"pc") || !strcmp(e,"0"));
    }
    return selected;
}

/* Match the world setters: post-clock direct Y with one gamut scale, and
 * clamped ambient desaturated toward Y. W and material gains stay separate. */
static void carbon_dn_neutral(DaynightRecord *record) {
    float z = carbon_dn_clock.sample.light[2];
    float elevation = asinf(fminf(1,fmaxf(-1,z))) * 57.29577951308232f;
    float t = elevation<=5 ? 3500 : elevation<15 ? 3500+(elevation-5)*100 :
        elevation<30 ? 4500+(elevation-15)*(800.f/15) :
        elevation<62 ? 5300+(elevation-30)*(500.f/32) : 5800;
    float white[3], direct[3], weight = carbon_dn_clock.weight;
    lighting_colour_white(t,white);
    for (int k=0; k<3; ++k) {
        direct[k] = fminf(1,record->diffuse[k]*weight);
        record->ambient[k] = fminf(1,record->ambient[k]);
    }
    float scale = fminf(lighting_colour_luminance(direct),
                        1/fmaxf(white[0],fmaxf(white[1],white[2])));
    for (int k=0; k<3; ++k)
        record->diffuse[k] = weight>0 ? white[k]*scale/weight : 0;
    lighting_colour_desaturate(record->ambient,2.f/3);
}

void carbon_daynight_blend(Cpu *c, void (*original)(Cpu *)) {
    uint32_t tod = c->ecx;
    original(c); /* A fresh weather/view blend every time; no accumulated mix. */
    if (!carbon_dn_on() || !tod || M32(0x00A99BBCu) != 6 ||
        !carbon_dn_clock.ready || carbon_dn_clock.object != tod) return;
    DaynightRecord *record = &carbon_dn_clock.record;
    memset(record,0,sizeof *record);
    memcpy(record->diffuse,gptr(tod+0x20),sizeof record->diffuse);
    memcpy(record->ambient,gptr(tod+0x30),sizeof record->ambient);
    DaynightRecord night;
    carbon_dn_night_record(&night);
    float n = carbon_dn_clock.sample.night;
    if (lighting_mode_d65()) {
        memcpy(record->specular,gptr(tod+0x40),sizeof record->specular);
        lighting_colour_d65(record->diffuse);
        lighting_colour_d65(record->ambient);
        lighting_colour_d65(record->specular);
        lighting_colour_d65(night.diffuse);
        lighting_colour_d65(night.ambient);
        lighting_colour_d65(night.specular);
        carbon_dn_clock.moon = n * night.diffuse[0] * carbon_dn_clock.weight;
        float sun = record->diffuse[0], ambient = record->ambient[0] * record->ambient[3];
        carbon_dn_mix(record,&night,n);
        carbon_dn_clock.sun_ratio = sun > 0 ? record->diffuse[0] / sun * carbon_dn_clock.weight : 0;
        carbon_dn_clock.ambient_ratio = ambient > 0 ? record->ambient[0] * record->ambient[3] / ambient : 0;
        // The vertex program adds the moon after the day/bake interpolation.
        record->diffuse[0] = record->diffuse[1] = record->diffuse[2] = sun;
    } else {
        memcpy(record->specular,gptr(tod+0x40),sizeof record->specular);
        carbon_dn_world_record(tod,record);
        carbon_dn_mix(record,&night,n);
        if (!carbon_dn_retail_mw()) carbon_dn_neutral(record);
    }
    carbon_dn_clock.blended = 1;
    /* Keep the guest block, especially fog/sky/reflection fields, unchanged. */
}

int carbon_daynight_d65_rig(float *sun, float *ambient) {
    if (!lighting_mode_d65() || M32(0x00A99BBCu) != 6 ||
        !carbon_dn_clock.ready || !carbon_dn_clock.blended) return 0;
    *sun = carbon_dn_clock.sun_ratio;
    *ambient = carbon_dn_clock.ambient_ratio;
    return 1;
}

int carbon_bounce_sun(float position[4], float rgb[4]) {
    if (!carbon_dn_on() || M32(0x00A99BBCu) != 6 ||
        !carbon_dn_clock.ready || !carbon_dn_clock.blended) return 0;
    memcpy(position,carbon_dn_clock.sample.light,3*sizeof(float));
    float night = carbon_dn_clock.sample.night;
    for (unsigned i=0; i<3; ++i)
        rgb[i] = lighting_mode_d65()
            ? (1-night)*carbon_dn_clock.record.diffuse[i]*carbon_dn_clock.weight + carbon_dn_clock.moon
            : carbon_dn_clock.record.diffuse[i]*carbon_dn_clock.weight;
    return 1;
}

int carbon_shadow_light(float position[4], float direct[4], float ambient[3]) {
    if (!carbon_bounce_sun(position,direct)) return 0;
    const DaynightRecord *record = &carbon_dn_clock.record;
    int d65 = lighting_mode_d65();
    float day = 1-carbon_dn_clock.sample.night;
    float gain = d65 ? record->ambient[3]*.25f : 1;
    for (unsigned i=0; i<3; ++i) {
        if (!d65) direct[i] *= day;
        // The authored ambient also estimates the contribution of the night bake.
        ambient[i] = record->ambient[i]*gain;
    }
    return 1;
}

static void carbon_dn_observe(unsigned pass) {
    static unsigned seen;
    if (!diag_on || M32(0x00A99BBCu) != 6 || (seen & (1u << pass))) return;
    uint32_t tod = M32(0x00B77F34u), fog = M32(0x00B4295Cu);
    if (!tod || !fog) return;
    seen |= 1u << pass;
    uint32_t bake = 0x00A6C204u;
    diag_event("carbon_daynight: pass=%u bake=%.6g,%.6g,%.6g,%.6g fog=%.6g,%.6g,%.6g,%.6g sun=%.6g,%.6g,%.6g ambient=%.6g,%.6g,%.6g,%.6g distances=%.9g,%.9g,%.9g,%.9g,%.9g,%.9g",
        pass, carbon_dn_float(bake), carbon_dn_float(bake+4), carbon_dn_float(bake+8), carbon_dn_float(bake+12),
        carbon_dn_float(fog), carbon_dn_float(fog+4), carbon_dn_float(fog+8), carbon_dn_float(fog+12),
        carbon_dn_float(tod+0x20), carbon_dn_float(tod+0x24), carbon_dn_float(tod+0x28),
        carbon_dn_float(tod+0x30), carbon_dn_float(tod+0x34), carbon_dn_float(tod+0x38), carbon_dn_float(tod+0x3c),
        carbon_dn_float(fog+0x10),carbon_dn_float(fog+0x14),carbon_dn_float(fog+0x18),carbon_dn_float(fog+0x1c),carbon_dn_float(fog+0x20),carbon_dn_float(fog+0x24));
}

static void carbon_dn_constants(Cpu *c) {
    if (!carbon_dn_on()) return;
    float constants[3][4] = {{0},{0,0,0,1},{0}};
    float neutral[4] = {0};
    int d65 = lighting_mode_d65();
    if (M32(0x00A99BBCu) == 6 && carbon_dn_clock.ready && carbon_dn_clock.blended) {
        memcpy(constants[0],carbon_dn_clock.sample.light,sizeof carbon_dn_clock.sample.light);
        for (int k = 0; k < 3; ++k)
            constants[1][k] = carbon_dn_clock.record.diffuse[k] * carbon_dn_clock.weight;
        constants[1][3] = carbon_dn_clock.sample.night;
        memcpy(constants[2],carbon_dn_clock.record.ambient,3*sizeof(float));
        constants[2][3] = carbon_dn_clock.weight;
        carbon_daylight_ambient(constants[2]);
        if (d65) {
            neutral[0] = .2126f;
            neutral[1] = .7152f;
            neutral[2] = .0722f;
            neutral[3] = carbon_dn_clock.moon;
            // The native world vertex program's daylight gain is calibrated
            // at ambient W=4. Preserve the live record's relative gain.
            for (int k=0; k<3; ++k) constants[2][k] *= carbon_dn_clock.record.ambient[3] * .25f;
            if (carbon_dn_isolate_moon_frame && carbon_dn_clock.sample.night >= 1 &&
                (carbon_dn_isolate_moon_frame == 1 || diag_current_frame() >= carbon_dn_isolate_moon_frame)) {
                memset(neutral,0,3*sizeof(float));
                static int reported;
                if (!reported) {
                    reported = 1;
                    diag_event("carbon_daynight: moon_only=1 after_frame=%llu moon=%.9g",
                        (unsigned long long)diag_current_frame(),neutral[3]);
                }
            }
        }
        if (diag_on) {
            static int recorded;
            if (!recorded) {
                recorded = 1;
                diag_event("carbon_daynight: constants hour=%.6g light=%.6g,%.6g,%.6g night=%.6g diffuse=%.6g,%.6g,%.6g ambient=%.6g,%.6g,%.6g",
                    carbon_dn_clock.hour, constants[0][0], constants[0][1], constants[0][2],
                    constants[1][3], constants[1][0], constants[1][1], constants[1][2],
                    constants[2][0], constants[2][1], constants[2][2]);
                if (d65) {
                    float direct[3];
                    for (int k=0; k<3; ++k) direct[k] = (1-constants[1][3])*constants[1][k]+neutral[3];
                    diag_event("carbon_daynight: d65 direct=%.9g,%.9g,%.9g moon=%.9g bake_y=%.9g,%.9g,%.9g specular=%.9g,%.9g,%.9g ambient_w=%.9g",
                        direct[0],direct[1],direct[2],neutral[3],neutral[0],neutral[1],neutral[2],
                        carbon_dn_clock.record.specular[0],carbon_dn_clock.record.specular[1],
                        carbon_dn_clock.record.specular[2],carbon_dn_clock.record.ambient[3]);
                }
            }
        }
    }
    uint32_t device = M32(0x00AB0ABCu), vt = device ? M32(device) : 0;
    if (!vt) return;
    /* Upload AFTER each native effect callback. A later activation can overwrite
     * constants even when the view's time-of-day blend has not run again. */
    Cpu upload = *c;
    upload.esp -= sizeof constants;
    memcpy(G+upload.esp,constants,sizeof constants);
    uint32_t args[] = {device,240,upload.esp,3};
    call_guest(&upload,M32(vt+94*4),4,args);
    if (d65) {
        upload = *c;
        upload.esp -= sizeof neutral;
        memcpy(G+upload.esp,neutral,sizeof neutral);
        uint32_t colour_args[] = {device,249,upload.esp,1};
        call_guest(&upload,M32(vt+94*4),4,colour_args);
    }
}

static void carbon_dn_moon_constants(Cpu *c) {
    if (!carbon_dn_on() || !carbon_dn_moon_on()) return;
    uint32_t device = M32(0x00AB0ABCu), vt = device ? M32(device) : 0;
    if (!vt) return;
    float moon[2][4] = {{0},{.992098f,.992098f,.992098f,0}};
    if (M32(0x00A99BBCu) == 6 && carbon_dn_clock.ready && carbon_dn_clock.blended) {
        // Native disc projection radius |(-50000, 60000, 30000)|.
        for (int k=0;k<3;++k) moon[0][k] = -83666.00265f * carbon_dn_clock.sample.sun[k];
        moon[0][3] = 1;
    }
    Cpu upload = *c;
    upload.esp -= sizeof moon;
    memcpy(G+upload.esp,moon,sizeof moon);
    uint32_t args[] = {device,17,upload.esp,lighting_mode_d65() ? 2u : 1u};
    call_guest(&upload,M32(vt+109*4),4,args);
}

#define CARBON_DN_PASS(name, index) \
void name(Cpu *c, void (*original)(Cpu *)) { \
    original(c); carbon_dn_observe(index); carbon_dn_constants(c); \
    if (index == 4) { carbon_dn_sky_constants(c); carbon_dn_moon_constants(c); } \
}
CARBON_DN_PASS(carbon_daynight_world,0)
CARBON_DN_PASS(carbon_daynight_normalmap,1)
CARBON_DN_PASS(carbon_daynight_glass,2)
CARBON_DN_PASS(carbon_daynight_reflect,3)
CARBON_DN_PASS(carbon_daynight_sky,4)
#undef CARBON_DN_PASS
