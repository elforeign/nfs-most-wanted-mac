/* Select the first gameplay frame at or after each simulation checkpoint. */
typedef struct {
    uint64_t frame;
    unsigned next, selected;
} CarbonPostFrames;

static unsigned carbon_post_select(CarbonPostFrames *state, int enabled, uint32_t flow, float sim, uint64_t frame) {
    static const unsigned thresholds[] = {15, 22, 30};
    if (!enabled) return 0;
    if (state->selected && state->frame == frame) return state->selected;
    state->selected = 0;
    if (flow == 6 && state->next < sizeof thresholds / sizeof *thresholds && sim >= thresholds[state->next]) {
        state->frame = frame;
        state->selected = thresholds[state->next++];
    }
    return state->selected;
}

/* Metal capture */
static int carbon_post_replay_on;
int carbon_post_replay_enhanced;
static CarbonPostFrames carbon_post_frames;
static unsigned carbon_post_sequence;

static void carbon_post_replay_init(void) {
    const char *setting = diag_on ? getenv("BOOT_DIAG_CARBON_POST_REPLAY") : NULL;
    carbon_post_replay_enhanced = hdrclip_on && setting && !strcmp(setting, "enhanced");
    carbon_post_replay_on = carbon_post_replay_enhanced || (hdrclip_on && setting && !strcmp(setting, "1"));
}

static unsigned carbon_post_frame(void) {
    return carbon_post_select(&carbon_post_frames, carbon_post_replay_on, M32(0x00A99BBCu),
                              MF32(0x00B4CFD8u), frame_serial);
}

void carbon_post_enhanced_dispatch(Cpu *cpu, void (*original)(Cpu *)) {
    uint32_t params = M32(0x00AB0B80u);
    if (!params || !carbon_post_frame()) { original(cpu); return; }
    // Native visual treatment tests this block at 00726BCF and 00726C5C.
    // Enter the real enhanced branch, including its second LUT binding.
    uint32_t fade = M32(params + 8), lut = M32(params + 0x90);
    if (!(MF32(params + 8) > 0)) MF32(params + 8) = 1.0f / 1024;
    if (MF32(params + 0x90) == 0) MF32(params + 0x90) = 1.0f / 1024;
    original(cpu);
    M32(params + 8) = fade;
    M32(params + 0x90) = lut;
}

static const char *carbon_post_effect(void) {
    extern char diag_fx_pass[];
    const char *effect = "IDI_SCREENEFFECT_FX/";
    if (!strncmp(diag_fx_pass, "IDI_VISUALTREATMENT_FX/", sizeof "IDI_VISUALTREATMENT_FX/" - 1))
        return diag_fx_pass;
    if (strncmp(diag_fx_pass, effect, strlen(effect))) return NULL;
    const char *technique = diag_fx_pass + strlen(effect);
    static const char *const post[] = {"DownScale", "GaussBlur", "TwoPassBlur", "Bloom", "Upscale"};
    for (unsigned i = 0; i < sizeof post / sizeof *post; ++i)
        if (!strncmp(technique, post[i], strlen(post[i]))) return diag_fx_pass;
    return NULL;
}

@interface CarbonPostCapture : NSObject {
@public
    NSString *directory;
    NSMutableDictionary *state;
    NSMutableArray *images;
}
@end
@implementation CarbonPostCapture
@end

static CarbonPostCapture *carbon_post_open(unsigned checkpoint, const char *pass) {
    CarbonPostCapture *capture = [CarbonPostCapture new];
    capture->directory = [NSString stringWithFormat:@"%s/carbon_post/sim%02u-%03u", diag_dir, checkpoint, ++carbon_post_sequence];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:capture->directory withIntermediateDirectories:YES
                                                  attributes:nil error:nil]) return nil;
    capture->images = [NSMutableArray new];
    capture->state = [@{ @"pass": @(pass), @"checkpoint": @(checkpoint), @"frame": @(frame_serial),
                         @"sim": @(MF32(0x00B4CFD8u)), @"float_scene": @(float_scene_on),
                         @"enhanced_probe": @(carbon_post_replay_enhanced), @"images": capture->images }
                       mutableCopy];
    return capture;
}

static dispatch_queue_t carbon_post_io(void) {
    static dispatch_queue_t io;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ io = dispatch_queue_create("carbon.post-replay", DISPATCH_QUEUE_SERIAL); });
    return io;
}

