// Static-world diffuse transport, updated in the same command stream as the ray scene.
#include "render_internal.h"
#include "rt_bounce.h"
#include "rt_bounce_msl.h"
#include "rt_quality.h"
#include "rt_scene.h"
#include "rt_native.h"
#include "rt_world.h"
#include "rt_vehicles.h"
#include "rt_shadow_msl.h"
#include "daynight.h"
#include "pipeline_cache.h"
#include <simd/simd.h>
#include <math.h>

#if NFS_GAME == NFS_GAME_MW
#include "rt_gi.h"
#include "lighting_colour.h"
#include "headlights.h"
#include "night_lamps.h"
#include "lamp_pools.h"
extern int daynight_bounce_live(void);
extern int diag_car_state(float position[3], float *speed);
extern void lighting_particle_scene(float ambient[3], float sun[3], float direction[3]);
#else
extern int private_carbon_player_pose(float *position, float *forward);
extern int carbon_bounce_sun(float position[4], float rgb[4]);
extern void carbon_bounce_lamps(void (*offer)(void *, const RTBounceEmitter *), void *context);
#endif

enum { PROBES = 9*9*4, PROBE_BYTES = 128, JOBS = 24, LAMPS = 24 };
typedef struct {
    simd_int4 base;
    simd_float4 time;
    simd_uint4 flags;                   // emitter count, controls, frame seed, shadow layers
    simd_int4 jobs[JOBS];
    RTBounceEmitter lights[1+LAMPS];
} BounceParams;

typedef struct {
    simd_float4x4 inverse;
    simd_float4 raster, eye;
    simd_int4 base;
    simd_float4 time;
} BounceReceiver;

_Static_assert(sizeof(BounceParams)==1632 && sizeof(BounceReceiver)==128, "Metal bounce arguments");
_Static_assert(sizeof(RTBounceInstance)==64 && sizeof(RTBounceGeometry)==8, "Metal hit payload");

int rt_bounce_enabled(void) {
    static dispatch_once_t once;
    static int enabled;
    dispatch_once(&once, ^{
        const char *e = getenv("NFS_RT_BOUNCE");
        enabled = e ? (!strcmp(e,"1") || !strcmp(e,"on")) : rt_quality_requested();
#if NFS_GAME == NFS_GAME_MW
        if (!e && enabled && rt_gi_requested()) enabled = 0;
#endif
    });
    return enabled;
}

uint32_t rt_bounce_pack_rgb(const float v[3]) {
    uint32_t result = 0;
    for (unsigned k=0; k<3; ++k)
        result |= (uint32_t)lrintf(fminf(1,fmaxf(0,v[k]))*1023) << (10*k);
    return result;
}

static uint16_t bounce_u16(const void *p) {
    uint16_t v; memcpy(&v,p,2); return v;
}
static void bounce_rgb565(uint16_t packed, unsigned rgb[3]) {
    rgb[0] = ((packed>>11)*255+15)/31;
    rgb[1] = (((packed>>5)&63)*255+31)/63;
    rgb[2] = ((packed&31)*255+15)/31;
}

uint32_t rt_bounce_texture_average(uint32_t format, unsigned w, unsigned h,
                                  const void *data, size_t size) {
    const float grey[3] = {.25f,.25f,.25f};
    if (!data || !w || !h || w>4096 || h>4096) return rt_bounce_pack_rgb(grey);
    BOOL bc1 = format==0x31545844;
    BOOL bc = bc1 || format==0x32545844 || format==0x33545844 ||
                     format==0x34545844 || format==0x35545844;
    unsigned stride = format==21 || format==22 ? 4 : format==25 || format==26 ? 2 : 0;
    if (!bc && !stride) return rt_bounce_pack_rgb(grey);
    uint8_t *alpha = malloc((size_t)w*h);
    if (!alpha) return rt_bounce_pack_rgb(grey);
    double sums[3] = {0};
    unsigned count = 0;
    if (rt_scene_decode_alpha(format,w,h,0,data,size,alpha)) {
        static dispatch_once_t once;
        static float linear[256];
        dispatch_once(&once, ^{
            for (unsigned i=0; i<256; ++i) {
                float x = i/255.f;
                linear[i] = x<=.04045f ? x/12.92f : powf((x+.055f)/1.055f,2.4f);
            }
        });
        unsigned block = bc1 ? 8 : bc ? 16 : stride;
        unsigned step = bc ? 4 : 1, row = (w+step-1)/step;
        for (unsigned y=0; y<h; y+=step) for (unsigned x=0; x<w; x+=step) {
            const uint8_t *src = (const uint8_t *)data+((y/step)*row+x/step)*block;
            unsigned palette[4][3] = {{0}};
            uint32_t selectors = 0;
            if (bc) {
                if (!bc1) src+=8;
                uint16_t a=bounce_u16(src), b=bounce_u16(src+2);
                bounce_rgb565(a,palette[0]); bounce_rgb565(b,palette[1]);
                memcpy(&selectors,src+4,4);
                for (unsigned k=0; k<3; ++k) {
                    unsigned u=palette[0][k], v=palette[1][k];
                    palette[2][k]=bc1 && a<=b ? (u+v)/2 : (2*u+v)/3;
                    palette[3][k]=(u+2*v)/3;
                }
            } else if (stride==4) {
                palette[0][0]=src[2]; palette[0][1]=src[1]; palette[0][2]=src[0];
            } else {
                unsigned v=bounce_u16(src), bits=format==25?5:4, mask=(1u<<bits)-1;
                for (unsigned k=0; k<3; ++k) palette[0][k]=((v>>((2-k)*bits))&mask)*255/mask;
            }
            for (unsigned j=0; j<step && y+j<h; ++j) for (unsigned i=0; i<step && x+i<w; ++i) {
                if (alpha[(y+j)*w+x+i]<128) continue;
                unsigned slot = (selectors>>(2*(4*j+i)))&3;
                for (unsigned k=0; k<3; ++k) sums[k]+=linear[palette[slot][k]];
                ++count;
            }
        }
    }
    free(alpha);
    if (!count) return rt_bounce_pack_rgb(grey);
    float mean[] = {sums[0]/count,sums[1]/count,sums[2]/count};
    return rt_bounce_pack_rgb(mean);
}

