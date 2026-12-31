// render_thread.m - NFS_RENDER_THREAD=1: Metal encoding on a host render thread. The game thread still does all D3D->Metal translation, uploads and object creation; every
// command buffer it asks for (rt_command_buffer) is a recorder whose encoders append compact ops (words: kind | size,
// then arguments; set*Bytes copied inline; objects retained once per buffer) instead of calling the driver. commit
// hands the recording to one render thread that replays it into a real command buffer in commit order, adds the
// recorded completed handlers and commits. Present normally waits for the previous frame's completion. A frame
// with a foliage depth batch in MW lets the CPU begin recording one more frame before waiting.
// Default on (solo A/B: game thread -1.15 ms busy p50). NFS_RENDER_THREAD=0: rt_command_buffer is [queue commandBuffer] and rt_after_commit runs its block at once.
#import <Metal/Metal.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include "d3d9_internal.h"
#include "rt_native.h"
#include "old_kit.h"

int rt_on = -1;

enum { OP_RENC = 1, OP_BENC, OP_BENCD, OP_END, OP_LABEL, OP_PSO, OP_DSS, OP_FTEX, OP_VTEX, OP_FSAMP, OP_VSAMP, OP_VBUF, OP_FBUF,
       OP_VBOFF, OP_FBOFF, OP_VBYTES, OP_FBYTES, OP_VIEWPORT, OP_SCISSOR, OP_CULL, OP_WINDING, OP_BIAS, OP_STENCIL, OP_BLENDC,
       OP_VIS, OP_FILL, OP_DRAW, OP_DRAWI, OP_DRAWIX, OP_COPY_TT, OP_COPY_TTR, OP_COPY_TB, OP_RLIST, OP_MIPMAPS, OP_NATIVE, OP_RLIST_X,
       OP_FAS, OP_FIFT, OP_USE_RESOURCES, OP_RLIST_CHOICE };

@interface RTNative : NSObject {
@public
    RTNativeEncode encode;
    NSData *bytes;
    NSArray *resources;
}
@end
@implementation RTNative
@end

static void native_hold_until_completed(id<MTLCommandBuffer> buffer, RTNative *operation) {
    __block RTNative *keep = operation;
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        (void)completed;
        (void)keep->resources.count;
        keep = nil;
    }];
}

@interface RTCmd : NSObject {
@public
    uint64_t *w; size_t n, cap;          // op words
    void **set; size_t nset, capset;     // objects retained by this recording (open addressing)
    void *last_index_buffer;             // borrowed from set, for consecutive indexed draws
    NSMutableArray *handlers, *after, *owned, *residency;   // residency: residency sets the replay attaches
    id<MTLTexture> comparison_image;
    RTFrameComparisonOutput comparison_output;
    unsigned comparison_choices;
    MTLRenderPassDescriptor *last_render;
    MTLRenderPassDescriptor *redirected_resolve;
    size_t last_render_start;
    MTLRenderPassDescriptor *seed, *seed_world, *hud;
    MTLClearColor seed_color;
    size_t filter_start[6];
    unsigned filters;
    id<MTLTexture> scratch[3];
    int treated;
    MTLRenderPassDescriptor *world_compare_clear, *world_compare_resolve, *world_compare_copy;
    id<MTLTexture> world_compare_original;
    int compact;
    id<MTLCommandBuffer> real;
    id<MTLEvent> end_event;
    uint64_t end_value;
    uint64_t t_commit;                   // host_ticks at the recorder's commit (latency stat)
    int state;                           // 0 recording, 1 committed (queued), 2 replayed and really committed
    RTCmd *next;
}
@end
@interface RTRender : NSObject { @public RTCmd *c; NSString *lab; }
@end
@interface RTBlit : NSObject { @public RTCmd *c; NSString *lab; }
@end

static pthread_mutex_t rq_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t rq_cv = PTHREAD_COND_INITIALIZER, rq_done = PTHREAD_COND_INITIALIZER;
static RTCmd *rq_head, *rq_tail;
// Latency the thread adds: recorder commit -> real commit (queue wait + replay), and the replay alone, per buffer.
static uint64_t st_n, st_lat, st_lat_max, st_rep;

static inline uint64_t *op(__unsafe_unretained RTCmd *c, unsigned kind, size_t nw) {
    if (c->n + nw + 1 > c->cap) {
        size_t minimum = c->compact ? 512 : 65536;
        c->cap = MAX((c->n + nw + 1) * 2, minimum);
        c->w = realloc(c->w, c->cap * 8);
    }
    uint64_t *p = c->w + c->n;
    p[0] = kind | (uint64_t)(nw + 1) << 8;
    c->n += nw + 1;
    return p + 1;
}
// Retain an object once per recording; released after the replay (the real command buffer retains what it uses).
static inline uint64_t obj_w(__unsafe_unretained RTCmd *c, __unsafe_unretained id o) {
    void *p = (__bridge void *)o;
    if (!p) return 0;
    if (c->nset * 2 >= c->capset) {
        size_t oc = c->capset; void **os = c->set;
        c->capset = oc ? oc * 2 : 1024; c->set = calloc(c->capset, sizeof(void *)); c->nset = 0;
        for (size_t i = 0; i < oc; ++i) if (os[i]) {
            size_t h = ((uintptr_t)os[i] >> 4) * 0x9E3779B97F4A7C15ull >> 20 & (c->capset - 1);
            while (c->set[h]) h = (h + 1) & (c->capset - 1);
            c->set[h] = os[i]; ++c->nset;
        }
        free(os);
    }
    size_t h = ((uintptr_t)p >> 4) * 0x9E3779B97F4A7C15ull >> 20 & (c->capset - 1);
    while (c->set[h]) { if (c->set[h] == p) return (uint64_t)(uintptr_t)p; h = (h + 1) & (c->capset - 1); }
    c->set[h] = p; ++c->nset;
    CFRetain((CFTypeRef)p);
    return (uint64_t)(uintptr_t)p;
}
static inline uint64_t index_w(__unsafe_unretained RTCmd *c, __unsafe_unretained id<MTLBuffer> b) {
    void *p = (__bridge void *)b;
    if (c->last_index_buffer != p) {
        obj_w(c, b);
        c->last_index_buffer = p;
    }
    return (uint64_t)(uintptr_t)p;
}
#define O(x) ((__bridge id)(void *)(uintptr_t)(x))

