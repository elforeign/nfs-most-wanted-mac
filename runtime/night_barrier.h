// night_barrier.h - the race route barrier keeps its authored brightness at night (night_barrier.m tags its textures).
//
// The barrier (XO_TrackBarrier* scenery: neon chevrons, additive, over a translucent stripe layer) draws through
// IDI_WORLD_FX, lit by DiffuseColour and AmbientColour like any wall. Retail never darkens those, so the barrier
// always reads as a lit sign; the day-night clock's night blend took it down with the scenery and left faint
// chevron shapes hanging over the road. A sign that emits its own light does not follow the sky: its draws get the
// two light constants at their authored luminance (divided by the night change of sun + sky).
#pragma once
#include <math.h>
#include <stdint.h>
#include <string.h>
#include "game_select.h"
#include "d3d9_internal.h"
#include "../host/shaders/sm_translate.h"
#include "daynight.h"

// TextureInfoPlatInterface::Init hook (x360_textures.m): tags the D3D texture of a barrier TextureInfo.
void night_barrier_texture(uint32_t ti, uint32_t pi);

int postfx_look_variant(const char *v);
// render.m, per draw: the vertex float constants for a draw whose stage 0 holds a tagged texture, with the world
// light restored; NULL leaves the draw alone (by day, any other texture, a shader without the two constants, or
// the held `barrierold` look variant). `k`/`n`: the vertex shader's named constants; `vsc`: the device registers.
static inline const float *night_barrier_constants(uint32_t tex0, const SmConstant *k, int n, const float (*vsc)[4]) {
#if NFS_GAME == NFS_GAME_MW
    float level = daynight_rain_level();
    if (!(level < 1)) return NULL;
    Obj *o = obj(tex0);
    if (!o || !o->night_barrier || postfx_look_variant("barrierold")) return NULL;
    static float lit[256][4];
    float gain = 1 / fmaxf(level, 1.0f / 64);
    int found = 0;
    for (int i = 0; i < n; ++i) {
        if (k[i].set != 2 || k[i].reg >= 256 || (strcmp(k[i].name, "DiffuseColour") && strcmp(k[i].name, "AmbientColour"))) continue;
        if (!found++) memcpy(lit, vsc, sizeof lit);
        for (int j = 0; j < 3; ++j) lit[k[i].reg][j] = vsc[k[i].reg][j] * gain;
    }
    return found ? lit[0] : NULL;
#else   // the later game authors its barriers for the night
    (void)tex0; (void)k; (void)n; (void)vsc;
    return NULL;
#endif
}
