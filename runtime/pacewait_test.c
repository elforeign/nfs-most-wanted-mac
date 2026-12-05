// Offline: clang -std=c11 -Wall -Wextra -Werror runtime/pacewait_test.c -o /tmp/pacewait_test
// Real thread-directed signals interrupt the production absolute wait. The suite also
// mutates its retry loop to a single call (the original behavior), which must fail.
// Measured: fixed 250.007 / 240 ms, 4 waits, 3 aborted, 3 signals, exit 0;
// single-wait control 41.737 / 240 ms, 1 wait, 1 aborted, 3 signals, exit 1.
// Uninterrupted control: 85.098 / 80 ms, exactly 1 wait, 0 aborted.
// Default check (run from the repo root): unset selects the precise wait, "0" the plain one;
// with the old default (code and row) it prints FAIL and exits 1.
// Late-timer fixture: original wait 1000, finish 1074; precise wait 875, finish 1000.
#include <mach/mach_time.h>
#include <mach/kern_return.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>

static unsigned waits, aborted;
static int fake_clock;
static uint64_t fake_now, fake_wait_deadline;
static uint64_t observed_time(void) {
    return fake_clock ? fake_now++ : mach_absolute_time();
}
static kern_return_t observed_wait(uint64_t deadline) {
    if (fake_clock) {
        fake_wait_deadline = deadline;
        fake_now = deadline + 75;
        return KERN_SUCCESS;
    }
    ++waits;
    kern_return_t result = mach_wait_until(deadline);
    if (result == KERN_ABORTED) ++aborted;
    return result;
}
#define mach_wait_until observed_wait
#define mach_absolute_time observed_time
#include "pacewait.h"
#undef mach_absolute_time
#undef mach_wait_until

static mach_timebase_info_data_t tb;
static uint64_t ms_ticks(unsigned ms) {
    return (uint64_t)ms * 1000000 * tb.denom / tb.numer;
}
static double elapsed_ms(uint64_t start, uint64_t end) {
    return (double)(end - start) * tb.numer / tb.denom / 1e6;
}
static volatile sig_atomic_t signals_seen;
static void signal_handler(int sig) { (void)sig; ++signals_seen; }
typedef struct { pthread_t target; uint64_t start; int error; } Sender;
static void *send_signals(void *arg) {
    Sender *s = arg;
    for (unsigned i = 1; i <= 3; ++i) {
        while (mach_wait_until(s->start + ms_ticks(40 * i)) == KERN_ABORTED) {}
        int error = pthread_kill(s->target, SIGUSR1);
        if (error) s->error = error;
    }
    return NULL;
}

static int precise_wait_test(void) {
    const uint64_t deadline = 1000, lead = 125;
    fake_clock = 1;
    fake_now = 1;
    pacewait_until_precise(deadline, lead);
    uint64_t woke = fake_now - 1;
    int early_ok = fake_wait_deadline == deadline - lead && woke == deadline;
    printf("early wake: wait until %llu, finish at %llu, deadline %llu: %s\n",
           (unsigned long long)fake_wait_deadline, (unsigned long long)woke,
           (unsigned long long)deadline, early_ok ? "PASS" : "FAIL");

    fake_wait_deadline = 0;
    fake_now = deadline - 3;
    pacewait_until_precise(deadline, lead);
    int near_ok = fake_wait_deadline == 0 && fake_now - 1 == deadline;
    fake_now = deadline + 3;
    pacewait_until_precise(deadline, lead);
    int expired_ok = fake_wait_deadline == 0 && fake_now == deadline + 4;
    fake_clock = 0;
    printf("near/expired deadlines: %s\n", near_ok && expired_ok ? "PASS" : "FAIL");
    return early_ok && near_ok && expired_ok;
}

static int file_has(const char *path, const char *text) {
    static char buf[1 << 17];
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[n] = 0;
    return strstr(buf, text) != NULL;
}

static int default_test(void) {
    int code_ok = file_has("recomp/private_runtime/carbon_picture_clock.c",
                           "precise = !setting || strcmp(setting, \"0\");");
    int row_ok = file_has("runtime/switches.tsv", "NFS_CARBON_PRECISE_PACE\tinternal\t1\t");
    printf("precise default On (code %d, switches row %d): %s\n", code_ok, row_ok,
           code_ok && row_ok ? "PASS" : "FAIL");
    return code_ok && row_ok;
}

int main(void) {
    if (mach_timebase_info(&tb) != KERN_SUCCESS) return 2;
    struct sigaction action = {0};
    action.sa_handler = signal_handler;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGUSR1, &action, NULL)) return 2;
    sigset_t mask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGUSR1);
    if (pthread_sigmask(SIG_UNBLOCK, &mask, NULL)) return 2;

    uint64_t start = mach_absolute_time(), deadline = start + ms_ticks(80);
    pacewait_until(deadline);
    uint64_t woke = mach_absolute_time();
    int plain_ok = woke >= deadline && waits == 1 && aborted == 0;
    printf("plain: %.3f / 80 ms, %u waits, %u aborted: %s\n",
           elapsed_ms(start, woke), waits, aborted, plain_ok ? "PASS" : "FAIL");

    waits = aborted = 0;
    Sender sender = {.target = pthread_self(), .start = mach_absolute_time()};
    pthread_t thread;
    if (pthread_create(&thread, NULL, send_signals, &sender)) return 2;
    deadline = sender.start + ms_ticks(240);
    pacewait_until(deadline);
    woke = mach_absolute_time();
    if (pthread_join(thread, NULL)) return 2;
    int interrupted_ok = woke >= deadline && aborted >= 1 &&
                         waits == aborted + 1 && signals_seen == 3 && !sender.error;
    printf("signaled: %.3f / 240 ms, %u waits, %u aborted, %d signals: %s\n",
           elapsed_ms(sender.start, woke), waits, aborted, (int)signals_seen,
           interrupted_ok ? "PASS" : "FAIL");
    int precise_ok = precise_wait_test() && default_test();
    printf("PACEWAIT %s\n", plain_ok && interrupted_ok && precise_ok ? "PASS" : "FAIL");
    return plain_ok && interrupted_ok && precise_ok ? 0 : 1;
}
