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
    return 0;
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