static int carbon_post_write(NSString *path, const void *data, size_t size) {
    FILE *file = fopen(path.fileSystemRepresentation, "wb");
    if (!file) return 0;
    size_t written = fwrite(data, 1, size, file);
    return fclose(file) == 0 && written == size;
}

static void carbon_post_bytes(CarbonPostCapture *capture, NSString *file, const void *data, size_t size) {
    if (!capture || !data || !size) return;
    if (!carbon_post_write([capture->directory stringByAppendingPathComponent:file], data, size))
        capture->state[@"incomplete"] = @"draw state write failed";
}

static const char carbon_post_copy_msl[] =
    "#include <metal_stdlib>\nusing namespace metal;\n"
    "vertex float4 post_vs(uint i [[vertex_id]]) {\n"
    "  float2 p[3] = {float2(-1,-1),float2(3,-1),float2(-1,3)}; return float4(p[i],0,1);\n}\n"
    "fragment float4 post_1(float4 p [[position]], texture2d<float,access::read> t [[texture(0)]]) {\n"
    "  return t.read(uint2(p.xy));\n}\n"
    "fragment float4 post_ms(float4 p [[position]], uint i [[sample_id]], texture2d_ms<float,access::read> t [[texture(0)]]) {\n"
    "  return t.read(uint2(p.xy),i);\n}\n"
    "fragment float4 post_resolve(float4 p [[position]], texture2d_ms<float,access::read> t [[texture(0)]]) {\n"
    "  float4 sum = 0; for (uint i=0; i<t.get_num_samples(); ++i) sum += t.read(uint2(p.xy),i);\n"
    "  return sum / t.get_num_samples();\n}\n"
    "kernel void post_samples_unorm(texture2d_ms<float,access::read> t [[texture(0)]], device uchar4 *out [[buffer(0)]],\n"
    "  uint2 p [[thread_position_in_grid]]) {\n"
    "  uint n=t.get_num_samples(), start=(p.y*t.get_width()+p.x)*n;\n"
    "  for (uint i=0;i<n;++i) out[start+i]=uchar4(rint(saturate(t.read(p,i))*255));\n}\n"
    "kernel void post_samples_half(texture2d_ms<half,access::read> t [[texture(0)]], device ushort4 *out [[buffer(0)]],\n"
    "  uint2 p [[thread_position_in_grid]]) {\n"
    "  uint n=t.get_num_samples(), start=(p.y*t.get_width()+p.x)*n;\n"
    "  for (uint i=0;i<n;++i) out[start+i]=as_type<ushort4>(t.read(p,i));\n}\n"
    "kernel void post_depth_1(depth2d<float,access::read> t [[texture(0)]], device float *z [[buffer(0)]],\n"
    "  uint2 p [[thread_position_in_grid]]) { z[p.y*t.get_width()+p.x]=t.read(p); }\n"
    "kernel void post_depth_ms(depth2d_ms<float,access::read> t [[texture(0)]], device float *z [[buffer(0)]],\n"
    "  uint2 p [[thread_position_in_grid]]) {\n"
    "  uint n=t.get_num_samples(), start=(p.y*t.get_width()+p.x)*n;\n"
    "  for (uint i=0;i<n;++i) z[start+i]=t.read(p,i);\n}\n";

static id<MTLLibrary> carbon_post_copy_library(void) {
    static id<MTLLibrary> library;
    if (!library) {
        NSError *error = nil;
        library = [mtl newLibraryWithSource:@(carbon_post_copy_msl) options:nil error:&error];
        if (!library) diag_event("Carbon post replay copy library: %s", error.localizedDescription.UTF8String);
    }
    return library;
}

