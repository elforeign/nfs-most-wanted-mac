// Setup accepts developer tools from the macOS 14 kit on, and Metal grew after it: residency sets in the macOS 15 kit, the
// denoiser path tracing uses in the macOS 26 kit. With an older kit this header declares the parts the runtime uses.
// Classes are looked up by name, so nothing links against a symbol the older kit lacks; the features work on a newer
// macOS whichever kit built the game. Checked by old_kit_test.py.
#pragma once
#include <Availability.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 150000
@interface MTLCompileOptions (OldKit)
@property (readwrite, nonatomic) NSInteger mathMode;
@end
@protocol MTLAllocation <NSObject>
@end
@interface MTLResidencySetDescriptor : NSObject <NSCopying>
@property (nullable, copy, nonatomic) NSString *label;
@property (nonatomic) NSUInteger initialCapacity;
@end
@protocol MTLResidencySet <NSObject>
- (void)requestResidency;
- (void)addAllocations:(const id<MTLAllocation> _Nonnull[_Nonnull])allocations count:(NSUInteger)count;
- (void)commit;
@end
// Send these to (id)device and (id)command buffer: the older kit's protocols do not have them.
@protocol OldKitResidency
- (nullable id<MTLResidencySet>)newResidencySetWithDescriptor:(nonnull MTLResidencySetDescriptor *)d
                                                        error:(NSError *_Nullable *_Nullable)error;
- (void)useResidencySet:(nonnull id<MTLResidencySet>)set;
@end
#endif
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 260000
@protocol MTLFXTemporalDenoisedScaler <NSObject>
@property (nonatomic, readonly) MTLTextureUsage colorTextureUsage;
@property (nonatomic, retain, nullable) id<MTLTexture> colorTexture;
@property (nonatomic, readonly) MTLTextureUsage depthTextureUsage;
@property (nonatomic, retain, nullable) id<MTLTexture> depthTexture;
@property (nonatomic, readonly) MTLTextureUsage motionTextureUsage;
@property (nonatomic, retain, nullable) id<MTLTexture> motionTexture;
@property (nonatomic, readonly) MTLTextureUsage diffuseAlbedoTextureUsage;
@property (nonatomic, retain, nullable) id<MTLTexture> diffuseAlbedoTexture;
@property (nonatomic, readonly) MTLTextureUsage specularAlbedoTextureUsage;
@property (nonatomic, retain, nullable) id<MTLTexture> specularAlbedoTexture;
@property (nonatomic, readonly) MTLTextureUsage normalTextureUsage;
@property (nonatomic, retain, nullable) id<MTLTexture> normalTexture;
@property (nonatomic, readonly) MTLTextureUsage roughnessTextureUsage;
@property (nonatomic, retain, nullable) id<MTLTexture> roughnessTexture;
@property (nonatomic, readonly) MTLTextureUsage outputTextureUsage;
@property (nonatomic, retain, nullable) id<MTLTexture> outputTexture;
@property (nonatomic) float motionVectorScaleX;
@property (nonatomic) float motionVectorScaleY;
@property (nonatomic) float preExposure;
@property (nonatomic) BOOL shouldResetHistory;
@property (readwrite, nonatomic, getter=isDepthReversed) BOOL depthReversed;
- (void)encodeToCommandBuffer:(nonnull id<MTLCommandBuffer>)commandBuffer;
@end
@interface MTLFXTemporalDenoisedScalerDescriptor : NSObject <NSCopying>
@property (readwrite, nonatomic) MTLPixelFormat colorTextureFormat;
@property (readwrite, nonatomic) MTLPixelFormat depthTextureFormat;
@property (readwrite, nonatomic) MTLPixelFormat motionTextureFormat;
@property (readwrite, nonatomic) MTLPixelFormat diffuseAlbedoTextureFormat;
@property (readwrite, nonatomic) MTLPixelFormat specularAlbedoTextureFormat;
@property (readwrite, nonatomic) MTLPixelFormat normalTextureFormat;
@property (readwrite, nonatomic) MTLPixelFormat roughnessTextureFormat;
@property (readwrite, nonatomic) MTLPixelFormat outputTextureFormat;
@property (readwrite, nonatomic) NSUInteger inputWidth;
@property (readwrite, nonatomic) NSUInteger inputHeight;
@property (readwrite, nonatomic) NSUInteger outputWidth;
@property (readwrite, nonatomic) NSUInteger outputHeight;
- (nullable id<MTLFXTemporalDenoisedScaler>)newTemporalDenoisedScalerWithDevice:(nonnull id<MTLDevice>)device;
+ (BOOL)supportsDevice:(nonnull id<MTLDevice>)device;
@end
#endif

// Fast maths that keeps infinities and NaNs. macOS 14 only knows fast maths on or off, and on drops them.
static inline void shader_relaxed_math(MTLCompileOptions *_Nonnull options) {
    if (@available(macOS 15.0, *)) options.mathMode = 1;  // MTLMathModeRelaxed
    else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        options.fastMathEnabled = NO;
#pragma clang diagnostic pop
    }
}

static inline Class _Nullable metalfx_denoiser_class(void) {
    return NSClassFromString(@"MTLFXTemporalDenoisedScalerDescriptor");
}
