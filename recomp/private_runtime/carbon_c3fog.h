/* MW PC scattering projected onto Carbon WORLD's RGB fog and one opacity. */
#include "world_choice.h"

typedef struct {
    float colour[4], value[4];
} CarbonC3Fog;

static float carbon_c3fog_unit(float x) {
    return fminf(1, fmaxf(0, x));
}

static CarbonC3FogProfile carbon_c3fog_mix(CarbonC3FogProfile a, CarbonC3FogProfile b, float weight) {
    for (unsigned k = 0; k < 3; ++k) {
        a.haze[k] += weight * (b.haze[k] - a.haze[k]);
        a.sky[k] += weight * (b.sky[k] - a.sky[k]);
    }
    a.distance_scale += weight * (b.distance_scale - a.distance_scale);
    a.haze_scale += weight * (b.haze_scale - a.haze_scale);
    a.sky_scale += weight * (b.sky_scale - a.sky_scale);
    a.scatter += weight * (b.scatter - a.scatter);
    a.falloff += weight * (b.falloff - a.falloff);
    return a;
}

static CarbonC3Fog carbon_c3fog_project(const CarbonC3FogInputs *inputs, float weather, float sun_z,
                                        float night, float night_scatter) {
    /* MW PC 00769580 blends weather first, then the low/high sun records. */
    float high = carbon_c3fog_unit((sun_z - .25f) * 4);
    const CarbonC3FogProfile *profiles = inputs->profiles;
    CarbonC3FogProfile low = carbon_c3fog_mix(profiles[C3_FOG_SUNNY_LOW], profiles[C3_FOG_CLOUDY_LOW], weather);
    CarbonC3FogProfile day = carbon_c3fog_mix(profiles[C3_FOG_SUNNY_HIGH], profiles[C3_FOG_CLOUDY_HIGH], weather);
    CarbonC3FogProfile fog = carbon_c3fog_mix(low, day, high);
    /* Retail has no midnight record. Extend low-sun optics with the existing
     * full-orbit night record's incoming light at the midnight endpoint. */
    fog.scatter += night * (night_scatter - fog.scatter);

    /* Match the player's WORLD in-scatter and luma transmittance at its
     * distance cap, using side scattering and a linear view-depth ramp. */
    const float minimum = inputs->beta_min, span = inputs->beta_max - minimum;
    const float cap = inputs->distance_cap;
    float rayleigh_scale = minimum + .01f * fog.sky_scale * span;
    float mie_scale = minimum + .01f * fog.haze_scale * span;
    float g = fog.falloff;
    float mie_phase = inputs->mie_phase * (1 - g) * (1 - g) / powf(1 + g * g, 1.5f);
    const float luma[3] = {.2126f,.7152f,.0722f};
    CarbonC3Fog projected = {.colour = {0,0,0,1}, .value = {cap / fog.distance_scale, fog.distance_scale / cap, 0, 1}};
    for (unsigned k = 0; k < 3; ++k) {
        float br = rayleigh_scale * fog.sky[k], bm = mie_scale * fog.haze[k];
        float opacity = -expm1f(-cap * (br + bm));
        projected.value[2] += opacity * luma[k];
        projected.colour[k] = fminf(1, opacity * fog.scatter *
                                  (inputs->rayleigh_phase * br + mie_phase * bm) / (br + bm));
    }
    for (unsigned k = 0; k < 3; ++k) projected.colour[k] /= projected.value[2];
    return projected;
}

static int carbon_c3fog_on(void) {
    static int configured, enabled;
    if (!configured) {
        const char *setting = getenv("NFS_CARBON_C3_FOG");
        const char *overlay = getenv("NFS_CARBON_TRACK_OVERLAY");
        enabled = !(setting && (!strcmp(setting, "0") || !strcasecmp(setting, "off"))) &&
                  overlay && *overlay && world_choice_c3_fog();
        configured = 1;
    }
    return enabled;
}

static int carbon_c3fog_region(Cpu *c, uint32_t camera) {
    Cpu work = *c;
    work.esp -= 512;
    work.ecx = 0x00B69CD0u;
    uint32_t position = camera + 0x40;
    uint32_t row = call_guest(&work, 0x007A3290u, 1, &position);
    if (!row) return 0;
    /* Same visibility query and imported marker as carbon_daynight_view.
     * The three Palmont-side coast link rows precede the 2100 marker. */
    unsigned number = M16(row + 0xc);
    if (number == 913 || number == 924 || number == 925) return 1;
    unsigned count = M16(row + 0x10);
    for (unsigned i = 0; i < count && i < 384; ++i)
        if (M16(row + 0x12 + 2*i) == 2100) return 1;
    return 0;
}

