#include "car_shadow.h"
#include "car_shadow_msl.h"
#include "daynight.h"
#include "daynight_lamps.h"
#include "headlights.h"
#include "hdrclip.h"
#include "night_lamps.h"
#include "pipeline_cache.h"
#include "render_internal.h"
#include "rt_shadow.h"
#include "rt_sun.h"
#include "rt_vehicles.h"
#include "rt_world.h"

extern int postfx_look_variant(const char *);
extern int postfx_look_listed(const char *);

int car_shadow_enabled;
int car_shadow_roll = 1;
static int requested, look_enabled, ground;

void car_shadow_init(void) {
    const char *value = getenv("NFS_CAR_SHADOWS");
    requested = !(value && (!strcmp(value,"off") || !strcmp(value,"0")));
    value = getenv("NFS_CAR_GROUND_SHADOW");
    // 4K solo pairs, 2026-12-22: midnight GPU 15.56 -> 15.75 ms (off runs 0.36 apart), noon 6.00 -> 6.00.
    ground = !(value && (!strcmp(value,"off") || !strcmp(value,"0")));
    look_enabled = diag_on && (postfx_look_listed("carshadowon") || postfx_look_listed("carshadowoff") ||
        postfx_look_listed("carshadowflat") || postfx_look_listed("carshadownofade") ||
        postfx_look_listed("carbloboff") || postfx_look_listed("carblobnorays") ||
        postfx_look_listed("carshadowdirect"));
    car_shadow_enabled = requested || look_enabled;
    // Compile the previous contact path for a whole diagnostic timing run.
    car_shadow_roll = !(diag_on && postfx_look_listed("rollbaseline"));
}

int car_shadow_mode(void) {
    if (look_enabled) {
        if (postfx_look_variant("carbloboff") || postfx_look_variant("carblobnorays")) return -1;
        if (postfx_look_variant("carshadowoff")) return 0;
        if (postfx_look_variant("carshadowon")) return 1;
        if (postfx_look_variant("carshadowflat")) return 2;
        if (postfx_look_variant("carshadownofade")) return 3;
    }
    return requested;
}

// Match the player to the live rendering connection once per frame. Use
// DrawAmbientShadow's model bounds and the caster transform, so pitch, roll
// and a non-centred model origin also move the contact footprint.
static CarGround nearby[CAR_SKY_LIMIT];
static int has_tilt;
static unsigned nearby_count;

// The sun pass calls this after car_shadow_player has refreshed the roster.
unsigned car_shadow_nearby(const CarGround **cars) {
    *cars = nearby;
    return nearby_count;
}

static CarGround player_bounds(void) {
    has_tilt = 0;
    nearby_count = 1; // Reserve the first entry for the player.
    CarGround result = {0};
    uint32_t car = M32(0x009142D0u), state = car ? M32(car + 0x34) : 0;
    uint32_t list = M32(0x009b37cc), count = M32(0x009b37d4);
    if (!state || !list || count > 4096 || list > UINT32_MAX-count*4) return result;
    simd_float3 player = {0};
    memcpy(&player,G+state+0x40,3*sizeof(float));
    float nearest = 9.f;
    for (uint32_t i=0; i<count; ++i) {
        uint32_t conn = M32(list+i*4);
        if (conn < 0x10000 || conn > UINT32_MAX-0x370 || M8(conn+0x60) || M32(conn+0x28)!=3) continue;
        uint32_t info = M32(conn+0x44);
        if (info < 0x10000 || info > UINT32_MAX-0xb0) continue;
        simd_float4x4 body;
        memcpy(&body,G+conn+0x330,sizeof body);
        float d = simd_distance_squared(body.columns[3].xyz,player);
        if (!(d < nearest || (d < 72.f*72.f && nearby_count < CAR_SKY_LIMIT))) continue;
        simd_float3 lo = {0}, hi = {0};
        memcpy(&lo,G+info+0x90,3*sizeof(float));
        memcpy(&hi,G+info+0xa0,3*sizeof(float));
        simd_float3 half = (hi-lo)*.5f, mid = (hi+lo)*.5f;
        if (!(half.x>.25f && half.x<6 && half.y>.25f && half.y<3 && fabsf(lo.z)<3)) continue;
        simd_float4 center = simd_mul(body,(simd_float4){mid.x,mid.y,lo.z,1});
        if (!simd_all(simd_abs(center.xyz)<1e5f)) continue;
        center.w = 1;
        if (car_shadow_roll && body.columns[2].z < .96f && half.z > .2f && half.z < 3.f) {
            center.w += 2.f*half.z;
            has_tilt = 1;
        }
        CarGround bounds = {center,body.columns[0],body.columns[1]};
        bounds.x.w = half.x;
        bounds.y.w = half.y;
        if (d < nearest) {
            nearest = d;
            if (result.center.w && nearby_count < CAR_SKY_LIMIT) nearby[nearby_count++] = result;
            result = bounds;
        } else if (nearby_count < CAR_SKY_LIMIT) nearby[nearby_count++] = bounds;
    }
    nearby[0] = result;
    return result;
}

