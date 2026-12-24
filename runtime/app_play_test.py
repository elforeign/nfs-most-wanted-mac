"""A9. Foreground display holds on fake play/pause/menu/background/quit, old 0/4, fixed 4/4."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).with_name('app.m').read_text()
delegate = app[app.index('@interface AppDelegate'):app.index('- (void)changeGameFolder:')]
source = r'''
#import <Cocoa/Cocoa.h>
#define NFS_GAME 1
#define NFS_GAME_MW 1
static unsigned char memory[0xA00000], *G = memory;
const char *gptr(uint32_t a) { return a ? (char *)G+a : NULL; }
#define M32(a) (*(uint32_t *)(G+(a)))
#define M8(a) G[a]
static int menu, starts, ends;
int portmenu_is_open(void) { return menu; }
#define feedback_suppress(a,b) ((void)0)
void feedback_poll_pause(void) {}
void stream_key_quit(void) {}
int user32_request_close(void) { return 1; }
void quit_now(void) { abort(); }
@interface CountingProcess : NSObject
@end
@implementation CountingProcess
+ (instancetype)processInfo { return [self new]; }
- (id)beginActivityWithOptions:(NSActivityOptions)o reason:(NSString *)why {
    assert(o & NSActivityIdleDisplaySleepDisabled);
    starts++;
    return self;
}
- (void)endActivity:(id)obj { assert(obj); ends++; }
@end
#define NSProcessInfo CountingProcess
static NSTimer *tick;
@interface NSTimer (TestClock)
@end
@implementation NSTimer (TestClock)
+ (NSTimer *)testTimerWithTimeInterval:(double)t repeats:(BOOL)r block:(void (^)(NSTimer *))b {
    return tick = [NSTimer timerWithTimeInterval:t repeats:r block:b];
}
@end
#define scheduledTimerWithTimeInterval testTimerWithTimeInterval
''' + delegate + r'''
@end
int main(void) { @autoreleasepool {
    unsetenv("BOOT_BACKGROUND"); unsetenv("BOOT_DEADLINE");
    AppDelegate *d = [AppDelegate new];
    M32(0x009885E0) = 1024;
    M32(1024+44) = 3;
    [d applicationDidBecomeActive:nil]; [tick fire];
    assert(!starts);
    M32(0x00925E90) = 6;
    [tick fire]; [tick fire];
    M32(1024+44) = 4; [tick fire];
    assert(starts == ends);
    M32(1024+44) = 3; [tick fire];
    menu = 1; [tick fire];
    assert(starts == ends);
    menu = 0;
    M32(0x0091CADC) = 2048; M32(2048) = 3072; M32(3072+0xE4) = 4096;
    M32(4096+0x20) = 1; M32(4096+12) = 5000;
    strcpy((char *)G+5000, "Results"); [tick fire];
    assert(starts == ends);
    strcpy((char *)G+5000, "HUD_Race"); [tick fire];
    [d applicationWillResignActive:nil]; [tick fire];
    assert(starts == ends);
    setenv("BOOT_BACKGROUND", "0", 1);
    [d applicationDidBecomeActive:nil]; [tick fire];
    assert(starts == ends);
    unsetenv("BOOT_BACKGROUND");
    [d applicationDidBecomeActive:nil]; [tick fire];
    [d applicationShouldTerminate:nil]; [tick fire];
    printf("A9 display starts %d ends %d (expected 4 each)\n", starts, ends);
    return starts != 4 || ends != 4;
}}
'''
with tempfile.TemporaryDirectory() as tmp:
    exe = Path(tmp) / 'play'
    subprocess.run(['clang', '-fobjc-arc', '-Wno-nonnull', '-framework', 'Cocoa', '-x', 'objective-c',
                    '-', '-o', exe], input=source, text=True, check=True)
    raise SystemExit(subprocess.call([exe]))