@interface BouncePipeline : NSObject {
@public
    id<MTLComputePipelineState> state;
    id<MTLFunction> alpha;
    id<MTLIntersectionFunctionTable> world, vehicles;
    id<MTLBuffer> world_atlas, vehicle_atlas, empty;
}
@end
@implementation BouncePipeline
@end

static BouncePipeline *bounce_pipeline;
static int bounce_gpu_failed;
extern int postfx_look_variant(const char *);
extern int postfx_look_listed(const char *);
static id<MTLBuffer> probe_grid;
static NSArray *last_payload;
static BounceReceiver receiver;
static simd_float3 last_player, last_direction, last_sun;
static float last_lamp_strength;
static unsigned last_control, last_lamps;
static uint64_t start_time, ready_frame;
static int generation;
static int mute_after_proof;

typedef struct { simd_int3 cell; uint64_t frame; } ScheduledProbe;
static ScheduledProbe schedule[PROBES];

static unsigned probe_index(simd_int3 cell) {
    unsigned x=(cell.x%9+9)%9, y=(cell.y%9+9)%9, z=(cell.z%4+4)%4;
    return (z*9+y)*9+x;
}

void rt_bounce_reset(void) {
    if (!ready_frame && !last_payload) return;
    ready_frame=0;
    last_payload=nil;
    memset(schedule,0,sizeof schedule);
}

static BouncePipeline *new_pipeline(id<MTLDevice> device) {
    NSError *error=nil;
    NSString *source=[NSString stringWithFormat:@"%s%s%s",
        rt_shadow_msl,RT_OPACITY_INTERSECTION_MSL,rt_bounce_update_msl];
    id<MTLLibrary> lib=pipeline_library_source(source,"diffuse probe update",&error);
    id<MTLFunction> fn=[lib newFunctionWithName:@"bounce_update"];
    BouncePipeline *p=[BouncePipeline new];
    p->alpha=[lib newFunctionWithName:@"world_cutout"];
    if (fn && p->alpha) {
        MTLComputePipelineDescriptor *desc=[MTLComputePipelineDescriptor new];
        desc.label=@"Diffuse probe update";
        desc.computeFunction=fn;
        desc.linkedFunctions=[MTLLinkedFunctions new];
        desc.linkedFunctions.functions=@[p->alpha];
        p->state=[device newComputePipelineStateWithDescriptor:desc options:0 reflection:nil error:&error];
        p->empty=[device newBufferWithLength:1 options:MTLResourceStorageModeShared];
    }
    if (p->state && p->empty) return p;
    fprintf(stderr,"ray bounce: pipeline unavailable: %s\n",error.localizedDescription.UTF8String ?: "missing kernel");
    return nil;
}

void rt_bounce_warm(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ if (rt_scene_supported(mtl)) bounce_pipeline=new_pipeline(mtl); });
}

static BOOL bounce_filters(BouncePipeline *p,id<MTLBuffer> world,id<MTLBuffer> vehicles) {
    world=world ?: p->empty;
    vehicles=vehicles ?: p->empty;
    if (!p->world || p->world_atlas!=world) {
        p->world=rt_scene_probe_filters(p->state,p->alpha,world);
        p->world_atlas=world;
    }
    if (!p->vehicles || p->vehicle_atlas!=vehicles) {
        p->vehicles=rt_scene_probe_filters(p->state,p->alpha,vehicles);
        p->vehicle_atlas=vehicles;
    }
    return p->world && p->vehicles;
}

static void use_children(id<MTLComputeCommandEncoder> encoder, NSArray *children) {
    id<MTLResource> __unsafe_unretained resources[256];
    for (NSUInteger i=0; i<children.count; i+=256) {
        NSUInteger count=MIN(256,children.count-i);
        [children getObjects:(id __unsafe_unretained *)resources range:NSMakeRange(i,count)];
        [encoder useResources:resources count:count usage:MTLResourceUsageRead];
    }
}

enum { UPDATE_STATE, UPDATE_GRID, UPDATE_WORLD, UPDATE_VEHICLES, UPDATE_WORLD_FILTER,
       UPDATE_VEHICLE_FILTER, UPDATE_WORLD_ATLAS, UPDATE_VEHICLE_ATLAS, UPDATE_WORLD_CHILDREN,
       UPDATE_VEHICLE_CHILDREN, UPDATE_PAYLOAD, UPDATE_COUNTERS };
typedef struct { BounceParams params; unsigned jobs; uint64_t frame; double tick_ns, prepare_ms; } BounceUpdate;

