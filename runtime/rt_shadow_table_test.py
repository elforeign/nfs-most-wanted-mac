"""Ray-shadow function tables stay alive until the frame that bound them has finished.

Compiles the production rt_shadow_bind and binds it on a real Metal command buffer, then grows the vehicle opacity
atlas and binds again on the next one, as the first frames of a race do. Metal does not retain a bound intersection
function table, so a table released with its frame in flight is a GPU page fault (ray shadows off for the session).
Expected: 2 of 2 first-frame tables alive before that frame completes, 0 of 2 after it (nothing leaks).
Broken control: the completion hold removed (the original code) -> 0 of 2 alive while the frame is unfinished.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
HOLD = re.compile(r'^    \[cmd addCompletedHandler:[^\n]*\(void\)tables; \}\];\n', re.M)
HARNESS = r'''
#import <Metal/Metal.h>
#include <stdio.h>
static id<MTLDevice> mtl;
static id<MTLCommandBuffer> cmd;
static id<MTLBuffer> empty_atlas, vehicle_atlas;
static id<MTLAccelerationStructure> scene;
static id<MTLFunction> filter;
static id world_set;
static NSArray *world_set_children;
static __weak id<MTLCommandBuffer> world_set_cmd;
static id<MTLFunction> shadow_filter(void) { return filter; }
static uint32_t rt_shadow_layers(void) { return 2; }
static id<MTLBuffer> rt_world_opacity_atlas(void) { return empty_atlas; }
static id<MTLBuffer> rt_vehicles_opacity_atlas(void) { return vehicle_atlas; }
static id<MTLAccelerationStructure> rt_world_tlas(void) { return scene; }
static id<MTLAccelerationStructure> rt_vehicles_tlas(void) { return scene; }
static NSArray *rt_world_blas(void) { return @[scene]; }
static NSArray *rt_vehicles_blas(void) { return @[scene]; }
static void use_blas(id<MTLRenderCommandEncoder> e, NSArray *b) { (void)e; (void)b; }
%s
static __weak id first[2];
static id<MTLCommandBuffer> frame(id<MTLCommandQueue> queue, id<MTLRenderPipelineState> pipeline, id<MTLTexture> target, int grab) {
    id<MTLCommandBuffer> mine;
    @autoreleasepool {
        mine = cmd = [queue commandBuffer];
        vehicle_atlas = [mtl newBufferWithLength:grab ? 262144 : 1048576 options:MTLResourceStorageModeShared];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target;
        id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:pipeline];
        if (!rt_shadow_bind(e,pipeline)) { fprintf(stderr,"bind failed\n"); exit(2); }
        [e endEncoding];       // lifetime only: nothing is traced
        if (grab) for (int i = 0; i < 2; ++i) first[i] = last_tables->table[i];
        last_tables = nil;
        cmd = nil;
    }
    return mine;
}
int main(void) {
    @autoreleasepool {
        mtl = MTLCreateSystemDefaultDevice();
        if (!mtl || !mtl.supportsRaytracingFromRender) { puts("SKIP: no ray tracing from render"); return 3; }
        NSError *error = nil;
        id<MTLLibrary> library = [mtl newLibraryWithSource:@
            "#include <metal_stdlib>\n#include <metal_raytracing>\nusing namespace metal; using namespace metal::raytracing;\n"
            "[[intersection(triangle,triangle_data,instancing)]] bool cut(uint p [[primitive_id]],constant uchar *a [[buffer(0)]]) { return a[p]>3; }\n"
            "vertex float4 v(uint i [[vertex_id]]) { return float4(i==1?3:-1,i==2?3:-1,0,1); }\n"
            "fragment float4 f(float4 p [[position]],instance_acceleration_structure s [[buffer(11)]],\n"
            " intersection_function_table<triangle_data,instancing> t [[buffer(13)]]) {\n"
            " ray r; r.origin=float3(p.xy,0); r.direction=float3(0,0,1); r.min_distance=0; r.max_distance=9;\n"
            " intersector<triangle_data,instancing> q; return q.intersect(r,s,0xff,t).distance; }\n" options:nil error:&error];
        filter = [library newFunctionWithName:@"cut"];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"v"];
        d.fragmentFunction = [library newFunctionWithName:@"f"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.fragmentLinkedFunctions = [MTLLinkedFunctions new];
        d.fragmentLinkedFunctions.functions = @[filter];
        id<MTLRenderPipelineState> pipeline = [mtl newRenderPipelineStateWithDescriptor:d error:&error];
        if (!pipeline) { fprintf(stderr,"%%s\n",error.description.UTF8String); return 2; }
        empty_atlas = [mtl newBufferWithLength:16 options:MTLResourceStorageModeShared];
        scene = [mtl newAccelerationStructureWithSize:65536];
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
        t.usage = MTLTextureUsageRenderTarget; t.storageMode = MTLStorageModePrivate;
        id<MTLTexture> target = [mtl newTextureWithDescriptor:t];
        id<MTLCommandQueue> queue = [mtl newCommandQueue];
        id<MTLCommandBuffer> one = frame(queue,pipeline,target,1), two = frame(queue,pipeline,target,0);
        int during = (first[0] != nil)+(first[1] != nil);
        [one commit]; [two commit];
        [one waitUntilCompleted]; [two waitUntilCompleted];
        one = two = nil;
        for (int i = 0; i < 200 && (first[0] || first[1]); ++i) usleep(5000);   // completion handlers return
        printf("%%d %%d\n",during,(first[0] != nil)+(first[1] != nil));
    }
    return 0;
}
'''


def run(body):
    # Expose the tables the call bound, so the test can watch them with weak references.
    body = body.replace('int rt_shadow_bind(', 'static __strong RTShadowTables *last_tables;\nstatic int rt_shadow_bind(', 1)
    body, count = re.subn(r'\n    return 1;\n\}', '\n    last_tables = tables;\n    return 1;\n}', body)
    assert count == 1, 'rt_shadow_bind end moved'
    with tempfile.TemporaryDirectory(prefix='rt-shadow-table-') as directory:
        exe = Path(directory) / 'table'
        subprocess.run(['clang', '-fobjc-arc', '-fmodules', '-Wall', '-Werror', '-Wno-unused-variable', '-x', 'objective-c', '-',
                        '-framework', 'Metal', '-framework', 'Foundation', '-o', exe], input=HARNESS % body, text=True, check=True)
        result = subprocess.run([exe], capture_output=True, text=True)
    if result.returncode == 3:
        print(result.stdout.strip())
        sys.exit(3)
    assert not result.returncode, result.stderr
    return tuple(map(int, result.stdout.split()))


source = (ROOT / 'rt_shadow.m').read_text()
parts = [re.search(pattern, source, re.M | re.S) for pattern in
         (r'^@interface RTShadowTables.*?^@implementation RTShadowTables\n@end\n', r'^int rt_shadow_bind\(.*?^\}')]
assert all(parts), 'RTShadowTables or rt_shadow_bind moved'
body = '\n'.join(p[0] for p in parts)
fixed = run(body)
control = run(HOLD.sub('', body))
print(f'first-frame tables alive while in flight / after: {fixed[0]}/2, {fixed[1]}/2; hold removed: {control[0]}/2')
sys.exit(0 if fixed == (2, 0) and control[0] == 0 else 1)
