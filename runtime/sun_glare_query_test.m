#include "game_select.h"
#include "render_internal.h"
#include <assert.h>
#include <stdarg.h>
#include <math.h>

uint8_t *G;
int diag_on;
uint64_t frame_serial = 10;
id<MTLBuffer> vis_buf;
static id<MTLDevice> device;
id<MTLCommandQueue> queue;
static id<MTLCommandBuffer> submitted[4];
static id<MTLSharedEvent> gates[4];
static id<MTLRenderPipelineState> pipeline;
static id<MTLDepthStencilState> depth_state;
static Obj queries[4];
static unsigned waits, fallback_events;
static uint32_t last_hr;
static int q_fake;
static uint64_t stat_q_read, stat_q_hidden, stat_q_partial;
float q_bb[4];
Obj *obj(uint32_t p) {
    if (!p) return NULL;
    assert(p >= 0x100 && p < 0x140 && !(p & 15));
    return &queries[(p - 0x100) / 16];
}
#define THIS obj(arg(c, 0))
#define S_FALSE 1
#define D3D_OK 0
void diag_event(const char *format, ...) {
    if (strstr(format, "sun query fallback")) ++fallback_events;
}
int in_flight(uint64_t serial) {
    for (int i=0;i<4;i++) if (queries[i].q_serial == serial && submitted[i])
        return submitted[i].status != MTLCommandBufferStatusCompleted;
    return 0;
}
void wait_serial(uint64_t serial) { (void)serial; ++waits; assert(!"query must never wait"); }
#include "sun_query.inc"

static id<MTLTexture> target(MTLPixelFormat format) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:32 height:32 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = format == MTLPixelFormatDepth32Float ? MTLStorageModePrivate : MTLStorageModeShared;
    return [device newTextureWithDescriptor:d];
}
static void pending_query(int i, uint64_t serial, int roof) {
    Obj *q = &queries[i];
    memset(q, 0, sizeof *q);
    q->guest = 0x100 + 16*i; q->resource_id = i+1;
    q->qtype = 9; q->q_state = 2; q->q_serial = serial;
    q->q_nseg = 1; q->q_samples[0] = 1; q->q_slot[0] = i;
    ((uint64_t *)vis_buf.contents)[i] = 0;
    gates[i] = [device newSharedEvent];
    submitted[i] = [queue commandBuffer];
    [submitted[i] encodeWaitForEvent:gates[i] value:1];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = target(MTLPixelFormatRGBA8Unorm);
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.depthAttachment.texture = target(MTLPixelFormatDepth32Float);
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.clearDepth = roof ? .5 : 1;
    p.visibilityResultBuffer = vis_buf;
    id<MTLRenderCommandEncoder> e = [submitted[i] renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:pipeline]; [e setDepthStencilState:depth_state];
    float alpha = 1;
    [e setFragmentBytes:&alpha length:4 atIndex:0];
    [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8*i];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding]; [submitted[i] commit];
}
static uint32_t get(int i, uint32_t caller) {
    Cpu c = {.esp = 0x1000};
    M32(c.esp) = caller; M32(c.esp+4) = 0x100 + 16*i;
    M32(c.esp+8) = 0x200; M32(c.esp+12) = 4; M32(c.esp+16) = 0;
    M32(0x200) = 0;
    q_GetData(&c); last_hr = c.eax;
    assert(c.esp == 0x1014);
    return M32(0x200);
}
static void finish(int i) { gates[i].signaledValue = 1; [submitted[i] waitUntilCompleted];
    assert(submitted[i].status == MTLCommandBufferStatusCompleted); }
