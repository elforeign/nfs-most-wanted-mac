// Included by materials.m. Match wet driving groups in the main car pass to
// EmitterSystem::Render. Never edit the shared emitter data or particle pool.
typedef struct {
    uint32_t group;
    float pos[3], outward[2], speed, wet, film;
    int player;
    uint32_t tyre;
    float velocity[3];
} SprayWheel;
static SprayWheel spray_wheels[128], *spray_active;
static uint64_t spray_frame = UINT64_MAX;
static unsigned spray_count, spray_used;

// PlatStartParticleRender starts one emitter per draw. Resolve the collection
// here, before a slip plume detaches from its wheel. Dust shares the mist
// texture. The speed option only controls interpolation, not water optics.
static float spray_roof, spray_medium = -1;
static int spray_drop_mode;
static void spray_light_constants(float k[4]) {
    k[2] = spray_roof;
    k[3] = spray_drop_mode > 0 ? 2 : spray_medium;
}
// F10 > World > Tyre spray. Natural is lit by the drawn sky (owner's pick, 12-24), Bright keeps the
// first version's light, Original is the PC game's spray. Only Physical particles use the first two.
enum { SPRAY_NATURAL, SPRAY_BRIGHT, SPRAY_ORIGINAL };
static int spray_choice = -1;
void tyre_spray_set(int choice) { spray_choice = choice; }
static int spray_picked(void) {
    if (spray_choice < 0) {
        const char *v = getenv("NFS_TYRE_SPRAY");
        spray_choice = v && !strcmp(v, "original") ? SPRAY_ORIGINAL : v && !strcmp(v, "bright") ? SPRAY_BRIGHT : SPRAY_NATURAL;
    }
    return spray_choice;
}
static int spray_sky_light(void) {
    if (diag_on && (postfx_look_variant("sprayold") || postfx_look_variant("oldnodrops") ||
                    postfx_look_variant("oldmask"))) return 0;
    if (diag_on && (postfx_look_variant("spraynew") || postfx_look_variant("spraysecond") ||
                    postfx_look_variant("spraycard"))) return 1;
    return spray_picked() == SPRAY_NATURAL && particles_physical_enabled();
}
static int spray_material(Cpu *c) {
    // EmitterGroup (0050C650), Attrib::Instance (00452380), GetCollectionKey (004528D0).
    uint32_t group = M32(c->edi+0x8c);
    uint32_t wrapper = group ? M32(group+0x70) : 0;
    uint32_t collection = wrapper ? M32(wrapper+4) : 0;
    // Collection+10 is the parent (00458C10). The wet group also has
    // children, and slide and skid can both inherit from the same parent.
    for (int i = 0; collection && i < 8; ++i, collection = M32(collection+0x10)) {
        uint32_t key = M32(collection+0x20);
        if (key == 0x98c0d7ac) return 1; // fxtd_dr_asphalt_wet
        if (key == 0x0aee9ee6) return 0; // terraindriving
    }
    return -1;
}
static void spray_light_start(Cpu *c) {
    spray_medium = -1; // keep the original light on non-tyre effects (e.g. race flares)
    spray_roof = 0;
    if (!spray_sky_light()) return;
    if ((particle_vid != 1 && particle_vid != 2) || M32(c->esp) != 0x503dfc) return;
    spray_medium = spray_material(c);
    if (spray_medium < 0) return;

    // Average shelter across the ends of this batch. Each sample covers
    // several metres so a narrow sign needn't shade the entire plume.
    for (int end = 0; end < 2; ++end) {
        uint32_t p = M32(c->edi+0x80+end*4);
        if (!p || p == c->edi+0x80) continue;
        float x = MF32(p+0x50), y = MF32(p+0x54), z = MF32(p+0x58);
        spray_roof += .1f * (rain_cover_wheel(x,y,z) +
            rain_cover_wheel(x-3,y,z) + rain_cover_wheel(x+3,y,z) +
            rain_cover_wheel(x,y-3,z) + rain_cover_wheel(x,y+3,z));
    }
}

// Car and street lamp glows use the same shader and draw before the next
// batch starts. Without this they took the last tyre's light and vanished.
static void spray_light_end(void) {
    spray_medium = -1;
    spray_roof = 0;
    spray_drop_mode = 0;
}

static int spray_enabled(void) {
    return spray_picked() != SPRAY_ORIGINAL && particles_physical_enabled();
}

