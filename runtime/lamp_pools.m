#include "game_select.h"
#include "rt_bounce.h"
#include "render_internal.h"
#include "daynight.h"
#include "daynight_lamps.h"
#include "car_locallight.h"
#include "headlights.h"
#include "night_lamps.h"
#include "lamp_pools.h"
#include "rt_shadow.h"
#include "rt_sun.h"
#include "rt_world.h"
#include <math.h>

extern int postfx_look_variant(const char *);
extern int postfx_look_listed(const char *);
extern uint64_t diag_current_frame(void);
extern id<MTLTexture> render_ssao_coverage(id<MTLTexture> depth, int allow_cuts);

static id<MTLTexture> full_receiver;
static id<MTLRenderPipelineState> shadow_mask_pipeline[3];
static id<MTLRenderPipelineState> shadow_filter_pipeline;

static id<MTLRenderPipelineState> lamp_mask_pipeline(unsigned mode) {
    static unsigned attempted;
    if (!(attempted&(1u<<mode))) {
        attempted|=1u<<mode;
        id<MTLLibrary> library = lamp_pool_shader_library(LAMP_POOL_RAY_MODE+mode);
        if (!library) return nil;
        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = [library newFunctionWithName:@"vs_full"];
        p.fragmentFunction = [library newFunctionWithName:@"fs_lamp_mask"];
        p.colorAttachments[0].pixelFormat = LAMP_SHADOW_FORMAT;
        if (rt_shadow_link(p)) shadow_mask_pipeline[mode] = pipeline_build(p,"ray lamp mask",NULL);
        if (!shadow_filter_pipeline) {
            p.fragmentLinkedFunctions = nil;
            p.fragmentFunction = [library newFunctionWithName:@"fs_lamp_filter"];
            shadow_filter_pipeline = pipeline_build(p,"ray lamp filter",NULL);
        }
    }
    return shadow_mask_pipeline[mode];
}

#include "traffic_shadow.h"

void render_mw_lamp_pools_prewarm(void) {
    if (!headlights_night_enabled()) return;
    lamp_pool_prewarm();
    const char *option = getenv("NFS_PSO_PREWARM");
    if (!rt_shadow_supported() || (option && !atoi(option))) return;
    rt_shadow_beam_prewarm();
    traffic_pipeline();
    for (unsigned mode=0; mode<=(render_gbuffer_on ? 2 : 0); ++mode) {
        lamp_mask_pipeline(mode);
        for (NSNumber *format in @[@(MTLPixelFormatBGRA8Unorm),@(MTLPixelFormatRGBA8Unorm),@(MTLPixelFormatRGBA16Float)])
            lamp_pool_pipeline_mode(format.unsignedIntegerValue,1,LAMP_POOL_RAY_MODE+mode);
    }
}

static unsigned select_lamps(const float view[16], const float white[3], int shift, LampPoolParams *params,
                             float positions[LAMP_POOL_CAPACITY][3], int own_fixture) {
    unsigned count, selected = 0;
    const NightLamp *lamps = night_lamps_current(&count);
    float distances[LAMP_POOL_CAPACITY];
    for (unsigned i = 0; i < count; ++i) {
        const NightLamp *lamp = &lamps[i];
        float p[3];
        for (int k = 0; k < 3; ++k)
            p[k] = lamp->position[0] * view[k] + lamp->position[1] * view[4+k] +
                   lamp->position[2] * view[8+k] + view[12+k];
        float d2 = p[0]*p[0] + p[1]*p[1] + p[2]*p[2];
        if (p[2] + lamp->radius <= 0 || d2 >= 40000.f) continue;
        unsigned at = selected;
        if (at == LAMP_POOL_CAPACITY) {
            if (d2 >= distances[at-1]) continue;
            --at;
        }
        while (at && d2 < distances[at-1]) {
            distances[at] = distances[at-1];
            params->lamps[at] = params->lamps[at-1];
            if (positions) memcpy(positions[at], positions[at-1], sizeof positions[at]);
            --at;
        }
        if (selected < LAMP_POOL_CAPACITY) ++selected;
        distances[at] = d2;
        LampPoolLight *out = &params->lamps[at];
        for (int k = 0; k < 3; ++k) {
            out->position[k] = p[k] + (shift ? 40.f * view[k] : 0);
            out->rgb[k] = white[k];
        }
        out->position[3] = lamp->radius * lamp->radius;
        out->rgb[3] = lighting_colour_luminance(lamp->rgb) *
                      fminf(1, (40000.f - d2) / 10000.f);
        out->range[0] = night_lamp_gain(lamp);
        out->range[1] = night_lamp_soft(lamp);
        out->range[2] = out->position[3] * .25f;
        // One for unowned flares, one plus the instance ID for derived flares.
        out->range[3] = 1 + (own_fixture ? rt_world_lamp_instance(lamp->fixture) : 0);
        if (positions) memcpy(positions[at], lamp->position, sizeof positions[at]);
    }
    return selected;
}