static void carbon_post_pack_samples(id<MTLCommandBuffer> cb, const void *bytes, size_t size, NSArray *resources) {
    (void)bytes; (void)size;
    id<MTLTexture> texture = resources[1];
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:resources[0]];
    [e setTexture:texture atIndex:0];
    [e setBuffer:resources[2] offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(texture.width,texture.height,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
    [e endEncoding];
}

/* The binary files preserve the source's packed texels. Multisample rows are
 * pixel-major, then sample-major, in RGBA order for both storage formats. */
static unsigned carbon_post_format(MTLPixelFormat format, unsigned *block) {
    *block = 1;
    switch (format) {
    case MTLPixelFormatA8Unorm: case MTLPixelFormatR8Unorm: return 1;
    case MTLPixelFormatRG8Unorm: case MTLPixelFormatR16Float: return 2;
    case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB:
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatRGBA8Unorm_sRGB:
    case MTLPixelFormatRG16Unorm: case MTLPixelFormatRG16Float: case MTLPixelFormatR32Float: return 4;
    case MTLPixelFormatRGBA16Unorm: case MTLPixelFormatRGBA16Float: case MTLPixelFormatRG32Float: return 8;
    case MTLPixelFormatRGBA32Float: return 16;
    case MTLPixelFormatBC1_RGBA: case MTLPixelFormatBC1_RGBA_sRGB: *block = 4; return 8;
    case MTLPixelFormatBC2_RGBA: case MTLPixelFormatBC2_RGBA_sRGB:
    case MTLPixelFormatBC3_RGBA: case MTLPixelFormatBC3_RGBA_sRGB: *block = 4; return 16;
    default: return 0;
    }
}

static void carbon_post_image(CarbonPostCapture *capture, NSString *name, id<MTLTexture> t,
                              NSUInteger level, NSUInteger slice) {
    unsigned block;
    NSUInteger bytes = carbon_post_format(t.pixelFormat, &block), samples = t.sampleCount;
    BOOL depth = is_depth_pf(t.pixelFormat);
    if (depth) bytes = sizeof(float);
    NSUInteger w = mipdim((uint32_t)t.width, (uint32_t)level), h = mipdim((uint32_t)t.height, (uint32_t)level);
    NSUInteger d = t.textureType == MTLTextureType3D ? mipdim((uint32_t)t.depth, (uint32_t)level) : 1;
    if (!bytes || (!depth && samples > 1 && t.pixelFormat != MTLPixelFormatBGRA8Unorm && t.pixelFormat != MTLPixelFormatRGBA16Float)) {
        capture->state[@"incomplete"] = [NSString stringWithFormat:@"%@ format %lu", name, (unsigned long)t.pixelFormat];
        return;
    }
    NSUInteger row = (w + block - 1) / block * bytes * samples, rows = (h + block - 1) / block;
    NSUInteger pitch = depth || samples > 1 ? row : (row + 255) & ~(NSUInteger)255;
    id<MTLBuffer> buffer = [mtl newBufferWithLength:pitch * rows * d options:MTLResourceStorageModeShared];
    if (!buffer) { capture->state[@"incomplete"] = @"readback allocation failed"; return; }
    if (depth || samples > 1) {
        static id<MTLComputePipelineState> pipelines[4];
        unsigned index = depth ? (samples > 1 ? 3 : 2) : t.pixelFormat == MTLPixelFormatRGBA16Float;
        if (!pipelines[index]) {
            NSString *kernelName = (@[@"post_samples_unorm", @"post_samples_half", @"post_depth_1", @"post_depth_ms"])[index];
            id<MTLFunction> kernel = [carbon_post_copy_library() newFunctionWithName:kernelName];
            if (kernel) pipelines[index] = [mtl newComputePipelineStateWithFunction:kernel error:nil];
        }
        if (!pipelines[index] || !(t.usage & MTLTextureUsageShaderRead)) {
            capture->state[@"incomplete"] = @"depth or multisample readback unavailable";
            return;
        }
        rt_native_encode(cmd, carbon_post_pack_samples, NULL, 0, @[pipelines[index], t, buffer]);
    } else {
        id<MTLBlitCommandEncoder> e = [cmd blitCommandEncoder];
        [e copyFromTexture:t sourceSlice:slice sourceLevel:level sourceOrigin:MTLOriginMake(0,0,0)
                sourceSize:MTLSizeMake(w,h,d) toBuffer:buffer destinationOffset:0 destinationBytesPerRow:pitch
             destinationBytesPerImage:t.textureType == MTLTextureType3D ? pitch * rows : 0];
        [e endEncoding];
    }
    MTLTextureSwizzleChannels sw = t.swizzle;
    NSString *file = [name stringByAppendingPathExtension:@"bin"];
    [capture->images addObject:@{ @"file": file, @"format": @(t.pixelFormat), @"width": @(w), @"height": @(h),
                                  @"depth": @(d), @"samples": @(samples), @"level": @(level), @"slice": @(slice),
                                  @"row_bytes": @(row), @"texture_type": @(t.textureType), @"depth_float32": @(depth), @"swizzle": @[@(sw.red), @(sw.green), @(sw.blue), @(sw.alpha)] }];
    NSString *path = [capture->directory stringByAppendingPathComponent:file];
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        dispatch_async(carbon_post_io(), ^{
            FILE *f = fopen(path.fileSystemRepresentation, "wb");
            if (!f) return;
            const uint8_t *src = buffer.contents;
            for (NSUInteger y = 0; y < rows * d; ++y) {
                if (fwrite(src + y * pitch, 1, row, f) != row) break;
            }
            fclose(f);
        });
    }];
}

