#ifndef G4_HEADTRACK_H
#define G4_HEADTRACK_H

#include <math.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>

typedef struct { double x, y, z, w; } HeadQuaternion;
static const HeadQuaternion head_centered = {.w = 1};

// A single lock-free store publishes a coherent pose. Zero means no sample.
typedef struct { _Atomic uint64_t pose; } HeadPose;
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "the audio thread needs a lock-free pose");

const char *g4_head_motion_prepare(void);
void g4_head_motion_start(HeadPose *feed);

static inline double head_quat_dot(HeadQuaternion a, HeadQuaternion b) {
    return a.x*b.x + a.y*b.y + a.z*b.z + a.w*b.w;
}

static inline HeadQuaternion head_quat_normalize(HeadQuaternion q) {
    double s = 1 / sqrt(head_quat_dot(q, q));
    return (HeadQuaternion){q.x*s, q.y*s, q.z*s, q.w*s};
}

static inline void head_pose_publish(HeadPose *feed, HeadQuaternion q) {
    uint64_t x = (uint16_t)lrint(q.x * 32767), y = (uint16_t)lrint(q.y * 32767);
    uint64_t z = (uint16_t)lrint(q.z * 32767), w = (uint16_t)lrint(q.w * 32767);
    atomic_store_explicit(&feed->pose, x | (y << 16) | (z << 32) | (w << 48), memory_order_relaxed);
}

static inline void head_pose_clear(HeadPose *feed) {
    atomic_store_explicit(&feed->pose, 0, memory_order_relaxed);
}

typedef struct {
    HeadQuaternion reference, still;
    double since, last;
    bool ready, recentered;
} HeadCenter;

static inline HeadQuaternion head_motion_relative(HeadCenter *center, HeadQuaternion sample, double time) {
    if (!center->ready || time - center->last > .75 || time < center->last) {
        *center = (HeadCenter){.reference = sample, .still = sample, .since = time, .ready = true};
    } else if (fabs(head_quat_dot(sample, center->still)) < .999847695) { // 2 degrees
        center->still = sample;
        center->since = time;
        center->recentered = false;
    } else if (!center->recentered && time - center->since >= 10) {
        center->reference = sample;
        center->recentered = true;
    }
    center->last = time;
    HeadQuaternion r = center->reference, q = sample;
    // Core Motion attitude maps headphone coordinates into the reference
    // frame. Convert a neutral direction into current headphone coordinates
    // with inverse(current) * neutral. Swapping right and forward to match the
    // HRIR basis flips handedness, so the quaternion's vector changes sign.
    double x = q.w*r.x - q.x*r.w - q.y*r.z + q.z*r.y;
    double y = q.w*r.y + q.x*r.z - q.y*r.w - q.z*r.x;
    double z = q.w*r.z - q.x*r.y + q.y*r.x - q.z*r.w;
    return (HeadQuaternion){-y, -x, -z, head_quat_dot(q, r)};
}

enum { HEAD_POSE_TAU_MS = 32 };

typedef struct {
    const HeadPose *feed;
    HeadQuaternion rotation, target;
    uint64_t sample, revision;
} HeadTracking;

static inline bool head_tracking_advance(HeadTracking *tracking, unsigned frames) {
    uint64_t packed = atomic_load_explicit(&tracking->feed->pose, memory_order_relaxed);
    if (packed != tracking->sample) {
        tracking->sample = packed;
        tracking->target = packed ? head_quat_normalize((HeadQuaternion){
            (int16_t)packed, (int16_t)(packed >> 16), (int16_t)(packed >> 32), (int16_t)(packed >> 48),
        }) : head_centered;
    }
    HeadQuaternion a = tracking->rotation, b = tracking->target;
    double d = head_quat_dot(a, b);
    if (d < 0) {
        d = -d;
        b = (HeadQuaternion){-b.x, -b.y, -b.z, -b.w};
    }
    if (d >= 1 - 1e-11) {
        if (a.x == b.x && a.y == b.y && a.z == b.z && a.w == b.w) return false;
        tracking->rotation = b;
    } else {
        double blend = -expm1(-(double)frames / (48 * HEAD_POSE_TAU_MS));
        double u = 1 - blend, v = blend;
        if (d < .9995) {
            double arc = acos(d), inverse = 1 / sin(arc);
            u = sin(u * arc) * inverse;
            v = sin(v * arc) * inverse;
        }
        tracking->rotation = head_quat_normalize((HeadQuaternion){
            u*a.x + v*b.x, u*a.y + v*b.y, u*a.z + v*b.z, u*a.w + v*b.w,
        });
    }
    ++tracking->revision;
    return true;
}

static inline bool head_tracking_rotated(const HeadTracking *tracking) {
    return tracking && (tracking->rotation.x || tracking->rotation.y || tracking->rotation.z);
}

static inline void head_tracking_angles(const HeadTracking *tracking, double *azimuth, double *elevation,
                                        double *right) {
    const double radians = .01745329251994329577;
    double horizontal = cos(*elevation);
    double x = horizontal * cos(*azimuth * radians), y = horizontal * sin(*azimuth * radians);
    double z = sin(*elevation);
    HeadQuaternion q = tracking->rotation;
    double tx = 2 * (q.y*z - q.z*y), ty = 2 * (q.z*x - q.x*z), tz = 2 * (q.x*y - q.y*x);
    x += q.w*tx + q.y*tz - q.z*ty;
    y += q.w*ty + q.z*tx - q.x*tz;
    z += q.w*tz + q.x*ty - q.y*tx;
    *azimuth = atan2(y, x) / radians;
    *elevation = atan2(z, hypot(x, y));
    if (right) *right = y;
}

#endif