static id<MTLTexture> receiver_mask(id<MTLTexture> depth, int full_view, int legacy) {
    // The AO coverage pass conservatively erases whole translucent
    // triangles, including transparent car-shadow strips and flare quads.
    // Local light reaches the opaque surface reconstructed from depth.
    if (legacy) {
        id<MTLTexture> mask = render_ssao_coverage(depth, full_view);
        if (mask) return mask;
    }
    if (!full_receiver) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                  width:1 height:1 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        full_receiver = [mtl newTextureWithDescriptor:d];
        const uint8_t white = 255;
        [full_receiver replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:&white bytesPerRow:1];
    }
    return full_receiver;
}

static unsigned tile_count(unsigned size,unsigned step) { return (size+step-1)/step; }

static unsigned lamp_tiles(const LampPoolParams *k,LampShadowGrid *grid,uint32_t *tiles,MTLScissorRect *bounds) {
    unsigned w=grid->rect[2],h=grid->rect[3],step=64;
    while (tile_count(w,step)*tile_count(h,step)>LAMP_SHADOW_MAX_TILES) step*=2;
    unsigned nx=tile_count(w,step),ny=tile_count(h,step);
    grid->tiles_w=nx;
    grid->tile_shift=__builtin_ctz(step);
    unsigned padding=3*grid->scale; // Two coarse filter taps and the full-resolution resolve.
    unsigned left=nx,top=ny,right=0,bottom=0;
    for (unsigned i=0; i<(unsigned)k->tune[0]; ++i) {
        const float *p=k->lamps[i].position;
        float radius=sqrtf(p[3]);
        if (p[2]+radius<=0 || k->lamps[i].rgb[3]<=0) continue;
        unsigned x0,x1,y0,y1;
        if (!lamp_axis_tiles(p[0],p[2],radius,1/k->proj[0],w,step,padding,&x0,&x1) ||
            !lamp_axis_tiles(p[1],p[2],radius,-1/k->proj[1],h,step,padding,&y0,&y1)) continue;
        left=MIN(left,x0);top=MIN(top,y0);right=MAX(right,x1);bottom=MAX(bottom,y1);
        for (unsigned y=y0;y<y1;++y)
            for (unsigned x=x0;x<x1;++x) tiles[y*nx+x]|=1u<<i;
    }
    if (right<=left || bottom<=top) return 0;
    *bounds=(MTLScissorRect){left*step,top*step,MIN(w,right*step)-left*step,MIN(h,bottom*step)-top*step};
    return nx*ny;
}

typedef struct {
    id<MTLTexture> texture[2];
    id<MTLTexture> noisy;
    uint64_t frame, generation;
    uint32_t rect[4], layers;
    unsigned index;
} LampShadowHistory;
static LampShadowHistory lamp_history[TEMPORAL_MIRROR];

static LampShadowHistory *lamp_mask_history(TemporalViewId view_id,const LampShadowGrid *grid) {
    LampShadowHistory *history=&lamp_history[view_id];
    NSUInteger w=tile_count(grid->rect[2],grid->scale),h=tile_count(grid->rect[3],grid->scale);
    if (history->texture[0].width!=w || history->texture[0].height!=h || !history->texture[1] || !history->noisy) {
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:LAMP_SHADOW_FORMAT
                                                                                  width:w height:h mipmapped:NO];
        d.storageMode=MTLStorageModePrivate;
        d.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;
        history->texture[0]=[mtl newTextureWithDescriptor:d];
        history->texture[1]=[mtl newTextureWithDescriptor:d];
        history->noisy=[mtl newTextureWithDescriptor:d];
        history->frame=0;
    }
    return history->texture[0] && history->texture[1] && history->noisy ? history : NULL;
}