static void carbon_post_texture(CarbonPostCapture *capture, NSString *name, id<MTLTexture> texture) {
    unsigned slices = texture.textureType == MTLTextureTypeCube ? 6 : 1;
    for (unsigned level = 0; level < texture.mipmapLevelCount; ++level)
        for (unsigned slice = 0; slice < slices; ++slice)
            carbon_post_image(capture, [NSString stringWithFormat:@"%@.%u.%u", name, level, slice], texture, level, slice);
}

static void carbon_post_manifest(CarbonPostCapture *capture) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:capture->state options:NSJSONWritingPrettyPrinted error:nil];
    NSString *path = [capture->directory stringByAppendingPathComponent:@"draw.json"];
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status == MTLCommandBufferStatusCompleted && json)
            dispatch_async(carbon_post_io(), ^{ carbon_post_write(path, json.bytes, json.length); });
    }];
}

static id<MTLTexture> carbon_post_target(id<MTLTexture> like, MTLPixelFormat format, NSUInteger samples) {
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                    width:like.width height:like.height mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    if (samples > 1) { desc.textureType = MTLTextureType2DMultisample; desc.sampleCount = samples; }
    return [mtl newTextureWithDescriptor:desc];
}

static MTLRenderPassDescriptor *carbon_post_pass(id<MTLTexture> target, id<MTLTexture> depth, MTLLoadAction load) {
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = load;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (depth) {
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = MTLLoadActionLoad;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        if (depth.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) {
            pass.stencilAttachment.texture = depth;
            pass.stencilAttachment.loadAction = MTLLoadActionLoad;
            pass.stencilAttachment.storeAction = MTLStoreActionStore;
        }
    }
    return pass;
}

static int carbon_post_copy_image(id<MTLTexture> source, id<MTLTexture> target) {
    if (!source || !target || source.width != target.width || source.height != target.height ||
        !(source.usage & MTLTextureUsageShaderRead)) return 0;
    static Map pipelines;
    const unsigned mode = source.sampleCount == 1 ? 0 : target.sampleCount == 1 ? 1 : 2;
    const uint64_t key = ((uint64_t)target.pixelFormat << 32) | (target.sampleCount << 2) | mode;
    id<MTLRenderPipelineState> pipeline = (__bridge id)map_get(&pipelines, key);
    if (!pipeline) {
        id<MTLLibrary> library = carbon_post_copy_library();
        if (!library) return 0;
        MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"post_vs"];
        desc.fragmentFunction = [library newFunctionWithName:(@[@"post_1", @"post_resolve", @"post_ms"])[mode]];
        desc.rasterSampleCount = target.sampleCount;
        desc.colorAttachments[0].pixelFormat = target.pixelFormat;
        NSError *error = nil;
        pipeline = [mtl newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!pipeline) { diag_event("Carbon post replay copy PSO: %s", error.localizedDescription.UTF8String); return 0; }
        map_put(&pipelines, key, pipeline);
    }
    id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:carbon_post_pass(target, nil, MTLLoadActionDontCare)];
    [e setRenderPipelineState:pipeline];
    [e setFragmentTexture:source atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    return 1;
}

static const MTLPixelFormat carbon_post_formats[] = { MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA16Float };
static NSArray<NSString *> *carbon_post_reference_names(void) { return @[@"unorm", @"fp16"]; }

static void carbon_post_copy_reference(unsigned checkpoint, NSString *name, id<MTLTexture> source,
                                       id<MTLTexture> observed, NSUInteger level, NSUInteger slice) {
    CarbonPostCapture *capture = carbon_post_open(checkpoint, name.UTF8String);
    if (!capture) return;
    capture->state[@"operation"] = source.sampleCount > 1 && observed.sampleCount == 1 ? @"resolve" : @"copy";
    carbon_post_image(capture, @"input", source, 0, 0);
    carbon_post_image(capture, @"live", observed, level, slice);
    for (unsigned i = 0; i < sizeof carbon_post_formats / sizeof *carbon_post_formats; ++i) {
        id<MTLTexture> reference = carbon_post_target(source, carbon_post_formats[i], observed.sampleCount);
        if (carbon_post_copy_image(source, reference))
            carbon_post_image(capture, carbon_post_reference_names()[i], reference, 0, 0);
        else capture->state[@"incomplete"] = @"point copy replay failed";
    }
    carbon_post_manifest(capture);
}