static void encode_update(id<MTLCommandBuffer> command,const void *bytes,size_t size,NSArray *r) {
    if (size!=sizeof(BounceUpdate)) abort();
    const BounceUpdate *update=bytes;
    MTLComputePassDescriptor *pass=[MTLComputePassDescriptor computePassDescriptor];
    id<MTLCounterSampleBuffer> counters=r.count>UPDATE_COUNTERS ? r[UPDATE_COUNTERS] : nil;
    if (counters) {
        pass.sampleBufferAttachments[0].sampleBuffer=counters;
        pass.sampleBufferAttachments[0].startOfEncoderSampleIndex=0;
        pass.sampleBufferAttachments[0].endOfEncoderSampleIndex=1;
    }
    id<MTLComputeCommandEncoder> e=[command computeCommandEncoderWithDescriptor:pass];
    e.label=@"Diffuse probe update";
    NSArray *payload=r[UPDATE_PAYLOAD];
    [e setComputePipelineState:r[UPDATE_STATE]];
    [e setBuffer:r[UPDATE_GRID] offset:0 atIndex:0];
    [e setBytes:&update->params length:sizeof update->params atIndex:1];
    for (unsigned i=0; i<3; ++i) [e setBuffer:payload[i] offset:0 atIndex:2+i];
    [e setAccelerationStructure:r[UPDATE_WORLD] atBufferIndex:10];
    [e setAccelerationStructure:r[UPDATE_VEHICLES] atBufferIndex:11];
    [e setIntersectionFunctionTable:r[UPDATE_WORLD_FILTER] atBufferIndex:12];
    [e setIntersectionFunctionTable:r[UPDATE_VEHICLE_FILTER] atBufferIndex:13];
    uint32_t layers=update->params.flags.w;
    [e setBytes:&layers length:sizeof layers atIndex:14];
    [e useResource:r[UPDATE_WORLD_ATLAS] usage:MTLResourceUsageRead];
    [e useResource:r[UPDATE_VEHICLE_ATLAS] usage:MTLResourceUsageRead];
    use_children(e,r[UPDATE_WORLD_CHILDREN]);
    use_children(e,r[UPDATE_VEHICLE_CHILDREN]);
    [e dispatchThreadgroups:MTLSizeMake(update->jobs,1,1) threadsPerThreadgroup:MTLSizeMake(16,1,1)];
    [e endEncoding];
    if (update->frame) {
        double tick_ns=update->tick_ns, prepare=update->prepare_ms;
        uint64_t frame=update->frame;
        unsigned jobs=update->jobs, lights=update->params.flags.x;
        [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
            NSData *samples=[counters resolveCounterRange:NSMakeRange(0,2)];
            double ms=-1;
            if (samples.length==2*sizeof(MTLCounterResultTimestamp) && tick_ns>0) {
                const MTLCounterResultTimestamp *t=samples.bytes;
                if (t[0].timestamp!=MTLCounterErrorValue && t[1].timestamp!=MTLCounterErrorValue &&
                    t[1].timestamp>=t[0].timestamp)
                    ms=(t[1].timestamp-t[0].timestamp)*tick_ns*1e-6;
            }
            diag_event("rt-bounce frame=%llu jobs=%u lights=%u update_gpu_ms=%.6f prepare_ms=%.6f status=%lu",
                       (unsigned long long)frame,jobs,lights,ms,prepare,(unsigned long)done.status);
        }];
    }
}

typedef struct {
    simd_float3 center;
    float score[LAMPS];
    unsigned count;
    RTBounceEmitter *lamps;
} BounceSelection;

static void offer_lamp(void *context,const RTBounceEmitter *lamp) {
    BounceSelection *s=context;
    simd_float3 p={lamp->position[0],lamp->position[1],lamp->position[2]};
    simd_float3 offset=simd_abs(p-s->center);
    simd_float3 excess=simd_max(offset-(simd_float3){16,16,3},0);
    float r=lamp->position[3];
    if (simd_length_squared(excess)>(r+24)*(r+24)) return;
    float score=simd_length_squared(excess)*4+simd_length_squared(offset);
    unsigned at=MIN(s->count,LAMPS-1);
    if (s->count==LAMPS && score>=s->score[at]) return;
    while (at && score<s->score[at-1]) {
        s->score[at]=s->score[at-1]; s->lamps[at]=s->lamps[at-1]; --at;
    }
    s->score[at]=score; s->lamps[at]=*lamp;
    if (s->count<LAMPS) ++s->count;
}

static BOOL bounce_inputs(BounceParams *params,simd_float3 *player,simd_float3 *forward) {
    float pos[3], dir[3]={0};
    RTBounceEmitter *sun=params->lights;
#if NFS_GAME == NFS_GAME_MW
    float speed, ambient[3];
    if (M32(0x008EF998u)!=1 || !daynight_bounce_live() || !diag_car_state(pos,&speed)) return NO;
    lighting_particle_scene(ambient,sun->rgb,sun->position);
#else
    if (M32(0x00A9FF64u)!=1 || !private_carbon_player_pose(pos,dir) || !carbon_bounce_sun(sun->position,sun->rgb)) return NO;
#endif
    *player=(simd_float3){pos[0],pos[1],pos[2]};
    if (!isfinite(pos[0]) || !isfinite(pos[1]) || !isfinite(pos[2]) ||
        simd_length_squared(*player)>1e10f) return NO;
    *forward=(simd_float3){dir[0],dir[1],dir[2]};
    simd_float3 n={sun->position[0],sun->position[1],sun->position[2]};
    float length=simd_length(n);
    if (!(length>.001f) || !isfinite(length)) return NO;
    n/=length;
    memcpy(sun->position,&n,12);
    return YES;
}