// A wheel under a branch or a sign keeps its spray: the wheel fades to dry over 0.4 s under a real roof.
// Taken per frame, 120 changes in 26 s of forest road blinked the whole trail (12-23).
static float spray_shelter(uint32_t tyre, int covered, float now) {
    static struct { uint32_t tyre; float time, dry; } wheels[256];
    unsigned k = (tyre * 2654435761u) >> 24, n = 0;
    while (wheels[k].tyre && wheels[k].tyre != tyre && now >= wheels[k].time && now - wheels[k].time <= .5f && ++n < 256) k = (k+1) & 255;
    float dt = now - wheels[k].time;
    if (wheels[k].tyre != tyre || !(dt >= 0 && dt <= .5f)) wheels[k].dry = covered;
    else wheels[k].dry = fminf(1, fmaxf(0, wheels[k].dry + (covered ? dt : -dt)/.4f));
    wheels[k].tyre = tyre;
    wheels[k].time = now;
    return wheels[k].dry;
}

static int spray_trail(void) {
    return particles_physical_enabled() && spray_sky_light() &&
        !(diag_on && (postfx_look_variant("spraynew") || postfx_look_variant("spraysecond") ||
                      postfx_look_variant("spraycard")));
}

// Follow the contact even while its wet group is absent. A stationary
// tyre carries its film, and a fresh contact under cover starts dry.
static float spray_film(uint32_t tyre, const float pos[3], float now) {
    typedef struct { uint32_t tyre; float x, y, time, metres; } Track;
    static Track tracks[256];
    Track *s = tracks;
    for (unsigned i = 0; i < 256; ++i) {
        if (!tracks[i].tyre || tracks[i].tyre == tyre) { s = tracks+i; break; }
        if (tracks[i].time < s->time) s = tracks+i;
    }
    float metres = 0;
    if (rain_cover_wheel(pos[0],pos[1],pos[2])) {
        metres = s->tyre != tyre || now < s->time ? 20 :
            fminf(20, s->metres + hypotf(pos[0]-s->x,pos[1]-s->y));
    }
    *s = (Track){tyre,pos[0],pos[1],now,metres};
    float x = metres * .05f;
    return 1 - x*x*(3 - 2*x);
}

// GetNewParticle appends to emitter+80. Keep the wheel only on surviving
// slots, so an empty or recycled emitter has no wheel to fall back to.
// SpawnParticles sets +6e/+6f once. UpdateParticles decrements +68.
typedef struct {
    uint32_t particle, emitter, data, spin, ticks;
    uint64_t frame;
    float time, wet;
    SprayWheel wheel;
} SprayBirth;

static SprayBirth *spray_birth(uint32_t p, uint32_t emitter, const SprayWheel *wheel) {
    // 112-byte slots advance seven 16-byte units, coprime to 1024.
    static SprayBirth births[1024];
    SprayBirth *b = births + ((p>>4)&1023);
    unsigned ticks = M32(p+0x68) & 65535, spin = M32(p+0x6c)>>16;
    uint32_t data = M32(emitter+0x7c);
    float now = MF32(0x9885d8);
    // A slot can also return with a shorter life between draws. Allow
    // one tick of rounding in the game's 1024 Hz countdown.
    float elapsed = (now-b->time)*1024;
    if (b->particle != p || b->emitter != emitter || b->data != data ||
        b->wheel.group != M32(emitter+0x8c) || (wheel && b->wheel.tyre != wheel->tyre) ||
        b->spin != spin || ticks > b->ticks || dev.frames - b->frame > 1 ||
        elapsed < 0 || elapsed > b->ticks+1 || b->ticks > ticks+elapsed+1) {
        b->particle = 0;
        if (!wheel) return NULL;
        *b = (SprayBirth){.particle=p, .emitter=emitter, .data=data, .spin=spin, .wet=wheel->film};
    }
    if (wheel) b->wheel = *wheel;
    else for (int k = 0; k < 3; ++k)
        b->wheel.pos[k] += (now-b->time)*b->wheel.velocity[k];
    b->ticks = ticks;
    b->time = now;
    b->frame = dev.frames;
    return b;
}