static id<MTLRenderCommandEncoder> lamp_mask_pass(id<MTLTexture> target,id<MTLRenderPipelineState> pipeline,
                                                 MTLScissorRect bounds,const char *name,
                                                 const LampPoolParams *k,const LampShadowGrid *grid) {
    MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture=target;
    rp.colorAttachments[0].loadAction=MTLLoadActionClear;
    rp.colorAttachments[0].storeAction=MTLStoreActionStore;
    if (gpt_on) gpt_render(rp,name);
    id<MTLRenderCommandEncoder> e=[cmd renderCommandEncoderWithDescriptor:rp];
    if (gpt_on) gpt_name(e);
    [e setRenderPipelineState:pipeline];
    [e setScissorRect:bounds];
    [e setFragmentBytes:k length:sizeof *k atIndex:0];
    [e setFragmentBytes:grid length:sizeof *grid atIndex:2];
    return e;
}

static int lamp_shadow_draw(id<MTLTexture> target,id<MTLTexture> z,id<MTLTexture> receivers,
                            id<MTLTexture> surface,id<MTLTexture> samples,unsigned mode,
                            const uint32_t rect[4],const LampPoolParams *k,const float *matrix,TemporalViewId view_id,id<MTLTexture> walls) {
    id<MTLRenderPipelineState> p=lamp_mask_pipeline(mode);
    id<MTLRenderPipelineState> composite=lamp_pool_pipeline_mode(target.pixelFormat,target.sampleCount,LAMP_POOL_RAY_MODE+mode);
    if (!p || !shadow_filter_pipeline || !composite) return 0;
    LampShadowGrid grid={.scale=MAX(LAMP_SHADOW_SCALE,tile_count(rect[2],768)),.phase=frame_serial&15};
    memcpy(grid.rect,rect,sizeof grid.rect);
    uint32_t tiles[LAMP_SHADOW_MAX_TILES]={0};
    MTLScissorRect bounds;
    unsigned count=lamp_tiles(k,&grid,tiles,&bounds);
    if (!count) return !k->traffic[3] && !k->tunnel[3];
    if (gpt_on && frame_serial%120==0) {
        unsigned step=1u<<grid.tile_shift;
        unsigned nonempty=0,entries=0;
        for (unsigned i=0;i<count;++i) {
            nonempty+=tiles[i]!=0;
            entries+=__builtin_popcount(tiles[i]);
        }
        diag_event("rt_shadows_lamps: frame=%llu lights=%u tile_size=%u tiles=%u/%u entries=%u samples_max=%u",
                   (unsigned long long)frame_serial,(unsigned)k->tune[0],step,nonempty,count,entries,
                   nonempty*tile_count(step,grid.scale)*tile_count(step,grid.scale));
    }
    LampShadowHistory *history=lamp_mask_history(view_id,&grid);
    if (!history) return 0;
    const TemporalViewState *state=surface ? temporal_view_state(view_id) : NULL;
    uint32_t layers=rt_shadow_layers();
    if (state && state->history_valid && history->frame+1==frame_serial &&
        state->generation==history->generation && layers==history->layers &&
        !memcmp(history->rect,rect,sizeof history->rect)) {
        const float *previous=state->previous.matrices.view;
        for (unsigned row=0;row<3;++row)
            for (unsigned column=0;column<4;++column)
                grid.prev_view[row][column]=previous[4*column+row];
        grid.history_valid=1;
    }
    float view_to_world[3][4];
    for (unsigned i=0;i<3;++i) {
        const float *basis=matrix+i*4;
        memcpy(view_to_world[i],basis,3*sizeof(float));
        view_to_world[i][3]=-(basis[0]*matrix[12]+basis[1]*matrix[13]+basis[2]*matrix[14]);
    }
    unsigned next=history->index^1;
    id<MTLTexture> mask=history->texture[next];
    NSUInteger coarse_x=bounds.x/grid.scale,coarse_y=bounds.y/grid.scale;
    MTLScissorRect coarse={coarse_x,coarse_y,
        tile_count((unsigned)(bounds.x+bounds.width),grid.scale)-coarse_x,
        tile_count((unsigned)(bounds.y+bounds.height),grid.scale)-coarse_y};
    id<MTLRenderCommandEncoder> e=lamp_mask_pass(history->noisy,p,coarse,"ray lamp mask",k,&grid);
    if (!e) return 0;
    [e setFragmentTexture:z atIndex:1];
    if (surface) [e setFragmentTexture:surface atIndex:4];
    if (mode==2) [e setFragmentTexture:samples atIndex:5];
    if (mode) [e setFragmentTexture:history->texture[history->index] atIndex:6];
    [e setFragmentBytes:view_to_world length:sizeof view_to_world atIndex:1];
    [e setFragmentBytes:tiles length:count*sizeof *tiles atIndex:3];
    int bound=rt_shadow_bind(e,p);
    if (bound) lamp_pool_finish(e);
    else {
        [e endEncoding];
        return 0;
    }
    e=lamp_mask_pass(mask,shadow_filter_pipeline,coarse,"ray lamp filter",k,&grid);
    if (!e) return 0;
    [e setFragmentTexture:history->noisy atIndex:6];
    lamp_pool_finish(e);

    history->index=next;history->frame=frame_serial;history->layers=layers;
    history->generation=state ? state->generation : 0;
    memcpy(history->rect,rect,sizeof history->rect);
    e=lamp_pool_encoder(composite,target,z,receivers,rect,k,surface,mode==2 ? samples : nil,
        diag_on && postfx_look_variant("tunnelold") ? "tunnelold" :
        diag_on && postfx_look_variant("tunnelnew") ? "tunnelnew" :
        diag_on && postfx_look_variant("tunnelrepeat") ? "tunnelrepeat" :
        "ray lamp resolve");
    bounds.x+=rect[0];bounds.y+=rect[1];
    if (!k->traffic[3] && !k->tunnel[3]) [e setScissorRect:bounds];
    [e setFragmentTexture:walls ?: receivers atIndex:8];
    [e setFragmentTexture:mask atIndex:6];
    [e setFragmentTexture:k->size[2] ? rt_sun_vehicle_mask() : receivers atIndex:7];
    [e setFragmentBytes:&grid length:sizeof grid atIndex:2];
    [e setFragmentBytes:tiles length:count*sizeof *tiles atIndex:3];
    lamp_pool_finish(e);
    return 1;
}