static void sun_box(float alpha, uint8_t out[32*32*4]) {
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm);
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = t; p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    // The same pipeline expects a depth attachment; keep the sun visible.
    p.depthAttachment.texture = target(MTLPixelFormatDepth32Float);
    p.depthAttachment.loadAction = MTLLoadActionClear; p.depthAttachment.clearDepth = 1;
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:pipeline]; [e setDepthStencilState:depth_state];
    [e setFragmentBytes:&alpha length:4 atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding]; [c commit]; [c waitUntilCompleted];
    [t getBytes:out bytesPerRow:128 fromRegion:MTLRegionMake2D(0,0,32,32) mipmapLevel:0];
}
int main(void) { @autoreleasepool {
    device = MTLCreateSystemDefaultDevice(); if (!device) return 3;
    queue = [device newCommandQueue]; G = calloc(1, 0x2000);
    vis_buf = [device newBufferWithLength:32 options:MTLResourceStorageModeShared];
    NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
      "struct V { float4 p [[position]]; float2 uv; };"
      "vertex V vs(uint i [[vertex_id]]) { float2 p=float2((i==1)?3:-1,(i==2)?3:-1); return {float4(p,.999,1),p}; }"
      "fragment float4 ps(V v [[stage_in]], constant float &a [[buffer(0)]]) { float g=exp(-4*dot(v.uv,v.uv)); return float4(float3(1,.75,.25)*g*a,1); }";
    NSError *error = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:source options:nil error:&error]; assert(lib);
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"vs"]; pd.fragmentFunction = [lib newFunctionWithName:@"ps"];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    pipeline = [device newRenderPipelineStateWithDescriptor:pd error:&error]; assert(pipeline);
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new]; dd.depthCompareFunction = MTLCompareFunctionLessEqual;
    depth_state = [device newDepthStencilStateWithDescriptor:dd];
    // First read has no completed sun history: preserve S_FALSE and zero.
    pending_query(0, 8, 0); frame_serial = 9;
    assert(get(0, 0x006D0405u) == 0 && last_hr == S_FALSE); finish(0);
    assert(((uint64_t *)vis_buf.contents)[0] == 1024);
    // N-2 completed without a second GetData. Harvest it while N-1 is gated.
    pending_query(1, 9, 0); frame_serial = 10; diag_on = 1;
    uint32_t pixels = get(1, 0x006D0405u);
    assert(in_flight(9) && !waits);
    assert(!queries[1].q_cached);  // fallback must not become this query's real result
    get(1, 0x006D0405u);  // one diagnostic count per frame
    unsigned open_events = fallback_events;
    finish(1);
    uint8_t actual[4096], reference[4096]; sun_box(pixels/1024.f,actual); sun_box(1,reference);
    double mad = 0; for (int i=0;i<1024;i++) for(int j=0;j<3;j++) mad += abs(actual[4*i+j]-reference[4*i+j]);
    mad /= 3072;
    // The roof's actual GPU count is zero. Harvest it on the next sun read,
    // replacing the visible history, before the new open-sky query completes.
    pending_query(2, 10, 1); frame_serial = 11;
    get(2, 0x006D0405u); finish(2);
    assert(((uint64_t *)vis_buf.contents)[2] == 0);
    pending_query(3, 11, 0); frame_serial = 12;
    assert(get(3, 0x006D0405u) == 0 && !waits);
    uint32_t roof_hr = last_hr;
    // A completed non-sun query must not contaminate the sun history.
    queries[0].q_cached = 1; queries[0].q_result = 777;
    assert(get(0, 0x12345678u) == 777 && last_hr == D3D_OK);
    assert(get(0, 0x006D0405u) == 777);  // an older sun read must not replace the newer roof result
    assert(get(3, 0x006D0405u) == 0);
    assert(get(3, 0x12345678u) == 0 && last_hr == S_FALSE);
    for (int state=0;state<3;state++) {
        queries[3].q_state=state; queries[3].q_serial=frame_serial;
        assert(get(3, 0x006D0405u) == 0 && last_hr == S_FALSE && !waits);
    }
    finish(3);
    printf("sun box MAD %.9f/255, pixels %u, waits %u, roof pixels 0, fallback frames %u\n",mad,pixels,waits,fallback_events);
#if NFS_GAME == NFS_GAME_MW
    // The broken control reports MAD and exits 1 before fallback assertions.
    if (mad != 0) return 1;
    assert(open_events == 1 && roof_hr == D3D_OK && fallback_events == 3);
#else
    assert(pixels == 0 && fallback_events == 0 && roof_hr == S_FALSE);
#endif
    // A subsequently completed query returns its own count, then an object
    // replacement invalidates history rather than borrowing a retired sun.
    queries[3].q_state = 2; queries[3].q_serial = 11;
    assert(get(3, 0x006D0405u) == 1024 && last_hr == D3D_OK && queries[3].q_cached);
    ++queries[3].resource_id;
    pending_query(0, 12, 0); frame_serial = 13; diag_on = 0;
    assert(get(0, 0x006D0405u) == 0 && last_hr == S_FALSE && !waits);
    finish(0);
#if NFS_GAME == NFS_GAME_MW
    // With a second frame in flight, the roof count can first complete at age three.
    pending_query(1, 13, 1); frame_serial = 14;
    assert(get(1, 0x006D0405u) == 1024);
    pending_query(2, 14, 0); frame_serial = 15;
    assert(get(2, 0x006D0405u) == 1024);
    finish(1);
    pending_query(3, 15, 0); frame_serial = 16;
    uint32_t delayed_roof = get(3, 0x006D0405u);
    assert(last_hr == D3D_OK && !waits && in_flight(14));
    finish(2);
    finish(3);
    printf("three-frame-old roof count %u pixels\n", delayed_roof);
    if (delayed_roof != 0) return 2;
#endif
    free(G);
    return 0;
} }