static unsigned bounce_select(BounceParams *params,simd_float3 player) {
    BounceSelection selection={.center=player,.lamps=params->lights+1};
#if NFS_GAME == NFS_GAME_MW
    // The transport applies Lambert's 1/pi at the hit. Supply irradiance
    // in scene units, before the direct lamp pass's diffuse factor.
    float strength=daynight_headlight_scale()*daynight_lamp_level()/NIGHT_LIGHT_ILLUMINANCE_DIVISOR;
    if (strength>.0001f) {
        unsigned count;
        const NightLamp *lamps=night_lamps_current(&count);
        float white[3];
        lighting_colour_white(LAMP_POOL_WARM_K,white);
        for (unsigned i=0; i<count; ++i) {
            const NightLamp *lamp=&lamps[i];
            float scale=lighting_colour_luminance(lamp->rgb)*strength;
            RTBounceEmitter e={
                .position={lamp->position[0],lamp->position[1],lamp->position[2],lamp->radius},
                .rgb={white[0]*scale,white[1]*scale,white[2]*scale,0},
                .shape={lamp->gain>0?lamp->gain:70,lamp->gain>0?lamp->soft:18,0,0}
            };
            offer_lamp(&selection,&e);
        }
    }
#else
    carbon_bounce_lamps(offer_lamp,&selection);
#endif
    return selection.count;
}

typedef struct { simd_int3 cell; float score; BOOL reuse; } BounceCandidate;
static unsigned bounce_schedule(BounceParams *p,simd_int3 center,simd_float3 forward,uint64_t frame) {
    BounceCandidate near[8], outer[JOBS];
    unsigned counts[2]={0,0};
    for (int z=0; z<4; ++z) for (int y=0; y<9; ++y) for (int x=0; x<9; ++x) {
        simd_int3 cell=(simd_int3){x+p->base.x,y+p->base.y,z+p->base.z};
        ScheduledProbe *old=&schedule[probe_index(cell)];
        BOOL reuse=old->frame && simd_all(old->cell==cell);
        simd_int3 delta=cell-center;
        BOOL close=abs(delta.x)<=1 && abs(delta.y)<=1 && (delta.z==0 || delta.z==1);
        simd_float3 d=__builtin_convertvector(delta,simd_float3);
        float priority=reuse ? fminf(200,frame-old->frame) :
            512+simd_dot(d,forward)-simd_length_squared(d)*(close?1:.125f);
        // Interleave near work with the oldest cells and newly exposed columns.
        unsigned group=!close, capacity=group?JOBS:8;
        BounceCandidate *best=group?outer:near;
        unsigned at=MIN(counts[group],capacity-1);
        if (counts[group]==capacity && priority<=best[at].score) continue;
        while (at && priority>best[at-1].score) { best[at]=best[at-1]; --at; }
        best[at]=(BounceCandidate){cell,priority,reuse};
        if (counts[group]<capacity) ++counts[group];
    }
    unsigned count=0;
    for (unsigned group=0;group<2;++group) {
        BounceCandidate *best=group?outer:near;
        for (unsigned i=0;i<counts[group] && count<JOBS;++i) {
            simd_int3 c=best[i].cell;
            p->jobs[count++]=(simd_int4){c.x,c.y,c.z,best[i].reuse};
            schedule[probe_index(c)]=(ScheduledProbe){c,frame};
        }
    }
    return count;
}