static void spray_car(Cpu *c) {
    uint32_t call = M32(c->esp), matrix = M32(c->esp+16);
    if ((call != 0x7511ba && call != 0x75114d) || matrix < 0x130 ||
        M32(c->esp+4) != 0x919650 || M32(c->esp+36) || M32(0x925e90) != 6) return;
    uint32_t car = matrix - 0x130;
    if (M32(car+0x44) != c->ecx) return;
    uint32_t v = M32(car+0x38), rain = M32(0x9196b8);
    if (!v || !rain) return;
    if (spray_frame != dev.frames) {
        spray_frame = dev.frames;
        spray_count = spray_used = 0;
    }
    float speed = sqrtf(MF32(v)*MF32(v) + MF32(v+4)*MF32(v+4) + MF32(v+8)*MF32(v+8));
    if (!isfinite(speed)) return;
    int player = rt_paint_car(c);
    float wet = fminf(1, fmaxf(0, MF32(rain+0x36a0)));
    // The road stays wet after the rain. The game's own shelter flag follows the camera, so it only covers the player.
    int sheltered = M32(rain+0x234) && player;
    int trail = spray_trail();
    for (unsigned i = 0; i < 4 && spray_count < 128; ++i) {
        uint32_t t = M32(car+0x74+4*i);
        if (!t) continue;
        float film = trail ? spray_film(t, (const float *)(G+t+0x70), MF32(0x9885d8)) : 1;
        if (M32(t+0xd0) != 0x98c0d7ac || !M32(t+0xd4)) continue;
        SprayWheel *w = &spray_wheels[spray_count++];
        w->group = M32(t+0xd4);
        w->player = player;
        memcpy(w->pos, G+t+0x70, 12);
        uint32_t other = M32(car+0x74+4*(i^1));
        for (int k = 0; k < 2; ++k)
            w->outward[k] = other ? (w->pos[k] - MF32(other+0x70+4*k)) * .55f : 0;
        w->speed = speed;
        if (trail) {
            w->tyre = t;
            memcpy(w->velocity, G+v, sizeof w->velocity);
        }
        w->film = wet * film;
        w->wet = wet * (1 - spray_shelter(t, sheltered || rain_cover_wheel(w->pos[0], w->pos[1], w->pos[2]), MF32(0x009885D8u)));
    }
}

// Keep every native slot. Extra mist shares the source quad's UVs, colour,
// rotation, depth fade and lighting. Never reserve another simulation slot.
static unsigned spray_left, spray_extra, spray_written;
static float spray_gain, spray_life, spray_ratio;
static int spray_hide;
static uint32_t spray_previous, spray_emitter;
static float spray_wet[1024];

static void spray_start(Cpu *c) {
    spray_active = NULL;
    // 00503df7: edi = Emitter, ebx = EmitterSystem. Emitter+8c is the parent.
    if (particle_vid != 1 || M32(c->esp) != 0x503dfc) return;
    spray_emitter = spray_medium == 1 && spray_trail() ? c->edi : 0;
    if (spray_frame != dev.frames) {
        if (!spray_emitter) return;
        spray_frame = dev.frames;
        spray_count = spray_used = 0;
    }
    uint32_t group = M32(c->edi+0x8c);
    SprayWheel *w = NULL;
    for (unsigned i = 0; i < spray_count; ++i)
        if (spray_wheels[i].group == group) { w = spray_wheels+i; break; }
    unsigned sources = 0;
    if (spray_emitter) {
        // Walk the same list as EmitterSystem::Render before PlatStart
        // locks the buffer. A missing wheel cannot seed a new birth.
        uint32_t p = M32(spray_emitter+0x80);
        SprayWheel *last = NULL;
        unsigned n = M32(c->esp+12);
        if (n > 1024) return;
        for (unsigned i = 0; i < n; ++i, p = M32(p)) {
            if (!p || p == spray_emitter+0x80) return;
            SprayBirth *b = spray_birth(p,spray_emitter,w);
            spray_wet[n-1-i] = b ? b->wet : -1;
            if (b) last = &b->wheel;
            if (spray_wet[n-1-i] > 0) ++sources;
        }
        if (!w) w = last;
    }
    if (w) {
        spray_hide = diag_on && postfx_look_variant("sprayhide");
        if (diag_on && postfx_look_variant("sprayoff")) return;
        spray_active = w;
        spray_previous = 0;
        spray_left = M32(c->esp+12);
        if (!spray_emitter && w->wet > 0) sources = spray_left;
        spray_extra = spray_written = 0;
        spray_ratio = fmaxf(0, w->speed / 17.8816f - 1);
        spray_gain = fminf(1, spray_ratio / 3);
        // The two mist emitters contribute about 42 of 52 births/s. Keep
        // pinpoint drops single and make up their distance deficit in mist.
        spray_ratio = fminf(8, 1.40f * spray_ratio);
        spray_life = .09f + .065f * spray_gain;
        unsigned used = M32(c->ebx) + spray_used;
        if (sources && !spray_hide && spray_ratio > 0 && used < 1024) {
            // PlatStart locks the requested vertex range. PlatEnd uses the
            // actual vertex count at 93cb08, trimmed as each quad is written.
            spray_extra = (unsigned)ceilf(spray_ratio) * sources;
            if (spray_extra > 1024-used) spray_extra = 1024-used;
            M32(c->esp+12) += spray_extra;
        }
        return;
    }
}

