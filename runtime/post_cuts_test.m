// Held production curve + treatment inputs; max stored code delta <=1,
// exact final alpha, 1x/2x samples, and a deliberately wrong equal-weight kernel.
// Observed final max codes RGBA8/16F: 0/1; broken weights: 68/542 (exit 1).
// Curve max: 0/1; broken 176/2048. AO: 13,824 identical On/Off bytes.
// Production entry: 6 same-frame depth preparations / 0 failures / exit 0.
// Serial-cache control On and Off: 1 preparation / 5 failures / exit 1;
// the prior direct-preparation harness passed that mutation (exit 0).
// Split/partial: all channels identical; nonempty reuse/proof retain stores.
// Folded AO: 13,824 exact mask bytes with 3 standalone depth passes vs 6.
// Half-smoke composite: 75,264 SDR and 75,264 EDR pixels, byte-exact.
// Wrong AO gather order changes 12,804/16,030 pixels (exit 1 vs 0).
// New cuts: ten 3440x2160 2x held SDR/EDR frames, 74,304,000 pixels,
// changed=0/max=0. Wrong >0.25 blur threshold: eight equality failures,
// SDR frame 1 changed=1,250,528/max=53; EDR changed=1,423,804/max=14,006
// stored half-bit codes (exit 1). Fourteen kernels + twelve quad copies exact;
// four mip/array-slice/partial/view cases retain every other subresource.
// At 4K 2x BGRA8, the 21-tap shader with resolve on store scores max 0/1/1/1/1
// across five cases (exit 0). The 20-tap control scores 0/13/45/43/46 (exit 1).
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "post_cuts.h"
#include "blackbox_render.h"
void blackbox_render_host(uint64_t serial,uint32_t id) { (void)serial;(void)id; }
#include "shader.inc"
#include "load.inc"
#include "destination.inc"
static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLSamplerState> sampler;
static int failures;
#define CHECK(x) do{if(!(x)){++failures;fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#x);}}while(0)
static id<MTLLibrary> library(NSString *s) {
    NSError *error=nil;id<MTLLibrary> l=[device newLibraryWithSource:s options:nil error:&error];
    if(!l){fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);exit(2);}return l;
}
static id<MTLRenderPipelineState> pipeline(id<MTLLibrary> l,NSString *vs,NSString *fs,MTLPixelFormat f,unsigned samples) {
    MTLRenderPipelineDescriptor *d=[MTLRenderPipelineDescriptor new];d.vertexFunction=[l newFunctionWithName:vs];d.fragmentFunction=[l newFunctionWithName:fs];d.colorAttachments[0].pixelFormat=f;d.rasterSampleCount=samples;
    NSError *error=nil;id<MTLRenderPipelineState> p=[device newRenderPipelineStateWithDescriptor:d error:&error];
    if(!p){fprintf(stderr,"%s\n",error.localizedDescription.UTF8String);exit(2);}return p;
}
static id<MTLTexture> texture(MTLPixelFormat f,unsigned w,unsigned h,unsigned samples) {
    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    d.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;
    d.storageMode=samples>1?MTLStorageModePrivate:MTLStorageModeShared;
    if(samples>1){d.textureType=MTLTextureType2DMultisample;d.sampleCount=samples;}
    return [device newTextureWithDescriptor:d];
}
static unsigned bytes(MTLPixelFormat f){return f==MTLPixelFormatRGBA16Float?8:4;}
static void fill(id<MTLTexture> t,int kind) {
    unsigned b=bytes(t.pixelFormat),w=(unsigned)t.width,h=(unsigned)t.height;
    void *data=malloc(w*h*b);
    for(unsigned y=0;y<h;y++)for(unsigned x=0;x<w;x++)for(unsigned c=0;c<4;c++) {
        // Gradients, isolated bright pixels, checkerboard, deterministic noise,
        // borders and saturated HDR values in the same held input.
        uint32_t hash=(x*1973u+y*9277u+c*26699u)^0xabcdefu;hash^=hash>>16;hash*=0x27d4eb2du;hash^=hash>>15;
        float v=(hash&1023)/1023.f;
        switch((x/64)%5){case 0:v=(float)y/(h-1);break;case 1:v=((x+y)&1)?1:0;break;case 2:v=(x%31==0&&y%29==0)?1:0;break;default:break;}
        if(!x||!y||x==w-1||y==h-1)v=1;
        if(kind==1 && c<3)v*=t.pixelFormat==MTLPixelFormatRGBA16Float?3.5f:.8f;
        if(kind==2)v=c==0?.42f:c==1?0:c==2?1:.2f; // vignette
        if(kind==3)v=0; // no bloom
        unsigned i=(y*w+x)*4+c;
        if(b==8)((__fp16*)data)[i]=v;else ((uint8_t*)data)[i]=(uint8_t)lroundf(v*255);
    }
    [t replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:data bytesPerRow:w*b];free(data);
}
static void finish(id<MTLCommandBuffer> cb){[cb commit];[cb waitUntilCompleted];if(cb.status==MTLCommandBufferStatusError){fprintf(stderr,"%s\n",cb.error.localizedDescription.UTF8String);exit(2);}}
static id<MTLTexture> curve(id<MTLLibrary> l,id<MTLTexture> src) {
    id<MTLTexture> dst=texture(src.pixelFormat,320,180,1);
    id<MTLCommandBuffer> cb=[queue commandBuffer];MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture=dst;rp.colorAttachments[0].loadAction=MTLLoadActionDontCare;rp.colorAttachments[0].storeAction=MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:rp];
    [e setRenderPipelineState:pipeline(l,@"vs_full",@"fs_tdown",src.pixelFormat,1)];
    float k[132]={0};k[128]=4;k[129]=4;k[130]=1.f/960;k[131]=1.f/540;
    [e setFragmentTexture:src atIndex:0];[e setFragmentSamplerState:sampler atIndex:0];[e setFragmentBytes:k length:sizeof k atIndex:0];[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];finish(cb);return dst;
}
typedef struct {float coeffs[4][4],b[4],blur[4],dof[4],misc[4],zr[4],tp[4],rx[4];} VT;
static unsigned held_width=3840,held_height=2160;
static int held_case=-1;
static int held_resolve_separately;
static int held_taps=21;
static id<MTLTexture> treatment(id<MTLLibrary> l,id<MTLTexture> scene,id<MTLTexture> tone,id<MTLTexture> vig,id<MTLTexture> zero,id<MTLTexture> depth,unsigned samples,int on) {
    MTLPixelFormat f=scene.pixelFormat;id<MTLTexture> dst=texture(f,held_width,held_height,1),ms=samples>1?texture(f,held_width,held_height,samples):nil;
    fill(dst,3);
    id<MTLCommandBuffer> cb=[queue commandBuffer];
    // Seed all MS samples too: the Off load has a valid, unrelated prior target.
    if(ms){MTLRenderPassDescriptor *seed=[MTLRenderPassDescriptor renderPassDescriptor];seed.colorAttachments[0].texture=ms;seed.colorAttachments[0].loadAction=MTLLoadActionClear;seed.colorAttachments[0].clearColor=MTLClearColorMake(.19,.37,.61,.83);seed.colorAttachments[0].storeAction=MTLStoreActionStore;[[cb renderCommandEncoderWithDescriptor:seed] endEncoding];}
    MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];rp.colorAttachments[0].texture=ms?:dst;rp.colorAttachments[0].loadAction=on?final_load(0,0,0,held_width,held_height,ms?:dst):MTLLoadActionLoad;
    rp.colorAttachments[0].storeAction=ms && !held_resolve_separately?MTLStoreActionStoreAndMultisampleResolve:MTLStoreActionStore;
    if(ms && !held_resolve_separately)rp.colorAttachments[0].resolveTexture=dst;
    id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:rp];[e setRenderPipelineState:pipeline(l,@"vs_full",@"fs_vt",f,samples)];
    VT k={0};k.coeffs[0][0]=.72f;k.coeffs[1][0]=.25f;k.coeffs[2][0]=.10f;k.coeffs[3][0]=.03f;k.misc[0]=.87f;k.misc[1]=.1f;k.misc[2]=1.13f;k.misc[3]=1;k.dof[3]=held_taps;k.zr[0]=.5;k.zr[1]=1000;k.tp[3]=4;
    if(held_case>=0){
        k.b[0]=-.005f;k.b[1]=-.003f;k.b[2]=.005f;k.b[3]=.003f;
        // Stopped, slow, fast, DOF and deband: mixed exact-zero/nonzero masks.
        k.blur[0]=held_case==0?-1:held_case==1?-.3f:.05f;
        k.blur[1]=held_case==0?0:.1f;k.zr[2]=held_case==3;
        k.dof[0]=3;k.dof[1]=1;k.dof[2]=.1f;
        k.rx[2]=held_case==4?.015f:0;k.rx[3]=24;
    }
    [e setFragmentBytes:&k length:sizeof k atIndex:0];
    [e setFragmentTexture:scene atIndex:0];[e setFragmentTexture:tone atIndex:1];[e setFragmentTexture:vig atIndex:2];[e setFragmentTexture:zero atIndex:3];[e setFragmentTexture:zero atIndex:4];[e setFragmentTexture:depth atIndex:5];[e setFragmentTexture:zero atIndex:6];
    [e setFragmentSamplerState:sampler atIndex:0];[e setFragmentSamplerState:sampler atIndex:1];[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];
    if(ms && held_resolve_separately) {
        rp.colorAttachments[0].loadAction=MTLLoadActionLoad;
        rp.colorAttachments[0].storeAction=MTLStoreActionStoreAndMultisampleResolve;
        rp.colorAttachments[0].resolveTexture=dst;
        [[cb renderCommandEncoderWithDescriptor:rp] endEncoding];
    }
    finish(cb);return dst;
}
static unsigned compare(id<MTLTexture> a,id<MTLTexture> b,const char *label,int alpha_exact) {
    unsigned w=(unsigned)a.width,h=(unsigned)a.height,bp=bytes(a.pixelFormat),max=0,alpha=0;void *av=malloc(w*h*bp),*bv=malloc(w*h*bp);
    [a getBytes:av bytesPerRow:w*bp fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];[b getBytes:bv bytesPerRow:w*bp fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    for(unsigned i=0;i<w*h*4;i++){int x=bp==8?((uint16_t*)av)[i]:((uint8_t*)av)[i],y=bp==8?((uint16_t*)bv)[i]:((uint8_t*)bv)[i];unsigned d=(unsigned)abs(x-y);if(d>max)max=d;if(i%4==3&&d)++alpha;}
    printf("%s max_code=%u alpha_differences=%u pixels=%u\n",label,max,alpha,w*h);CHECK(max<=1);if(alpha_exact)CHECK(alpha==0);free(av);free(bv);return max;
}
// Held split/partial target: preserve pixels outside the submitted rectangle.
static void bounded_view(id<MTLLibrary> lib,MTLPixelFormat format,int split) {
    id<MTLTexture> src=texture(format,64,48,1);fill(src,0);
    id<MTLTexture> outputs[2];
    for(unsigned on=0;on<2;++on){
        id<MTLTexture> dst=outputs[on]=texture(format,96,64,1);fill(dst,1);
        id<MTLCommandBuffer> cb=[queue commandBuffer];MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture=dst;
        rp.colorAttachments[0].loadAction=on?final_load(split,0,0,64,48,dst):MTLLoadActionLoad;
        CHECK(rp.colorAttachments[0].loadAction==MTLLoadActionLoad);
        rp.colorAttachments[0].storeAction=MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:rp];
        [e setRenderPipelineState:pipeline(lib,@"vs_full",@"fs_tdown",format,1)];
        uint32_t rect[4]={16,8,64,48};x_destination(e,rect);
        float k[132]={0};k[128]=4;k[129]=4;k[130]=1.f/64;k[131]=1.f/48;
        [e setFragmentTexture:src atIndex:0];[e setFragmentSamplerState:sampler atIndex:0];[e setFragmentBytes:k length:sizeof k atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];finish(cb);
    }
    compare(outputs[0],outputs[1],split?"split target":"partial target",1);
}
// Execute the production AO descriptor and depth-preparation functions.
static id<MTLDevice> mtl;
static id<MTLCommandBuffer> cmd;
static id<MTLRenderCommandEncoder> enc;
typedef struct {id<MTLTexture> tex,ms;} RenderTex;
static RenderTex ssao_mask,ssao_reference_mask,ssao_cpu_reference_mask;
static id<MTLTexture> ssao_half_depth,ssao_depth;
static int ssao_reference_record,ssao_cpu_reference_record,proof_mode;
static uint64_t ssao_half_serial,ssao_cleared,ssao_serial=1,frame_serial=1;
static unsigned pending_ops,enc_samples,observed_depth_cuts,observed_ms_cuts;
static id ssao_rec,ssao_reference_rec,ssao_cpu_reference_rec;
static int ssao_cpu_diag;
static int coverage_fold;
static uint64_t ssao_diag_replay_ns;
static struct {int unused;} ssao_eb,ssao_reference_eb,ssao_cpu_reference_eb;
static uint64_t host_ticks(void){CHECK(0);return 0;}
static int x360_post_ssao_enabled(void){return 1;}
static int render_ao_fold_enabled(void){return coverage_fold;}
static unsigned depth_prepares,replay_phase,replayed;
static id<MTLRenderPipelineState> coverage_pipeline;
static id<MTLDepthStencilState> coverage_depth_state;
static void observe_depth_prepare(void){++depth_prepares;}
// Fixture recorder: submit held geometry through the production replay hook.
static void rt_render_list_replay(id rec,id<MTLRenderCommandEncoder> e){
    (void)rec;
    if(pending_ops){
        [e setRenderPipelineState:coverage_pipeline];[e setDepthStencilState:coverage_depth_state];
        [e setFragmentBytes:&replay_phase length:sizeof replay_phase atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];++replayed;
    }
    pending_ops=0;
}
static void lamprec_replay(id rec,id<MTLRenderCommandEncoder> e){
    (void)rec;[e setRenderPipelineState:coverage_pipeline];[e setDepthStencilState:coverage_depth_state];
    [e setFragmentBytes:&replay_phase length:sizeof replay_phase atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}
static int gpt_on,pass_dirty;
static struct {int unused;} eb;
static int ssao_proof(void){return proof_mode;}
static unsigned rt_render_list_ops(id x){(void)x;return pending_ops;}
static RenderTex *ssao_target(void){return ssao_cpu_reference_record?&ssao_cpu_reference_mask:ssao_reference_record?&ssao_reference_mask:&ssao_mask;}
static void end_pass(void){if(enc){[enc endEncoding];enc=nil;}}
static void ensure_cmd(void){}
#define gpt_render_auto(...) ((void)0)
#define gpt_name(...) ((void)0)
static id<MTLRenderPipelineState> pipeline_build(MTLRenderPipelineDescriptor *d,const char *name,NSError **error){(void)name;return [mtl newRenderPipelineStateWithDescriptor:d error:error];}
static id<MTLLibrary> pipeline_library_source(NSString *source,const char *name,NSError **error){(void)name;return [mtl newLibraryWithSource:source options:nil error:error];}
static void observe_coverage(MTLRenderPassDescriptor *rp,int allow_cuts,int fused){
    unsigned cuts=allow_cuts?post_cuts_ao(proof_mode,ssao_target()==&ssao_mask,ssao_cleared==frame_serial,pending_ops==0):0;
    CHECK(rp.depthAttachment.storeAction==((fused||(cuts&POST_CUTS_AO_DEPTH))?MTLStoreActionDontCare:MTLStoreActionStore));
    if(fused){CHECK(rp.depthAttachment.loadAction==MTLLoadActionDontCare);CHECK(!!rp.depthAttachment.texture==!!pending_ops);}
    CHECK(rp.colorAttachments[0].storeAction==((cuts&POST_CUTS_AO_MS)?MTLStoreActionMultisampleResolve:MTLStoreActionStoreAndMultisampleResolve));
    observed_depth_cuts+=rp.depthAttachment.storeAction==MTLStoreActionDontCare;
    observed_ms_cuts+=rp.colorAttachments[0].storeAction==MTLStoreActionMultisampleResolve;
}
#include "coverage.inc"
static int coverage_proof(const char *path){
    mtl=device;ssao_mask.tex=texture(MTLPixelFormatR8Unorm,64,36,1);ssao_mask.ms=texture(MTLPixelFormatR8Unorm,64,36,4);
    ssao_half_depth=texture(MTLPixelFormatDepth16Unorm,64,36,4);
    ssao_cpu_reference_mask.tex=texture(MTLPixelFormatR8Unorm,64,36,1);
    ssao_cpu_reference_mask.ms=texture(MTLPixelFormatR8Unorm,64,36,4);
    id<MTLTexture> z=texture(MTLPixelFormatDepth32Float,128,72,1);
    NSString *s=@"#include <metal_stdlib>\nusing namespace metal;\n"
    "vertex float4 v(uint v [[vertex_id]]) {float2 p=float2((v<<1)&2,v&2);return float4(p*float2(2,-2)+float2(-1,1),0,1);}\n"
    "struct O {float r [[color(0)]];float z [[depth(any)]];};\n"
    "fragment O f(float4 p [[position]],uint s [[sample_id]],constant uint &phase [[buffer(0)]]) {if((uint(p.x)+3*uint(p.y)+s+phase)%5<2)discard_fragment();return {0,0.3+0.12*s};}\n";
    id<MTLLibrary> l=library(s);MTLRenderPipelineDescriptor *pd=[MTLRenderPipelineDescriptor new];pd.vertexFunction=[l newFunctionWithName:@"v"];pd.fragmentFunction=[l newFunctionWithName:@"f"];pd.colorAttachments[0].pixelFormat=MTLPixelFormatR8Unorm;pd.depthAttachmentPixelFormat=MTLPixelFormatDepth16Unorm;pd.rasterSampleCount=4;
    pd.colorAttachments[0].blendingEnabled=YES;pd.colorAttachments[0].sourceRGBBlendFactor=pd.colorAttachments[0].destinationRGBBlendFactor=MTLBlendFactorZero;
    NSError *err=nil;id<MTLRenderPipelineState> p=[device newRenderPipelineStateWithDescriptor:pd error:&err];CHECK(p!=nil);
    MTLDepthStencilDescriptor *dd=[MTLDepthStencilDescriptor new];dd.depthCompareFunction=MTLCompareFunctionLessEqual;dd.depthWriteEnabled=NO;id<MTLDepthStencilState> ds=[device newDepthStencilStateWithDescriptor:dd];
    coverage_pipeline=p;coverage_depth_state=ds;ssao_depth=z;
    FILE *out=fopen(path,"wb");CHECK(out!=NULL);
    // Empty -> incremental draws -> further incremental draws, each against
    // changed depth: a discarded nonempty mask cannot be rebuilt from new depth.
    for(unsigned phase=0;phase<6;++phase){
        proof_mode=phase==4;
        ssao_cpu_reference_rec=phase==3?@1:nil;
        if(phase==3)proof_mode=1;
        pending_ops=phase!=0;
        float depth[128*72];for(unsigned i=0;i<128*72;++i)depth[i]=.25f+((i+phase)%7)*.1f;
        [z replaceRegion:MTLRegionMake2D(0,0,128,72) mipmapLevel:0 withBytes:depth bytesPerRow:128*4];
        if(phase==5)ssao_cleared=0; // split/partial calls cannot enable cuts, even on first use
        cmd=[queue commandBuffer];replay_phase=phase;
        CHECK(render_ssao_coverage(z,phase<5)==ssao_mask.tex);
        CHECK(depth_prepares==(coverage_fold?(phase<3?0:phase-2):phase+1));
        CHECK(pending_ops==0);CHECK(frame_serial==1);finish(cmd);
        uint8_t values[64*36];[ssao_target()->tex getBytes:values bytesPerRow:64 fromRegion:MTLRegionMake2D(0,0,64,36) mipmapLevel:0];
        if(phase==0)for(unsigned i=0;i<sizeof values;++i)CHECK(values[i]==255);
        fwrite(values,1,sizeof values,out);
    }
    fclose(out);CHECK(replayed==5);CHECK(observed_depth_cuts==(coverage_fold?3:post_cuts_enabled()?2:0));CHECK(observed_ms_cuts==(post_cuts_enabled()?1:0));
    printf("AO coverage: %u bytes, depth_cuts=%u ms_cuts=%u depth_prepares=%u calls=6 failures=%d\n",6*64*36,observed_depth_cuts,observed_ms_cuts,depth_prepares,failures);return failures?1:0;
}

// The complete production quad submission, with only cache/diagnostic fixtures.
static int float_scene_on=1,diag_on,blit_pipelines;
static id<MTLLibrary> blit_lib;
static id<MTLRenderPipelineState> blit_pso;
static id<MTLSamplerState> blit_linear,blit_point;
static MTLLoadAction quad_expected;
static void observe_quad(MTLRenderPassDescriptor *rp){CHECK(rp.colorAttachments[0].loadAction==quad_expected);CHECK(rp.colorAttachments[0].storeAction==MTLStoreActionStore);}
static void *map_get(int *m,uint64_t key){return NULL;}
static void map_put(int *m,uint64_t key,id p){}
static uint32_t mipdim(uint32_t v,uint32_t n){return v>>n?v>>n:1;}
static void diag_event(const char *f,...){}
#include "quad.inc"

static unsigned exact_compare(id<MTLTexture> a,id<MTLTexture> b,const char *label,int expect_difference){
    unsigned w=(unsigned)a.width,h=(unsigned)a.height,bp=bytes(a.pixelFormat),changed=0,max=0;
    uint8_t *av=malloc(w*h*bp),*bv=malloc(w*h*bp);
    [a getBytes:av bytesPerRow:w*bp fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    [b getBytes:bv bytesPerRow:w*bp fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    for(unsigned i=0;i<w*h;++i){int different=0;for(unsigned c=0;c<4;++c){unsigned j=i*4+c;int x=bp==8?((uint16_t*)av)[j]:av[j],y=bp==8?((uint16_t*)bv)[j]:bv[j];unsigned d=abs(x-y);different|=d!=0;if(d>max)max=d;}changed+=different;}
    printf("%s byte_equal=%s changed_pixels=%u max_code=%u pixels=%u\n",label,changed?"no":"yes",changed,max,w*h);
    if(expect_difference)CHECK(changed>0);CHECK(changed==0);
    free(av);free(bv);return changed;
}
#include "ao_composite.inc"
static int ao_composite_proof(int broken) {
    enum { w=384, h=196, hw=w/2, hh=h/2 };
    id<MTLTexture> z=texture(MTLPixelFormatDepth32Float,w,h,1);
    id<MTLTexture> hz=texture(MTLPixelFormatDepth32Float,hw,hh,1);
    id<MTLTexture> ao=texture(MTLPixelFormatRG16Float,hw,hh,1);
    id<MTLTexture> mask=texture(MTLPixelFormatR8Unorm,hw,hh,1);
    id<MTLTexture> smoke=texture(MTLPixelFormatBGRA8Unorm,hw,hh,1);
    float full[w*h],half[hw*hh];
    __fp16 amb[hw*hh][2];
    uint8_t cov[hw*hh],layer[hw*hh][4];
    MTLRegion small=MTLRegionMake2D(0,0,hw,hh);
    for(unsigned y=0;y<h;++y)for(unsigned x=0;x<w;++x)
        full[y*w+x]=y<12?1.0f:x<171?.9500f+(x%5)*.0001f:.9900f+(y%7)*.00015f;
    for(unsigned y=0;y<hh;++y)for(unsigned x=0;x<hw;++x) {
        unsigned i=y*hw+x;
        float d=full[2*y*w+2*x];
        half[i]=d;amb[i][0]=x<38||y>82?0.0f:((7*x+3*y)%11)*.012f;
        amb[i][1]=100.0f/(1000.0f-d*999.9f)+(int)(x%3)*.005f;
        cov[i]=(x+3*y)%19<2?120:255;
        // Include a transparent footprint and a colour-only texel. The smoke
        // fast path must keep RGB even when alpha quantizes to zero.
        unsigned a=x>61&&x<152&&y<70?(x+y)%128:0;
        layer[i][0]=a/2;layer[i][1]=a/3;layer[i][2]=x==76&&y==71?1:a/4;layer[i][3]=a;
    }
    [z replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:full bytesPerRow:w*sizeof(float)];
    [hz replaceRegion:small mipmapLevel:0 withBytes:half bytesPerRow:hw*sizeof(float)];
    [ao replaceRegion:small mipmapLevel:0 withBytes:amb bytesPerRow:hw*sizeof(*amb)];
    [mask replaceRegion:small mipmapLevel:0 withBytes:cov bytesPerRow:hw];
    [smoke replaceRegion:small mipmapLevel:0 withBytes:layer bytesPerRow:hw*sizeof(*layer)];
    id<MTLLibrary> lib=library([NSString stringWithFormat:@"%s%s%s%s%s%s",
        x360_src,ssao_src,soft_half_up_msl,ssao_smoke_src,ssao_fold_src,ssao_fold_broken_src]);
    float k[20]={1,1,.1f,1000,1.f/w,1.f/h,.25f,.25f,0,0,1,1,.5f/w,.5f/h,1-.5f/w,1-.5f/h,.75f,.08f};
    for(int hdr=0;hdr<2;++hdr){
        MTLPixelFormat format=hdr?MTLPixelFormatRGBA16Float:MTLPixelFormatBGRA8Unorm;
        id<MTLTexture> out[2];
        for(int fold=0;fold<2;++fold) {
            out[fold]=texture(format,w,h,1);fill(out[fold],1);
            MTLRenderPipelineDescriptor *pd=[MTLRenderPipelineDescriptor new];
            pd.vertexFunction=[lib newFunctionWithName:@"vs_full"];
            pd.fragmentFunction=[lib newFunctionWithName:fold?(broken?@"fs_ao_smoke_broken":@"fs_ao_smoke_fold"):@"fs_ao_smoke_half"];
            MTLRenderPipelineColorAttachmentDescriptor *a=pd.colorAttachments[0];
            a.pixelFormat=format;a.blendingEnabled=YES;
            a.sourceRGBBlendFactor=MTLBlendFactorOne;a.destinationRGBBlendFactor=MTLBlendFactorSourceAlpha;
            a.writeMask=MTLColorWriteMaskRed|MTLColorWriteMaskGreen|MTLColorWriteMaskBlue;
            NSError *err=nil;id<MTLRenderPipelineState> p=[device newRenderPipelineStateWithDescriptor:pd error:&err];
            if(!p){fprintf(stderr,"%s\n",err.localizedDescription.UTF8String);return 2;}
            id<MTLCommandBuffer> cb=[queue commandBuffer];
            MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture=out[fold];
            rp.colorAttachments[0].loadAction=MTLLoadActionLoad;rp.colorAttachments[0].storeAction=MTLStoreActionStore;
            id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:rp];
            [e setRenderPipelineState:p];[e setFragmentTexture:z atIndex:1];[e setFragmentTexture:ao atIndex:2];
            [e setFragmentTexture:mask atIndex:3];[e setFragmentTexture:smoke atIndex:4];[e setFragmentTexture:hz atIndex:5];
            [e setFragmentBytes:k length:sizeof k atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];finish(cb);
        }
        exact_compare(out[0],out[1],hdr?"AO and smoke EDR":"AO and smoke SDR",broken);
    }
    return failures?1:0;
}
static void quad_proof(void){
    mtl=device;blit_lib=library([NSString stringWithUTF8String:blit_src]);blit_linear=blit_point=sampler;
    blit_pso=pipeline(blit_lib,@"blit_vs",@"blit_fs",MTLPixelFormatBGRA8Unorm,1);
    for(unsigned hdr=0;hdr<2;++hdr)for(unsigned samples=1;samples<=4;samples*=2)for(unsigned partial=0;partial<2;++partial){@autoreleasepool{
        MTLPixelFormat f=hdr?MTLPixelFormatRGBA16Float:MTLPixelFormatBGRA8Unorm;
        id<MTLTexture> src=texture(f,160,96,1);fill(src,1);id<MTLTexture> results[2];
        for(unsigned on=0;on<2;++on){
            id<MTLTexture> dst=texture(f,160,96,samples),resolved=results[on]=samples>1?texture(f,160,96,1):dst;
            id<MTLCommandBuffer> cb=[queue commandBuffer];MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture=dst;rp.colorAttachments[0].loadAction=MTLLoadActionClear;rp.colorAttachments[0].clearColor=MTLClearColorMake(.19,.37,.61,.83);rp.colorAttachments[0].storeAction=MTLStoreActionStore;
            [[cb renderCommandEncoderWithDescriptor:rp] endEncoding];
            MTLRegion sr=MTLRegionMake2D(0,0,160,96),dr=partial?MTLRegionMake2D(8,4,144,88):sr;
            quad_expected=on&&!partial?MTLLoadActionDontCare:MTLLoadActionLoad;
            if(on)quad_into(cb,src,sr,dst,0,0,dr,1);else quad_legacy(cb,src,sr,dst,0,0,dr,1);
            if(samples>1){rp.colorAttachments[0].loadAction=MTLLoadActionLoad;rp.colorAttachments[0].resolveTexture=resolved;rp.colorAttachments[0].storeAction=MTLStoreActionMultisampleResolve;[[cb renderCommandEncoderWithDescriptor:rp] endEncoding];}
            finish(cb);
        }
        char label[100];snprintf(label,sizeof label,"quad %s %ux partial=%u",hdr?"RGBA16F":"BGRA8",samples,partial);exact_compare(results[0],results[1],label,0);
    }}
}
static void quad_subresources(void){
    for(unsigned mode=0;mode<4;++mode){@autoreleasepool{
        id<MTLTexture> src=texture(MTLPixelFormatBGRA8Unorm,64,48,1);fill(src,0);
        id<MTLTexture> outputs[2];
        for(unsigned on=0;on<2;++on){
            MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:src.pixelFormat width:128 height:96 mipmapped:YES];
            d.textureType=MTLTextureType2DArray;d.arrayLength=2;d.storageMode=MTLStorageModeShared;d.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget|MTLTextureUsagePixelFormatView;
            id<MTLTexture> target=outputs[on]=[device newTextureWithDescriptor:d];
            id<MTLCommandBuffer> cb=[queue commandBuffer];
            for(unsigned slice=0;slice<2;++slice)for(unsigned level=0;level<target.mipmapLevelCount;++level){
                MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];rp.colorAttachments[0].texture=target;rp.colorAttachments[0].level=level;rp.colorAttachments[0].slice=slice;
                rp.colorAttachments[0].loadAction=MTLLoadActionClear;rp.colorAttachments[0].clearColor=MTLClearColorMake(.1+.05*level,.2+.1*slice,.6,.8);rp.colorAttachments[0].storeAction=MTLStoreActionStore;
                [[cb renderCommandEncoderWithDescriptor:rp] endEncoding];
            }
            unsigned level=1,slice=mode?1:0;
            if(mode==3){target=[target newTextureViewWithPixelFormat:target.pixelFormat textureType:MTLTextureType2D levels:NSMakeRange(1,1) slices:NSMakeRange(1,1)];level=slice=0;}
            MTLRegion sr=MTLRegionMake2D(0,0,64,48),dr=mode==2?MTLRegionMake2D(4,2,56,44):sr;
            quad_expected=on&&mode<2?MTLLoadActionDontCare:MTLLoadActionLoad;
            if(on)quad_into(cb,src,sr,target,level,slice,dr,1);else quad_legacy(cb,src,sr,target,level,slice,dr,1);
            finish(cb);
        }
        unsigned changed=0,max=0,pixels=0;
        for(unsigned slice=0;slice<2;++slice)for(unsigned level=0;level<outputs[0].mipmapLevelCount;++level){
            unsigned w=mipdim(128,level),h=mipdim(96,level);uint8_t *values[2]={malloc(w*h*4),malloc(w*h*4)};
            for(unsigned on=0;on<2;++on)[outputs[on] getBytes:values[on] bytesPerRow:w*4 bytesPerImage:w*h*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:level slice:slice];
            for(unsigned i=0;i<w*h;++i){int different=0;for(unsigned c=0;c<4;++c){unsigned diff=abs(values[0][i*4+c]-values[1][i*4+c]);different|=diff!=0;if(diff>max)max=diff;}changed+=different;}
            pixels+=w*h;free(values[0]);free(values[1]);
        }
        CHECK(changed==0);printf("quad mip/slice/view case=%u changed_pixels=%u max_code=%u pixels=%u\n",mode,changed,max,pixels);
    }}
}
static id<MTLTexture> kernel_pass(id<MTLLibrary> lib,NSString *fs,id<MTLTexture> src,const XK *k,int second){
    id<MTLTexture> dst=texture(src.pixelFormat,860,540,1),other=second?texture(src.pixelFormat,860,540,1):nil;
    id<MTLCommandBuffer> cb=[queue commandBuffer];MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture=dst;rp.colorAttachments[0].loadAction=MTLLoadActionDontCare;rp.colorAttachments[0].storeAction=MTLStoreActionStore;
    if(other){rp.colorAttachments[1].texture=other;rp.colorAttachments[1].loadAction=MTLLoadActionDontCare;rp.colorAttachments[1].storeAction=MTLStoreActionStore;}
    MTLRenderPipelineDescriptor *pd=[MTLRenderPipelineDescriptor new];pd.vertexFunction=[lib newFunctionWithName:@"vs_full"];pd.fragmentFunction=[lib newFunctionWithName:fs];pd.colorAttachments[0].pixelFormat=src.pixelFormat;if(other)pd.colorAttachments[1].pixelFormat=src.pixelFormat;
    id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:rp];[e setRenderPipelineState:[device newRenderPipelineStateWithDescriptor:pd error:NULL]];
    [e setFragmentTexture:src atIndex:0];[e setFragmentSamplerState:sampler atIndex:0];[e setFragmentBytes:k length:sizeof *k atIndex:0];[e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];[e endEncoding];finish(cb);return second==2?other:dst;
}
static int vt21_proof(int broken) {
    NSString *source=x_cuts_source([NSString stringWithUTF8String:x360_src]);
    id<MTLLibrary> reference=library(source);
    MTLPixelFormat f=MTLPixelFormatBGRA8Unorm;
    id<MTLTexture> tone=texture(f,320,180,1);
    id<MTLTexture> vig=texture(MTLPixelFormatRGBA8Unorm,64,64,1),zero=texture(f,8,8,1);
    id<MTLTexture> depth=texture(MTLPixelFormatDepth32Float,8,8,1);
    fill(tone,0);fill(vig,2);fill(zero,3);
    float zs[64];for(int i=0;i<64;++i)zs[i]=(i%8)/8.f;
    [depth replaceRegion:MTLRegionMake2D(0,0,8,8) mipmapLevel:0 withBytes:zs bytesPerRow:32];
    unsigned eligible=0;
    const unsigned targets[][3]={{3840,2160,2},{3840,2160,1},{3200,1800,2}};
    for(unsigned i=0;i<6;++i){@autoreleasepool{
        unsigned t=i%3, hdr=i>=3;
        if (i==3) {
            f=MTLPixelFormatRGBA16Float;
            source=x_edr_source(source);
            reference=library(source);
        }
        held_width=targets[t][0];held_height=targets[t][1];unsigned samples=targets[t][2];
        held_taps=t==2?18:21;
        int taps=x_vt_fixed_taps(held_width,held_height,samples);
        if(t && !hdr)eligible+=taps==held_taps;
        CHECK(taps==held_taps);
        id<MTLLibrary> fixed=library(x_vt_fixed_source(source,taps-broken,!hdr && t==0));
        id<MTLTexture> scene=texture(f,held_width,held_height,1);fill(scene,1);
        for(held_case=0;held_case<5;++held_case){@autoreleasepool{
            held_resolve_separately=1;
            id<MTLTexture> a=treatment(reference,scene,tone,vig,zero,depth,samples,1);
            held_resolve_separately=t!=0;
            id<MTLTexture> b=treatment(fixed,scene,tone,vig,zero,depth,samples,1);
            char label[96];snprintf(label,sizeof label,"%s %ux%u %ux %d-tap treatment case %d",hdr?"HDR":"SDR",held_width,held_height,samples,taps,held_case);
            unsigned max=compare(a,b,label,1);
            if(t || hdr)CHECK(max==0);
        }}
    }}
    printf("new fixed-tap eligibility %u/2\n",eligible);
    CHECK(eligible==2);
    CHECK(!x_vt_fixed_taps(3200,1800,1)&&!x_vt_fixed_taps(3840,2160,4));
    return failures?1:0;
}