static id<MTLCounterSampleBuffer> bounce_counters(double *tick_ns) {
    static uint64_t clock_host, clock_gpu;
    static double scale;
    if (![mtl supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) return nil;
    MTLTimestamp cpu,gpu;
    uint64_t host=host_ticks();
    [mtl sampleTimestamps:&cpu gpuTimestamp:&gpu];
    host+=(host_ticks()-host)/2;
    if (clock_host && gpu>clock_gpu && host-clock_host>=1000000)
        scale=(double)(host-clock_host)/(gpu-clock_gpu);
    clock_host=host; clock_gpu=gpu;
    *tick_ns=scale;
    for (id<MTLCounterSet> set in mtl.counterSets) {
        if (![set.name isEqualToString:MTLCommonCounterSetTimestamp]) continue;
        MTLCounterSampleBufferDescriptor *d=[MTLCounterSampleBufferDescriptor new];
        d.counterSet=set; d.storageMode=MTLStorageModeShared; d.sampleCount=2;
        return [mtl newCounterSampleBufferWithDescriptor:d error:nil];
    }
    return nil;
}

static unsigned bounce_draws[4];
void rt_bounce_note_draw(unsigned kind) {
    ++bounce_draws[kind];
}

void rt_bounce_proof_captured(void) {
    diag_event("rt-bounce proof transport frame=%llu ready=%u muted=%u",
        (unsigned long long)frame_serial,ready_frame==frame_serial,(last_control&8)!=0);
    if (postfx_look_listed("rtbounceflip")) mute_after_proof=1;
}

void rt_bounce_present(id<MTLCommandBuffer> command) {
    uint64_t started=host_ticks();
    id<MTLAccelerationStructure> world=rt_world_tlas(), vehicles=rt_vehicles_tlas();
    NSArray *payload=rt_world_bounce_payload();
    BounceUpdate update={0};
    BounceParams *p=&update.params;
    simd_float3 player,forward;
    BOOL active=ready_frame && ready_frame==frame_serial;
    ready_frame=0;
    if (!world || !vehicles || !payload || q_active || __atomic_load_n(&bounce_gpu_failed,__ATOMIC_RELAXED) ||
        !bounce_inputs(p,&player,&forward)) {
        last_payload=nil;
        return;
    }
    rt_bounce_warm();
    BouncePipeline *pipeline=bounce_pipeline;
    if (!pipeline || !bounce_filters(pipeline,rt_world_opacity_atlas(),rt_vehicles_opacity_atlas())) return;
    if (!probe_grid) {
        probe_grid=[mtl newBufferWithLength:PROBES*PROBE_BYTES options:MTLResourceStorageModeShared];
        if (!probe_grid) return;
        memset(probe_grid.contents,0,probe_grid.length);
        probe_grid.label=@"Diffuse probe grid";
        start_time=started;
    }
    unsigned control=0;
    if (diag_on && postfx_look_variant("rtbounceopen")) control|=1;
    unsigned lamps=bounce_select(p,player);
    if (lamps && diag_on && (mute_after_proof || postfx_look_listed("rtbouncenolamp"))) {
        memset(p->lights[1].rgb,0,3*sizeof(float));
        control|=8;
    }
    simd_float3 direction,sun;
    memcpy(&direction,p->lights[0].position,12);
    memcpy(&sun,p->lights[0].rgb,12);
    float lamp_strength=lamps ? p->lights[1].rgb[0] : 0;
    simd_float3 travel=player-last_player;
    if (!active || last_payload!=payload || simd_length_squared(travel)>18*18 ||
        last_control!=control || (!!last_lamps != !!lamps) || simd_dot(direction,last_direction)<.95f ||
        simd_length_squared(sun-last_sun)>.12f || fabsf(lamp_strength-last_lamp_strength)>.5f) {
        memset(schedule,0,sizeof schedule);
        if (generation==INT32_MAX) {
            probe_grid=nil;
            generation=0;
            return;
        }
        ++generation;
    }
    if (simd_length_squared(forward)<.01f)
        forward=simd_length_squared(travel)>.0001f ? simd_normalize(travel) : (simd_float3){0};
    simd_int3 center={floorf(player.x*.25f),floorf(player.y*.25f),floorf(player.z/1.5f)};
    p->base=(simd_int4){center.x-4,center.y-4,center.z-1,generation};
    p->time.x=(started-start_time)*1e-9;
    p->flags=(simd_uint4){1+lamps,control,(uint32_t)frame_serial,
        3u|(!rt_world_has_cutouts()?4u:0u)|(!rt_vehicles_has_cutouts()?8u:0u)};
    update.jobs=bounce_schedule(p,center,forward,frame_serial);
    NSArray *resources=@[pipeline->state,probe_grid,world,vehicles,pipeline->world,pipeline->vehicles,
        pipeline->world_atlas,pipeline->vehicle_atlas,rt_world_blas(),rt_vehicles_blas(),payload];
    if (diag_on && frame_serial%30==0) {
        diag_event("rt-bounce receivers frame=%llu world=%u car=%u road=%u player=%.2f,%.2f,%.2f target_lamp=%.2f,%.2f,%.2f muted=%u",
            (unsigned long long)frame_serial,bounce_draws[RT_BOUNCE_WORLD],bounce_draws[RT_BOUNCE_CAR],
            bounce_draws[RT_BOUNCE_ROAD],player.x,player.y,player.z,
            p->lights[1].position[0],p->lights[1].position[1],p->lights[1].position[2],(control&8)!=0);
        memset(bounce_draws,0,sizeof bounce_draws);
        update.frame=frame_serial;
        id<MTLCounterSampleBuffer> counters=bounce_counters(&update.tick_ns);
        if (counters) resources=[resources arrayByAddingObject:counters];
        update.prepare_ms=(host_ticks()-started)*1e-6;
    }
    rt_native_encode(command,encode_update,&update,sizeof update,resources);
    [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status==MTLCommandBufferStatusError &&
            !__atomic_exchange_n(&bounce_gpu_failed,1,__ATOMIC_RELAXED))
            fprintf(stderr,"ray bounce: disabled after GPU error: %s\n",done.error.localizedDescription.UTF8String);
    }];
    last_player=player; last_payload=payload; last_control=control; last_lamps=lamps;
    last_direction=direction; last_sun=sun; last_lamp_strength=lamp_strength;
    receiver.base=p->base; receiver.time=p->time;
    ready_frame=frame_serial+1;
}

int rt_bounce_receiver_ready(void) {
    if (ready_frame!=frame_serial || !ready_frame ||
        (diag_on && postfx_look_variant("rtbounceoff")) ||
        __atomic_load_n(&bounce_gpu_failed,__ATOMIC_RELAXED) ||
        dev.viewport[4]!=0 || dev.viewport[5]!=0x3f800000u ||
        !dev.viewport[2] || !dev.viewport[3] || !rt_world_tlas()) return 0;
    RTSceneView view;
    return rt_scene_primary_view(&view);
}

void rt_bounce_bind(id<MTLRenderCommandEncoder> encoder,const float fixup[2]) {
    static uint64_t frame;
    static uint32_t viewport[4];
    static float previous_fixup[2];
    if (frame!=frame_serial || memcmp(viewport,dev.viewport,sizeof viewport) ||
        memcmp(previous_fixup,fixup,sizeof previous_fixup)) {
        RTSceneView view;
        simd_float4x4 vp;
        if (rt_scene_primary_view(&view)) {
            memcpy(&vp,view.vp,sizeof vp);
#if NFS_GAME == NFS_GAME_PRIVATE
            simd_double4x4 wide;
            for (unsigned i=0;i<4;++i)
                wide.columns[i]=__builtin_convertvector(vp.columns[i],simd_double4);
            wide=simd_inverse(wide);
            // The perspective eye maps to clip (0,0,z,0). Cancel its
            // translation in double precision before taking pixel derivatives.
            simd_double4 eye=wide.columns[2]/wide.columns[2].w;
            for (unsigned i=0;i<4;++i)
                receiver.inverse.columns[i]=__builtin_convertvector(
                    wide.columns[i]-eye*wide.columns[i].w,simd_float4);
            receiver.eye=__builtin_convertvector(eye,simd_float4);
#else
            receiver.inverse=simd_inverse(vp);
            // The near point of the center ray differs from the eye by its
            // small near distance, enough to pick the same receiver face.
            simd_float4 near=receiver.inverse.columns[3];
            receiver.eye=near/near.w;
#endif
            float sx=2.f/dev.viewport[2], sy=-2.f/dev.viewport[3];
            receiver.raster=(simd_float4){sx,sy,-1.f-sx*dev.viewport[0]-fixup[0],
                                              1.f-sy*dev.viewport[1]-fixup[1]};
            memcpy(viewport,dev.viewport,sizeof viewport);
            memcpy(previous_fixup,fixup,sizeof previous_fixup);
            frame=frame_serial;
        }
    }
    [encoder setFragmentBuffer:probe_grid offset:0 atIndex:29];
    [encoder setFragmentBytes:&receiver length:sizeof receiver atIndex:30];
#if NFS_GAME == NFS_GAME_PRIVATE
    [encoder setVertexBytes:&receiver.inverse length:sizeof receiver.inverse atIndex:27];
#endif
}