extern const float (*traffic_headlights_current(unsigned *count))[8];

extern void traffic_beam_trace(unsigned, const float *, const char *, const float *);
static void select_traffic(const float *view, LampPoolParams *k, int main_view) {
    unsigned count, n = 0;
    const float (*cars)[8] = traffic_headlights_current(&count);
    int trace = diag_on && main_view;
    if (trace) traffic_beam_trace(0,NULL,NULL,view);
    for (unsigned i = 0; i < count && (trace || n < LAMP_POOL_CAPACITY); ++i) {
        const float *b = cars[i];
        float extra[8], *v = n < LAMP_POOL_CAPACITY ? k->beams[n] : extra;
        for (int j = 0; j < 3; ++j) {
            v[j] = b[0]*view[j] + b[1]*view[4+j] + b[2]*view[8+j] + view[12+j];
            v[4+j] = b[4]*view[j] + b[5]*view[4+j] + b[6]*view[8+j];
        }
        v[3] = b[3];
        // Taper the two camera-depth boundaries independently for main and mirror.
        int outside = v[2] < -24 || v[2] > 200;
        if (!outside && (v[2]<-20 || v[2]>176)) {
            float edge = v[2]<0 ? (v[2]+24)*.25f : (200-v[2])/24;
            v[3] *= edge*edge*(3-2*edge);
        }
        if (trace) traffic_beam_trace(i,v,outside ? "view" : n == LAMP_POOL_CAPACITY ? "cap" : NULL,view);
        if (outside || n == LAMP_POOL_CAPACITY) continue;
        ++n;
    }
    memcpy(k->traffic, view+8, 3*sizeof(float));
    k->traffic[3] = n;
}

