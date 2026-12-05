// Absolute frame-slot wait: signals may abort Mach waits before the slot arrives.
#pragma once
#include <stdint.h>
#include <mach/mach_time.h>
#include <mach/kern_return.h>

static inline void pacewait_until(uint64_t deadline) {
    // Retry the same slot; an uninterrupted wait needs only the return-value check.
    while (mach_wait_until(deadline) == KERN_ABORTED) {}
}

// A short active wait can finish the original slot after an early timer wake.
// Both arguments use Mach absolute time units.
static inline void pacewait_until_precise(uint64_t deadline, uint64_t lead) {
    uint64_t now = mach_absolute_time();
    if (deadline <= now) return;
    if (deadline - now > lead) pacewait_until(deadline - lead);
    while (mach_absolute_time() < deadline) {
#if defined(__aarch64__)
        __asm__ volatile("yield");
#endif
    }
}