// The patch points below are decoded instructions or the corresponding named
// material terms. A changed signature leaves the normal draw available.
static BOOL insert_before(NSMutableString *s,NSString *marker,NSString *text) {
    NSRange match=[s rangeOfString:marker];
    if (match.location==NSNotFound) return NO;
    [s insertString:text atIndex:match.location];
    return YES;
}
static BOOL insert_after(NSMutableString *s,NSString *marker,NSString *text) {
    NSRange match=[s rangeOfString:marker];
    if (match.location==NSNotFound) return NO;
    [s insertString:text atIndex:NSMaxRange(match)];
    return YES;
}
static BOOL bounce_fields(NSMutableString *s,NSString *type,BOOL luma) {
    NSRange start=[s rangeOfString:[NSString stringWithFormat:@"struct %@ {",type]];
    if (start.location==NSNotFound) return NO;
    NSRange end=[s rangeOfString:@"};" options:0 range:NSMakeRange(NSMaxRange(start),s.length-NSMaxRange(start))];
    if (end.location==NSNotFound) return NO;
    NSString *fields=@"    float3 bounce_fill [[user(bounce_fill)]];\n"
                       "    float3 bounce_response [[user(bounce_response)]];\n";
    if (luma) fields=[fields stringByAppendingString:
        @"    float2 bounce_luma [[user(bounce_luma)]];\n"
         "    float3 bounce_normal [[user(bounce_normal)]];\n"];
    [s insertString:fields atIndex:end.location];
    return YES;
}

#if NFS_GAME == NFS_GAME_MW
static unsigned mw_bounce_vertex(uint64_t hash) {
    switch (hash) {
        case 0x090160e8e9a32d2cull: return 5; // WORLD t0, prelight with extinction
        case 0xed211730ccb25f1eull: return 9; // WORLD t1
        case 0x6d1a1765677d50deull: case 0xbb253668a28870f5ull: return 4;
        case 0x3883f8ffc7e49878ull: case 0x8bbb8dfef2edae21ull: return 8;
        default: return 0;
    }
}
static unsigned mw_car_vertex(uint64_t hash) {
    return hash==0x1bea38904139377aull ? 10 : hash==0xb1ce127c28045f2cull ? 14 : 0;
}
#endif

#if NFS_GAME == NFS_GAME_PRIVATE
static unsigned carbon_car_stage(uint64_t hash,unsigned stage) {
    if (stage==SM_VERTEX) {
        switch (hash) {
            case 0xb0fa697e82074657ull: case 0x4c70062f23adfc25ull: return 1; // saturated SH
            case 0x02ad8c64c66fc529ull: return 2; // SM3, linear SH
            case 0x5f097ccbab4310d2ull: case 0x32db3da103f82cacull: return 3; // SM2, linear SH
            default: return 0;
        }
    }
    switch (hash) {
        case 0x3c185b9815aee740ull: case 0x63c39e750b34dff3ull: case 0xc35feb322f2add1cull:
        case 0x107be5ec81ba9635ull: case 0xeab92bd8c08134bcull: return 1;
        default: return 0;
    }
}

