// car_shadow_defer.h - the ray contact strips of the car ground shadow wait for the opaque draws behind them.
//
// CarRenderInfo::DrawAmbientShadow 00743EA0 draws each car's strips straight away; the car's own parts are queued
// and drawn right after, opaque parts first. In that order every strip pixel under a car body traces its three
// contact rays and is then overwritten. The strips are recorded instead and replayed once the opaque draws that
// follow them are in the depth buffer, so the depth test removes the hidden pixels before any ray starts.
// The picture is the same as in the game's order: a later opaque draw replaces the strip's colour wherever it
// lands. Depth alone cannot say that for a surface between the strip (2 cm above the road) and the road, such as
// the bottom of a tyre, so each such draw also sets one stencil bit and the replayed strips skip marked samples.
#pragma once
#include <stdint.h>

enum { CAR_DEFER_FLUSH, CAR_DEFER_STRIP, CAR_DEFER_COVER };
enum { CAR_DEFER_STENCIL = 0x80 };

// What a scene draw does while strips wait. rs: the D3D9 render states; blend: alpha blending on;
// strip: a ray contact strip that may be recorded; strip_write: the colour channels the waiting strips write.
// A draw may pass the waiting strips only when it replaces every channel they write and writes depth.
static inline int car_shadow_defer_step(int strip, const uint32_t *rs, int blend, uint32_t strip_write) {
    if (rs[52]) return CAR_DEFER_FLUSH;                  // the game's own stencil use
    if (strip) return CAR_DEFER_STRIP;
    uint32_t need = strip_write & 15;
    return !blend && rs[7] && rs[14] && (rs[168] & need) == need ? CAR_DEFER_COVER : CAR_DEFER_FLUSH;
}

// The stencil states of a copy of rs: a cover draw sets the bit wherever it writes, a strip tests it.
static inline void car_shadow_defer_states(uint32_t *rs, int role) {
    rs[52] = 1; rs[53] = rs[54] = 1; rs[57] = CAR_DEFER_STENCIL;                            // KEEP on fail
    if (role == CAR_DEFER_STRIP) { rs[55] = 1; rs[56] = 6; rs[58] = CAR_DEFER_STENCIL; rs[59] = 0; }   // NOTEQUAL
    else { rs[55] = 3; rs[56] = 8; rs[58] = 255; rs[59] = CAR_DEFER_STENCIL; }               // ALWAYS, REPLACE
}
