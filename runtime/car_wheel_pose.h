// car_wheel_pose.h - where CarRenderInfo::Render (0074E160) draws a wheel, for the vehicle ray scene.
//
// The connection's wheel matrices hold spin, steering, suspension and the physics track. Render clears the track in
// place (loop at 0074F054), so the ray scene finds it set or zero depending on which of the two runs first in a frame.
// Render adds the rest on its way to the draw: the installed tyre's radius and width as a scale of the shared wheel
// model, the drawn track with the body kit's offset, a half turn for the left side (a mirror for the brakes), and the
// car's camber with the drop that goes with it.
#pragma once
#include <math.h>
#include <string.h>

typedef struct {
    float radius, width;  // CarRenderInfo +0x140, +0x130: scale of the wheel model
    float centre;         // +0x110: lateral centre with the kit offset, negated: negative on the left
    float half;           // wheel model width (+0x120 front, +0x124 rear) x width x the pivot share (00903314)
    float brake;          // brake offset (+0x150 front, +0x154 rear) as a share of the width
    float camber;         // the car record's +0xF0 front, +0xF8 rear: 7 degrees and 3 cm of drop per unit
} CarWheelPose;

// wheel: 0 front left, 1 front right, 2 rear right, 3 rear left. Row vectors, as the game's matrices.
static inline void car_wheel_pose(float out[16], const float connection[16], const CarWheelPose *p, unsigned wheel,
                                  int brake) {
    int left = wheel == 0 || wheel == 3;
    float side = left ? -1.f : 1.f;
    float radius = brake ? 1.f : p->radius, width = brake ? 1.f : p->width;
    float shift = !brake ? -p->half : p->brake != 0 ? p->brake*p->width-p->half : 0.f;
    // Scale and pivot, then LeftTireRotateZMatrix, then the connection's rotation without its track.
    float model[4][3] = {{brake ? 1.f : side*radius,0,0}, {0,side*width,0}, {0,0,radius}, {0,side*shift,0}};
    // Trunc as the game: 65536 angle units a turn, 458752 / 360 of them for each unit of camber.
    float a = (float)((int)(p->camber*458752.f)/360)*(6.28318531f/65536.f)*(left ? 1.f : -1.f);
    float c = cosf(a), s = sinf(a), turn[3][3];
    for (unsigned r = 0; r < 3; ++r) {
        const float *m = connection+4*r;
        turn[r][0] = m[0]; turn[r][1] = m[1]*c-m[2]*s; turn[r][2] = m[1]*s+m[2]*c;
    }
    memset(out,0,16*sizeof *out);
    for (unsigned r = 0; r < 4; ++r)
        for (unsigned col = 0; col < 3; ++col)
            out[4*r+col] = model[r][0]*turn[0][col]+model[r][1]*turn[1][col]+model[r][2]*turn[2][col];
    out[12] += connection[12];
    out[13] -= p->centre >= 0 ? p->centre-p->half : p->centre+p->half;
    out[14] += connection[14]-p->camber*.03f;
    out[15] = 1;
}