static void spray_quad(uint32_t p, uint32_t before) {
    SprayWheel *w = spray_active;
    float wet = spray_emitter ? spray_wet[spray_left-1] : w->wet;
    uint32_t prev = spray_previous;
    spray_previous = p;
    --spray_left;
    if (wet < 0) { // Unobserved slot in a detached batch stays native.
        spray_previous = 0;
        M32(0x93cb08) = 4*++spray_written;
        if (!spray_left) spray_active = NULL;
        return;
    }
    float dx = MF32(p+0x50)-w->pos[0], dy = MF32(p+0x54)-w->pos[1];
    float distance = sqrtf(dx*dx + dy*dy);
    float fade = fminf(1, fmaxf(0, (spray_life*w->speed-distance)*.5f));
    unsigned count = 0;
    if (spray_extra && wet > 0 && prev && fade > 0 && MF32(p+12) > .08f) {
        // Round fractional rates consistently over a source particle's life.
        float phase = ((p * 2654435761u) >> 16) / 65536.f;
        count = (unsigned)(spray_ratio + phase);
        if (count > spray_extra) count = spray_extra;
        uint32_t end = M32(PARTICLE_CURSOR+4);
        if (end < before+96*(1+count+spray_left)) count = 0;
    }
    uint32_t colour = M32(before+12);
    float alpha = (colour>>24) * (spray_hide ? 0 : wet);
    // Extend the visible tail of the authored fade without changing RGB.
    alpha *= 1 + .60f*spray_gain;
    float gain = fade * spray_gain;
    float size = 1 + .14f*gain;
    // Write the source last so every copy starts with the clamped native quad.
    for (int j = (int)count; j >= 0; --j) {
        float t = (float)j/(count+1);
        float move[3] = {0};
        if (j) for (int k = 0; k < 3; ++k)
            move[k] = t * (MF32(prev+0x50+4*k)-MF32(p+0x50+4*k));
        float lift = fminf(1, (distance + t*w->speed*.04f)/6);
        float spread = gain * lift * (.3f+t);
        // Keep the chase view clear even when the wake crosses the sightline
        // on bends. Move the whole plume outboard, including the native tail.
        if (w->player) spread += .75f * spray_gain * fminf(1, 2*lift);
        for (int k = 0; k < 2; ++k) move[k] += spread*w->outward[k];
        move[2] += gain * lift * (.28f + .55f*t);
        float a = alpha * (1 + .23f*gain) * (j ? fade : 1);
        uint32_t packed = (colour&0xffffff) | ((uint32_t)fminf(255,a+.5f)<<24);
        uint32_t dst = before+96*j;
        if (j) memcpy(G+dst, G+before, 96);
        for (int v = 0; v < 4; ++v) {
            uint32_t q = dst+24*v;
            for (int k = 0; k < 3; ++k) {
                float centre = MF32(p+0x50+4*k);
                MF32(q+4*k) += move[k] + (size-1)*(MF32(q+4*k)-centre);
            }
            M32(q+12) = packed;
        }
    }
    spray_used += count;
    spray_extra -= count;
    M32(PARTICLE_CURSOR) += 96*count;
    spray_written += 1+count;
    M32(0x93cb08) = 4*spray_written;
    if (!spray_left) spray_active = NULL;
}