static int exact_proof(int broken){
    held_width=3440;held_height=2160;
    CHECK(post_cuts_full_target(0,0,0,3440,2160,3440,2160));CHECK(!post_cuts_curve(3440,2160,0));
    for(unsigned i=0;i<2;++i){unsigned w=i?3440:1920,h=i?2160:1080;
        CHECK(post_cuts_quad(0,0,0,w,h,1,w,h));CHECK(!post_cuts_quad(1,0,0,w,h,1,w,h));CHECK(!post_cuts_quad(0,1,0,w,h,1,w,h));CHECK(!post_cuts_quad(0,0,1,w,h,1,w,h));CHECK(!post_cuts_quad(0,0,0,w-1,h,1,w,h));CHECK(!post_cuts_quad(0,0,0,w,h,2,w,h));}
    if(!broken){quad_proof();quad_subresources();}
    for(unsigned hdr=0;hdr<2;++hdr){@autoreleasepool{
        MTLPixelFormat f=hdr?MTLPixelFormatRGBA16Float:MTLPixelFormatRGBA8Unorm;
        NSString *off=[NSString stringWithUTF8String:x360_src],*on=x_cuts_source(off);
        if(broken)on=[on stringByReplacingOccurrencesOfString:@"if (amt != 0.0)" withString:@"if (amt > 0.25)"];
        id<MTLLibrary> legacy=library(hdr?x_edr_source(off):off),cuts=library(hdr?x_edr_source(on):on);
        id<MTLTexture> scene=texture(f,3440,2160,1),tone=texture(f,287,180,1),vig=texture(f,64,64,1),zero=texture(f,8,8,1),depth=texture(MTLPixelFormatDepth32Float,8,8,1);
        fill(scene,1);fill(tone,0);fill(zero,3);fill(vig,2);
        // Positive vignette channels varying spatially: some pixels saturate to
        // zero; others keep small and large contributions in the same draw.
        unsigned bp=bytes(f);void *v=calloc(64*64,bp);
        for(unsigned i=0;i<64*64;++i)for(unsigned c=0;c<4;++c){float x=c==0?(i%64)/63.f:c==2?1:0;if(bp==8)((__fp16*)v)[i*4+c]=x;else ((uint8_t*)v)[i*4+c]=lroundf(x*255);}
        [vig replaceRegion:MTLRegionMake2D(0,0,64,64) mipmapLevel:0 withBytes:v bytesPerRow:64*bp];free(v);
        float zs[64];for(int i=0;i<64;++i)zs[i]=i%8/8.f;[depth replaceRegion:MTLRegionMake2D(0,0,8,8) mipmapLevel:0 withBytes:zs bytesPerRow:32];
        if(!broken)for(unsigned mode=0;mode<7;++mode){@autoreleasepool{
            XK k={0};NSString *fs=mode<4?@"fs_downscale":@"fs_taps";
            if(mode<4){for(unsigned n=0;n<16;++n){k.off[n][0]=(n%4-1.5f)/860;k.off[n][1]=(n/4-1.5f)/540;}k.p0[2]=1;k.p0[3]=mode>=2;}
            else if(mode==4)x_gauss5(860,540,&k);else x_bloomk(mode==5?430:270,mode==5,&k,mode==6);
            char label[100];snprintf(label,sizeof label,"kernel %s case=%u",hdr?"RGBA16F":"RGBA8",mode);
            exact_compare(kernel_pass(legacy,fs,scene,&k,mode<4?(mode%2?2:1):0),kernel_pass(cuts,fs,scene,&k,mode<4?(mode%2?2:1):0),label,0);
        }}
        for(held_case=0;held_case<5;++held_case){@autoreleasepool{
            char label[100];snprintf(label,sizeof label,"held frame %d %s 3440x2160 2x%s",held_case,hdr?"EDR":"SDR",broken?" broken":"");
            id<MTLTexture> a=treatment(legacy,scene,tone,vig,zero,depth,2,0),b=treatment(cuts,scene,tone,vig,zero,depth,2,1);
            exact_compare(a,b,label,broken&&held_case>0);
        }}
    }}
    printf("exact post cuts failures=%d\n",failures);return failures?1:0;
}