@implementation RTCmd
- (void)dealloc {
    // Standalone render lists are retained by their parent frame until replay.
    // Normal command buffers have already released these in replay().
    if (set) for (size_t j=0;j<capset;++j) if(set[j]) CFRelease((CFTypeRef)set[j]);
    free(set);free(w);
}
- (id<MTLDevice>)device { return mtl; }
- (id<MTLRenderCommandEncoder>)renderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)d {
    MTLRenderPassDescriptor *k = [d copy];
    if (seed && !seed_world && last_render!=seed &&
        last_render.colorAttachments[0].texture==seed.colorAttachments[0].texture) seed=nil;
    if (redirected_resolve) {
        id<MTLTexture> samples = redirected_resolve.colorAttachments[0].texture;
        for (NSUInteger i = 0; i < 8; ++i) {
            if (d.colorAttachments[i].texture == samples) {
                redirected_resolve = nil;
                break;
            }
        }
    }
    [owned addObject:k];
    op(self, OP_RENC, 1)[0] = (uint64_t)(uintptr_t)(__bridge void *)k;
    last_render = k;
    last_render_start = n;
    RTRender *e = [RTRender new]; e->c = self;
    return (id<MTLRenderCommandEncoder>)e;
}
- (id<MTLBlitCommandEncoder>)blitCommandEncoder {
    op(self, OP_BENC, 0);
    RTBlit *e = [RTBlit new]; e->c = self;
    return (id<MTLBlitCommandEncoder>)e;
}
- (id<MTLBlitCommandEncoder>)blitCommandEncoderWithDescriptor:(MTLBlitPassDescriptor *)d {
    MTLBlitPassDescriptor *k = [d copy];
    [owned addObject:k];
    op(self, OP_BENCD, 1)[0] = (uint64_t)(uintptr_t)(__bridge void *)k;
    RTBlit *e = [RTBlit new]; e->c = self;
    return (id<MTLBlitCommandEncoder>)e;
}
- (void)addCompletedHandler:(MTLCommandBufferHandler)h { [handlers addObject:[h copy]]; }
- (void)useResidencySet:(id<MTLResidencySet>)s API_AVAILABLE(macos(15.0)) {
    if (!residency) residency = [NSMutableArray new];
    [residency addObject:s];
}
- (void)commit {
    t_commit = host_ticks();
    pthread_mutex_lock(&rq_mu);
    state = 1;
    if (rq_tail) rq_tail->next = self; else rq_head = self;
    rq_tail = self;
    CFRetain((__bridge CFTypeRef)self);
    pthread_cond_signal(&rq_cv);
    pthread_mutex_unlock(&rq_mu);
}
- (void)waitUntilCompleted {
    pthread_mutex_lock(&rq_mu);
    while (state != 2) pthread_cond_wait(&rq_done, &rq_mu);
    id<MTLCommandBuffer> r = real;
    pthread_mutex_unlock(&rq_mu);
    [r waitUntilCompleted];
}
- (void)doesNotRecognizeSelector:(SEL)s { fprintf(stderr, "boot: render thread: command buffer recorder lacks %s\n", sel_getName(s)); abort(); }
@end

void rt_native_encode(id<MTLCommandBuffer> buffer, RTNativeEncode encode,
                      const void *bytes, size_t size, NSArray *resources) {
    if (!buffer || !encode || (size && !bytes)) abort();
    RTNative *entry = [RTNative new];
    entry->encode = encode;
    entry->bytes = [NSData dataWithBytes:bytes length:size];
    entry->resources = resources ? [resources copy] : @[];
    if ([(id)buffer isKindOfClass:[RTCmd class]]) {
        RTCmd *c = (RTCmd *)buffer;
        if (c->state) abort();
        if (!c->seed_world) c->seed = nil;
        c->redirected_resolve = nil;  // Native encoders can load the sample storage.
        [c->owned addObject:entry];
        op(c, OP_NATIVE, 1)[0] = (uint64_t)(uintptr_t)(__bridge void *)entry;
    } else {
        native_hold_until_completed(buffer, entry);
        entry->encode(buffer, entry->bytes.bytes, entry->bytes.length, entry->resources);
    }
}

void rt_signal_frame_end(id<MTLCommandBuffer> buffer, id<MTLEvent> event, uint64_t serial) {
    if ([(id)buffer isKindOfClass:[RTCmd class]]) {
        RTCmd *c = (RTCmd *)buffer;
        c->end_event = event;
        c->end_value = serial;
    } else {
        [buffer encodeSignalEvent:event value:serial];
    }
}

