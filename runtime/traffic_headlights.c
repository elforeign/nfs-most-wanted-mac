// Night road glow ahead of the other cars (On by default, NFS_TRAFFIC_HEADLIGHTS=0 turns it off; needs NFS_DAYNIGHT=on).
// Retail owns a headlight ground quad: RenderTextureHeadlights 00738180 draws 2PLAYERHEADLIGHT1 additively,
// 3..23 m ahead of the car and 9.8 m wide, colour 0x40CCCCCC (00903524). RenderFlaresOnCar 00742950 calls it
// only for the wet-road reflection view, as retail's world is always day. With the clock driving and a lamp
// level L > 0 this draws the same quad in the main view, on the road plane, for every car but the player's
// (which has the projected beam). The quad's alpha follows L, so dusk fades it in with the lamp flares.
#include "host.h"
#include "daynight.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

enum {
    FLOW = 0x00925E90u,
    CONNECTIONS = 0x009B37CCu, CONNECTION_COUNT = 0x009B37D4u,   // RenderVehicleFlares 00750B00's car vector
    PLAYERS = 0x0092D87Cu, PLAYER_COUNT = 0x0092D884u,           // local players (00425200)
    QUAD = 0x00738180u, QUAD_COLOUR = 0x00903524u,
};
#define NOSE 2.5f

static int enabled(void) {
    static int on = -1;
    if (on < 0) {
        const char *e = getenv("NFS_TRAFFIC_HEADLIGHTS");
        on = !(e && (!strcmp(e, "0") || !strcasecmp(e, "off")));
    }
    return on;
}

// World ID of the first local player's car (IPlayer+1C slot 0, GetSimable +4, GetWorldID +70); 0 if none.
static uint32_t player_world_id(const Cpu *in) {
    uint32_t list = M32(PLAYERS), count = M32(PLAYER_COUNT), player = 0;
    if (!list || !count || count > 8) return 0;
    for (unsigned i = 0; i < count && !player; ++i) {
        uint32_t p = M32(list + 4 * i);
        if (p && !M32(p + 0x1c)) player = p;
    }
    if (!player) return 0;
    Cpu c = *in;
    c.ecx = player;
    uint32_t sim = call_guest(&c, M32(M32(player) + 4), 0, NULL);
    if (!sim) return 0;
    c.ecx = sim;
    return call_guest(&c, M32(M32(sim) + 0x70), 0, NULL);
}

uint64_t diag_current_frame(void);
int postfx_look_variant(const char *v);   // BOOT_DIAG_LOOK_AB `trafficoff`: the same held frame without the quads

// Called after RenderVehicleFlares(view, reflexion, type) returned.
void traffic_headlights_draw(const Cpu *in, uint32_t view, uint32_t reflexion, uint32_t type) {
    if (!enabled() || !view || M32(view + 4) != 1 || reflexion || type || M32(FLOW) != 6) return;
    if (diag_on && postfx_look_variant("trafficoff")) return;
    if (!(daynight_headlight_scale() > 1)) return;               // clock off, or day
    float level = daynight_lamp_level();
    if (!(level > 0)) return;
    uint32_t cars = M32(CONNECTIONS), n = M32(CONNECTION_COUNT);
    if (!cars || !n || n > 256) return;
    static uint32_t matrix;
    if (!matrix) matrix = galloc(0x40);
    uint32_t player = player_world_id(in), colour = M32(QUAD_COLOUR);
    uint32_t alpha = (uint32_t)lroundf((colour >> 24) * fminf(level, 1));
    M32(QUAD_COLOUR) = (colour & 0x00FFFFFFu) | alpha << 24;
    unsigned drawn = 0, seen = 0;
    for (unsigned i = 0; i < n; ++i) {
        uint32_t car = M32(cars + 4 * i), info;
        // The same admission as 00750B00: a live, drawn car with render info.
        if (!car || G[car + 0x60] || M32(car + 0x28) != 3 || !(info = M32(car + 0x44))) continue;
        ++seen;
        if (player && M32(car + 0x30) == player) continue;
        if ((M32(info + 0x1624) & 3) == 3) continue;             // both headlights broken (00742950's off bits)
        Cpu c = *in;
        c.ecx = car;
        uint32_t a[] = { matrix };
        call_guest(&c, M32(M32(car) + 0x18), 1, a);              // car-to-world matrix, as 00750B00 fetches it
        // The quad starts 3 m ahead of the origin, tuned for a car's 2.5 m nose. A longer nose (a truck's cab)
        // moves it forward along the car's X axis by the excess (+A0: the bounding box maximum 00742950 culls with).
        float nose = MF32(info + 0xA0) - NOSE;
        if (isfinite(nose) && nose > 0 && nose < 10)
            for (int k = 0; k < 3; ++k) MF32(matrix + 0x30 + 4 * k) += nose * MF32(matrix + 4 * k);
        float ground = MF32(info + 0x1178), z = MF32(matrix + 0x38);   // +1178: road height under the car
        if (isfinite(ground) && fabsf(z - ground) < 1.5f) MF32(matrix + 0x38) = ground + .03f;
        c = *in;
        c.ecx = info;
        uint32_t q[] = { view, matrix, 0 };
        call_guest(&c, QUAD, 3, q);
        ++drawn;
    }
    M32(QUAD_COLOUR) = colour;
    if (diag_on) {
        static uint64_t logged = UINT64_MAX;
        uint64_t frame = diag_current_frame();
        if (frame != logged && frame % 60 == 0) {
            logged = frame;
            diag_event("traffic_headlights: frame=%llu cars=%u drawn=%u level=%.4f alpha=%u",
                       (unsigned long long)frame, seen, drawn, (double)level, alpha);
        }
    }
}
