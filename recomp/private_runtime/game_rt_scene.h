// Primary scene adapter, isolated from the other renderer's camera state.
#ifdef RT_WORLD_IMPLEMENTATION
#ifndef GAME_RT_WORLD_BINDINGS
#define GAME_RT_WORLD_BINDINGS
enum {
    RTW_LATER = 1, RTW_INSTANCE_WIDTH = 96, RTW_FLAGS = 12, RTW_INFO = 84, RTW_MIRROR = 0x800,
    RTW_SECTION_HEAD = 0x00B70640u
};
static uint32_t rtw_guest_overrides(uint32_t *size) {
    *size = M32(0x00B69BE4u)*6;
    return M32(0x00B69BE0u);
}
#endif
#elif defined(RT_VEHICLES_IMPLEMENTATION)
#ifndef GAME_RT_VEHICLES_BINDINGS
#define GAME_RT_VEHICLES_BINDINGS

// 0071E540 uploads the three position coefficient arrays to effect parameters
// 67..69. Shader 786cf7c8e6683068 / 3029974506c26d5e consume them at c64..87.
static BOOL carbon_morph_weights(uint32_t state, float weights[3][32]) {
    if (!guest_range(state,20)) return NO;
    uint32_t animated = M32(state+12), block = animated ?: M32(state+16);
    if (!guest_range(block,animated ? 0x8c : 0xa8)) return NO;
    uint32_t first = M32(state), second = M32(state+4);
    float mix = MF32(state+8);
    unsigned count = M16(block+(animated ? 6 : 0x36));
    uint32_t fields = block+(animated ? 0x10 : 0x40);
    if (count > 64 || !guest_range(fields,count*12)) return NO;
    unsigned bound = 0;
    for (unsigned i = 0; i < count; ++i) {
        uint32_t field = fields+i*12;
        unsigned parameter = M32(field);
        if (parameter < 0x67 || parameter > 0x69) continue;
        unsigned axis = parameter-0x67, selector = M8(field-8);
        if ((M8(field-7)>>2) != 32 || (bound&(1u<<axis))) return NO;
        if (!animated) {
            if (selector > 8) return NO;
            uint64_t at = (uint64_t)M32(block+0xa4) +
                          4ull*(M16(block+12*(selector+5))+(uint64_t)M16(block+0x32)*first);
            if (at > UINT32_MAX || !guest_range((uint32_t)at,128)) return NO;
            memcpy(weights[axis],G+at,128);
        } else {
            // 0070D650 interpolates two quantized frames, then expands each
            // coefficient with the corresponding base and range.
            if (selector > 8 || !isfinite(mix)) return NO;
            unsigned size = M16(block+2), offset = M16(block+12*selector+0xc);
            if (size < 32 || offset > size-32) return NO;
            uint64_t base = (uint64_t)M32(block+0x7c)+4*offset;
            uint64_t scale = (uint64_t)M32(block+0x80)+4*offset;
            uint64_t samples = M32(block+0x88);
            uint64_t a = samples+2*(first*(uint64_t)size+offset);
            uint64_t b = samples+2*(second*(uint64_t)size+offset);
            if (base > UINT32_MAX || scale > UINT32_MAX || a > UINT32_MAX || b > UINT32_MAX ||
                !guest_range((uint32_t)base,128) || !guest_range((uint32_t)scale,128) ||
                !guest_range((uint32_t)a,64) || !guest_range((uint32_t)b,64)) return NO;
            for (unsigned k = 0; k < 32; ++k) {
                float sample = (1-mix)*M16(a+2*k)+mix*M16(b+2*k);
                weights[axis][k] = MF32(base+4*k)+MF32(scale+4*k)*sample/65535.f;
            }
        }
        for (unsigned k = 0; k < 32; ++k) if (!isfinite(weights[axis][k])) return NO;
        bound |= 1u<<axis;
    }
    return bound == 7;
}