static const CarbonC3Fog *carbon_c3fog_view(Cpu *c) {
    static uint32_t last_frame, last_view, last_camera;
    static int imported;
    static CarbonC3Fog fog;
    uint32_t active = M32(0x00AB08F4u);
    uint32_t index = active ? M32(active + 4) : 32;
    if (index >= 32) return NULL;
    uint32_t view = 0x00B4AF10u + index * 0x80u;
    uint32_t camera = M32(view + 0x40);
    if (!camera) return NULL;
    uint32_t frame = M32(0x00AB0A78u);
    if (frame != last_frame || view != last_view || camera != last_camera) {
        last_frame = frame;
        last_view = view;
        last_camera = camera;
        imported = carbon_c3fog_region(c, camera);
        if (imported) {
            if (!carbon_dn_night_record)
                carbon_dn_night_record = (void (*)(DaynightRecord *))dlsym(RTLD_DEFAULT, "daynight_night_record");
            if (!carbon_dn_night_record) {
                imported = 0;
                return NULL;
            }
            DaynightRecord night_record;
            carbon_dn_night_record(&night_record);
            float night = carbon_daynight_night();
            float sun_z = night < 1 ? carbon_dn_clock.sample.sun[2] : 0;
            uint32_t lighting = M32(view + 0x6c);
            float weather = lighting ? carbon_c3fog_unit(carbon_dn_float(lighting + 0x290)) : 0;
            fog = carbon_c3fog_project(world_choice_c3_fog(), weather, sun_z, night, night_record.scatter);
            if (lighting_mode_d65()) lighting_colour_d65(fog.colour);
        }
    }
    return imported ? &fog : NULL;
}

/* The sky uses the same projected colour as WORLD when that provider is active. */
static int carbon_c3fog_neutral_horizon(Cpu *c, float rgb[3]) {
    if (!carbon_c3fog_on() || M32(0x00A99BBCu) != 6 ||
        M32(0x00B77E84u) != 12349) return 0;
    const CarbonC3Fog *fog = carbon_c3fog_view(c);
    if (!fog) return 0;
    memcpy(rgb,fog->colour,3*sizeof(float));
    return 1;
}

static uint32_t carbon_c3fog_vector(Cpu *c, uint32_t effect, uint32_t method, uint32_t handle, float v[4], int set) {
    Cpu work = *c;
    work.esp -= 32;
    if (set) memcpy(G + work.esp, v, 4 * sizeof(float));
    uint32_t args[] = {effect, handle, work.esp};
    uint32_t result = call_guest(&work, method, 3, args);
    if (!set && !result) memcpy(v, G + args[2], 4 * sizeof(float));
    return result;
}

/* 0071ECB0 commits the active pool values immediately before its indexed
 * draw. Restore the shared vectors and bound constants before returning. */
static int carbon_c3fog_draw(Cpu *c, void (*original)(Cpu *)) {
    if (!carbon_c3fog_on() || M32(c->ecx + 4) != 0 ||
        M32(0x00A99BBCu) != 6 || M32(0x00B77E84u) != 12349) return 0;
    const CarbonC3Fog *fog = carbon_c3fog_view(c);
    if (!fog) return 0;
    uint32_t effect = M32(c->ecx + 0x44);
    uint32_t vt = effect ? M32(effect) : 0;
    uint32_t colour = M32(c->ecx + 0x70 + 0x47 * 0x28);
    uint32_t value = M32(c->ecx + 0x70 + 0x49 * 0x28);
    if (!vt || !colour || !value) return 0;
    uint32_t set = M32(vt + 0x88), get = M32(vt + 0x8c);
    CarbonC3Fog saved, active = *fog;
    if (carbon_c3fog_vector(c, effect, get, colour, saved.colour, 0) ||
        carbon_c3fog_vector(c, effect, get, value, saved.value, 0)) return 0;
    active.colour[3] = saved.colour[3];
    if (carbon_c3fog_vector(c, effect, set, colour, active.colour, 1)) return 0;
    int ready = !carbon_c3fog_vector(c, effect, set, value, active.value, 1);
    if (ready && !carbon_tree_draw(c, original)) original(c);
    if (ready) carbon_c3fog_vector(c, effect, set, value, saved.value, 1);
    carbon_c3fog_vector(c, effect, set, colour, saved.colour, 1);
    if (ready) {
        Cpu restore = *c;
        call_guest(&restore, M32(vt + 0x104), 1, &effect);
    }
    return ready;
}
