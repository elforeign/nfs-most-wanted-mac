/* NFS_DAYNIGHT_GRADE (On unless 0/off): by day
 * inside converted Rockport, the visual treatment's 3D colour grade is blended
 * toward identity by the day weight, so Carbon's retail grade (a blue cast made
 * for Palmont) no longer tints Rockport's daylight. Before the grade the road
 * already has Most Wanted's balance. Bloom, vignette, desaturation and fades
 * stay native. Neutral D65 opens the bypass in every treatment view and hour.
 * This is a code-value LUT bypass, separate from the presenter sRGB decode;
 * it does not establish a float scene composition contract.
 * Palmont daylight (On unless NFS_CARBON_DAYLIGHT=off, owner 12-23) adds a neutral midtone lift.
 * Weight 0 keeps the grade exactly. */
static float carbon_compat_day(void);

static int carbon_dn_grade_on(void) {
    static int configured, enabled;
    if (configured) return enabled;
    configured = 1;
    const char *setting = getenv("NFS_DAYNIGHT_GRADE");
    enabled = (lighting_mode_d65() || carbon_dn_on()) &&
        !(setting && (!strcmp(setting,"0") || !strcasecmp(setting,"off")));
    return enabled;
}

#include "carbon_mw_grade.h"

/* Startup choice. Keep the original programs for Off, Neutral D65 and
 * the optional source treatment, which has its own luminance contract. */
static int carbon_daylight_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *value = getenv("NFS_CARBON_DAYLIGHT");
        enabled = !(value && (!strcasecmp(value,"off") || !strcmp(value,"0"))) &&
            carbon_dn_grade_on() && !lighting_mode_d65() && !carbon_mw_grade_on();
    }
    return enabled;
}

static float carbon_dn_palmont_share(void) {
    return carbon_dn_imported_view ? carbon_dn_crossing : 1;
}

float carbon_daylight_weight(void) {
    float share = carbon_dn_palmont_share();
    if (!carbon_daylight_enabled() || share <= 0) return 0;
    if (carbon_compat_day() <= 0) return 0;
    // The clock still mixes night colour after the sun has set. End at the horizon.
    double hour = carbon_dn_clock.hour;
    float x = (float)fmin(1, fmin(hour-6,18-hour));
    return x > 0 ? share*x*x*(3-2*x) : 0;
}

static void carbon_daylight_ambient(float ambient[3]) {
    // Keep the clock's direct sun. Open the shade and reduce its cast
    // only in the native world upload, leaving the shared record intact.
    float daylight = carbon_daylight_weight();
    if (daylight > 0) {
        lighting_colour_desaturate(ambient, .70f*daylight);
        for (int k=0; k<3; ++k) ambient[k] *= 1 + .25f*daylight;
    }
}

/* The pinned shaders use r0..2 / r0..5 respectively. rT is their
 * saturated LUT input. Lift midtones with x + gain*x*(1-x)^2, fixing
 * black and white and retaining a positive slope (gain < 3). Scale the
 * filtered bloom before the ordinary grade or after enhanced desaturation.
 * c31 = (one, gain, bypass, bloom). No new fetch or render pass. */
static uint32_t *carbon_daylight_variant(const uint32_t *tokens, uint32_t count,
        uint32_t *patched_count, uint32_t insert, uint32_t temp, const uint32_t *extra) {
    const uint32_t plain[] = {0x04000004u,0x80270000u,0xa0000001u,0x80e40001u,0x80e40000u};
    const uint32_t enhanced[] = {0x03000005u,0x80270002u,0x80e40002u,0xa0000002u};
    unsigned bloom = temp == 3 ? 1 : 2;
    unsigned bytes = bloom == 1 ? sizeof plain : sizeof enhanced;
    const uint32_t *pattern = bloom == 1 ? plain : enhanced;
    unsigned at = 0;
    for (unsigned i=1; i+bytes/4<count; ++i)
        if (!memcmp(tokens+i,pattern,bytes)) {
            if (at) return NULL;
            at = i;
        }
    if (!at) return NULL;
    uint32_t src = 0x80e40000u | temp;
    const uint32_t curve[] = {
        0x03000002u,0x80070007u,0xa000001fu,src|0x01000000u, /* 1-x */
        0x03000005u,0x80070007u,0x80e40007u,0x80e40007u,
        0x03000005u,0x80070007u,0x80e40007u,src,
        0x04000004u,0x80070000u|temp,0xa055001fu,0x80e40007u,src
    };
    const uint32_t scale[] = {0x03000005u,0x80070000u|bloom,0x80e40000u|bloom,0xa0ff001fu};
    uint32_t *out = (uint32_t *)malloc(count*4 + 8*4 + sizeof curve + sizeof scale);
    if (!out) return NULL;
    unsigned n = 0;
    for (unsigned i=0; i<count; ++i) {
        if (i == at) { memcpy(out+n,scale,sizeof scale); n+=sizeof scale/4; }
        if (i == insert) {
            memcpy(out+n,extra,3*4); n+=3;
            memcpy(out+n,curve,sizeof curve); n+=sizeof curve/4;
            memcpy(out+n,extra+3,5*4); n+=5;
        }
        out[n++] = tokens[i];
    }
    *patched_count = n;
    return out;
}

