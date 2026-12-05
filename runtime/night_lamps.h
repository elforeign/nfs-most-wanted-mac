#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct {
    float position[3], radius, rgb[3], gain, soft;   // falloff gain / (2 d2 + soft)
    uint32_t fixture; // scenery section in the high word, ordinal + 1 in the low word
} NightLamp;

#define NIGHT_LAMP_WARM_K 2700.f
static inline float night_lamp_gain(const NightLamp *lamp) {
    return lamp->gain > 0 ? lamp->gain : 2.f * 35.f;
}
static inline float night_lamp_soft(const NightLamp *lamp) {
    return lamp->gain > 0 ? lamp->soft : 18.f;
}

// Shared by the world receiver pass and the forward car material.
#define NIGHT_LAMP_RADIANCE_MSL \
"static float night_lamp_incident(float d2,float numerator,float soft,float inner2,float outer2,float incidence) {\n" \
"    return numerator*(1.f-smoothstep(inner2,outer2,d2))*incidence/max(2.f*d2+soft,1e-6f);\n" \
"}\n" \
"static float night_lamp_shoulder(float lux,float knee) {\n" \
"    return knee*(1.f-exp(-lux/knee));\n" \
"}\n"

// Owned by the streamed list. Reacquire after any load/unload or call that refreshes it.
const NightLamp *night_lamps_current(unsigned *count);
enum { NIGHT_LAMP_PACK_HEADER = 16, NIGHT_LAMP_FIRST_FLARE = 128, NIGHT_LAMP_FLARE_STRIDE = 48 };
int night_lamps_fixture_name(const void *name, size_t size);
// Populate the immutable bulb mesh catalog once, before the scenery loader runs.
size_t night_lamps_load_heads(void);
// Return an unlinked flare chunk and the native source ordinals owned by its caller.
uint32_t night_lamps_scenery_pack(uint32_t header, uint32_t *size, uint16_t **ordinals);