// Transform a horizontal world plane to the same camera space as the receiver.
static void tunnel_plane(float out[4], const float *m, float x, float y, float nx, float ny) {
    out[3] = -x*nx-y*ny;
    for (int i=0;i<3;++i) {
        out[i]=nx*m[i]+ny*m[4+i];
        out[3]-=out[i]*m[12+i];
    }
}

extern int daynight_bounce_live(void);
void render_mw_lamp_pools(uint32_t scene_texture, uint32_t platform, const X360PostView *view, uint32_t mirror_depth) {
    if (!daynight_lamps_active || !headlights_night_enabled() || M32(0x00925E90u) != 6) return;
    float scale = night_light_scale(daynight_headlight_scale(), daynight_lamp_level()).pool;
    // AmIinATunnel and the game's smoothed exit fade belong to the primary view.
    static int tunnel_light = -1;
    if (tunnel_light < 0) {
        const char *e = getenv("NFS_TUNNEL_LIGHT");
        tunnel_light = !(e && (!strcmp(e,"0") || !strcasecmp(e,"off")));
    }
    int enabled = tunnel_light && !view && !mirror_depth && daynight_bounce_live() &&
                   !(diag_on && postfx_look_variant("tunnelold"));
    float tunnel = enabled ?
                   fminf(1.f, fmaxf(0.f, MF32(0x00982BA8u))) : 0;
    if (!platform || scale <= 0) return;
    int mirror = mirror_depth != 0;
    if (mirror) {
        static int enabled = -1;
        if (enabled < 0) {
            const char *s = getenv("NFS_MIRROR_LAMPS");
            enabled = !s || (strcmp(s, "0") && strcasecmp(s, "off"));
        }
        if (!enabled) return;
    }
    if (diag_on && postfx_look_variant("lamplightoff")) return;
    const float *matrix = (const float *)(G + platform);
    for (int i = 0; i < 16; ++i) if (!isfinite(matrix[i])) return;
    float px = matrix[16], py = matrix[21], a = matrix[26], b = matrix[30];
    float zn = -b / a, zf = -b / (a - 1);
    if (!isfinite(px) || !isfinite(py) || fabsf(px) < .01f || fabsf(py) < .01f || !(zn > 0 && zf > zn && zf < 1e7f))
        return;
    int shift = diag_on && postfx_look_variant("lamplightshift");
    int proof = !mirror && diag_on && (postfx_look_listed("lamplightoff") || postfx_look_listed("gbufdepth")) && diag_shot_due(diag_current_frame()+1);
    float white[3];
    lighting_colour_white(LAMP_POOL_WARM_K, white);
    float positions[LAMP_POOL_CAPACITY][3];
    LampPoolParams k = {0};
    memcpy(k.tunnel, white, sizeof white);
    if (enabled) {
        // TRN_CP_IT_Terrain_A_13 overpass (beyond type-3 zone 9), A_14 east
        // soffit and the tunnel centreline. Distances in metres, positive inside.
        tunnel_plane(k.west,matrix,3370,616,.9203f,.3911f);
        tunnel_plane(k.east,matrix,3800.57f,743.07f,-.96593f,-.25882f);
        tunnel_plane(k.crossroad,matrix,3545,677,-.25882f,.96593f);
        float z=-(matrix[8]*matrix[12]+matrix[9]*matrix[13]+matrix[10]*matrix[14]);
        if (k.west[3]>-110 && k.east[3]>-110 && fabsf(k.crossroad[3])<80 && z<40) {
            k.coast[0]=1;
            k.coast[1]=z;
            tunnel=1;
        } else if (tunnel>0) {
            // Group contiguous type-3 volumes by their STREAML2RA_PERM
            // auxiliary fixture RGB. Bounds include room for the exit fade.
            // Keep the warm Highlander (27) reference and unlit zones alone.
            float x=-(matrix[0]*matrix[12]+matrix[1]*matrix[13]+matrix[2]*matrix[14]);
            float y=-(matrix[4]*matrix[12]+matrix[5]*matrix[13]+matrix[6]*matrix[14]);
            if (x>-160 && x<510 && y>1780 && y<2250) // Highway 4, 22/23
                memcpy(k.fixture,(float[]){.87f,.98f,1,1},sizeof k.fixture);
            else if (x>720 && x<1060 && y>3410 && y<3740) // Campus, 26
                memcpy(k.fixture,(float[]){.78f,.91f,1,1},sizeof k.fixture);
            else if (x>1340 && x<2010 && y>-600 && y<-100) // 43/44/52/57
                memcpy(k.fixture,(float[]){1,1,1,1},sizeof k.fixture);
        }
    }
    // Outside either portal and looking away, no view ray can reach the
    // coast envelope. Preserve the game fade for other tunnel groups.
    if (k.coast[0]) {
        const float *edge=k.west[3]<k.east[3] ? k.west : k.east;
        if (edge[3]<=-38 && edge[2]+fabsf(edge[0]/px)+fabsf(edge[1]/py)<=0) tunnel=0;
    }
    int own_fixture = !mirror && rt_shadow_requested() && !shift &&
        !(diag_on && (postfx_look_variant("rtlamporig") || postfx_look_listed("rtlampselfall")));
    unsigned count = scale > 0 ? select_lamps(matrix, white, shift, &k, proof ? positions : NULL, own_fixture) : 0;
    if (!view && scale > 0) select_traffic(matrix, &k, !mirror);
    if (tunnel) {
        unsigned j=0;
        while (j<count && k.lamps[j].range[0]!=7.f) ++j;
        if (j==count) tunnel=0;
    }
    k.tunnel[3] = tunnel;
    if (diag_on && !view && !mirror) {
        const char *arm=postfx_look_variant("tunnelold") ? "tunnelold" :
                        postfx_look_variant("tunnelnew") ? "tunnelnew" :
                        postfx_look_variant("tunnelrepeat") ? "tunnelrepeat" : NULL;
        if (arm) diag_event("tunnel arm=%s fade=%.3f west=%.2f east=%.2f side=%.2f z=%.2f",
                            arm,tunnel,k.west[3],k.east[3],k.crossroad[3],k.coast[1]);
    }
    if (!count && !k.traffic[3]) return;

    Obj *source = view ? NULL : obj(scene_texture);
    RenderTex *world = view ? surface_rt(view->source_surface) : source ? gpu_tex(source) : NULL;
    RenderTex *depth = mirror ? surface_rt(mirror_depth) : view ? surface_rt(view->depth_surface) : &ad_rt;
    if (!world || !depth || !world->tex || !depth->tex) return;
    id<MTLTexture> target = world->tex, z = depth->tex;
    if (target == z || target.width != z.width || target.height != z.height) return;
    uint32_t rect[4] = {0, 0, (uint32_t)target.width, (uint32_t)target.height};
    if (view) {
        if (memcmp(view->source, view->depth, sizeof rect)) return;
        memcpy(rect, view->source, sizeof rect);
        if (!rect[2] || !rect[3] || (uint64_t)rect[0] + rect[2] > target.width ||
            (uint64_t)rect[1] + rect[3] > target.height) return;
    }
    id<MTLTexture> samples = depth->ms ?: z;
    int depth_control = diag_on && postfx_look_variant("gbufdepth");
    // In single player the lamp pass writes a pre-post copy of the current
    // backbuffer, while the sidecar belongs to the original forward pass.
    id<MTLTexture> surface = nil;
    if (!mirror && render_gbuffer_on && !depth_control) {
        id<MTLTexture> geometry = view ? (world->ms ?: world->tex) : render_primary_world_attachment();
        surface = render_gbuffer_for_scene(geometry,samples);
    }
    unsigned mode = !surface ? 0 : surface.sampleCount > 1 ? 2 : 1;
    int reflections = car_lamp_reflections_active() && !depth_control;
    if (!mirror && reflections && !surface) return;
    if (reflections || tunnel) {
        memcpy(k.receiver_up, matrix + 8, 3 * sizeof(float));
        k.receiver_up[3] = reflections;
    }
    if (tunnel) tunnel_bounce(&k,count);
    // The mirror has no material buffer. Reconstruct normals from depth
    // for all receivers and leave the main shadow history untouched.
    int old = mirror && diag_on && postfx_look_variant("mirrorold");
    if (mirror && diag_on && (old || postfx_look_variant("mirrornew")))
        diag_event("mirror_pools: serial=%llu size=%lux%lu fmt=%lu lamps=%u beams=%u scale=%.4f enabled=%d",
                   (unsigned long long)frame_serial, (unsigned long)target.width,
                   (unsigned long)target.height, (unsigned long)target.pixelFormat, count,
                   (unsigned)k.traffic[3], scale, !old);
    if (old) return;
    int ray = !mirror && rt_shadow_prepare();
    end_pass();
    msaa_resolve(world);
    msaa_resolve(depth);
    ensure_cmd();
    int legacy = diag_on && (postfx_look_variant("beam3") || postfx_look_variant("beam3raw"));
    id<MTLTexture> mask = receiver_mask(z, !view, legacy);
    if (!mask) return;

    float w = target.width, h = target.height;
    memcpy(k.tune, (float[]){count, scale, NIGHT_LIGHT_KNEE, !legacy}, sizeof k.tune);
    memcpy(k.proj, (float[]){1/px, 1/py, zn, zf}, sizeof k.proj);
    memcpy(k.size, (float[]){1.f/rect[2], 1.f/rect[3], 0, 0}, sizeof k.size);
    if (!view && !mirror && k.traffic[3] && rt_sun_vehicle_mask()) k.size[2] = 1; // the mask is the main view's
    memcpy(k.rect, (float[]){rect[0]/w, rect[1]/h, rect[2]/w, rect[3]/h}, sizeof k.rect);
    memcpy(k.bounds, (float[]){(rect[0]+.5f)/w, (rect[1]+.5f)/h,
                              (rect[0]+rect[2]-.5f)/w, (rect[1]+rect[3]-.5f)/h}, sizeof k.bounds);
    id<MTLTexture> walls=traffic_maps(&k,matrix,mirror);
    TemporalViewId view_id=!view ? TEMPORAL_SP : (view->source_view==0x009196C0u ? TEMPORAL_P1 : TEMPORAL_P0);
    if (!count || !ray || !lamp_shadow_draw(target,z,mask,surface,samples,mode,rect,&k,matrix,view_id,walls)) {
        id<MTLRenderPipelineState> pipeline=lamp_pool_pipeline_mode(target.pixelFormat,target.sampleCount,mode);
        if (!pipeline && surface) {
            if (reflections) return;
            surface=nil;mode=0;
            pipeline=lamp_pool_pipeline(target.pixelFormat,target.sampleCount);
        }
        if (!pipeline) return;
        id<MTLRenderCommandEncoder> e=lamp_pool_encoder(pipeline,target,z,mask,rect,&k,surface,mode==2 ? samples : nil,mirror ? "mirror lamps" : "lamplight");
        [e setFragmentTexture:walls ?: mask atIndex:8];
        [e setFragmentTexture:k.size[2] ? rt_sun_vehicle_mask() : mask atIndex:7];
        lamp_pool_finish(e);
    }
    if (surface && diag_on && diag_shot_due(diag_current_frame()+1) == 2) {
        if (!view && rt_bounce_enabled() && postfx_look_listed("rtbounceproof")) {
            if (!postfx_look_variant("rtbounceoff"))
                render_gbuffer_capture_scene(surface,z,samples,rect,k.proj,target);
        } else render_gbuffer_capture(surface,z,samples,rect,k.proj);
    }
    if (proof) {
        uint64_t frame = diag_current_frame()+1;
        for (unsigned i = 0; i < count; ++i)
            diag_event("mw_lamp_pool: frame=%llu shift=%d xyz=%.5f,%.5f,%.5f view=%.5f,%.5f,%.5f",
                       (unsigned long long)frame, shift, positions[i][0], positions[i][1], positions[i][2],
                       k.lamps[i].position[0], k.lamps[i].position[1], k.lamps[i].position[2]);
    }
}