/* Replay the original guest program without the port's material, HDR export,
 * or float-store shader wrappers. Keep its live declaration and options. */
static id<MTLFunction> carbon_post_shader(const Obj *shader, const ShaderEntry *live) {
    static Map functions;
    uint64_t key = fnv(shader->tokens, shader->ntokens * sizeof *shader->tokens,
                       fnv(&live->opt, sizeof live->opt, 14695981039346656037ull));
    id<MTLFunction> function = (__bridge id)map_get(&functions, key);
    if (function) return function;
    SmResult result = {0};
    if (sm_translate(shader->tokens, shader->ntokens, &live->opt, &result)) {
        diag_event("Carbon post replay translate: %s", result.error);
    } else {
        MTLCompileOptions *options = [MTLCompileOptions new];
        options.mathMode = MTLMathModeRelaxed;
        NSError *error = nil;
        id<MTLLibrary> library = [mtl newLibraryWithSource:@(result.msl) options:options error:&error];
        function = [library newFunctionWithName:@"sm_main"];
        if (!function) diag_event("Carbon post replay shader: %s", error.localizedDescription.UTF8String);
    }
    sm_result_free(&result);
    if (function) map_put(&functions, key, function);
    return function;
}

@interface CarbonPostEncoder : NSProxy {
@public
    id<MTLRenderCommandEncoder> live;
    id<MTLRenderCommandEncoder> replay;
    id<MTLRenderPipelineState> pipeline;
    id<MTLRenderPipelineState> expected;
    id recording;
    CarbonPostCapture *capture;
    NSMutableDictionary<NSString *, id<MTLTexture>> *textures;
    unsigned draws;
    BOOL replaced;
}
@end

@implementation CarbonPostEncoder
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [(id)(live ?: replay) methodSignatureForSelector:selector];
}
- (BOOL)isKindOfClass:(Class)type { return type == [CarbonPostEncoder class] || type == [NSProxy class]; }
- (void)forwardInvocation:(NSInvocation *)invocation {
    SEL selector = invocation.selector;
    if (replay) {
        if (selector == @selector(setRenderPipelineState:)) [replay setRenderPipelineState:pipeline];
        else [invocation invokeWithTarget:replay];
        return;
    }
    if (selector == @selector(setRenderPipelineState:)) {
        __unsafe_unretained id<MTLRenderPipelineState> pso;
        [invocation getArgument:&pso atIndex:2];
        replaced |= pso != expected;
    } else if (selector == @selector(setVertexTexture:atIndex:) || selector == @selector(setFragmentTexture:atIndex:)) {
        __unsafe_unretained id<MTLTexture> texture;
        NSUInteger slot;
        [invocation getArgument:&texture atIndex:2];
        [invocation getArgument:&slot atIndex:3];
        if (texture) textures[[NSString stringWithFormat:@"%@%lu", selector == @selector(setVertexTexture:atIndex:) ? @"vs" : @"ps", (unsigned long)slot]] = texture;
    } else if (selector == @selector(setVertexBytes:length:atIndex:) || selector == @selector(setFragmentBytes:length:atIndex:)) {
        const void *bytes;
        NSUInteger length, slot;
        [invocation getArgument:&bytes atIndex:2];
        [invocation getArgument:&length atIndex:3];
        [invocation getArgument:&slot atIndex:4];
        NSString *name = [NSString stringWithFormat:@"%@.bytes.%lu.bin", selector == @selector(setVertexBytes:length:atIndex:) ? @"vs" : @"ps", (unsigned long)slot];
        carbon_post_bytes(capture, name, bytes, length);
    } else if (selector == @selector(drawPrimitives:vertexStart:vertexCount:) ||
               selector == @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:) ||
               selector == @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:)) {
        ++draws;
    }
    [invocation invokeWithTarget:recording];
    [invocation invokeWithTarget:live];
}
@end

