/* Draw scope for the optional Carbon WATER fragment. The game's objects and
 * persistent sampler state stay untouched. */
#include <zlib.h>

typedef enum { WATER_OCEAN, WATER_RIVER, WATER_LAKE } CarbonWaterBody;
typedef struct {
    uint32_t key;
    CarbonWaterBody kind;
    unsigned width, height, offset, size;
    float bounds[4];
} CarbonWaterMask;
#include "gen/carbon_water_shore.inc"

uint32_t carbon_water_inputs(CarbonWaterConstants *,int *);
unsigned carbon_water_capture_mode(int *);
RenderTex *carbon_envcube_water_texture(void);
int carbon_water_planar_safe(int preview);

typedef struct {
    CarbonWaterConstants constants;
    __unsafe_unretained id<MTLTexture> detail, cube, shore;
} CarbonWaterDraw;

static id<MTLTexture> carbon_water_detail(void) {
    static id<MTLTexture> image;
    if (image) return image;
    enum { EDGE = 64 };
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG8Unorm
        width:EDGE height:EDGE mipmapped:YES];
    desc.usage = MTLTextureUsageShaderRead;
    image = [mtl newTextureWithDescriptor:desc];
    if (!image) return nil;
    uint8_t texels[EDGE*EDGE*2];
    for (unsigned y=0; y<EDGE; ++y) for (unsigned x=0; x<EDGE; ++x) {
        float u = x*(2*M_PI/EDGE), v = y*(2*M_PI/EDGE);
        float a = sinf(3*u+2*v), b = sinf(4*u-5*v+.73f), c = sinf(9*u+8*v+2.1f);
        texels[2*(y*EDGE+x)] = (uint8_t)lroundf(127.5f + 60*a + 38*b + 19*c);
        texels[2*(y*EDGE+x)+1] = (uint8_t)lroundf(127.5f + 40*a - 48*b + 17*c);
    }
    for (unsigned level=0, edge=EDGE; edge; ++level, edge/=2) {
        [image replaceRegion:MTLRegionMake2D(0,0,edge,edge) mipmapLevel:level withBytes:texels bytesPerRow:2*edge];
        unsigned half = edge/2;
        for (unsigned y=0; y<half; ++y) for (unsigned x=0; x<half; ++x) for (unsigned i=0; i<2; ++i) {
            unsigned a = 2*(y*2*edge+x*2)+i;
            texels[2*(y*half+x)+i] = (texels[a]+texels[a+2]+texels[a+2*edge]+texels[a+2*edge+2]+2)/4;
        }
    }
    return image;
}

static id<MTLTexture> carbon_water_shore(const CarbonWaterMask *mask) {
    static id<MTLTexture> images[sizeof carbon_water_masks / sizeof *carbon_water_masks];
    // Contiguous pieces in a body share one mask and one upload.
    const CarbonWaterMask *first = carbon_water_masks;
    while (first->offset != mask->offset) ++first;
    id<MTLTexture> __strong *slot = &images[first-carbon_water_masks];
    if (*slot) return *slot;
    uLongf size = (uLongf)mask->width * mask->height;
    uint8_t *pixels = malloc(size);
    if (!pixels) return nil;
    if (uncompress(pixels,&size,carbon_water_shore_bytes+mask->offset,mask->size) == Z_OK &&
        size == (uLongf)mask->width * mask->height) {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
            width:mask->width height:mask->height mipmapped:NO];
        desc.usage = MTLTextureUsageShaderRead;
        *slot = [mtl newTextureWithDescriptor:desc];
        [*slot replaceRegion:MTLRegionMake2D(0,0,mask->width,mask->height) mipmapLevel:0
                   withBytes:pixels bytesPerRow:mask->width];
    }
    free(pixels);
    return *slot;
}

static unsigned carbon_water_draw_variant(Obj *ps, Obj *vs, CarbonWaterDraw *draw) {
    if (!carbon_water_pair(ps->tokens_hash,vs->tokens_hash)) return 0;
    int enabled = carbon_water_enabled();
    unsigned diagnostic = diag_on ? carbon_water_capture_mode(&enabled) : 0;
    if ((!enabled && !diagnostic) ||
        M32(0x00A99BBCu) != 6 || ssao_replay || lamp_replay || q_active || headlights_casting())
        return 0;
    Obj *color = obj(dev.rt[0]), *depth = obj(dev.ds);
    if (!color || !depth || (color->parent ?: color->guest) != M32(0x00AB04F4u) ||
        (depth->parent ?: depth->guest) != M32(0x00AB04F8u)) return 0;

    int planar = carbon_water_planar_safe(0), ready;
    uint32_t key = carbon_water_inputs(&draw->constants,&ready);
    const CarbonWaterMask *mask = carbon_water_masks;
    while (mask->key && mask->key != key) ++mask;
    unsigned variant = carbon_water_variant(diagnostic,enabled,ps->tokens_hash,vs->tokens_hash,
                                            1,ready && mask->key != 0,
                                            diagnostic == CARBON_WATER_PLANAR && carbon_water_planar_safe(1));
    if (variant == CARBON_WATER_COLOUR) {
        CarbonWaterConstants *w = &draw->constants;
        // Ocean: long swell; dam channel: directed flow; lake: quieter slopes.
        static const float profile[][5] = {
            /* scale, u drift, v drift, PCA amplitude, roughness */
            {.043f,.031f,.007f,.66f,.12f},
            {.092f,.082f,.047f,.78f,.16f},
            {.125f,.017f,.011f,.38f,.19f}
        };
        const float *p = profile[mask->kind];
        float time = w->animation[0];
        w->animation[0] = p[0];
        w->animation[1] = fmodf(time*p[1],1);
        w->animation[2] = fmodf(time*p[2],1);
        w->animation[3] = p[3];
        w->ambient[3] = mask->kind == WATER_LAKE ? .56f : 1;
        w->haze[3] = p[4];
        memcpy(w->shore,mask->bounds,sizeof w->shore);
        draw->detail = carbon_water_detail();
        draw->shore = carbon_water_shore(mask);
        if (!draw->detail || !draw->shore) variant = 0;
        RenderTex *cube = variant ? carbon_envcube_water_texture() : NULL;
        draw->cube = cube && cube->tex.textureType == MTLTextureTypeCube ? cube->tex : nil;
        w->options[0] = !!draw->cube;
        w->options[1] = planar;
    }
    if (diag_on && (diagnostic || enabled)) {
        static uint64_t last = UINT64_MAX;
        if (last != dev.frames && (diagnostic || dev.frames%120 == 0 ||
            postfx_look_variant("wateron") || postfx_look_variant("water18on") ||
            postfx_look_variant("water00on"))) {
            last = dev.frames;
            Obj *s2 = obj(dev.tex[2]);
            diag_event("WATER frame=%llu variant=%x solid=%08X s2=%08X size=%ux%u valid=%d cube=%d rain=%.3f",
                       (unsigned long long)dev.frames,variant,key,dev.tex[2],s2?s2->w:0,s2?s2->h:0,
                       planar,!!draw->cube,draw->constants.options[2]);
        }
    }
    return variant;
}

static void carbon_water_bind(const CarbonWaterDraw *draw) {
    [enc setFragmentBytes:&draw->constants length:sizeof draw->constants atIndex:7];
    id<MTLTexture> textures[] = { draw->detail, draw->cube ?: zero_texcube, draw->shore };
    for (unsigned i=0; i<3; ++i) {
        unsigned slot = i+3;
        [enc setFragmentTexture:textures[i] atIndex:slot];
        eb.ftex[slot] = (__bridge void *)textures[i];
    }
}