CarGround car_shadow_player(void) {
    if (!ground || car_shadow_mode() != 1 ||
        (diag_on && (postfx_look_variant("cargroundold") || postfx_look_variant("carbenchold"))))
        return (CarGround){0};
    static uint64_t frame;
    static CarGround bounds;
    if (frame != frame_serial) {
        frame = frame_serial;
        bounds = player_bounds();
    }
    return bounds;
}

// Held diagnostic variant: the strips are drawn in the game's order, before the cars (car_shadow_defer.h).
int car_shadow_direct(void) { return look_enabled && postfx_look_variant("carshadowdirect"); }

void car_shadow_prepare_sun(void) {
    if (car_shadow_mode() <= 0 || rt_vehicles_shadows_ready()) return;
    end_pass();
    ensure_cmd();
    rt_vehicles_prepare_shadows(cmd);
}

// The retail shadow is submitted as three eight-vertex world-space strips.
// Their bounds allow us to admit local lights before starting any contact rays.
static int strip_bounds(const RTSceneDraw *draw, simd_float3 *center, float *radius) {
    if (draw->type != 5 || draw->prims != 6) return 0;
    const RTSceneElement *position = NULL;
    for (unsigned i = 0; i < draw->element_count; ++i) {
        const RTSceneElement *e = &draw->elements[i];
        if (e->usage == SM_USAGE_POSITION && !e->index && (e->type == 2 || e->type == 3)) {
            position = e;
            break;
        }
    }
    if (!position || position->stream >= 16) return 0;
    unsigned stream = position->stream;
    Obj *buffer = draw->up_vertices ? NULL : obj(dev.stream[stream]);
    uint32_t vertices = draw->up_vertices ?: (buffer ? buffer->mem[0] + dev.stream_off[stream] : 0);
    unsigned stride = draw->up_vertices ? draw->up_stride : dev.stream_stride[stream];
    if (!vertices || stride < position->offset + 3 * sizeof(float)) return 0;
    Obj *indices = draw->indexed && !draw->up_indices ? obj(dev.indices) : NULL;
    uint32_t index_data = draw->up_indices ?: (indices ? indices->mem[0] : 0);
    unsigned index_fmt = draw->up_indices ? draw->up_index_fmt : indices ? indices->fmt : 0;
    if (draw->indexed && (!index_data || (index_fmt != 101 && index_fmt != 102))) return 0;
    simd_float3 low = {INFINITY,INFINITY,INFINITY}, high = -low;
    for (unsigned i = 0; i < 8; ++i) {
        int64_t index = (draw->up_vertices && !draw->indexed ? 0 : (int64_t)draw->start) + i;
        if (draw->indexed) {
            unsigned size = index_fmt == 102 ? 4 : 2;
            uint64_t address = index_data + index * size;
            if (address + size > UINT32_MAX || (indices && (index+1)*size > indices->size)) return 0;
            index = draw->base_vertex + (int64_t)(size == 4 ? M32(address) : M16(address));
        }
        if (index < 0) return 0;
        uint64_t offset = (uint64_t)index * stride + position->offset;
        if (offset + vertices + 3*sizeof(float) > UINT32_MAX ||
            (buffer && offset + dev.stream_off[stream] + 3*sizeof(float) > buffer->size)) return 0;
        simd_float3 p = {0};
        memcpy(&p, G + vertices + offset, 3 * sizeof(float));
        if (!isfinite(p.x) || !isfinite(p.y) || !isfinite(p.z)) return 0;
        low = simd_min(low,p);
        high = simd_max(high,p);
    }
    *center = (low + high) * .5f;
    *radius = simd_length(high - low) * .5f;
    return *radius < 12.f;
}