static void carbon_post_draw_state(CarbonPostCapture *capture, Obj *vs, Obj *ps,
                                   const ShaderEntry *vse, const ShaderEntry *pse,
                                   const DrawAttr *attr, int nattr, const uint32_t *strides, uint32_t streams,
                                   uint32_t type, uint32_t prims, int indexed, int32_t base_vertex,
                                   uint32_t min_index, uint32_t num_vertices, uint32_t start, uint32_t up_vertices,
                                   uint32_t up_stride, uint32_t up_indices, uint32_t up_index_fmt, int ff) {
    capture->state[@"operation"] = @"draw";
    capture->state[@"fixed_function"] = @(ff);
    capture->state[@"rt"] = @(dev.rt[0]);
    capture->state[@"ds"] = @(dev.ds);
    capture->state[@"vs_key"] = [NSString stringWithFormat:@"%016llx", (unsigned long long)vse->key];
    capture->state[@"ps_key"] = [NSString stringWithFormat:@"%016llx", (unsigned long long)pse->key];
    capture->state[@"primitive"] = @[@(type), @(prims), @(indexed), @(base_vertex), @(min_index), @(num_vertices), @(start)];
    capture->state[@"up_stride"] = @(up_stride);
    capture->state[@"fvf"] = @(dev.fvf);
    carbon_post_bytes(capture, @"vs.tokens.bin", vs->tokens, vs->ntokens * sizeof *vs->tokens);
    carbon_post_bytes(capture, @"ps.tokens.bin", ps->tokens, ps->ntokens * sizeof *ps->tokens);
    carbon_post_bytes(capture, @"vs.options.bin", &vse->opt, sizeof vse->opt);
    carbon_post_bytes(capture, @"ps.options.bin", &pse->opt, sizeof pse->opt);
    carbon_post_bytes(capture, @"vs.constants.bin", dev.vsc, sizeof dev.vsc);
    carbon_post_bytes(capture, @"ps.constants.bin", dev.psc, sizeof dev.psc);
    carbon_post_bytes(capture, @"render_states.bin", dev.rs, sizeof dev.rs);
    carbon_post_bytes(capture, @"sampler_states.bin", dev.ss, sizeof dev.ss);
    carbon_post_bytes(capture, @"texture_stages.bin", dev.tss, sizeof dev.tss);
    carbon_post_bytes(capture, @"texture_handles.bin", dev.tex, sizeof dev.tex);
    carbon_post_bytes(capture, @"viewport.bin", dev.viewport, sizeof dev.viewport);
    carbon_post_bytes(capture, @"scissor.bin", dev.scissor, sizeof dev.scissor);
    NSMutableArray *declaration = [NSMutableArray new];
    for (int i = 0; i < nattr; ++i)
        [declaration addObject:@[@(attr[i].reg), @(attr[i].fmt_type), @(attr[i].buf), @(attr[i].zero), @(attr[i].offset)]];
    capture->state[@"declaration"] = declaration;
    NSMutableDictionary *stream_strides = [NSMutableDictionary new];
    uint32_t count = prim_vertices(type, prims), first = start;
    if (indexed) {
        Obj *index = obj(dev.indices);
        uint32_t src = up_indices ?: (index ? index->mem[0] : 0);
        uint32_t fmt = up_indices ? up_index_fmt : (index ? index->fmt : 0);
        unsigned size = fmt == 102 ? 4 : 2;
        if (!src || !count) { capture->state[@"incomplete"] = @"missing index data"; return; }
        src += start * size;
        carbon_post_bytes(capture, @"indices.bin", G + src, count * size);
        capture->state[@"index_size"] = @(size);
        uint32_t lo = UINT32_MAX, hi = 0;
        for (uint32_t i = 0; i < count; ++i) {
            uint32_t value = size == 4 ? M32(src + i * size) : M16(src + i * size);
            if (value < lo) lo = value;
            if (value > hi) hi = value;
        }
        first = base_vertex + lo;
        count = hi - lo + 1;
    } else if (up_vertices) first = 0;
    capture->state[@"first_vertex"] = @(first);
    capture->state[@"vertex_count"] = @(count);
    for (unsigned s = 0; s < 16; ++s) if (streams & (1u << s)) {
        Obj *buffer = obj(dev.stream[s]);
        uint32_t src = up_vertices ?: (buffer ? buffer->mem[0] + dev.stream_off[s] : 0);
        if (!src) { capture->state[@"incomplete"] = @"missing vertex stream"; continue; }
        carbon_post_bytes(capture, [NSString stringWithFormat:@"stream.%u.bin", s],
                          G + src + (size_t)first * strides[s], (size_t)count * strides[s]);
        stream_strides[[@(s) stringValue]] = @(strides[s]);
    }
    capture->state[@"strides"] = stream_strides;
}

