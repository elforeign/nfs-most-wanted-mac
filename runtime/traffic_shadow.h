#pragma once
// One strip per nearby cone. Both views consume their own strips immediately,
// before another view can overwrite the atlas.
static id<MTLRenderPipelineState> traffic_pipeline(void) {
    static id<MTLRenderPipelineState> pipeline;
    static int attempted;
    if (!attempted) {
        attempted=1;
        id<MTLLibrary> library=lamp_pool_shader_library(LAMP_POOL_RAY_MODE);
        MTLRenderPipelineDescriptor *p=[MTLRenderPipelineDescriptor new];
        p.vertexFunction=[library newFunctionWithName:@"vs_full"];
        p.fragmentFunction=[library newFunctionWithName:@"fs_traffic_depth"];
        p.colorAttachments[0].pixelFormat=MTLPixelFormatR16Float;
        if (p.fragmentFunction && rt_shadow_link(p)) pipeline=pipeline_build(p,"traffic depth",NULL);
    }
    return pipeline;
}

static float traffic_fade(float x) {
    x=fminf(1,fmaxf(0,x));
    return x*x*(3-2*x);
}

static id<MTLTexture> traffic_maps(LampPoolParams *k,const float *view,int mirror) {
    if (!k->traffic[3] || !rt_shadow_requested() ||
        (diag_on && (postfx_look_variant("wallold") || postfx_look_listed("wallbase")))) return nil;
    enum { cap=8 };
    unsigned indices[cap+1]={0};
    float score[cap+1]={0},weight[LAMP_POOL_CAPACITY];
    // Rank by projected strength. Include the footprint even if its source
    // is behind the camera. Fade to zero at the first excluded score, so
    // exchanging slots at the cutoff cannot toggle a shadow.
    for (unsigned j=0;j<k->traffic[3];++j) {
        const float *b=k->beams[j];
        float range=sqrtf(b[0]*b[0]+b[1]*b[1]+b[2]*b[2]);
        if (range>=60 || b[3]<=0) continue;
        float pitch=b[4]*view[8]+b[5]*view[9]+b[6]*view[10];
        if (fabsf(pitch)>.98f) continue;
        float x=b[0]+11*b[4],y=b[1]+11*b[5],z=b[2]+11*b[6];
        float edge=fmaxf(fabsf(x)-z*fabsf(k->proj[0]),fabsf(y)-z*fabsf(k->proj[1]));
        weight[j]=traffic_fade((60-range)/12)*traffic_fade((20-edge)/10);
        float value=weight[j]*b[3]/(64+x*x+y*y+z*z);
        if (value<=score[cap]) continue;
        unsigned i=cap;
        while (i && value>score[i-1]) {
            score[i]=score[i-1];indices[i]=indices[i-1];--i;
        }
        score[i]=value;indices[i]=j;
    }
    unsigned n=0;
    while (n<cap && score[n]>score[cap]) ++n;
    if (!n || !rt_shadow_prepare() || !(rt_shadow_layers()&1) || !traffic_pipeline()) return nil;
    static id<MTLTexture> atlas;
    if (!atlas) {
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR16Float
            width:160 height:96*cap mipmapped:NO];
        d.storageMode=MTLStorageModePrivate;
        d.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;
        atlas=[mtl newTextureWithDescriptor:d];
    }
    if (!atlas) return nil;
    MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture=atlas;
    rp.colorAttachments[0].loadAction=MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction=MTLStoreActionStore;
    if (gpt_on) gpt_render(rp,"traffic depth%s",mirror ? " mirror" : "");
    id<MTLRenderCommandEncoder> e=[cmd renderCommandEncoderWithDescriptor:rp];
    if (!e) return nil;
    if (gpt_on) gpt_name(e);
    [e setRenderPipelineState:traffic_pipeline()];
    [e setScissorRect:(MTLScissorRect){0,0,160,96*n}];
    [e setFragmentBytes:k length:sizeof *k atIndex:0];
    [e setFragmentBytes:view length:16*sizeof(float) atIndex:1];
    [e setFragmentBytes:indices length:sizeof indices atIndex:2];
    int bound=rt_shadow_bind(e,traffic_pipeline());
    if (bound) [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    if (!bound) return nil;
    for (unsigned i=0;i<n;++i) {
        unsigned j=indices[i];
        k->beams[j][7]=2*i+weight[j]*traffic_fade(4*(score[i]-score[cap])/score[i]);
    }
    return atlas;
}
