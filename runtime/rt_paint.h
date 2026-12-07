#pragma once
#include "game_select.h"
#include <stdlib.h>
#include <string.h>

static inline int rt_paint_requested(void) {
#if NFS_GAME == NFS_GAME_MW
    const char *option = getenv("NFS_RT_PAINT_REFLECTIONS");
    return option && (!strcmp(option, "1") || !strcmp(option, "on"));
#else
    return 0;
#endif
}

#if NFS_GAME == NFS_GAME_MW && defined(__OBJC__)
#import <Metal/Metal.h>

enum { RT_PAINT_VARIANT = 1u << 24 };
struct Cpu;
extern int rt_paint_on;
void rt_paint_init(void);
void rt_paint_capture_face(unsigned face, uint32_t cube);
void rt_paint_forget_cube(uint32_t cube);
int rt_paint_car(const struct Cpu *c);
void rt_paint_queue_append(unsigned index, int player);
int rt_paint_queue_owner(uint32_t record);
void rt_paint_queue_reset(void);
extern int rt_paint_player_draw;
int rt_paint_ready(void);
int rt_paint_shader_hash(uint64_t hash);
char *rt_paint_shader(const char *source);
void rt_paint_bind(id<MTLRenderCommandEncoder> encoder, const float fixup[2]);
#endif