static void carbon_car(RTVSnapshot *s, uint32_t conn, uint32_t info, uint32_t method) {
    unsigned lod = M32(info+0x30c8);
    if (lod > 4) return;
    uint32_t pose = method == 0x007e16a0 ? conn+0x170 : M32(conn+0x110);
    uint32_t wheel_pose = method == 0x007e16a0 ? conn+0x70 : pose+0x40;
    uint32_t tire_pose = method == 0x007e16a0 ? wheel_pose : pose+0x140;
    if (!guest_range(pose,64) || !guest_range(wheel_pose,4*64) || !guest_range(tire_pose,4*64)) return;
    float body[16]; memcpy(body,G+pose,sizeof body);
    uint32_t ride = M32(info+0x3f0);
    for (unsigned part = 0; part < 0x5a; ++part) {
        uint32_t packed = M32(info+0xcc0+0x14*part+lod*4);
        if (packed & 1) continue;
        switch (part) {
        case 0x18: case 0x19: case 0x23: case 0x24: case 0x30: case 0x4d:
        case 0x54: case 0x55: case 0x56: continue;
        case 0x22: case 0x2c: break;
        default:
            if (!ride || !(M8(ride+0x1fc+part)&1)) continue;
        }
        emit_model(s,part,packed&~3u,body);
    }
    if (!ride) return;
    for (unsigned i = 0; i < 2; ++i) {
        unsigned part = i ? 0x4d : 0x30;
        if (lod > M32(ride+0x34+4*i)) continue;
        uint32_t articulation = M32(info+(i ? 0x428 : 0x420));
        float world[16]; memcpy(world,body,sizeof world);
        if (guest_range(articulation,0x50)) multiply(world,(const float *)(G+articulation+0x10),body);
        emit_model(s,part,M32(info+0xcc0+0x14*part+lod*4)&~3u,world);
    }
    const uint16_t tire_models[4] = {0xea0,0xeb4,0xf7c,0xf90};
    for (unsigned wheel = 0; wheel < 4; ++wheel) {
        uint32_t model = M32(info+(wheel < 2 ? 0x1350 : 0x1364)+lod*4) & ~3u;
        float local[16], world[16];
        memcpy(local,G+wheel_pose+wheel*64,sizeof local);
        multiply(world,local,body);
        emit_model(s,0x100+wheel,model,world);
        if (lod > M32(ride+0x30) || !M8(info+0x3178+wheel*0x20)) continue;
        memcpy(local,G+tire_pose+wheel*64,sizeof local);
        multiply(world,local,body);
        emit_model(s,0x110+wheel,M32(info+tire_models[wheel]+lod*4)&~3u,world);
    }
}

