// Optional clock-aligned sun-map fit. Returns zero without writing when off.
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
int daynight_shadows_fit(const float player_view[16], float focus_x, float focus_y,
                        const float light[3], float focus_near, float focus_far,
                        float projection[16]);
#ifdef __cplusplus
}
#endif
