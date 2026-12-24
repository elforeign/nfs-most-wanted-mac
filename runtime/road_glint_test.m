// The production worldreflect t0 pair on a flat road (road_glint_test.py builds and runs it, and states the numbers).
#import <Metal/Metal.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../host/shaders/sm_translate.h"
#include "road_glint_compat.inc"
#include "road_glint.h"
enum { W = 160, H = 90, STEPS = 18 };
#define SEGMENT 9.0f                    // road mesh vertex spacing, metres
static id<MTLDevice> gpu;
static id<MTLCommandQueue> queue;
static id<MTLTexture> flat(float r, float g, float b, float a) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:1 height:1 mipmapped:NO];
    id<MTLTexture> t = [gpu newTextureWithDescriptor:d];
    float v[4] = {r, g, b, a};
    [t replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:v bytesPerRow:16];
    return t;
}
static char *source(const char *dir, const char *name) {
    char path[2048]; snprintf(path, sizeof path, "%s/%s", dir, name);
    FILE *f = fopen(path, "rb"); if (!f) exit(3);
    static uint32_t words[4096]; size_t n = fread(words, 4, 4096, f); fclose(f);
    SmOptions o; sm_default_options(&o); SmResult r = {0};
    if (sm_translate(words, n, &o, &r)) { fprintf(stderr, "translate: %s\n", r.error); exit(2); }
    char *s = strdup(r.msl); sm_result_free(&r); return s;
}
static id<MTLFunction> function(const char *msl) {
    NSError *e = nil; id<MTLLibrary> l = [gpu newLibraryWithSource:@(msl) options:nil error:&e];
    if (!l) { fprintf(stderr, "compile: %s\n", e.localizedDescription.UTF8String); exit(2); }
    return [l newFunctionWithName:@"sm_main"];
}
static id<MTLRenderPipelineState> pipeline(const char *vs, const char *ps) {
    MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
    for (int i = 0; i < 5; ++i) { v.attributes[i].format = MTLVertexFormatFloat4; v.attributes[i].offset = i * 16; v.attributes[i].bufferIndex = 0; }
    v.layouts[0].stride = 80;
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = function(vs); p.fragmentFunction = function(ps); p.vertexDescriptor = v;
    p.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    NSError *e = nil; id<MTLRenderPipelineState> r = [gpu newRenderPipelineStateWithDescriptor:p error:&e];
    if (!r) { fprintf(stderr, "pipeline: %s\n", e.localizedDescription.UTF8String); exit(2); }
    return r;
}
static void vec(float *v, float x, float y, float z, float w) { v[0] = x; v[1] = y; v[2] = z; v[3] = w; }
static float glint_colour = 1.0f;
// The road behind the car: mean of the lower left of the picture. at: camera travel, metres. shade: <0 no mask, else visibility.
static float road(id<MTLRenderPipelineState> pso, float at, float segment, float shade) {
    const float eye[3] = {0, -at, 2.0f}, px = 0.926f, py = 1.503f, s = sinf(0.17f), k = cosf(0.17f);
    const float axis[3][3] = {{-1, 0, 0}, {0, -s, k}, {0, -k, -s}};             // right, up, forward (-y, toward the sun)
    float c[32][4] = {{0}}, scale[3] = {px, py, 1};
    for (int r = 0; r < 4; ++r) for (int i = 0; i < 3; ++i) c[r][i] = axis[r < 2 ? r : 2][i] * (r < 2 ? scale[r] : 1);
    for (int r = 0; r < 4; ++r) c[r][3] = -(c[r][0] * eye[0] + c[r][1] * eye[1] + c[r][2] * eye[2]) - (r == 2 ? 0.5f : 0);
    vec(c[4], .22f, .237f, .263f, 4); vec(c[5], .066f, -.475f, .878f, 0);           // ambient, light
    vec(c[8], 13603, 8480, 4172, 0); vec(c[11], 1, 1, 0, 10); vec(c[12], 4, 0, 0, 0); // fog
    vec(c[13], eye[0], eye[1], eye[2], 0);
    int rows = (int)lroundf(90 / segment) + 1;
    float *v = calloc(rows * 2 * 20, 4); uint32_t *index = calloc(rows * 6, 4); int n = 0;
    for (int r = 0; r < rows; ++r) for (int x = 0; x < 2; ++x) {
        float *p = v + (r * 2 + x) * 20;
        vec(p, x ? 6 : -6, 18 - r * segment, 0, 1); vec(p + 4, 0, 0, 1, 0); vec(p + 8, 1, 1, 1, 1); vec(p + 12, 0, 0, 0, 1); vec(p + 16, 1, 0, 0, 1);
    }
    for (int r = 0; r + 1 < rows; ++r) { uint32_t b = r * 2, q[6] = {b, b + 1, b + 2, b + 1, b + 3, b + 2}; memcpy(index + n, q, sizeof q); n += 6; }
    float pc[8][4] = {{.532f, .477f, .452f, 1}, {.58f * glint_colour, .52f * glint_colour, .41f * glint_colour, 0}, {11, 0, 0, 0}};
    float m[16][4] = {{0}};
    for (int i = 0; i < 4; ++i) m[1 + i][i] = 1;
    m[5][0] = W; m[5][1] = H; m[5][2] = 1; m[5][3] = shade < 0 ? 0 : 1;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:W height:H mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> out = [gpu newTextureWithDescriptor:d], mask = [gpu newTextureWithDescriptor:d];
    static float image[H][W][4];
    for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) {                   // depth of the road at the pixel
        float ny = 1 - (y + .5f) / H * 2, z = ny / py * axis[1][2] + axis[2][2];
        image[y][x][0] = shade; image[y][x][2] = z < -1e-3f ? eye[2] / -z : 0; image[y][x][3] = 1;
    }
    [mask replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:image bytesPerRow:W * 16];
    static id<MTLTexture> tex[4]; static id<MTLSamplerState> smp;
    if (!smp) {
        smp = [gpu newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        tex[0] = flat(.35f, .35f, .35f, 1); tex[1] = flat(.5f, .5f, 1, 1); tex[2] = flat(.2f, .2f, .2f, 1); tex[3] = flat(0, 0, 0, 1);
    }
    MTLTextureDescriptor *a = [d copy]; a.textureType = MTLTextureType2DArray; a.width = a.height = 1;
    id<MTLTexture> ripples = [gpu newTextureWithDescriptor:a];
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = out; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:pass];
    static const int zero[64]; float psize[16] = {0};
    [e setRenderPipelineState:pso];
    [e setVertexBuffer:[gpu newBufferWithBytes:v length:rows * 160 options:0] offset:0 atIndex:0];
    [e setVertexBytes:c length:sizeof c atIndex:16]; [e setVertexBytes:zero length:256 atIndex:17]; [e setVertexBytes:zero length:256 atIndex:18]; [e setVertexBytes:psize length:64 atIndex:19];
    [e setFragmentBytes:pc length:sizeof pc atIndex:0]; for (int i = 1; i < 4; ++i) [e setFragmentBytes:zero length:256 atIndex:i];
    [e setFragmentBytes:m length:sizeof m atIndex:4];
    for (int i = 0; i < 4; ++i) { [e setFragmentTexture:tex[i] atIndex:i]; [e setFragmentSamplerState:smp atIndex:i]; }
    [e setFragmentTexture:mask atIndex:13]; [e setFragmentTexture:ripples atIndex:15];
    [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:n indexType:MTLIndexTypeUInt32 indexBuffer:[gpu newBufferWithBytes:index length:n * 4 options:0] indexBufferOffset:0];
    [e endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
    if (cmd.status != MTLCommandBufferStatusCompleted) { fprintf(stderr, "render: %s\n", cmd.error.localizedDescription.UTF8String); exit(2); }
    [out getBytes:image bytesPerRow:W * 16 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
    free(v); free(index);
    float sum = 0; int count = 0;
    for (int y = 72; y < H; ++y) for (int x = 40; x < 120; ++x) { sum += image[y][x][1]; ++count; }
    return sum / count;
}
static void series(id<MTLRenderPipelineState> pso, float segment, float *out) { for (int i = 0; i < STEPS; ++i) out[i] = road(pso, i * SEGMENT / STEPS, segment, -1); }
static float swing(const float *v) { float lo = v[0], hi = v[0]; for (int i = 1; i < STEPS; ++i) { lo = fminf(lo, v[i]); hi = fmaxf(hi, v[i]); } return hi / lo - 1; }
static float off(const float *v, const float *ref) { float worst = 0; for (int i = 0; i < STEPS; ++i) worst = fmaxf(worst, fabsf(v[i] / ref[i] - 1)); return worst; }

int main(int argc, char **argv) {
    @autoreleasepool {
        gpu = MTLCreateSystemDefaultDevice(); if (!gpu) return 77;
        queue = [gpu newCommandQueue];
        const char *dir = argv[1], *mutant = argc > 2 ? argv[2] : "";
        char *vs = ripple_vs_patch(source(dir, "t0_world_reflect_noshadow_2_0_p0_vs_1_1.bin")), *ps = ripple_ps_patch(source(dir, "t0_world_reflect_noshadow_2_0_p0_ps_2_0.bin"));
        id<MTLRenderPipelineState> game = pipeline(vs, ps);
        if (strcmp(mutant, "eye")) vs = road_eye_patch(vs);
        if (strcmp(mutant, "shade")) ps = road_glint_patch(ps);
        id<MTLRenderPipelineState> port = pipeline(vs, ps);
        float exact[STEPS], now[STEPS]; series(game, .25f, exact); series(port, SEGMENT, now);
        float shaded = road(port, 0, SEGMENT, 0), lit = road(port, 0, SEGMENT, 1), open = road(port, 0, SEGMENT, -1);
        glint_colour = 0; float none = road(port, 0, SEGMENT, -1);
        printf("road glint: swing over one road segment %.3f (exact %.3f), worst error to a 0.25 m mesh %.3f; glint left in shade %.3f, in sun %.3f\n",
               swing(now), swing(exact), off(now, exact), (shaded - none) / (open - none), (lit - none) / (open - none));
        return !(open > none * 1.02f && swing(now) < .02f && off(now, exact) < .01f && fabsf(shaded / none - 1) < .001f && fabsf(lit / open - 1) < .001f);
    }
}