static BOOL patch_carbon_car_vertex(NSMutableString *s,uint64_t hash) {
    unsigned shader=carbon_car_stage(hash,SM_VERTEX);
    if (!shader) return NO;
    NSString *slot=shader==3?@"    // mul oD0.xyz, r2, r0":@"    // mul o1.xyz, r1, r0";
    NSString *luma_slot=shader==3?@"    // mul oD1.w, r1.w, r1.x":@"    // mul o2.w, r1.w, r0.w";
    NSString *saturate_sh=shader==1 ?
        @"    bf=saturate(bounce_sh(c,bn))-saturate(bounce_sh(c,bn)-bf);\n" : @"";
    NSString *rgb_fill=shader==3 ? @"saturate(r2.xyz*r0.xyz)-saturate((r2.xyz-bf)*r0.xyz)" : @"bf*r0.xyz";
    NSString *luma_fill=shader==3 ? @"saturate(r1.x*r1.w)-saturate((r1.x-by)*r1.w)" : @"by*r0.w";
    NSString *luma_response=shader==3 ? @"r1.w" : @"r0.w";
    const char *evaluation=
        "static float3 bounce_sh(constant float4 *c,float3 n) {\n"
        " return c[0].rgb+c[1].rgb*n.x*n.x+c[2].rgb*n.y*n.y+c[3].rgb*n.z*n.z+c[4].rgb*n.x*n.y"
        "+c[5].rgb*n.x*n.z+c[6].rgb*n.y*n.z+c[7].rgb*n.x+c[8].rgb*n.y+c[9].rgb*n.z;\n"
        "}\n";
    return insert_before(s,@"static void sm_body(",@(evaluation)) &&
        insert_after(s,@"static void sm_body(",@"constant float4 *bounce_sh_fill, ") &&
        insert_after(s,@"    sm_body(",@"bounce_sh_fill, ") &&
        insert_after(s,@"constant SmVSAux &aux [[buffer(19)]]",
            @", constant float4 *bounce_sh_fill [[buffer(26)]], constant float4x4 &bounce_inverse [[buffer(27)]]") &&
        insert_after(s,@"float4 psize;",@" float3 bounce_fill,bounce_response; float2 bounce_luma;") &&
        insert_before(s,slot,[NSString stringWithFormat:
            @"    float3 bn=si.v[1].xyz,bf=bounce_sh(bounce_sh_fill,bn);\n"
             "%@    so.bounce_fill=%@; so.bounce_response=r0.xyz;\n",saturate_sh,rgb_fill]) &&
        // The paint/vinyl blend also consumes the SH luminance via colour 1 alpha.
        insert_before(s,luma_slot,[NSString stringWithFormat:
            @"    float by=dot(bf,float3(.2125f,.7154f,.0721f));\n"
             "    so.bounce_luma=float2(%@,%@);\n",luma_fill,luma_response]) &&
        bounce_fields(s,@"SmVSStageOut",YES) &&
        // c10..13 are the part's world-view-projection rows. The receiver
        // inverse cancels the camera transform for this rigid normal direction.
        insert_before(s,@"    return r;\n}",
            @"    r.bounce_fill=so.bounce_fill; r.bounce_response=so.bounce_response;\n"
             "    r.bounce_luma=so.bounce_luma;\n"
             "    float3 n=si.v[1].xyz;\n"
             "    float4 clip_n=float4(dot(c[10].xyz,n),dot(c[11].xyz,n),dot(c[12].xyz,n),dot(c[13].xyz,n));\n"
             "    r.bounce_normal=(bounce_inverse*clip_n).xyz;\n");
}
#endif

unsigned rt_bounce_stage_kind(uint64_t hash,unsigned stage,const char *source) {
#if NFS_GAME == NFS_GAME_MW
    if (stage==SM_VERTEX) return mw_bounce_vertex(hash) ? RT_BOUNCE_WORLD :
        mw_car_vertex(hash) ? RT_BOUNCE_CAR : 0;
    unsigned material=headlights_material(hash);
    if (material>=1 && material<=3) return RT_BOUNCE_WORLD;
    return material==4 || material==5 ? RT_BOUNCE_CAR : 0;
#else
    if (!source) return 0;
    if (carbon_car_stage(hash,stage)) return RT_BOUNCE_CAR;
    if (stage==SM_VERTEX)
        return strstr(source,"// mad r10.xyz, c241, r10.x, c242") ||
               (strstr(source,"c242") && strstr(source,"// lrp") && strstr(source,"c241.w")) ? RT_BOUNCE_WORLD : 0;
    if (strstr(source,"// mul r18.xyz, r20, c21") && strstr(source,"c25.x"))
        return RT_BOUNCE_ROAD;
    return strstr(source,"si.col[0] = pi.color0;") ? RT_BOUNCE_WORLD : 0;
#endif
}

static BOOL patch_bounce_vertex(NSMutableString *s,uint64_t hash,unsigned kind) {
    NSString *fill=@"float3(0)", *response=@"float3(1)", *extra=@"";
#if NFS_GAME == NFS_GAME_MW
    if (kind==RT_BOUNCE_CAR) {
        unsigned light=mw_car_vertex(hash);
        if (!light) return NO;
        extra=[NSString stringWithFormat:
            @"    float3 bn=si.v[1].xyz, bv=normalize(c[%u].xyz-si.v[0].xyz);\n"
             "    float3 bd=(c[%u].rgb+max(dot(bn,bv),0.f)*c[%u].rgb)*saturate(2.f*si.v[2].x);\n"
             "    float3 bfill=saturate(dot(bn,c[%u].xyz)+.1f)*float3(c[%u].y,c[%u].y,c[%u].y)\n"
             "                +saturate(dot(bn,c[%u].xyz)+.1f)*float3(c[%u].z,c[%u].z,c[%u].z);\n",
             light+3,light+4,light+5,light+1,light-3,light-2,light-1,light+2,light-3,light-2,light-1];
        fill=@"bfill*bd";
        response=@"bd";
    } else {
        unsigned ambient=mw_bounce_vertex(hash);
        if (!ambient) return NO;
        if (ambient==5 || ambient==9) {
            if (!insert_after(s,@"float4 psize;",@" float3 bounce_extinction;") ||
                !insert_before(s,@"    // mul oD0.xyz, r1, r0", @"    so.bounce_extinction=r1.xyz;\n")) return NO;
            response=@"so.bounce_extinction";
        }
        fill=[NSString stringWithFormat:@"saturate(c[%u].rgb*c[%u].w*si.v[2].rgb*(%@))",ambient,ambient,response];
    }
#else
    if (kind==RT_BOUNCE_CAR) return patch_carbon_car_vertex(s,hash);
    if (kind!=RT_BOUNCE_WORLD || ![s containsString:@"c[242]"]) return NO;
    // At the day/bake interpolation r11 contains all native night prelight.
    // The moon is added in a later instruction and remains on the direct path.
    NSRegularExpression *lrp=[NSRegularExpression regularExpressionWithPattern:
        @"(?m)^    // lrp [^\\n]+, c241\\.w, r11, r10[ \\t]*$" options:0 error:nil];
    NSTextCheckingResult *mix=[lrp firstMatchInString:s options:0 range:NSMakeRange(0,s.length)];
    if (!mix) return NO;
    [s insertString:@"    so.bounce_ambient=mix(c[242].rgb,r11.rgb,saturate(c[241].w));\n" atIndex:mix.range.location];
    if (!insert_after(s,@"float4 psize;",@" float3 bounce_ambient;")) return NO;
    fill=@"so.bounce_ambient";
#endif
    return bounce_fields(s,@"SmVSStageOut",NO) &&
        insert_before(s,@"    return r;\n}",[NSString stringWithFormat:
            @"%@    r.bounce_fill=%@; r.bounce_response=%@;\n",extra,fill,response]);
}