int main(int argc,char **argv){@autoreleasepool{
    if(argc>1&&!strcmp(argv[1],"--off")) {
        CHECK(!post_cuts_enabled());CHECK(!post_cuts_curve(3840,2160,0));CHECK(!post_cuts_full_target(0,0,0,3840,2160,3840,2160));CHECK(!post_cuts_quad(0,0,0,3440,2160,1,3440,2160));CHECK([x_cuts_source([NSString stringWithUTF8String:x360_src]) isEqualToString:[NSString stringWithUTF8String:x360_src]]);return failures?1:0;
    }
    if(argc>1&&!strcmp(argv[1],"--on")) {
        CHECK(post_cuts_enabled());CHECK(post_cuts_curve(3840,2160,0));CHECK(post_cuts_full_target(0,0,0,3840,2160,3840,2160));return failures?1:0;
    }
    int broken=argc>1&&!strcmp(argv[1],"--broken");
    // Eligibility checks execute the production functions, including Off/invalid sizes.
    if(argc<=1 || strcmp(argv[1],"--coverage"))setenv("NFS_POST_CUTS","1",1);
    if(argc<=1 || strcmp(argv[1],"--coverage")){
    CHECK(post_cuts_full_target(0,0,0,3840,2160,3840,2160));
    CHECK(!post_cuts_full_target(1,0,0,3840,2160,3840,2160));CHECK(!post_cuts_full_target(0,0,0,1920,1080,3840,2160));CHECK(!post_cuts_full_target(0,1,0,3840,2160,3840,2160));CHECK(!post_cuts_full_target(0,0,1,3840,2160,3840,2160));
    CHECK(post_cuts_curve(3840,2160,0));CHECK(!post_cuts_curve(3840,2160,1));CHECK(!post_cuts_curve(2560,1440,0));CHECK(!post_cuts_curve(3840,2159,0));
    }
    device=MTLCreateSystemDefaultDevice();if(!device){puts("SKIP: native Metal device unavailable");return 3;}queue=[device newCommandQueue];
    MTLSamplerDescriptor *sd=[MTLSamplerDescriptor new];sd.minFilter=sd.magFilter=MTLSamplerMinMagFilterLinear;sd.sAddressMode=sd.tAddressMode=MTLSamplerAddressModeClampToEdge;sampler=[device newSamplerStateWithDescriptor:sd];
    if(argc>2&&!strcmp(argv[1],"--coverage")){
        coverage_fold=argc>3&&!strcmp(argv[3],"fold");
        return coverage_proof(argv[2]);
    }
    if(argc>1&&!strncmp(argv[1],"--ao-composite",14))return ao_composite_proof(strstr(argv[1],"broken")!=NULL);
    if(argc>1&&!strncmp(argv[1],"--exact",7))return exact_proof(strstr(argv[1],"broken")!=NULL);
    if(argc>1&&!strncmp(argv[1],"--vt21",6))return vt21_proof(strstr(argv[1],"broken")!=NULL);
    NSString *cut=[NSString stringWithUTF8String:post_cuts_curve_source()];if(broken)cut=[cut stringByReplacingOccurrencesOfString:@"w[5]={2,2,2,2,1}" withString:@"w[5]={1,1,1,1,1}"];
    id<MTLLibrary> cuts=library(cut);
    for(unsigned hdr=0;hdr<2;hdr++){@autoreleasepool{
        MTLPixelFormat f=hdr?MTLPixelFormatRGBA16Float:MTLPixelFormatRGBA8Unorm;
        id<MTLLibrary> legacy=library(hdr?x_edr_source([NSString stringWithUTF8String:x360_src]):[NSString stringWithUTF8String:x360_src]);
        bounded_view(legacy,f,0);bounded_view(legacy,f,1);
        id<MTLTexture> src=texture(f,960,540,1);fill(src,0);id<MTLTexture> a=curve(legacy,src),b=curve(cuts,src);compare(a,b,hdr?"RGBA16F curve":"RGBA8 curve",0);
        id<MTLTexture> scene=texture(f,3840,2160,1),vig=texture(f,8,8,1),zero=texture(f,8,8,1),depth=texture(MTLPixelFormatDepth32Float,8,8,1);fill(scene,1);fill(vig,2);fill(zero,3);float zs[64];for(int i=0;i<64;i++)zs[i]=.5;[depth replaceRegion:MTLRegionMake2D(0,0,8,8) mipmapLevel:0 withBytes:zs bytesPerRow:32];
        for(unsigned samples=1;samples<=2;samples++){@autoreleasepool{
            id<MTLTexture> off=treatment(legacy,scene,a,vig,zero,depth,samples,0),on=treatment(legacy,scene,b,vig,zero,depth,samples,1);
            char label[80];snprintf(label,sizeof label,"%s final %ux",hdr?"RGBA16F":"RGBA8",samples);compare(off,on,label,1);
        }}
    }}
    printf("post cuts failures=%d\n",failures);return failures?1:0;
}}
