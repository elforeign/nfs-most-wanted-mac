// Keep the clock's sun/moon bearing in the directional shadow map.
#include "daynight_shadows.h"
#include <stdlib.h>
#include <string.h>
#include <strings.h>

void x360_shadow_fit_unclamped(const float player_view[16], float focus_x, float focus_y,
                               const float light[3], float focus_near, float focus_far,
                               float projection[16]);

int daynight_shadows_fit(const float player_view[16], float focus_x, float focus_y,
                        const float light[3], float focus_near, float focus_far,
                        float projection[16]) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *e = getenv("NFS_DAYNIGHT_SHADOWS");
        enabled = !e || (strcmp(e, "0") && strcasecmp(e, "off"));
    }
    if (!enabled) return 0;
    x360_shadow_fit_unclamped(player_view, focus_x, focus_y, light, focus_near, focus_far, projection);
    return 1;
}
