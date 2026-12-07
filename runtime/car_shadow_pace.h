#ifndef CAR_SHADOW_PACE_H
#define CAR_SHADOW_PACE_H

#include <stdbool.h>
#include <stddef.h>

enum { CAR_SHADOW_PACE_CAP = 12 };

typedef enum {
    CAR_SHADOW_PACE_KNOWN,
    CAR_SHADOW_PACE_NEW,
    CAR_SHADOW_PACE_SKIP,
} CarShadowPacePart;

static inline bool car_shadow_pace_needed(size_t missing, bool has_scene) {
    return has_scene && missing > CAR_SHADOW_PACE_CAP;
}

static inline bool car_shadow_pace_first_batch(size_t missing, bool has_scene) {
    return !has_scene && missing > CAR_SHADOW_PACE_CAP;
}

// Revisit the current snapshot in each pass. Choosing a BLAS makes later
// parts that share it skip, including when they belong to another entity.
static inline void car_shadow_pace_select(
    size_t count, void *context,
    CarShadowPacePart (*classify)(void *, size_t), void (*choose)(void *, size_t))
{
    for (unsigned pass = CAR_SHADOW_PACE_KNOWN; pass <= CAR_SHADOW_PACE_NEW; ++pass) {
        size_t budget = CAR_SHADOW_PACE_CAP;
        for (size_t i = 0; i < count; ++i) {
            if (classify(context, i) != pass) continue;
            if (pass == CAR_SHADOW_PACE_NEW && budget-- == 0) break;
            choose(context, i);
        }
    }
}

#endif