// C9678BA8 is the small wet-road drop batch. Keep the native UVs and
// colour, including the wheel film. PlatAddParticle orders corners around
// the billboard, so edges 01 and 03 span its plane even as it rotates.
static void spray_drop_start(Cpu *c) {
    spray_drop_mode = 0;
    int hide = diag_on && (postfx_look_variant("pcnodrops") ||
        postfx_look_variant("oldnodrops") || postfx_look_variant("skynodrops") ||
        postfx_look_variant("pcmask") || postfx_look_variant("oldmask") ||
        postfx_look_variant("skymask") || postfx_look_variant("skyblank"));
    if (!hide && (spray_medium != 1 || !spray_trail() ||
                  (diag_on && postfx_look_variant("skydots")))) return;
    if ((particle_vid != 1 && particle_vid != 2) || M32(c->esp) != 0x503dfc) return;
    uint32_t tex = M32(c->esp+8);
    if (tex && M32(tex+0x24) == 0xc9678ba8 && (!hide || spray_material(c) == 1))
        spray_drop_mode = hide ? -1 : 1;
}

// Record the footprint of each held control. Lens rain can move between
// redraws, so a whole-frame difference cannot identify a tyre drop.
static void spray_drop_trace(const float *m, const float *quad, const char *look) {
    float xy[8];
    for (int i = 0; i < 4; ++i) {
        float x, y;
        if (!particle_ndc(m,quad+6*i,&x,&y)) return;
        xy[2*i] = (1+x)*dev.viewport[2]*.5f;
        xy[2*i+1] = (1-y)*dev.viewport[3]*.5f;
    }
    diag_event("wetdrop %.4f %s %.2f %.2f %.2f %.2f %.2f %.2f %.2f %.2f",
               MF32(0x9885d8),look,xy[0],xy[1],xy[2],xy[3],xy[4],xy[5],xy[6],xy[7]);
}

static void spray_drop(uint32_t p, uint32_t q) {
    float *quad = (float *)(G+q);
    float centre[3], u[3], v[3], d2 = 0, du = 0, dv = 0;
    for (int k = 0; k < 3; ++k) {
        centre[k] = .5f*(quad[k]+quad[12+k]);
        u[k] = quad[6+k]-quad[k];
        v[k] = quad[18+k]-quad[k];
        d2 += u[k]*u[k];
        // UpdateParticles (00508C30) integrates +10..18 in world units/s.
        float speed = MF32(p+0x10+4*k);
        du += speed*u[k];
        dv += speed*v[k];
    }
    uint32_t view = M32(0x9195e0 + particle_vid*0x70);
    if (!view || !(d2 > 0)) return;
    const float *m = (const float *)(G+view+0x80);
    float w = m[15], scale2 = 0;
    for (int k = 0; k < 3; ++k) {
        w += centre[k]*m[4*k+3];
        scale2 += m[4*k+1]*m[4*k+1];
    }
    if (!(w > 0 && scale2 > 0 && dev.viewport[3])) return;
    float pixel = 2*w/(sqrtf(scale2)*dev.viewport[3]);
    float diameter = .1f*sqrtf(d2);
    if (spray_drop_mode < 0) {
        if (postfx_look_variant("pcnodrops")) spray_drop_trace(m,quad,"PC");
        if (postfx_look_variant("oldnodrops")) spray_drop_trace(m,quad,"A");
        if (postfx_look_variant("skynodrops")) spray_drop_trace(m,quad,"D0");
        for (int i = 0; i < 4; ++i) M32(q+24*i+12) &= 0xffffff;
        return;
    }
    // Sweep the drop over 1/80 s. Expand the sampling footprint to keep
    // subpixel streaks covered, conserving integrated area through alpha.
    float norm = hypotf(du,dv);
    float length = diameter + norm/(80*sqrtf(d2));
    // Each of the two bright cores spans about a quarter of the card.
    float width = fmaxf(diameter,4*pixel);
    length = fmaxf(length,width);
    float coverage = diameter*diameter/(width*length);
    float fade = fminf(1,(.25f*diameter)/(.5f*pixel));
    coverage *= fade*fade*(3-2*fade);
    float a = norm > 0 ? du/norm : 1, b = norm > 0 ? dv/norm : 0;
    for (int i = 0; i < 4; ++i) {
        float along = (i == 1 || i == 2 ? .5f : -.5f)*length/sqrtf(d2);
        float across = (i >= 2 ? .5f : -.5f)*width/sqrtf(d2);
        for (int k = 0; k < 3; ++k)
            quad[6*i+k] = centre[k] + along*(a*u[k]+b*v[k]) + across*(a*v[k]-b*u[k]);
        uint32_t colour = M32(q+24*i+12);
        unsigned alpha = (colour>>24)*coverage+.5f;
        M32(q+24*i+12) = (colour&0xffffff) | (alpha<<24);
    }
    if (diag_on && postfx_look_variant("skyfixed")) spray_drop_trace(m,quad,"D");
}
