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

void render_mw_lamp_pools_prewarm(void) {
    if (!headlights_night_enabled()) return;
    lamp_pool_prewarm();
    const char *option = getenv("NFS_PSO_PREWARM");
    if (!rt_shadow_supported() || (option && !atoi(option))) return;
    rt_shadow_beam_prewarm();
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
        // Street records locate the bulb and its reach. The point source uses
        // inverse square with a 3 m soft core. Imported lights supply their lobe.
        out->range[0] = night_lamp_gain(lamp);
        out->range[1] = night_lamp_soft(lamp);
        out->range[2] = out->position[3] * .25f;
        // Zero for imported lights, one for street flares without an owning
        // instance, and one plus the one-based instance ID for derived flares.
        out->range[3] = lamp->gain > 0 ? 0 : 1 + (own_fixture ? rt_world_lamp_instance(lamp->fixture) : 0);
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

// Project tangent rays of the light sphere. A sphere crossing the camera
// plane can still be bounded on one side of the view.
static int lamp_axis_tiles(float center,float depth,float radius,float scale,
                           unsigned pixels,unsigned tile,unsigned padding,unsigned *first,unsigned *end) {
    double min_q=-INFINITY,max_q=INFINITY;
    if (depth>radius) {
        double dz=((double)depth-radius)*((double)depth+radius);
        double midpoint=(double)center*depth;
        double extent=radius*sqrt((double)center*center+dz);
        min_q=(midpoint-extent)/dz;
        max_q=(midpoint+extent)/dz;
    } else {
        if (center>radius) min_q=((double)center-radius)/((double)depth+radius);
        if (center<-radius) max_q=((double)center+radius)/((double)depth+radius);
    }
    double a=min_q*scale,b=max_q*scale;
    double low=(.5+.5*fmin(a,b))*pixels-padding;
    double high=(.5+.5*fmax(a,b))*pixels+padding;
    if (high<=0 || low>=pixels) return 0;
    *first=(unsigned)fmax(low,0)/tile;
    *end=MIN(tile_count(pixels,tile),(unsigned)fmin(high,pixels)/tile+1);
    return 1;
}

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
                            const uint32_t rect[4],const LampPoolParams *k,const float *matrix,TemporalViewId view_id) {
    id<MTLRenderPipelineState> p=lamp_mask_pipeline(mode);
    id<MTLRenderPipelineState> composite=lamp_pool_pipeline_mode(target.pixelFormat,target.sampleCount,LAMP_POOL_RAY_MODE+mode);
    if (!p || !shadow_filter_pipeline || !composite) return 0;
    LampShadowGrid grid={.scale=MAX(LAMP_SHADOW_SCALE,tile_count(rect[2],768)),.phase=frame_serial&15};
    memcpy(grid.rect,rect,sizeof grid.rect);
    uint32_t tiles[LAMP_SHADOW_MAX_TILES]={0};
    MTLScissorRect bounds;
    unsigned count=lamp_tiles(k,&grid,tiles,&bounds);
    if (!count) return 1;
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
    e=lamp_pool_encoder(composite,target,z,receivers,rect,k,surface,mode==2 ? samples : nil,"ray lamp resolve");
    bounds.x+=rect[0];bounds.y+=rect[1];
    [e setScissorRect:bounds];
    [e setFragmentTexture:mask atIndex:6];
    [e setFragmentBytes:&grid length:sizeof grid atIndex:2];
    [e setFragmentBytes:tiles length:count*sizeof *tiles atIndex:3];
    lamp_pool_finish(e);
    return 1;
}

