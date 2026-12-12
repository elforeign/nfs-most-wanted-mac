#include "host.h"
#include <strings.h>

extern float carbon_fe_kx(void);
extern float carbon_fe_ky(void);

void carbon_movie_fit(Cpu *c, void (*original)(Cpu *)) {
    /* FE queue adapter and the live movie texture descriptor from 00598D00. */
    if (M32(c->esp) != 0x0070EFC4u || arg(c, 1) != 0x00A97BF0u) {
        original(c);
        return;
    }
    const char *movie = gptr(0x00A97A88u);
    int opening = !strncasecmp(movie, "Seq01_Opening", sizeof "Seq01_Opening");
    if (!opening && strncasecmp(movie, "EA_Bumper_WS", sizeof "EA_Bumper_WS")) {
        original(c);
        return;
    }

    /* This FE pass covers the presentation viewport. Invert the quad
       renderer's 640x480 normalization and the FE matrix about its center. */
    uint32_t width = M32(0x00AB06FCu), height = M32(0x00AB0700u);
    if (!width || !height) {
        original(c);
        return;
    }
    float kx = carbon_fe_kx();
    if (opening && kx >= 1.0f) {
        original(c);
        return;
    }
    float aspect = (float)width / (float)height;
    const float movie_aspect = 16.0f / 9.0f;
    float half_x = 320.0f / kx;
    float half_y = 240.0f / carbon_fe_ky();
    if (aspect > movie_aspect)
        half_x *= movie_aspect / aspect;
    else
        half_y *= aspect / movie_aspect;

    /* In WS_LETTERBOX_MOVIE the opening uses all 512 VP6 rows, including
       the 64-row bars. Expand the quad so its 384 picture rows fit. */
    if (opening)
        half_y *= 512.0f / 384.0f;

    /* Corner order from 00584700: top left, top right, bottom right, bottom left.
       0071C770 reads the queued quad synchronously. Preserve it for reuse. */
    uint32_t quad = arg(c, 0);
    uint32_t saved[4][2];
    for (unsigned i = 0; i < 4; ++i) {
        uint32_t vertex = quad + 16 * i;
        saved[i][0] = M32(vertex);
        saved[i][1] = M32(vertex + 4);
        MF32(vertex) = 320.0f + (i == 1 || i == 2 ? half_x : -half_x);
        MF32(vertex + 4) = 240.0f + (i >= 2 ? half_y : -half_y);
    }
    original(c);
    for (unsigned i = 0; i < 4; ++i) {
        uint32_t vertex = quad + 16 * i;
        M32(vertex) = saved[i][0];
        M32(vertex + 4) = saved[i][1];
    }
}
