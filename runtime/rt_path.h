#pragma once
#include "game_select.h"

int rt_path_requested(void);
int rt_path_materials(void);
int rt_path_hold(void);
#ifdef __OBJC__
#import <Metal/Metal.h>
enum { RT_PATH_WIDTH = 1920, RT_PATH_HEIGHT = 1080 };
#define RT_PATH_MATTE 0
#define RT_PATH_PAINT 1
#define RT_PATH_GLASS 2
#define RT_PATH_ROAD 3
#define RT_PATH_PRELIT 4
#define RT_PATH_TRIM 5
#define RT_PATH_RASTER 6
#define RT_PATH_TEXTURED 8
#define RT_PATH_WRAP_U 16
#define RT_PATH_WRAP_V 32
// Tier 2 direct argument-buffer records. The GPU sees a texture followed by flags.
typedef struct { MTLResourceID texture; uint32_t flags, padding; } RTPathMaterial;
typedef struct { _Float16 uv[3][2]; } RTPathUV;
_Static_assert(sizeof(RTPathMaterial) == 16 && sizeof(RTPathUV) == 12, "Metal path material layout");
static inline RTPathMaterial rt_path_material(id<MTLTexture> texture, uint32_t flags) {
    RTPathMaterial material = {.flags=flags};
    if (texture) {
        material.texture = texture.gpuResourceID;
        material.flags |= RT_PATH_TEXTURED;
    }
    return material;
}
int rt_path_ready(void);
#if NFS_GAME == NFS_GAME_MW
int rt_path_scaled(void);
id<MTLTexture> rt_path_scene(id<MTLTexture> raster, id<MTLTexture> depth, id<MTLTexture> surface);
#else
struct RenderTex;
int rt_path_carbon_post(struct RenderTex *world, struct RenderTex *depth, uint32_t platform);
#endif
#endif
