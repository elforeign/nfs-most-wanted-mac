// Production render_thread.m with pthread_create forced to fail: the first command buffer request must come back as a
// plain queue buffer (no recorder with nobody to replay it) and rt_on must be 0.
#include <stdio.h>
#include <errno.h>
#include <pthread.h>
#include <time.h>
#define pthread_create(t, a, f, x) EAGAIN
#ifndef RT_RECORDER_SOURCE
#define RT_RECORDER_SOURCE "render_thread.m"
#endif
#include RT_RECORDER_SOURCE

id<MTLDevice> mtl;
id<MTLCommandQueue> queue;
int diag_on;
uint64_t host_ticks(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
void diag_event(const char *fmt, ...) { (void)fmt; }

@interface FakeQueue : NSObject
- (id)commandBuffer;
@end
@implementation FakeQueue
- (id)commandBuffer { return [NSObject new]; }
@end

@interface FakeResolveTexture : NSObject
- (MTLTextureUsage)usage;
@end
@implementation FakeResolveTexture
- (MTLTextureUsage)usage { return MTLTextureUsageRenderTarget; }
@end

@interface FilterSink : NSObject
@property unsigned draws;
@end
@implementation FilterSink
- (id)renderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)p { return self; }
- (void)endEncoding {}
- (void)setFragmentTexture:(id)t atIndex:(NSUInteger)i {}
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n instanceCount:(NSUInteger)k { ++_draws; }
@end

static int filter_checks(void) {
    RTCmd *frame=render_list_cmd();
    id<MTLCommandBuffer> cb=(id)frame;
    MTLRenderPassDescriptor *p=[MTLRenderPassDescriptor renderPassDescriptor];
    id<MTLTexture> taps[]={(id)[FakeResolveTexture new],(id)[FakeResolveTexture new],(id)[FakeResolveTexture new]};
    id<MTLTexture> samples=(id)[FakeResolveTexture new];
    p.colorAttachments[0].texture=samples;
    frame->redirected_resolve=[p copy];
    unsigned order[]={1,3,2,1,2,1};
    for (unsigned i=0;i<6;++i) {
        p.colorAttachments[0].texture=taps[order[i]-1];
        id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:p];
        rt_pc_filter(cb,order[i]);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
    }
    FilterSink *sink=[FilterSink new];
    replay_commands(frame,(id)sink,1);
    if (sink.draws!=6) return 6; // PC fallback still needs every pass
    rt_discard_resolved_samples(cb,samples);
    sink.draws=0;
    replay_commands(frame,(id)sink,1);
    if (sink.draws) return 7;
    id<MTLRenderCommandEncoder> reader=[cb renderCommandEncoderWithDescriptor:[MTLRenderPassDescriptor renderPassDescriptor]];
    [reader setFragmentTexture:taps[2] atIndex:0];
    [reader endEncoding];
    replay_commands(frame,(id)sink,1);
    if (sink.draws!=6) return 8;
    printf("PASS PC filters: fallback 6, full treatment 0, later consumer 6\n");
    return 0;
}

static int world_resolve_checks(void) {
    id<MTLTexture> samples = (id)[FakeResolveTexture new];
    id<MTLTexture> original = (id)[FakeResolveTexture new];
    id<MTLTexture> destination = (id)[FakeResolveTexture new];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = samples;
    pass.colorAttachments[0].resolveTexture = original;
    pass.colorAttachments[0].storeAction = MTLStoreActionStoreAndMultisampleResolve;

    RTCmd *frame = [RTCmd new];
    id<MTLCommandBuffer> cb = (id)frame;
    [cb renderCommandEncoderWithDescriptor:pass];
    if (!rt_redirect_color_resolve(cb, samples, original, destination) ||
        frame->last_render.colorAttachments[0].resolveTexture != destination) return 1;
    MTLRenderPassColorAttachmentDescriptor *world = frame->last_render.colorAttachments[0];
    [cb renderCommandEncoderWithDescriptor:[MTLRenderPassDescriptor renderPassDescriptor]];
    rt_discard_resolved_samples(cb, samples);
    if (world.storeAction != MTLStoreActionMultisampleResolve) return 2;

    [cb renderCommandEncoderWithDescriptor:pass];
    if (!rt_redirect_color_resolve(cb, samples, original, destination)) return 3;
    world = frame->last_render.colorAttachments[0];
    [cb renderCommandEncoderWithDescriptor:pass];
    rt_discard_resolved_samples(cb, samples);
    if (world.storeAction != MTLStoreActionStoreAndMultisampleResolve) return 4;

    id<MTLRenderCommandEncoder> encoder = [cb renderCommandEncoderWithDescriptor:pass];
    id list = rt_render_list_new_compact();
    [(id<MTLRenderCommandEncoder>)list setFragmentTexture:destination atIndex:0];
    rt_render_list_replay(list, encoder);
    if (rt_redirect_color_resolve(cb, samples, original, destination)) return 5;
    printf("PASS resolve redirected, dead samples discarded, later readers and aliased destinations preserved\n");
    return filter_checks();
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "--world-resolve")) return world_resolve_checks();
        queue = (id)[FakeQueue new];
        id cb = rt_command_buffer();
        int recorder = [cb isKindOfClass:[RTCmd class]];
        printf("recorder=%d rt_on=%d\n", recorder, rt_on);
        return recorder || rt_on != 0;
    }
}
