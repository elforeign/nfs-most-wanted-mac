#import <CoreMotion/CoreMotion.h>
#import <Foundation/Foundation.h>
#include <time.h>
#include "g4_headtrack.h"

void diag_event(const char *fmt, ...);

static CMHeadphoneMotionManager *manager API_AVAILABLE(macos(14.0));
static dispatch_source_t watchdog;
static HeadPose *motion_feed;
static HeadCenter motion_center;
static uint64_t motion_deadline;
static bool reported_fallback;

// Only the serial motion queue touches these fields after startup.
static void motion_unavailable(const char *reason) {
    head_pose_clear(motion_feed);
    motion_center.ready = false;
    motion_deadline = 0;
    if (!reported_fallback) {
        reported_fallback = true;
        diag_event("g4 head tracking: %s, using camera-relative audio", reason);
    }
}

const char *g4_head_motion_prepare(void) {
    if (@available(macOS 14.0, *)) {
        CMAuthorizationStatus status = [CMHeadphoneMotionManager authorizationStatus];
        if (status == CMAuthorizationStatusDenied || status == CMAuthorizationStatusRestricted)
            return "motion permission unavailable";
        CMHeadphoneMotionManager *device = [[CMHeadphoneMotionManager alloc] init];
        if (!device.deviceMotionAvailable) return "no motion-capable headphones";
        NSString *usage = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSMotionUsageDescription"];
        if (!usage.length) return "app bundle has no motion usage description";
        manager = device;
        return NULL;
    }
    return "headphone motion requires macOS 14 or later";
}

void g4_head_motion_start(HeadPose *feed) {
    if (@available(macOS 14.0, *)) {
        motion_feed = feed;
        dispatch_queue_t motion_queue = dispatch_queue_create("g4.head-motion", DISPATCH_QUEUE_SERIAL);
        NSOperationQueue *updates = [[NSOperationQueue alloc] init];
        updates.maxConcurrentOperationCount = 1;
        updates.underlyingQueue = motion_queue;
        motion_deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 3 * NSEC_PER_SEC;
        watchdog = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, motion_queue);
        dispatch_source_set_timer(watchdog, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4),
                                  NSEC_PER_SEC / 4, NSEC_PER_SEC / 20);
        dispatch_source_set_event_handler(watchdog, ^{
            if (motion_deadline && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= motion_deadline)
                motion_unavailable("headphone motion data unavailable");
        });
        dispatch_activate(watchdog);
        [manager startDeviceMotionUpdatesToQueue:updates withHandler:^(CMDeviceMotion *motion, NSError *error) {
            if (!motion || error) {
                motion_unavailable("headphone motion data unavailable");
                return;
            }
            CMQuaternion raw = motion.attitude.quaternion;
            HeadQuaternion q = {raw.x, raw.y, raw.z, raw.w};
            double norm = head_quat_dot(q, q);
            if (!isfinite(norm) || norm < .5 || !isfinite(motion.timestamp)) return;
            motion_deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 3 * NSEC_PER_SEC / 4;
            head_pose_publish(feed, head_motion_relative(&motion_center, head_quat_normalize(q), motion.timestamp));
        }];
    }
}