#define REC(kind, nw) uint64_t *a = op(c, kind, nw)
@implementation RTRender
- (void)setLabel:(NSString *)s { lab = s; REC(OP_LABEL, 1); [c->owned addObject:s]; a[0] = (uint64_t)(uintptr_t)(__bridge void *)s; }
- (NSString *)label { return lab; }
- (void)endEncoding { op(c, OP_END, 0); }
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)s { REC(OP_PSO, 1); a[0] = obj_w(c, s); }
- (void)setDepthStencilState:(id<MTLDepthStencilState>)s { REC(OP_DSS, 1); a[0] = obj_w(c, s); }
- (void)setFragmentTexture:(id<MTLTexture>)t atIndex:(NSUInteger)i { REC(OP_FTEX, 2); a[0] = obj_w(c, t); a[1] = i; }
- (void)setVertexTexture:(id<MTLTexture>)t atIndex:(NSUInteger)i { REC(OP_VTEX, 2); a[0] = obj_w(c, t); a[1] = i; }
- (void)setFragmentSamplerState:(id<MTLSamplerState>)t atIndex:(NSUInteger)i { REC(OP_FSAMP, 2); a[0] = obj_w(c, t); a[1] = i; }
- (void)setVertexSamplerState:(id<MTLSamplerState>)t atIndex:(NSUInteger)i { REC(OP_VSAMP, 2); a[0] = obj_w(c, t); a[1] = i; }
- (void)setVertexBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i { REC(OP_VBUF, 3); a[0] = obj_w(c, b); a[1] = o; a[2] = i; }
- (void)setFragmentBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i { REC(OP_FBUF, 3); a[0] = obj_w(c, b); a[1] = o; a[2] = i; }
- (void)setFragmentAccelerationStructure:(id<MTLAccelerationStructure>)s atBufferIndex:(NSUInteger)i {
    REC(OP_FAS, 2); a[0] = obj_w(c,s); a[1] = i;
}
- (void)setFragmentIntersectionFunctionTable:(id<MTLIntersectionFunctionTable>)t atBufferIndex:(NSUInteger)i {
    REC(OP_FIFT, 2); a[0] = obj_w(c,t); a[1] = i;
}
- (void)useResources:(const id<MTLResource> __unsafe_unretained *)resources count:(NSUInteger)count
               usage:(MTLResourceUsage)usage stages:(MTLRenderStages)stages {
    REC(OP_USE_RESOURCES, 3+count); a[0] = count; a[1] = usage; a[2] = stages;
    for (NSUInteger i=0; i<count; ++i) a[3+i] = obj_w(c,resources[i]);
}
- (void)setVertexBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i { REC(OP_VBOFF, 2); a[0] = o; a[1] = i; }
- (void)setFragmentBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i { REC(OP_FBOFF, 2); a[0] = o; a[1] = i; }
// Rectangle clears use these inline copies plus OP_SCISSOR: replay never reads guest rects or stack clear values.
- (void)setVertexBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i {
    REC(OP_VBYTES, 2 + (n + 7) / 8); a[0] = n; a[1] = i; memcpy(a + 2, p, n);
}
- (void)setFragmentBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i {
    REC(OP_FBYTES, 2 + (n + 7) / 8); a[0] = n; a[1] = i; memcpy(a + 2, p, n);
}
- (void)setViewport:(MTLViewport)v { REC(OP_VIEWPORT, 6); memcpy(a, &v, sizeof v); }
- (void)setScissorRect:(MTLScissorRect)r { REC(OP_SCISSOR, 4); memcpy(a, &r, sizeof r); }
- (void)setCullMode:(MTLCullMode)m { REC(OP_CULL, 1); a[0] = m; }
- (void)setFrontFacingWinding:(MTLWinding)m { REC(OP_WINDING, 1); a[0] = m; }
- (void)setTriangleFillMode:(MTLTriangleFillMode)m { REC(OP_FILL, 1); a[0] = m; }
- (void)setDepthBias:(float)b slopeScale:(float)s clamp:(float)k { REC(OP_BIAS, 3); memcpy(a, &b, 4); memcpy(a + 1, &s, 4); memcpy(a + 2, &k, 4); }
- (void)setStencilReferenceValue:(uint32_t)v { REC(OP_STENCIL, 1); a[0] = v; }
- (void)setBlendColorRed:(float)r green:(float)g blue:(float)b alpha:(float)al {
    REC(OP_BLENDC, 4); memcpy(a, &r, 4); memcpy(a + 1, &g, 4); memcpy(a + 2, &b, 4); memcpy(a + 3, &al, 4);
}
- (void)setVisibilityResultMode:(MTLVisibilityResultMode)m offset:(NSUInteger)o { REC(OP_VIS, 2); a[0] = m; a[1] = o; }
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n { REC(OP_DRAW, 4); a[0] = t; a[1] = s; a[2] = n; a[3] = 1; }
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n instanceCount:(NSUInteger)k {
    REC(OP_DRAW, 4); a[0] = t; a[1] = s; a[2] = n; a[3] = k;
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(id<MTLBuffer>)b
            indexBufferOffset:(NSUInteger)o {
    REC(OP_DRAWI, 5); a[0] = t; a[1] = n; a[2] = it; a[3] = index_w(c, b); a[4] = o;
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(id<MTLBuffer>)b
            indexBufferOffset:(NSUInteger)o instanceCount:(NSUInteger)k baseVertex:(NSInteger)bv baseInstance:(NSUInteger)bi {
    REC(OP_DRAWIX, 8); a[0] = t; a[1] = n; a[2] = it; a[3] = index_w(c, b); a[4] = o; a[5] = k; a[6] = (uint64_t)bv; a[7] = bi;
}
- (void)doesNotRecognizeSelector:(SEL)s { fprintf(stderr, "boot: render thread: render encoder recorder lacks %s\n", sel_getName(s)); abort(); }
@end

@implementation RTBlit
- (void)generateMipmapsForTexture:(id<MTLTexture>)t { REC(OP_MIPMAPS, 1); a[0] = obj_w(c, t); }
- (void)setLabel:(NSString *)s { lab = s; REC(OP_LABEL, 1); [c->owned addObject:s]; a[0] = (uint64_t)(uintptr_t)(__bridge void *)s; }
- (NSString *)label { return lab; }
- (void)endEncoding { op(c, OP_END, 0); }
- (void)copyFromTexture:(id<MTLTexture>)s toTexture:(id<MTLTexture>)d {
    if (c->seed && !c->seed_world && c->seed.colorAttachments[0].texture == s) c->seed = nil;
    if (c->redirected_resolve && c->redirected_resolve.colorAttachments[0].texture == s)
        c->redirected_resolve = nil;
    REC(OP_COPY_TT, 2); a[0] = obj_w(c, s); a[1] = obj_w(c, d);
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz
              toTexture:(id<MTLTexture>)d destinationSlice:(NSUInteger)ds destinationLevel:(NSUInteger)dl destinationOrigin:(MTLOrigin)dorg {
    if (c->seed && !c->seed_world && c->seed.colorAttachments[0].texture == s) c->seed = nil;
    if (c->redirected_resolve && c->redirected_resolve.colorAttachments[0].texture == s)
        c->redirected_resolve = nil;
    REC(OP_COPY_TTR, 15); a[0] = obj_w(c, s); a[1] = ss; a[2] = sl; memcpy(a + 3, &so, 24); memcpy(a + 6, &sz, 24);
    a[9] = obj_w(c, d); a[10] = ds; a[11] = dl; memcpy(a + 12, &dorg, 24);
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz
               toBuffer:(id<MTLBuffer>)b destinationOffset:(NSUInteger)o destinationBytesPerRow:(NSUInteger)bpr
destinationBytesPerImage:(NSUInteger)bpi options:(MTLBlitOption)opt {
    if (c->seed && !c->seed_world && c->seed.colorAttachments[0].texture == s) c->seed = nil;
    if (c->redirected_resolve && c->redirected_resolve.colorAttachments[0].texture == s)
        c->redirected_resolve = nil;
    REC(OP_COPY_TB, 14); a[0] = obj_w(c, s); a[1] = ss; a[2] = sl; memcpy(a + 3, &so, 24); memcpy(a + 6, &sz, 24);
    a[9] = obj_w(c, b); a[10] = o; a[11] = bpr; a[12] = bpi; a[13] = opt;
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz
               toBuffer:(id<MTLBuffer>)b destinationOffset:(NSUInteger)o destinationBytesPerRow:(NSUInteger)bpr
destinationBytesPerImage:(NSUInteger)bpi {
    [self copyFromTexture:s sourceSlice:ss sourceLevel:sl sourceOrigin:so sourceSize:sz toBuffer:b destinationOffset:o
   destinationBytesPerRow:bpr destinationBytesPerImage:bpi options:MTLBlitOptionNone];
}
- (void)doesNotRecognizeSelector:(SEL)s { fprintf(stderr, "boot: render thread: blit encoder recorder lacks %s\n", sel_getName(s)); abort(); }
@end

// The same typed op stream serves ordinary frames and deferred coverage lists.
// Lists capture bytes inline and retain resources once; they never redo D3D translation.
static int replay_render_op(unsigned k,const uint64_t *a,id<MTLRenderCommandEncoder> r);
static void replay_render_list_x(RTCmd *c,id<MTLRenderCommandEncoder> r,const uint64_t *x);
static void replay_render_list(RTCmd *c,id<MTLRenderCommandEncoder> r) {
    for(size_t i=0;i<c->n;){const uint64_t *w=c->w+i;i+=w[0]>>8;
        if(!replay_render_op(w[0]&255,w+1,r)){fprintf(stderr,"boot: bad render list op %u\n",(unsigned)(w[0]&255));abort();}}
}
static int replay_render_op(unsigned k,const uint64_t *a,id<MTLRenderCommandEncoder> r) {
    float f[4];
    switch(k){
        case OP_LABEL:r.label=O(a[0]);break;
        case OP_RLIST:replay_render_list((RTCmd *)O(a[0]),r);break;
        case OP_RLIST_CHOICE:replay_render_list((RTCmd *)O(a[1]),r);break;
        case OP_RLIST_X:replay_render_list_x((RTCmd *)O(a[0]),r,a+1);break;
        case OP_PSO: [r setRenderPipelineState:O(a[0])]; break;
        case OP_DSS: [r setDepthStencilState:O(a[0])]; break;
        case OP_FTEX: [r setFragmentTexture:O(a[0]) atIndex:a[1]]; break;
        case OP_VTEX: [r setVertexTexture:O(a[0]) atIndex:a[1]]; break;
        case OP_FSAMP: [r setFragmentSamplerState:O(a[0]) atIndex:a[1]]; break;
        case OP_VSAMP: [r setVertexSamplerState:O(a[0]) atIndex:a[1]]; break;
        case OP_VBUF: [r setVertexBuffer:O(a[0]) offset:a[1] atIndex:a[2]]; break;
        case OP_FBUF: [r setFragmentBuffer:O(a[0]) offset:a[1] atIndex:a[2]]; break;
        case OP_FAS: [r setFragmentAccelerationStructure:O(a[0]) atBufferIndex:a[1]]; break;
        case OP_FIFT: [r setFragmentIntersectionFunctionTable:O(a[0]) atBufferIndex:a[1]]; break;
        case OP_USE_RESOURCES: {
            NSUInteger count = a[0];
            id<MTLResource> __unsafe_unretained resources[256];
            for (NSUInteger i=0; i<count; i+=256) {
                NSUInteger batch = MIN(256,count-i);
                for (NSUInteger j=0; j<batch; ++j) resources[j] = O(a[3+i+j]);
                [r useResources:resources count:batch usage:a[1] stages:a[2]];
            }
            break;
        }
        case OP_VBOFF: [r setVertexBufferOffset:a[0] atIndex:a[1]]; break;
        case OP_FBOFF: [r setFragmentBufferOffset:a[0] atIndex:a[1]]; break;
        case OP_VBYTES: [r setVertexBytes:a + 2 length:a[0] atIndex:a[1]]; break;
        case OP_FBYTES: [r setFragmentBytes:a + 2 length:a[0] atIndex:a[1]]; break;
        case OP_VIEWPORT: { MTLViewport v; memcpy(&v, a, sizeof v); [r setViewport:v]; break; }
        case OP_SCISSOR: { MTLScissorRect s; memcpy(&s, a, sizeof s); [r setScissorRect:s]; break; }
        case OP_CULL: [r setCullMode:(MTLCullMode)a[0]]; break;
        case OP_WINDING: [r setFrontFacingWinding:(MTLWinding)a[0]]; break;
        case OP_FILL: [r setTriangleFillMode:(MTLTriangleFillMode)a[0]]; break;
        case OP_BIAS: memcpy(f, a, 4); memcpy(f + 1, a + 1, 4); memcpy(f + 2, a + 2, 4); [r setDepthBias:f[0] slopeScale:f[1] clamp:f[2]]; break;
        case OP_STENCIL: [r setStencilReferenceValue:(uint32_t)a[0]]; break;
        case OP_BLENDC: for (int j = 0; j < 4; ++j) memcpy(f + j, a + j, 4); [r setBlendColorRed:f[0] green:f[1] blue:f[2] alpha:f[3]]; break;
        case OP_VIS: [r setVisibilityResultMode:(MTLVisibilityResultMode)a[0] offset:a[1]]; break;
        case OP_DRAW: [r drawPrimitives:(MTLPrimitiveType)a[0] vertexStart:a[1] vertexCount:a[2] instanceCount:a[3]]; break;
        case OP_DRAWI: [r drawIndexedPrimitives:(MTLPrimitiveType)a[0] indexCount:a[1] indexType:(MTLIndexType)a[2] indexBuffer:O(a[3]) indexBufferOffset:a[4]]; break;
        case OP_DRAWIX:
            [r drawIndexedPrimitives:(MTLPrimitiveType)a[0] indexCount:a[1] indexType:(MTLIndexType)a[2] indexBuffer:O(a[3]) indexBufferOffset:a[4]
                       instanceCount:a[5] baseVertex:(NSInteger)a[6] baseInstance:a[7]];
            break;
        default:return 0;
    }
    return 1;
}
// A list replayed into a target 1/div the size (soft_smoke_half.m): viewports and scissors divided and clamped,
// fragment texture `from` bound as `to`, and optionally one float of a fragment-bytes block replaced (a diagnostic
// control). Words: div, width, height, from, to, bytes index, bytes length, bytes offset, float bits (0 length: none).
// Only lists replayed through rt_render_list_replay_scaled take this path; every other replay is unchanged.
static void replay_render_list_x(RTCmd *c,id<MTLRenderCommandEncoder> r,const uint64_t *x) {
    double div=(double)x[0];
    for(size_t i=0;i<c->n;){const uint64_t *w=c->w+i,*a=w+1;i+=w[0]>>8;unsigned k=(unsigned)(w[0]&255);
        if(k==OP_VIEWPORT){MTLViewport v;memcpy(&v,a,sizeof v);v.originX/=div;v.originY/=div;v.width/=div;v.height/=div;[r setViewport:v];}
        else if(k==OP_SCISSOR){MTLScissorRect s;memcpy(&s,a,sizeof s);
            NSUInteger x0=MIN(s.x/x[0],x[1]),y0=MIN(s.y/x[0],x[2]),x1=MIN((s.x+s.width+x[0]-1)/x[0],x[1]),y1=MIN((s.y+s.height+x[0]-1)/x[0],x[2]);
            [r setScissorRect:(MTLScissorRect){x0,y0,x1>x0?x1-x0:0,y1>y0?y1-y0:0}];}
        else if(k==OP_FTEX)[r setFragmentTexture:O(a[0]==x[3]?x[4]:a[0]) atIndex:a[1]];
        else if(k==OP_FBYTES && x[6] && a[1]==x[5] && a[0]==x[6] && x[7]+4<=x[6] && x[6]<=4096){
            uint8_t b[4096];uint32_t f=(uint32_t)x[8];memcpy(b,a+2,a[0]);memcpy(b+x[7],&f,4);[r setFragmentBytes:b length:a[0] atIndex:a[1]];}
        else if(k==OP_RLIST)replay_render_list_x((RTCmd *)O(a[0]),r,x);
        else if(!replay_render_op(k,a,r)){fprintf(stderr,"boot: bad render list op %u\n",k);abort();}
    }
}
static RTCmd *render_list_cmd(void){RTCmd *c=[RTCmd new];c->owned=[NSMutableArray new];return c;}
id rt_render_list_new(void){RTRender *r=[RTRender new];r->c=render_list_cmd();return r;}
id rt_render_list_new_compact(void) {
    RTRender *list = rt_render_list_new();
    list->c->compact = 1;
    return list;
}
id rt_render_list_clone(id list) {
    RTCmd *source = ((RTRender *)list)->c;
    RTRender *copy = rt_render_list_new_compact();
    RTCmd *target = copy->c;
    target->n = source->n;
    target->cap = source->n + 64;
    target->w = malloc(target->cap * sizeof *target->w);
    memcpy(target->w, source->w, source->n * sizeof *target->w);
    for (size_t i = 0; i < source->capset; ++i)
        if (source->set[i]) obj_w(target, (__bridge id)source->set[i]);
    return copy;
}
unsigned rt_render_list_ops(id list){return list?(unsigned)((RTRender *)list)->c->n:0;}
void rt_render_list_replay(id list,id<MTLRenderCommandEncoder> encoder){
    if(!list)return;
    RTRender *r=list;RTCmd *recording=r->c;
    if(encoder){
        if([(id)encoder isKindOfClass:[RTRender class]]){
            RTCmd *target=((RTRender *)encoder)->c;
            op(target,OP_RLIST,1)[0]=obj_w(target,recording);
        }else replay_render_list(recording,encoder);
    }
    // Detach the immutable snapshot: later draws and discard cannot mutate an
    // already queued frame. The render thread releases its resource ownership.
    r->c=render_list_cmd();
}
void rt_render_list_choice(id baseline, id candidate, id<MTLRenderCommandEncoder> encoder) {
    if (![(id)encoder isKindOfClass:[RTRender class]]) {
        rt_render_list_replay(candidate, encoder);
        return;
    }
    RTCmd *target = ((RTRender *)encoder)->c;
    uint64_t *args = op(target, OP_RLIST_CHOICE, 2);
    args[0] = obj_w(target, ((RTRender *)baseline)->c);
    args[1] = obj_w(target, ((RTRender *)candidate)->c);
    ++target->comparison_choices;
}

void rt_frame_comparison(id<MTLCommandBuffer> cb, id<MTLTexture> image, RTFrameComparisonOutput output) {
    if (!output || ![(id)cb isKindOfClass:[RTCmd class]] || image.pixelFormat != MTLPixelFormatBGRA8Unorm) return;
    RTCmd *frame = (RTCmd *)cb;
    frame->comparison_image = image;
    frame->comparison_output = [output copy];
}

static int rt_render_binds_texture(RTCmd *c, size_t first, id<MTLTexture> texture) {
    for (size_t i = first; i < c->n;) {
        const uint64_t *w = c->w + i;
        i += w[0] >> 8;
        switch (w[0] & 255) {
        case OP_FTEX:
        case OP_VTEX:
        case OP_COPY_TT:
        case OP_COPY_TTR:
        case OP_COPY_TB:
        case OP_MIPMAPS:
            if (O(w[1]) == texture) return 1;
            break;
        case OP_RLIST:
        case OP_RLIST_X:
            if (rt_render_binds_texture(O(w[1]), 0, texture) ||
                ((w[0] & 255) == OP_RLIST_X && O(w[6]) == texture))
                return 1;
            break;
        case OP_RLIST_CHOICE:
            if (rt_render_binds_texture(O(w[1]), 0, texture) ||
                rt_render_binds_texture(O(w[2]), 0, texture))
                return 1;
            break;
        }
    }
    return 0;
}

// Only fold a draw-free BGRA clear followed by the explicit HDR seed quad.
// The FP16 world is private render-target-only storage. Its first use must
// be a load in the redirected world pass. Preserve FE drawing and fallbacks.
void rt_hdr_seed(id<MTLCommandBuffer> cb, id<MTLTexture> source) {
    if (![(id)cb isKindOfClass:[RTCmd class]]) return;
    RTCmd *c = (RTCmd *)cb;
    if (!c->n || (c->w[0]&255)!=OP_RENC || !source) return;
    MTLRenderPassDescriptor *clear = O(c->w[1]);
    MTLRenderPassColorAttachmentDescriptor *a = clear.colorAttachments[0];
    if (a.resolveTexture!=source || a.loadAction!=MTLLoadActionClear) return;
    size_t i = c->w[0]>>8;
    while (i<c->n && (c->w[i]&255)==OP_LABEL) i+=c->w[i]>>8;
    if (i>=c->n || (c->w[i]&255)!=OP_END || i+3!=c->last_render_start) return;
    c->seed = c->last_render;
    c->seed_color = a.clearColor;
}

// Require the full downsample, mask and two horizontal/vertical blur pairs.
// A later bind of any scratch texture keeps the entire dependency chain.
void rt_pc_filter(id<MTLCommandBuffer> cb, unsigned slot) {
    if (![(id)cb isKindOfClass:[RTCmd class]]) return;
    RTCmd *c = (RTCmd *)cb;
    static const unsigned order[] = {1,3,2,1,2,1};
    if (!c->redirected_resolve || c->filters>=6 || slot!=order[c->filters]) return;
    c->filter_start[c->filters]=c->last_render_start-2;
    c->scratch[slot-1]=c->last_render.colorAttachments[0].texture;
    ++c->filters;
}

// The next HDR composition starts with a full treatment or a preserving
// world copy. Only the resolved texture leaves the composition pass.
void rt_hdr_finish(id<MTLCommandBuffer> cb, id<MTLTexture> samples, id<MTLTexture> resolved) {
    if (![(id)cb isKindOfClass:[RTCmd class]]) return;
    RTCmd *c = (RTCmd *)cb;
    MTLRenderPassColorAttachmentDescriptor *a=c->last_render.colorAttachments[0];
    if (c->treated && samples && resolved && a.texture==samples && a.resolveTexture==resolved &&
        a.storeAction==MTLStoreActionStoreAndMultisampleResolve) c->hud=c->last_render;
}

static size_t unused_filters(RTCmd *c) {
    if (!c->treated || c->filters!=6) return 0;
    size_t i=c->filter_start[0];
    for (unsigned j=0;j<6;++j) {
        if (i!=c->filter_start[j] || i>=c->n || (c->w[i]&255)!=OP_RENC) return 0;
        unsigned draws=0;
        for (i+=2;i<c->n;i+=c->w[i]>>8) {
            unsigned k=c->w[i]&255;
            if (k==OP_END) break;
            if (k==OP_DRAW || k==OP_DRAWI || k==OP_DRAWIX) ++draws;
            if (k==OP_VIS || k==OP_RLIST || k==OP_RLIST_X || k==OP_RLIST_CHOICE) return 0;
        }
        if (draws!=1 || i>=c->n) return 0;
        ++i;
    }
    for (unsigned j=0;j<3;++j)
        if (rt_render_binds_texture(c,i,c->scratch[j])) return 0;
    return i;
}

int rt_redirect_color_resolve(id<MTLCommandBuffer> cb, id<MTLTexture> samples,
                              id<MTLTexture> original, id<MTLTexture> destination) {
    if (![(id)cb isKindOfClass:[RTCmd class]]) return 0;
    RTCmd *c = (RTCmd *)cb;
    MTLRenderPassColorAttachmentDescriptor *color = c->last_render.colorAttachments[0];
    if (!samples || !original || !destination || original == destination ||
        color.texture != samples || color.resolveTexture != original ||
        color.storeAction != MTLStoreActionStoreAndMultisampleResolve ||
        samples.usage != MTLTextureUsageRenderTarget ||
        rt_render_binds_texture(c, c->last_render_start, destination))
        return 0;
    for (NSUInteger i = 1; i < 8; ++i) {
        MTLRenderPassColorAttachmentDescriptor *other = c->last_render.colorAttachments[i];
        if (other.texture == destination || other.resolveTexture == destination) return 0;
    }
    color.resolveTexture = destination;
    if (c->seed && c->seed.colorAttachments[0].texture==samples && color.loadAction==MTLLoadActionLoad)
        c->seed_world=c->last_render;
    c->redirected_resolve = c->last_render;
    return 1;
}

void rt_discard_resolved_samples(id<MTLCommandBuffer> cb, id<MTLTexture> samples) {
    if (![(id)cb isKindOfClass:[RTCmd class]]) return;
    RTCmd *c = (RTCmd *)cb;
    MTLRenderPassColorAttachmentDescriptor *color = c->redirected_resolve.colorAttachments[0];
    if (samples && color.texture == samples) {
        c->treated=1;
        color.storeAction = MTLStoreActionMultisampleResolve;
        c->redirected_resolve = nil;
    }
}

void rt_world_compare_clear(id<MTLCommandBuffer> cb) {
    if (![(id)cb isKindOfClass:[RTCmd class]]) return;
    RTCmd *c = (RTCmd *)cb;
    if (!c->world_compare_clear) {
        c->world_compare_clear = c->last_render;
        ++c->comparison_choices;
    }
}

void rt_world_compare_resolve(id<MTLCommandBuffer> cb, id<MTLTexture> original) {
    RTCmd *c = (RTCmd *)cb;
    c->world_compare_resolve = c->last_render;
    c->world_compare_original = original;
    ++c->comparison_choices;
}

void rt_world_compare_copy(id<MTLCommandBuffer> cb) {
    RTCmd *c = (RTCmd *)cb;
    c->world_compare_copy = c->last_render;
}

static MTLRenderPassDescriptor *world_reference_pass(RTCmd *c, id<MTLCommandBuffer> cb,
                                                     MTLRenderPassDescriptor *pass) {
    int split_clear = pass == c->world_compare_clear;
    if (pass == c->world_compare_resolve) {
        pass = [pass copy];
        pass.colorAttachments[0].resolveTexture = c->world_compare_original;
        pass.colorAttachments[0].storeAction = MTLStoreActionStoreAndMultisampleResolve;
    }
    if (split_clear) {
        MTLRenderPassDescriptor *clear = [pass copy];
        for (NSUInteger i = 0; i < 4; ++i) clear.sampleBufferAttachments[i].sampleBuffer = nil;
        [[cb renderCommandEncoderWithDescriptor:clear] endEncoding];
        pass = [pass copy];
        for (NSUInteger i = 0; i < 8; ++i) {
            if (pass.colorAttachments[i].loadAction == MTLLoadActionClear)
                pass.colorAttachments[i].loadAction = MTLLoadActionLoad;
        }
        pass.depthAttachment.loadAction = MTLLoadActionLoad;
        if (pass.stencilAttachment.loadAction == MTLLoadActionClear)
            pass.stencilAttachment.loadAction = MTLLoadActionLoad;
    }
    return pass;
}
void rt_render_list_replay_scaled(id list,id<MTLRenderCommandEncoder> encoder,const RTListScale *s,int keep){
    if(!list||!encoder||!s||!s->div)return;
    RTRender *r=list;RTCmd *recording=r->c;
    uint64_t x[9]={s->div,s->width,s->height,(uint64_t)(uintptr_t)s->from,(uint64_t)(uintptr_t)s->to,s->bytes_index,s->bytes_length,s->bytes_offset,0};
    memcpy(&x[8],&s->bytes_value,4);
    if([(id)encoder isKindOfClass:[RTRender class]]){
        RTCmd *target=((RTRender *)encoder)->c;
        uint64_t *a=op(target,OP_RLIST_X,10);a[0]=obj_w(target,recording);
        x[3]=obj_w(target,(__bridge id)s->from);x[4]=obj_w(target,(__bridge id)s->to);memcpy(a+1,x,sizeof x);
    }else replay_render_list_x(recording,encoder,x);
    if(!keep)r->c=render_list_cmd();
}

static void replay_commands(RTCmd *c, id<MTLCommandBuffer> real, int candidate) {
    id<MTLRenderCommandEncoder> r = nil;
    const char *e=diag_on ? getenv("BOOT_DIAG_POST_WORK") : NULL;
    int cuts=candidate && !(e && !strcmp(e,"reference"));
    size_t filter_end=cuts ? unused_filters(c) : 0;
    id<MTLBlitCommandEncoder> b = nil;
    for (size_t i = 0; i < c->n;) {
        const uint64_t *w = c->w + i;
        unsigned k = (unsigned)(w[0] & 255);
        i += w[0] >> 8;
        const uint64_t *a = w + 1;
        switch (k) {
        case OP_RENC: {
            MTLRenderPassDescriptor *pass = O(a[0]);
            if (candidate && pass == c->world_compare_copy) break;
            if ((filter_end && i>c->filter_start[0] && i<=filter_end) ||
                (cuts && c->seed_world && pass==c->seed)) {
                // Keep profiler slots valid even when their draws disappear.
                if (pass.sampleBufferAttachments[0].sampleBuffer)
                    [[real renderCommandEncoderWithDescriptor:pass] endEncoding];
                while ((c->w[i]&255)!=OP_END) i+=c->w[i]>>8;
                ++i;
                break;
            }
            if (cuts && pass==c->seed_world) {
                pass=[pass copy];
                pass.colorAttachments[0].loadAction=MTLLoadActionClear;
                pass.colorAttachments[0].clearColor=c->seed_color;
            }
            if (cuts && pass==c->hud) {
                pass=[pass copy];
                pass.colorAttachments[0].storeAction=MTLStoreActionMultisampleResolve;
            }
            if (!candidate) pass = world_reference_pass(c, real, pass);
            r = [real renderCommandEncoderWithDescriptor:pass];
            break;
        }
        case OP_BENC: b = [real blitCommandEncoder]; break;
        case OP_BENCD: b = [real blitCommandEncoderWithDescriptor:O(a[0])]; break;
        case OP_END: if (r) [r endEncoding]; if (b) [b endEncoding]; r = nil; b = nil; break;
        case OP_RLIST_CHOICE: replay_render_list((RTCmd *)O(a[candidate]), r); break;
        case OP_NATIVE: {
            if (r || b) abort();
            RTNative *entry = O(a[0]);
            native_hold_until_completed(real, entry);
            entry->encode(real, entry->bytes.bytes, entry->bytes.length, entry->resources);
            break;
        }
        case OP_LABEL: if (r) r.label = O(a[0]); else if (b) b.label = O(a[0]); break;
        case OP_COPY_TT: [b copyFromTexture:O(a[0]) toTexture:O(a[1])]; break;
        case OP_MIPMAPS: [b generateMipmapsForTexture:O(a[0])]; break;
        case OP_COPY_TTR: {
            MTLOrigin so, dorg; MTLSize sz; memcpy(&so, a + 3, 24); memcpy(&sz, a + 6, 24); memcpy(&dorg, a + 12, 24);
            [b copyFromTexture:O(a[0]) sourceSlice:a[1] sourceLevel:a[2] sourceOrigin:so sourceSize:sz toTexture:O(a[9])
              destinationSlice:a[10] destinationLevel:a[11] destinationOrigin:dorg];
            break;
        }
        case OP_COPY_TB: {
            MTLOrigin so; MTLSize sz; memcpy(&so, a + 3, 24); memcpy(&sz, a + 6, 24);
            [b copyFromTexture:O(a[0]) sourceSlice:a[1] sourceLevel:a[2] sourceOrigin:so sourceSize:sz toBuffer:O(a[9])
             destinationOffset:a[10] destinationBytesPerRow:a[11] destinationBytesPerImage:a[12] options:(MTLBlitOption)a[13]];
            break;
        }
        default: if(!replay_render_op(k,a,r)){fprintf(stderr, "boot: render thread: bad op %u\n", k); abort();}
        }
    }
}

static int replay_comparison(RTCmd *c, id<MTLCommandBuffer> real) {
    id<MTLTexture> image = c->comparison_image;
    if (!c->comparison_choices && (c->treated || c->seed_world || c->hud)) {
        diag_event("post work: filters=%u skip=%d seed=%d fold=%d hud=%d treated=%d",c->filters,
                   unused_filters(c)!=0,c->seed!=nil,c->seed_world!=nil,c->hud!=nil,c->treated);
        ++c->comparison_choices;
    }
    if (!c->comparison_choices) {
        diag_event("frame comparison: no alternate draws recorded");
        return 0;
    }
    const NSUInteger width = image.width, height = image.height;
    const NSUInteger pitch = (width * 4 + 255) & ~(NSUInteger)255;
    NSMutableArray<id<MTLBuffer>> *buffers = [NSMutableArray arrayWithCapacity:4];
    for (NSUInteger i = 0; i < 4; ++i) {
        id<MTLBuffer> buffer = [mtl newBufferWithLength:pitch * height options:MTLResourceStorageModeShared];
        if (!buffer) return 0;
        [buffers addObject:buffer];
    }
    // A0 seeds resources reused in the frame. A2 checks the baseline after
    // the candidate and becomes the frame's final output.
    for (NSUInteger i = 0; i < buffers.count; ++i) {
        replay_commands(c, real, i == 2);
        id<MTLBlitCommandEncoder> blit = [real blitCommandEncoder];
        [blit copyFromTexture:image sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(width, height, 1) toBuffer:buffers[i] destinationOffset:0
          destinationBytesPerRow:pitch destinationBytesPerImage:pitch * height];
        [blit endEncoding];
    }
    unsigned choices = c->comparison_choices;
    RTFrameComparisonOutput output = c->comparison_output;
    [real addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        if (completed.status != MTLCommandBufferStatusCompleted) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            output(buffers, (uint32_t)pitch);
            diag_event("frame comparison: %u alternate draw groups replayed", choices);
        });
    }];
    return 1;
}

static void replay(RTCmd *c) {
    uint64_t t0 = host_ticks();
    id<MTLCommandBuffer> real = [queue commandBuffer];
    if (@available(macOS 15.0, *)) for (id<MTLResidencySet> s in c->residency) [(id)real useResidencySet:s];
    if (!c->comparison_image || !replay_comparison(c, real)) replay_commands(c, real, 1);
    if (c->end_event) [real encodeSignalEvent:c->end_event value:c->end_value];
    for (MTLCommandBufferHandler h in c->handlers) [real addCompletedHandler:h];
    [real commit];
    uint64_t t1 = host_ticks();
    pthread_mutex_lock(&rq_mu);
    ++st_n; st_lat += t1 - c->t_commit; st_rep += t1 - t0;
    if (t1 - c->t_commit > st_lat_max) st_lat_max = t1 - c->t_commit;
    c->real = real;
    c->state = 2;
    NSArray *after = c->after;
    c->after = nil;
    pthread_cond_broadcast(&rq_done);
    pthread_mutex_unlock(&rq_mu);
    for (dispatch_block_t blk in after) blk();
    for (size_t j = 0; j < c->capset; ++j) if (c->set[j]) CFRelease((CFTypeRef)c->set[j]);
    free(c->set); c->set = NULL; free(c->w); c->w = NULL;
    c->handlers = nil; c->owned = nil; c->residency = nil;
}

static void *render_thread(void *arg) {
    (void)arg;
    pthread_setname_np("nfsmw.render");
    for (;;) {
        pthread_mutex_lock(&rq_mu);
        while (!rq_head) pthread_cond_wait(&rq_cv, &rq_mu);
        RTCmd *c = rq_head;
        rq_head = c->next; if (!rq_head) rq_tail = nil;
        c->next = nil;
        pthread_mutex_unlock(&rq_mu);
        @autoreleasepool { replay(c); }
        CFRelease((__bridge CFTypeRef)c);
    }
    return NULL;
}

static void rt_init(void) {
    const char *e = getenv("NFS_RENDER_THREAD");
    rt_on = !(e && *e == '0');                     // default on (solo A/B verified)
    if (!rt_on) return;
    pthread_attr_t at;
    pthread_attr_init(&at);
    pthread_attr_set_qos_class_np(&at, QOS_CLASS_USER_INTERACTIVE, 0);
    pthread_t t;
    int err = pthread_create(&t, &at, render_thread, NULL);
    pthread_attr_destroy(&at);
    if (err) {            // no consumer: encode directly instead of waiting on buffers nothing will replay
        rt_on = 0;
        fprintf(stderr, "boot: render: render thread failed to start (%d), encoding on the calling thread\n", err);
        return;
    }
    fprintf(stderr, "boot: render: Metal encoding on a render thread (NFS_RENDER_THREAD=0 turns it off)\n");
}

id<MTLCommandBuffer> rt_command_buffer(void) {
    if (rt_on < 0) rt_init();
    if (!rt_on) return [queue commandBuffer];
    RTCmd *c = [RTCmd new];
    c->handlers = [NSMutableArray new]; c->owned = [NSMutableArray new]; c->after = [NSMutableArray new];
    return (id<MTLCommandBuffer>)c;
}
// Runs blk once cb has really been committed (recorded buffers: on the render thread right after its commit), so work
// that commits its own command buffer elsewhere (the present queue) stays behind it in the queue.
void rt_after_commit(id<MTLCommandBuffer> cb, dispatch_block_t blk) {
    if (![(id)cb isKindOfClass:[RTCmd class]]) { blk(); return; }
    RTCmd *c = (RTCmd *)cb;
    pthread_mutex_lock(&rq_mu);
    if (c->state != 2) { [c->after addObject:[blk copy]]; blk = nil; }
    pthread_mutex_unlock(&rq_mu);
    if (blk) blk();
}
// BOOT_DIAG, once a second from render_present: "render thread:" buffers, mean/max commit->real commit, mean replay.
void rt_stats_log(void) {
    static uint64_t since;
    if (rt_on != 1 || !diag_on) return;
    uint64_t now = host_ticks();
    if (!since) since = now;
    if (now - since < 1000000000ull) return;
    since = now;
    pthread_mutex_lock(&rq_mu);
    uint64_t n = st_n, lat = st_lat, mx = st_lat_max, rep = st_rep;
    st_n = st_lat = st_lat_max = st_rep = 0;
    pthread_mutex_unlock(&rq_mu);
    if (n) diag_event("render thread: buffers=%llu commit_to_gpu_ms mean=%.3f max=%.3f replay_ms mean=%.3f", (unsigned long long)n,
                      lat / 1e6 / n, mx / 1e6, rep / 1e6 / n);
}