static void carbon_daylight_constants(float weight[4]) {
    float daylight = carbon_daylight_weight(), share = carbon_dn_palmont_share();
    if (carbon_daylight_enabled()) weight[2] = weight[2]*(1-share) + daylight;
    if (daylight > 0) {
        weight[0] = 1;
        // Neutralise the lookup over the twilight hour, but bring up
        // exposure gradually as the sun climbs. A full lift in that same
        // hour causes a second, much steeper rise in frame brightness.
        float elevation = 6 - fabsf((float)carbon_dn_clock.hour-12);
        float lift = fminf(1, fmaxf(.05f, (elevation-.6f)/5));
        weight[1] = 2.05f*lift*share;
    }
    if (carbon_daylight_enabled()) weight[3] = 1 - .8f*daylight;
}

/* The ordinary visual treatment samples its colour LUT after bloom, then applies vignette and exposure.
 * The enhanced visual treatment blends its two colour LUTs, then applies
 * desaturation, fade and exposure. After the grade, insert
 *   mov_sat rT.rgb, r0 ; lrp grade.rgb, c31.z, rT, grade
 * Neutral D65 omits SAT so the same bypass carries float highlights to EDR.
 * rT is unused by the program. PS c31.z is the bypass weight (c31.x/.y
 * belong to the world draws, which run earlier and reset c31 per draw). */
static uint32_t *carbon_dn_grade_variant(const uint32_t *tokens, uint32_t count,
                                        uint32_t *patched_count) {
    static const uint32_t plain[] = {0x03000042u,0x802f0001u,0x80e40000u,0xa0e40803u}; /* texld_pp r1,r0,s3 */
    static const uint32_t blend[] = {0x04000012u,0x80270005u,0xa0aa0001u,0x80e40003u,0x80e40004u}; /* lrp_pp r5.rgb,c1.z,r3,r4 */
    const uint32_t *pattern;
    uint32_t length, grade, temp;
    switch (carbon_dn_shader_key(tokens,count)) {
        case 0x3879b8c8d72df0cbull: pattern = plain; length = 4; grade = 1; temp = 3; break;
        case 0x5ad9ea49cac6d49bull: pattern = blend; length = 5; grade = 5; temp = 6; break;
        default: return NULL;
    }
    if (carbon_mw_grade_on()) return carbon_mw_grade_variant(tokens,count,patched_count,grade==5);
    if (count < 2 || tokens[0] != 0xffff0200u || tokens[count-1] != 0xffffu) return NULL;
    uint32_t insert = 0, matches = 0;
    for (uint32_t i = 1; i + length < count; ++i)
        if (!memcmp(tokens+i,pattern,length*4)) { insert = i+length; ++matches; }
    if (matches != 1) return NULL;
    const uint32_t extra[] = {
        0x02000001u, (lighting_mode_d65() ? 0x80070000u : 0x80170000u) | temp, 0x80e40000u, /* mov[_sat] rT.rgb, r0 */
        0x04000012u, 0x80070000u | grade, 0xa0aa001fu, 0x80e40000u | temp, 0x80e40000u | grade, /* lrp */
    };
    if (carbon_daylight_enabled()) return carbon_daylight_variant(tokens,count,patched_count,insert,temp,extra);
    uint32_t n = sizeof extra / 4;
    uint32_t *out = (uint32_t *)malloc((size_t)(count+n)*4);
    if (!out) return NULL;
    memcpy(out,tokens,(size_t)insert*4);
    memcpy(out+insert,extra,sizeof extra);
    memcpy(out+insert+n,tokens+insert,(size_t)(count-insert)*4);
    *patched_count = count+n;
    return out;
}

/* Neutral covers both cities at every hour, independent of overlay/sky.
 * The legacy daylight bypass still requires the native dome and camera row
 * section 2100; the row identifies converted scenery without rebinding sky. */
static float carbon_dn_grade_weight(void) {
    if (lighting_mode_d65()) return 1;
    const char *overlay = getenv("NFS_CARBON_TRACK_OVERLAY");
    if (!overlay || !*overlay || !M32(0x00A73358u) || M32(0x00B77918u) != 0xED85BA82u || !carbon_dn_imported_view) return 0;
    return carbon_compat_day();
}

/* 0071D4E0(this, technique, effect) sets the final treatment's parameters; its
 * only caller, 00726AF0, then draws the full-screen pass with that effect
 * (B42FE8, the visual treatment) and no other draw in between. The program
 * leaves PS c31 free for the treatment constants set here. */
void carbon_daynight_grade_draw(Cpu *c, void (*original)(Cpu *)) {
    uint32_t effect = M32(c->esp+8);
    original(c);
    if (!carbon_dn_grade_on() || !effect || effect != M32(0x00B42FE8u)) return;
    uint32_t device = M32(0x00AB0ABCu), vt = device ? M32(device) : 0;
    if (!vt) return;
    float weight[4] = {0,0,carbon_dn_grade_weight(),0};
    carbon_daylight_constants(weight);
    if (carbon_mw_grade_on() && !carbon_mw_grade_bind(c,device,vt)) weight[2]=0;
    if (diag_on) {
        static unsigned long long day, zero;
        static uint64_t last;
        if (weight[2] > 0) ++day; else ++zero;
        uint64_t now = host_ticks();
        if (!last || now-last >= 2000000000ull) {
            last = now;
            diag_event("carbon_daynight_grade: weight=%.6g draws day=%llu zero=%llu",weight[2],day,zero);
        }
    }
    Cpu upload = *c;
    upload.esp -= 32;
    memcpy(G+upload.esp,weight,16);
    uint32_t args[] = {device,31,upload.esp,1};
    call_guest(&upload,M32(vt+109*4),4,args);
}
