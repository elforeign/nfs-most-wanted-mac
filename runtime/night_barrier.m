// night_barrier.m - tags the race route barrier's textures for night_barrier.h's draw-time light restore.
#include "night_barrier.h"
#include "render_internal.h"

// The game's own test for these textures (TextureInfoPlatInterface::Init 006D6820): the first 16 characters.
void night_barrier_texture(uint32_t ti, uint32_t pi) {
    if (!pi) return;
    Obj *o = obj(M32(pi + 0x18));
    if (!o) return;
    o->night_barrier = !strncmp((const char *)G + ti + 0x0C, "SFX_TRACKBARRIER", 16);
    if (diag_on && o->night_barrier) diag_event("night_barrier: tagged %08X %.24s tex %08X", M32(ti + 0x24), (const char *)G + ti + 0x0C, o->guest);
}