static void collect_guest(RTVSnapshot *s) {
    // Both arrays are traversed by 007CCA20 before its virtual render calls.
    uint32_t count = M32(0x00b77dbc), list = M32(0x00b77db4);
    if (count <= RTV_MAX_ROSTER && guest_range(list,count*4)) {
        for (unsigned i = 0; i < count; ++i) {
            uint32_t conn = M32(list+i*4);
            if (!guest_range(conn,0x1a0) || M8(conn+0x60) || M32(conn+0x24) != 3) continue;
            uint32_t info = M32(conn+0x40), table = M32(conn);
            if (!guest_range(info,0x30d0) || !guest_range(table,16)) continue;
            uint32_t method = M32(table+12);
            begin_entity(s,RTV_CAR,conn,M32(conn+0x2c));
            uint64_t before = s->counts.unresolved[RTV_CAR];
            if (method == 0x007e1160 || method == 0x007e16a0) carbon_car(s,conn,info,method);
            finish_entity(s,before);
        }
    } else if (count) ++s->counts.unresolved[RTV_CAR];

    // 007C45C0 walks embedded links at +10. The world model vtable has
    // simple accessors for render activation, pose and model/hierarchy.
    const uint32_t head = 0x00b76d18;
    uint32_t link = M32(head);
    for (unsigned i = 0; i < RTV_MAX_ROSTER && link != head && guest_range(link,0x84);
         ++i, link = M32(link)) {
        uint32_t prop = link-16, vtable = M32(prop);
        if (vtable != 0x009f1c88) { ++s->counts.unresolved[RTV_PROP]; continue; }
        if (!M8(prop+0x90)) continue;
        uint32_t space = M32(prop+0x38);
        if (space && !guest_range(space,0xfc)) { ++s->counts.unresolved[RTV_PROP]; continue; }
        if (space && M32(space+0xf8) && !M32(0x00a65354)) continue;
        uint32_t model = M32(prop+0x18), tree = M32(prop+0x20), root = M32(prop+0x24);
        if (!tree && !model_solid(model)) { ++s->counts.empty[RTV_PROP]; continue; }
        begin_entity(s,RTV_PROP,prop,tree ?: model);
        s->palette = space ? M32(space+0xf8) : 0;
        s->morph = M32(prop+0x88);
        uint64_t before = s->counts.unresolved[RTV_PROP];
        float matrix[16] = {0};
        if (space) space_pose(space,0,matrix);
        else memcpy(matrix,G+prop+0x40,sizeof matrix);
        prop_models(s,tree,root,M32(prop+0x28),model,matrix,before);
    }
    if (link != head && link) ++s->counts.unresolved[RTV_PROP];

    // The standard AI controller's +50 method (0040CBA0) returns without
    // submitting geometry. An unclassified render callback is unresolved.
    count = M32(0x00aa26a4);
    list = M32(0x00aa269c);
    if (count <= RTV_MAX_ROSTER && guest_range(list,count*4)) {
        for (unsigned i = 0; i < count; ++i) {
            uint32_t extra = M32(list+i*4);
            if (!guest_range(extra,4)) continue;
            uint32_t vtable = M32(extra);
            if (guest_range(vtable,0x54) && M32(vtable+0x50) == 0x0040cba0) continue;
            begin_entity(s,RTV_CAR,extra,vtable);
            finish_entity(s,s->counts.unresolved[RTV_CAR]);
        }
    } else if (count) ++s->counts.unresolved[RTV_CAR];
}
#endif
#else
#ifndef GAME_RT_SCENE_VIEW_BINDINGS
#define GAME_RT_SCENE_VIEW_BINDINGS
static int rt_scene_private_program(uint64_t shader) {
    // Decoded SM3 WORLDREFLECT: POSITION v0; dp4 clip.xyzw with c0..c3.
    return shader == 0x932f3e4ad7bf792dull;
}
static int rt_scene_guest_active(void) { return M32(0x00A99BBCu) == 6; }
static int rt_scene_guest_view(RTSceneView *view) {
    if (!rt_scene_guest_active()) return 0;
    Obj *color = obj(dev.rt[0]), *depth = obj(dev.ds);
    uint32_t owner = color && color->parent ? color->parent : dev.rt[0];
    uint32_t zowner = depth && depth->parent ? depth->parent : dev.ds;
    if (owner != M32(0x00AB04F4u) || zowner != M32(0x00AB04F8u)) return 0;
    uint32_t platform = M32(0x00B4AF90u);
    if (!platform) return 0;
    view->view = 1;
    memcpy(view->vp, G + platform + 0x80, sizeof view->vp);
    return 1;
}

#ifdef RT_SCENE_TEST
static void rt_scene_fixture_camera(uint32_t platform) {
    M32(0x00A99BBCu)=6; M32(0x00AB04F4u)=dev.rt[0]; M32(0x00AB04F8u)=dev.ds;
    M32(0x00B4AF90u)=platform;
}
static void rt_scene_fixture_inactive(void) { M32(0x00A99BBCu)=0; }
#endif
#endif
#endif