static CarbonPostEncoder *carbon_post_begin(unsigned checkpoint, const char *name, id<MTLTexture> target,
                                            id<MTLRenderPipelineState> pso, id<MTLTexture> __strong references[2]) {
    begin_pass();                 // materialize any pending native clear before reading its target
    end_pass();
    ensure_cmd();
    CarbonPostCapture *capture = carbon_post_open(checkpoint, name);
    if (!capture) return nil;
    carbon_post_image(capture, @"before", target, 0, 0);
    for (unsigned i = 0; i < sizeof carbon_post_formats / sizeof *carbon_post_formats; ++i) {
        id<MTLTexture> reference = carbon_post_target(target, carbon_post_formats[i], target.sampleCount);
        if (carbon_post_copy_image(target, reference)) references[i] = reference;
        else capture->state[@"incomplete"] = @"destination seed failed";
    }
    CarbonPostEncoder *tee = [CarbonPostEncoder alloc];
    tee->capture = capture;
    tee->recording = rt_render_list_new_compact();
    tee->textures = [NSMutableDictionary new];
    tee->expected = pso;
    return tee;
}

static void carbon_post_finish(CarbonPostEncoder *tee, id<MTLTexture> target, id<MTLTexture> depth,
                               id<MTLTexture> __strong references[2], Obj *vs, Obj *ps,
                               const ShaderEntry *vse, const ShaderEntry *pse, uint64_t pipeline_key,
                               const DrawAttr *attr, int nattr, const uint32_t *strides, uint32_t streams,
                               int need_zero, const uint32_t *rs, int blend, int a2c) {
    end_pass();
    CarbonPostCapture *capture = tee->capture;
    capture->state[@"draws"] = @(tee->draws);
    if (tee->draws != 1 || tee->replaced) capture->state[@"incomplete"] = @"non-native or missing draw";
    if (depth && ((rs[7] && rs[14]) || rs[52])) capture->state[@"incomplete"] = @"draw writes depth or uses stencil";
    else if (depth && rs[7]) carbon_post_image(capture, @"depth", depth, 0, 0);
    for (NSString *name in [tee->textures.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        id<MTLTexture> texture = tee->textures[name];
        if (texture == target || texture.parentTexture == target) capture->state[@"incomplete"] = @"source aliases destination";
        carbon_post_texture(capture, name, texture);
    }
    carbon_post_image(capture, @"live", target, 0, 0);
    if (!capture->state[@"incomplete"]) {
        static Map pipelines;
        for (unsigned i = 0; i < sizeof carbon_post_formats / sizeof *carbon_post_formats; ++i) {
            id<MTLTexture> reference = references[i];
            MTLPixelFormat format = carbon_post_formats[i];
            uint64_t key = fnv(&format, sizeof format, pipeline_key);
            id<MTLRenderPipelineState> pso = (__bridge id)map_get(&pipelines, key);
            if (!pso) {
                id<MTLFunction> vertex = carbon_post_shader(vs, vse), fragment = carbon_post_shader(ps, pse);
                if (!vertex || !fragment) { capture->state[@"incomplete"] = @"retail shader unavailable"; break; }
                MTLRenderPipelineDescriptor *desc = draw_pipeline_descriptor(vertex, fragment, attr, nattr, strides,
                    streams, need_zero, reference, depth, rs, blend, a2c);
                NSError *error = nil;
                pso = [mtl newRenderPipelineStateWithDescriptor:desc error:&error];
                if (!pso) { capture->state[@"incomplete"] = error.localizedDescription ?: @"retail pipeline failed"; break; }
                map_put(&pipelines, key, pso);
            }
            tee->replay = [cmd renderCommandEncoderWithDescriptor:carbon_post_pass(reference, depth, MTLLoadActionLoad)];
            tee->pipeline = pso;
            id recording = i == 0 ? rt_render_list_clone(tee->recording) : tee->recording;
            rt_render_list_replay(recording, (id<MTLRenderCommandEncoder>)tee);
            [tee->replay endEncoding];
            tee->replay = nil;
            carbon_post_image(capture, carbon_post_reference_names()[i], reference, 0, 0);
        }
    }
    carbon_post_manifest(capture);
}