void render_mw_lamp_pools(uint32_t scene_texture, uint32_t platform, const X360PostView *view) {
    if (!daynight_lamps_active || !headlights_night_enabled() || M32(0x00925E90u) != 6) return;
    float unit = daynight_headlight_scale(), level = daynight_lamp_level();
    if (unit <= 1 || level <= 0 || !platform) return;
    if (diag_on && postfx_look_variant("lamplightoff")) return;
    const float *matrix = (const float *)(G + platform);
    for (int i = 0; i < 16; ++i) if (!isfinite(matrix[i])) return;
    float px = matrix[16], py = matrix[21], a = matrix[26], b = matrix[30];
    float zn = -b / a, zf = -b / (a - 1);
    if (!isfinite(px) || !isfinite(py) || fabsf(px) < .01f || fabsf(py) < .01f || !(zn > 0 && zf > zn && zf < 1e7f))
        return;
    int shift = diag_on && postfx_look_variant("lamplightshift");
    int proof = diag_on && (postfx_look_listed("lamplightoff") || postfx_look_listed("gbufdepth")) && diag_shot_due(diag_current_frame()+1);
    float white[3];
    lighting_colour_white(LAMP_POOL_WARM_K, white);
    float positions[LAMP_POOL_CAPACITY][3];
    LampPoolParams k = {0};
    int own_fixture = rt_shadow_requested() && !shift &&
        !(diag_on && (postfx_look_variant("rtlamporig") || postfx_look_listed("rtlampselfall")));
    unsigned count = select_lamps(matrix, white, shift, &k, proof ? positions : NULL, own_fixture);
    if (!count) return;

    Obj *source = view ? NULL : obj(scene_texture);
    RenderTex *world = view ? surface_rt(view->source_surface) : source ? gpu_tex(source) : NULL;
    RenderTex *depth = view ? surface_rt(view->depth_surface) : &ad_rt;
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
    if (render_gbuffer_on && !depth_control) {
        id<MTLTexture> geometry = view ? (world->ms ?: world->tex) : render_primary_world_attachment();
        surface = render_gbuffer_for_scene(geometry,samples);
    }
    unsigned mode = !surface ? 0 : surface.sampleCount > 1 ? 2 : 1;
    int reflections = car_lamp_reflections_active() && !depth_control;
    if (reflections && !surface) return;
    if (reflections) {
        memcpy(k.receiver_up, matrix + 8, 3 * sizeof(float));
        k.receiver_up[3] = 1;
    }
    int ray = rt_shadow_prepare();
    end_pass();
    msaa_resolve(world);
    msaa_resolve(depth);
    ensure_cmd();
    int legacy = diag_on && (postfx_look_variant("beam3") || postfx_look_variant("beam3raw"));
    id<MTLTexture> mask = receiver_mask(z, !view, legacy);
    if (!mask) return;

    float w = target.width, h = target.height;
    k.tune[0] = count;
    k.tune[1] = unit * level / NIGHT_LIGHT_DIFFUSE;
    k.tune[2] = NIGHT_LIGHT_KNEE;
    k.tune[3] = !legacy;
    memcpy(k.proj, (float[]){1/px, 1/py, zn, zf}, sizeof k.proj);
    memcpy(k.size, (float[]){1.f/rect[2], 1.f/rect[3], 0, 0}, sizeof k.size);
    memcpy(k.rect, (float[]){rect[0]/w, rect[1]/h, rect[2]/w, rect[3]/h}, sizeof k.rect);
    memcpy(k.bounds, (float[]){(rect[0]+.5f)/w, (rect[1]+.5f)/h,
                              (rect[0]+rect[2]-.5f)/w, (rect[1]+rect[3]-.5f)/h}, sizeof k.bounds);
    TemporalViewId view_id=!view ? TEMPORAL_SP : (view->source_view==0x009196C0u ? TEMPORAL_P1 : TEMPORAL_P0);
    if (!ray || !lamp_shadow_draw(target,z,mask,surface,samples,mode,rect,&k,matrix,view_id)) {
        id<MTLRenderPipelineState> pipeline=lamp_pool_pipeline_mode(target.pixelFormat,target.sampleCount,mode);
        if (!pipeline && surface) {
            if (reflections) return;
            surface=nil;mode=0;
            pipeline=lamp_pool_pipeline(target.pixelFormat,target.sampleCount);
        }
        if (!pipeline) return;
        lamp_pool_finish(lamp_pool_encoder(pipeline,target,z,mask,rect,&k,surface,mode==2 ? samples : nil,"lamplight"));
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