static BOOL bounce_fragment_signature(NSMutableString *s) {
    NSRange stage=[s rangeOfString:@"[[stage_in]]"];
    if (stage.location==NSNotFound) return NO;
    NSRange brace=[s rangeOfString:@"{" options:0 range:NSMakeRange(NSMaxRange(stage),s.length-NSMaxRange(stage))];
    if (brace.location==NSNotFound) return NO;
    NSRange close=[s rangeOfString:@")" options:NSBackwardsSearch range:NSMakeRange(NSMaxRange(stage),brace.location-NSMaxRange(stage))];
    if (close.location==NSNotFound) return NO;
    [s insertString:@", const device BounceProbe *bounce_grid [[buffer(29)]], constant BounceReceiver &bounce_k [[buffer(30)]]"
        atIndex:close.location];
    const char *math="#include <metal_stdlib>\nusing namespace metal;\n"
#if NFS_GAME == NFS_GAME_PRIVATE
        "#define BOUNCE_CARBON 1\n"
#endif
        RT_BOUNCE_GATHER_MSL;
    [s insertString:@(math) atIndex:0];
    return YES;
}

static BOOL patch_bounce_fragment(NSMutableString *s,unsigned kind) {
    if (!bounce_fragment_signature(s)) return NO;
    NSString *sample=@"    float4 c3=bounce_pixel(pi.pos,bounce_grid,bounce_k);\n";
#if NFS_GAME == NFS_GAME_MW
    if (kind==RT_BOUNCE_CAR && [s containsString:@"float3 dif = m.k[1].rgb * w0 + m.k[3].rgb * w1;"]) {
        if (!bounce_fields(s,@"In",NO) || !insert_before(s,@"    float4 v1 = saturate(pi.color1)",sample)) return NO;
        NSString *paint=@"tex.a * v0.w);\n";
        if (!insert_after(s,paint,@"    o.c0.rgb+=c3.w*tex.rgb*(c3.rgb*pi.bounce_response"
                                    "-pi.bounce_fill*(m.k[7].z>.5f?1.f:shade));\n")) return NO;
        return insert_after(s,@"shade + e2, tex.a * v0.w);\n",
            @"        o.c0.rgb+=c3.w*D*tex.rgb*(c3.rgb-m.k[3].rgb*w1*(m.k[7].z>.5f?1.f:shade));\n");
    }
#else
    if (kind==RT_BOUNCE_ROAD) {
        // Compute the receiver derivatives outside the tagged-road branch.
        if (!bounce_fields(s,@"SmPSStageIn",NO) ||
            !insert_before(s,@"    sm_body(si, so,",[sample stringByAppendingString:
                @"    si.col[0].rgb+=c3.w*max(c3.rgb*pi.bounce_response-pi.bounce_fill,0.f);\n"]) ||
            !insert_after(s,@"static void sm_body(",@"float4 c3, ") ||
            !insert_after(s,@"    sm_body(",@"c3, ")) return NO;
        NSRange anchor=[s rangeOfString:@"// mul r18.xyz, r20, c21"];
        if (anchor.location==NSNotFound) return NO;
        NSRange line=[s lineRangeForRange:anchor];
        line=[s lineRangeForRange:NSMakeRange(NSMaxRange(line),0)];
        [s insertString:@"        r18.rgb+=c3.w*max(c3.rgb-r18.rgb,0.f);\n" atIndex:NSMaxRange(line)];
        return YES;
    }
    if (kind==RT_BOUNCE_CAR) {
        if (!bounce_fields(s,@"SmPSStageIn",YES)) return NO;
        return insert_before(s,@"    sm_body(si, so,",
            @"    float4 c3=bounce_car_pixel(pi.pos,pi.bounce_normal,bounce_grid,bounce_k);\n"
             "    si.col[0].rgb+=c3.w*max(c3.rgb*pi.bounce_response-pi.bounce_fill,0.f);\n"
             "    si.col[1].w+=c3.w*max(dot(c3.rgb,float3(.2125f,.7154f,.0721f))*pi.bounce_luma.y-pi.bounce_luma.x,0.f);\n");
    }
#endif
    // Black probe misses carry no sky irradiance or baked lamp lighting.
    NSString *light = @"    si.col[0].rgb+=c3.w*max(c3.rgb*pi.bounce_response-pi.bounce_fill,0.f);\n";
#if NFS_GAME == NFS_GAME_MW
    if (kind!=RT_BOUNCE_WORLD)
        light = @"    si.col[0].rgb+=c3.w*(c3.rgb*pi.bounce_response-pi.bounce_fill);\n";
#endif
    if (!bounce_fields(s,@"SmPSStageIn",NO)) return NO;
    return insert_before(s,@"    sm_body(si, so,",[sample stringByAppendingString:light]);
}

char *rt_bounce_shader(const char *source,uint64_t hash,unsigned stage,unsigned kind) {
    if (!source || !kind) return NULL;
    NSMutableString *s=[NSMutableString stringWithUTF8String:source];
    BOOL ok=stage==SM_VERTEX ? patch_bounce_vertex(s,hash,kind) : patch_bounce_fragment(s,kind);
    return ok ? strdup(s.UTF8String) : NULL;
}