static unsigned car_shadow_lamps(CarShadowParams *params, const RTSceneDraw *draw) {
    if (!daynight_lamps_active || !headlights_night_enabled() || daynight_headlight_scale() <= 1) return 0;
    if (diag_on && (postfx_look_variant("lamplightoff") || postfx_look_variant("lamplightshift"))) return 0;
    simd_float3 center;
    float half_extent;
    if (!strip_bounds(draw,&center,&half_extent)) return 0;
    // Reuse the streamed light list across the strips, even if another pass
    // refreshes and grows its backing store later in the frame.
    static uint64_t lamp_frame;
    static NSMutableData *lamp_snapshot;
    if (!lamp_snapshot || lamp_frame != frame_serial) {
        unsigned count;
        const NightLamp *live = night_lamps_current(&count);
        if (!lamp_snapshot) lamp_snapshot = [NSMutableData new];
        [lamp_snapshot setLength:count * sizeof *live];
        if (count) memcpy(lamp_snapshot.mutableBytes,live,count * sizeof *live);
        lamp_frame = frame_serial;
    }
    const NightLamp *lamps = lamp_snapshot.bytes;
    unsigned count = (unsigned)(lamp_snapshot.length / sizeof *lamps), selected = 0;
    float distances[CAR_SHADOW_LAMPS];
    for (unsigned i = 0; i < count; ++i) {
        const NightLamp *lamp = &lamps[i];
        simd_float3 p = {lamp->position[0],lamp->position[1],lamp->position[2]};
        float reach = lamp->radius + half_extent;
        float d2 = simd_distance_squared(p,center);
        if (d2 >= reach * reach || lamp->radius <= 0) continue;
        unsigned at = selected;
        if (at == CAR_SHADOW_LAMPS) {
            if (d2 >= distances[at-1]) continue;
            --at;
        }
        while (at && d2 < distances[at-1]) {
            distances[at] = distances[at-1];
            params->lamps[at] = params->lamps[at-1];
            --at;
        }
        if (selected < CAR_SHADOW_LAMPS) ++selected;
        distances[at] = d2;
        params->lamps[at] = (simd_float4){p.x,p.y,p.z,1.f / (lamp->radius * lamp->radius)};
    }
    return selected;
}

int car_shadow_params(CarShadowParams *params, int mode, const RTSceneDraw *draw) {
    if (!mode || q_active || !mtl.supportsRaytracingFromRender || !rt_world_tlas()) return 0;
    RTSceneView view;
    if (!rt_scene_primary_view(&view) || !dev.viewport[2] || !dev.viewport[3] ||
        dev.viewport[4] != 0 || dev.viewport[5] != 0x3f800000) return 0;
    int sun = rt_sun_active();
    float level = daynight_lamp_level();
    if (!sun && (!rt_shadow_requested() || level <= 0)) return 0;
    unsigned count = 0;
    int beams = 0;
    memset(params,0,sizeof *params);
    if (!sun) {
        count = car_shadow_lamps(params,draw);
        const HLGpuLamp *lights = headlights_ray_lamps();
        if (lights) {
            for (unsigned i = 0; i < 2; ++i) {
                memcpy(params->beams[i],&lights[i],sizeof params->beams[i]);
                beams += lights[i].position[3] > 0;
            }
        }
        if ((!count && !beams) || !rt_shadow_prepare()) return 0;
    }
    if (!rt_vehicles_shadows_ready()) return 0;

    simd_float4x4 vp;
    memcpy(&vp,view.vp,sizeof vp);
    params->inverse = simd_inverse(vp);
    if (!isfinite(params->inverse.columns[3].w)) return 0;
    float sx = 2.f / dev.viewport[2], sy = -2.f / dev.viewport[3];
    params->viewport = (simd_float4){sx,sy,-1.f-(dev.viewport[0]+.5f)*sx,1.f-(dev.viewport[1]+.5f)*sy};
    if (sun && rt_sun_ground_ready()) params->player = car_shadow_player().center;
    // Only unpack strip vertices on frames with a rolled car. Match
    // against all cars so a neighbouring upright car keeps its decal.
    if (params->player.w && has_tilt) {
        simd_float3 p;
        float radius;
        if (strip_bounds(draw,&p,&radius)) {
            float nearest = 16.f;
            for (unsigned i=0; i<nearby_count; ++i) {
                CarGround c = nearby[i];
                simd_float3 mid = c.center.xyz + .5f*(c.center.w-1.f)*simd_cross(c.x.xyz,c.y.xyz);
                float d = simd_distance_squared(p,mid);
                if (d < nearest) {
                    nearest = d;
                    params->tilted = c;
                }
            }
        }
    }
    if (params->player.w) sun = 2;
    params->control = (simd_float4){sun,count,fminf(1.f,level * 2.f),mode};
    return 1;
}

@interface CarShadowShader : NSObject {
@public
    id<MTLFunction> function;
    int ready;
}
@end
@implementation CarShadowShader
@end

id<MTLFunction> car_shadow_fragment(uint64_t key, const char *source, int material, unsigned variant) {
    if (!mtl.supportsRaytracingFromRender) return nil;
    static NSMutableDictionary<NSNumber *, CarShadowShader *> *functions;
    static dispatch_queue_t queue;
    if (!functions) {
        functions = [NSMutableDictionary new];
        queue = dispatch_queue_create("nfs.car-contact",DISPATCH_QUEUE_SERIAL);
    }
    NSNumber *k = @(key);
    CarShadowShader *shader = functions[k];
    if (shader) return __atomic_load_n(&shader->ready,__ATOMIC_ACQUIRE) ? shader->function : nil;
    shader = functions[k] = [CarShadowShader new];
    NSString *patched = car_shadow_source(source);
    if (!patched) return nil;
    patched = hdrclip_world_source(patched,key,material,variant);
    dispatch_async(queue, ^{ @autoreleasepool {
        NSError *error = nil;
        shader->function = [pipeline_library_source(patched,"ray car contact",&error) newFunctionWithName:@"sm_main"];
        if (!shader->function) fprintf(stderr,"ray car contact: %s\n",error.localizedDescription.UTF8String ?: "no fragment");
        __atomic_store_n(&shader->ready,1,__ATOMIC_RELEASE);
    }});
    return nil;
}

void car_shadow_bind(id<MTLRenderCommandEncoder> encoder, const CarShadowParams *params) {
    static __weak id<MTLRenderCommandEncoder> bound;
    static uint64_t bound_frame;
    if (bound != encoder || bound_frame != frame_serial) {
        id<MTLAccelerationStructure> scene = rt_vehicles_tlas();
        NSArray<id<MTLAccelerationStructure>> *children = rt_vehicles_blas();
        id<MTLResource> __unsafe_unretained resources[256];
        for (NSUInteger first = 0; first < children.count; first += 256) {
            NSUInteger count = MIN(256,children.count-first);
            [children getObjects:(id __unsafe_unretained *)resources range:NSMakeRange(first,count)];
            [encoder useResources:resources count:count usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        }
        [encoder setFragmentAccelerationStructure:scene atBufferIndex:19];
        [cmd addCompletedHandler:^(id<MTLCommandBuffer> completed) { (void)children.count; }];
        bound = encoder;
        bound_frame = frame_serial;
    }
    [encoder setFragmentBytes:params length:sizeof *params atIndex:18];
    if (look_enabled && (postfx_look_variant("carshadowon") || postfx_look_variant("carshadowflat") ||
        postfx_look_variant("carshadownofade")))
        diag_event("car_shadow: frame=%llu sun=%d lamps=%u beams=%d mode=%d",
            (unsigned long long)frame_serial,(int)params->control.x,(unsigned)params->control.y,
            (params->beams[0][0].w>0)+(params->beams[1][0].w>0),(int)params->control.w);
}
