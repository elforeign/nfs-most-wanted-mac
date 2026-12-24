"""











"""
from pathlib import Path
import hashlib
import signal
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
OLD = '''void diag_report(const char *file, const char *why) {
    extern void diag_flush(void);
    char path[4096];
    snprintf(path, sizeof path, "%s/%s", diag_dir ? diag_dir : userdata_dir(), file);
    FILE *f = fopen(path, "w");
    if (!f) return;
    fprintf(f, "%s\\nframe: %llu\\nreporting thread backtrace (not the game thread):\\n",
            why, (unsigned long long)__atomic_load_n(&frame_now, __ATOMIC_ACQUIRE));
    write_backtrace(f);
    dump_ring(f, 4000);
    fclose(f);
    diag_flush();
}'''
OLD_SHA = '2e8bb1bb53ef7a81e9269b6dfcfc7a70d23918e1ea191bd06dd4446ab366ec2e'
OLD_FATAL = '''static void crash_signal(int sig) {
    static int once;
    if (once++) _exit(128 + sig);
    char why[64];
    snprintf(why, sizeof why, "crash: signal %d", sig);
    diag_report("crash.txt", why);
    _exit(128 + sig);
}'''
OLD_FATAL_SHA = '10eaf666a1e6603f8609bc6b1ff99d2f00ca64fd327c5c660b4cbeb8da0fe000'

RINGS = r'''
#define _DARWIN_C_SOURCE
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static pthread_mutex_t file_mu=PTHREAD_MUTEX_INITIALIZER;
static FILE *events_f;
static uint64_t frame_now=7;
static int dump_during_call, dump_during_note, unavailable;
static uint64_t host_ticks(void) { return 0; }
static uint64_t diag_current_frame(void);
static void session_note(const char *line, int audio);
'''

RINGS_MAIN = r'''
static int rows(int report) {
    char *text=NULL;
    size_t size=0;
    FILE *out=open_memstream(&text,&size);
    if(!out) exit(2);
    if(report) report_notes_dump(out);
    else dump_ring(out,1);
    fclose(out);
    int count=0;
    for(char *p=text; *p; ++p) if(*p=='\n' && p!=text && p[-1]!='\n') ++count;
    // The diagnostics header is also a line.
    free(text);
    return report ? count : count-1;
}
uint32_t diag_thread_id(void) {
    if(dump_during_call) unavailable+=rows(0);
    return 8;
}
static uint64_t diag_current_frame(void) {
    if(dump_during_note) unavailable+=rows(1);
    return frame_now;
}
static void session_note(const char *line, int audio) { (void)line; (void)audio; }
int main(void) {
    alarm(5);
    diag_event_ring("complete text");
    int completed=rows(0);
    ring_head=RING;
    dump_during_call=1;
    uint32_t arg=3;
    diag_call_ring("complete raw",1,&arg,4,5);
    dump_during_call=0;
    completed+=rows(0);
    ring_head=2*RING+1;
    unavailable+=rows(0);

    report_note("complete note");
    completed+=rows(1);
    if(!note_lock(0)) return 2;
    unavailable+=rows(1);
    note_unlock(0);
    notes_head=NOTES;
    dump_during_note=1;
    report_note("next note");
    printf("event rings: unavailable=%d completed=%d\n",unavailable,completed);
    return unavailable || completed!=3;
}
'''


def function(source, signature):
    start = source.index(signature)
    end = source.index('{', start) + 1
    depth = 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


def event_rings(tmp, mw):
    ring = mw.split('// ---------------- event ring ----------------\n')[1].split('// Only synchronous diagnostic work')[0]
    report = (ROOT / 'runtime/report.m').read_text()
    notes = report.split('// ---------------- notable events ----------------\n')[1].split('// ---------------- the per-second ring')[0]
    assert 'report_notes_dump(f);' in report
    fixed = RINGS + '\n#include <unistd.h>\n' + ring + notes + RINGS_MAIN
    # Recreate the original readers' behavior while retaining the writer guards
    # so the same deterministic pauses are available to both binaries.
    old_diag = '''        if (!ring_lock(i)) continue;
        int valid = ring_slots[i].seq == k + 1;
        if (valid) ring_line(i, buf, sizeof buf);
        ring_unlock(i);
        if (valid) fprintf(f, "%s\\n", buf);'''
    old_note = '''        if (!note_lock(i)) continue;
        char line[NOTE_LEN];
        int valid = notes[i].seq == k + 1;
        if (valid) memcpy(line, notes[i].line, sizeof line);
        note_unlock(i);
        if (valid) fprintf(f, "%s\\n", line);'''
    assert old_diag in fixed and old_note in fixed
    original = fixed.replace(old_diag, '        ring_line(i, buf, sizeof buf); fprintf(f, "%s\\n", buf);')
    original = original.replace(old_note, '        fprintf(f, "%s\\n", notes[i].line);')
    for label, source, expected in [('guarded', fixed, 0), ('original', original, 4)]:
        fixture = tmp / 'ring.c'
        fixture.write_text(source)
        binary = tmp / 'ring'
        build = subprocess.run(['clang', '-std=c11', '-O1', '-Wall', '-Wextra', '-Werror',
                                str(fixture), '-o', str(binary)], capture_output=True, text=True)
        assert build.returncode == 0, build.stderr[-3000:]
        run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=8)
        print(f'{label}: {run.stdout.strip()}')
        assert run.returncode == bool(expected) and f'unavailable={expected} completed=3' in run.stdout


PRE = r'''
#include <execinfo.h>
#include "blackbox.h"
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
typedef struct { uint32_t esp; } Cpu;
static const char *diag_dir;
static uint64_t frame_now = 900;
static int exiting, done;
static atomic_int fatal_signal;
static pthread_t game_threads[3];
static int game_thread_count = 3;
static void (*report_begin)(void);
static const char *diag_symbol(uint32_t a, uint32_t *off) { (void)a; *off=0; return NULL; }
static const char *userdata_dir(void) { return diag_dir; }
static const char *log_dir(void) { return diag_dir; }
static const char *log_name(void) { return "test"; }
void diag_flush(void) {}
static void dump_ring(FILE *f, int n) { (void)n; fputs("events sentinel\n",f); }
void sstr_pool_stats(uint32_t *a,uint32_t *b,uint32_t *c,uint32_t *d,uint32_t *e) {
    *a=*b=*c=*d=*e=0;
}
static void guest_state(FILE *f, Cpu *c, uint32_t tid) { (void)c; fprintf(f,"guest %u\n",tid); }
int threads_list(pthread_t *ths, Cpu **cpus, uint32_t *tids, int cap) {
    if (report_begin) report_begin();
    if(cap<game_thread_count)abort();
    for(int i=0;i<game_thread_count;++i) { ths[i]=game_threads[i]; cpus[i]=NULL; tids[i]=i+1; }
    return game_thread_count;
}
'''
MAIN = r'''
static void *game_loop(void *p) {
    (void)p;
    while(!__atomic_load_n(&done,__ATOMIC_ACQUIRE))usleep(1000);
    return NULL;
}
static void *reporter(void *p) {
    (void)p;
    diag_report("hang_1.txt","forced hang");
    __atomic_store_n(&exiting,1,__ATOMIC_RELEASE);
    diag_report("hang_exit.txt","exit");
    diag_report("stall_exit.txt","exit");
    diag_report("crash.txt","crash");
    __atomic_store_n(&done,1,__ATOMIC_RELEASE);
    return NULL;
}
int main(int argc,char **argv) {
    if(argc!=2)return 2;
    alarm(30); diag_dir=argv[1]; game_threads[0]=pthread_self();
    for(int i=1;i<3;++i)if(pthread_create(&game_threads[i],NULL,game_loop,NULL))return 2;
    for(int i=0;i<3;++i)printf("target=%p\n",(void *)game_threads[i]);
    pthread_t monitor;
    if(pthread_create(&monitor,NULL,reporter,NULL))return 2;
    game_loop(NULL);
    pthread_join(monitor,NULL);
    for(int i=1;i<3;++i)pthread_join(game_threads[i],NULL);
    return 0;
}
'''
REPORT_STUB = 'static void report_auto(const char *why, const char *path) { (void)why; (void)path; }\n'

FATAL_PRE = r'''
enum { ATTEMPTS = 32 };
static pthread_mutex_t guest_lock = PTHREAD_MUTEX_INITIALIZER;
static atomic_int notified, steps, guest_released;
static int diag_on, sign_diag_on, diag_fixed_step, sim_hz, lock_tick;
static unsigned presents;
static float timestep[2];
#define MF32(addr) timestep[((addr) / 4) % 2]
static int sign_diag_active(void) { return 0; }
static int lockstep_now(void) { return 0; }
static void count_pass(Cpu *c) { (void)c; atomic_fetch_add(&steps, 1); }
#define f_00661280_orig count_pass
static uint64_t host_ticks(void) { return 0; }
static void report_note(const char *fmt, ...) { (void)fmt; }
static void session_summary(void) {}
static const char *report_write(const char *category, const char *note, const char *why, const char *path);
void gil_release(void) {
    if (pthread_mutex_unlock(&guest_lock)) abort();
    atomic_store(&guest_released, 1);
}
'''

CARBON_FATAL_PRE = r'''
#define M32(addr) 0u
static uint64_t carbon_frames, carbon_one, carbon_zero, carbon_multi;
static void portmenu_pass(Cpu *c) { (void)c; }
static int portmenu_hold(void) { return 0; }
static int postfx_ab_hold(void) { return 0; }
static int carbon_look_holding;
static int rt_path_hold(void) { return 0; }
static void carbon_simrate_real_time(void) {}
void diag_warp_pass(Cpu *c) { (void)c; }
'''

FATAL_MAIN = r'''
// Open the report barrier only after the game has parked or admitted every trial pass.
static void report_barrier(void) {
    atomic_store(&notified, 1);
    while (!atomic_load(&guest_released) && atomic_load(&steps) < ATTEMPTS) usleep(1000);
}
static const char *report_write(const char *category, const char *note, const char *why, const char *path) {
    if (strcmp(category, "Crash-freeze") || *note) abort();
    int lock_available = pthread_mutex_trylock(&guest_lock) == 0;
    if (lock_available) pthread_mutex_unlock(&guest_lock);
    char result[1024];
    snprintf(result, sizeof result, "%s/complete.txt", diag_dir);
    FILE *f = fopen(result, "w");
    if (!f) abort();
    fprintf(f, "%s\nsteps=%d lock_available=%d attachment=%s\n", why,
            atomic_load(&steps), lock_available, path);
    if (fclose(f)) abort();
    return path;
}
static void *raise_fatal_signal(void *arg) {
    (void)arg;
    raise(SIGSEGV);
    abort();
}
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    alarm(10);
    diag_dir = argv[1];
    int fatal = !strcmp(argv[2], "fatal");
    if (pthread_mutex_lock(&guest_lock)) return 2;
    if (fatal) {
        game_threads[0] = pthread_self();
        game_thread_count = 1;
        report_begin = report_barrier;
        signal(SIGSEGV, crash_signal);
        pthread_t fault_thread;
        if (pthread_create(&fault_thread, NULL, raise_fatal_signal, NULL)) return 2;
        while (!atomic_load(&notified)) usleep(1000);
    }
    Cpu c = {0};
    for (int i = 0; i < ATTEMPTS; ++i) run_pass(&c);
    if (fatal) for (;;) pause();
    printf("steps=%d\n", atomic_load(&steps));
    return pthread_mutex_unlock(&guest_lock);
}
'''


def fatal_boundary(tmp, shared, diagnostics, image):
    assert hashlib.sha256(OLD_FATAL.encode()).hexdigest() == OLD_FATAL_SHA
    tmp.mkdir()
    report_m = (ROOT / 'runtime/report.m').read_text()
    fixture = tmp / 'fatal.c'
    binary = tmp / 'fatal'
    wait = function(diagnostics, 'void diag_wait_for_crash(')
    crash_handler = function(diagnostics, 'static void crash_signal(')
    source = [PRE, shared, FATAL_PRE, function(report_m, 'void report_auto('),
              function(diagnostics, 'void diag_report('), wait]
    if image == 'carbon':
        clock = (ROOT / 'recomp/private_runtime/carbon_picture_clock.c').read_text()
        boundary = function(clock, 'void carbon_prepare_real_timestep(')
        source += [CARBON_FATAL_PRE]
        runner = 'static void run_pass(Cpu *c) { carbon_prepare_real_timestep(c, count_pass); }'
        control = boundary.replace('    diag_wait_for_crash();\n', '')
        cases = [('original', control, crash_handler, 32), ('fixed', boundary, crash_handler, 0)]
    else:
        pacing = (ROOT / 'runtime/pacing.c').read_text()
        boundary = function(pacing, 'void f_00661280(')
        runner = 'static void run_pass(Cpu *c) { f_00661280(c); }'
        # The original MW handler published no fatal state.
        cases = [('original', boundary, OLD_FATAL, 32), ('fixed', boundary, crash_handler, 0)]
    for label, boundary, handler, expected in cases:
        fixture.write_text('\n'.join(source + [boundary, runner, handler, FATAL_MAIN]))
        build = subprocess.run(['clang', '-O1', '-g', '-fno-omit-frame-pointer', '-I'+str(ROOT / 'runtime'),
                                str(fixture), str(ROOT / 'runtime/blackbox.c'), '-o', str(binary)],
                               capture_output=True, text=True)
        assert build.returncode == 0, build.stderr[-3000:]
        if label == 'fixed':
            normal = tmp / 'normal'
            normal.mkdir()
            run = subprocess.run([str(binary), str(normal), 'normal'], capture_output=True, text=True, timeout=12)
            assert run.returncode == 0 and run.stdout.strip() == 'steps=32' and not list(normal.iterdir()), run
            print(f'{image} normal boundary: {run.stdout.strip()}')
        out = tmp / ('fatal-' + label)
        out.mkdir()
        run = subprocess.run([str(binary), str(out), 'fatal'], capture_output=True, text=True, timeout=12)
        assert run.returncode == 128 + signal.SIGSEGV, run
        why = f'crash: signal {signal.SIGSEGV}'
        crash = out / 'crash.txt'
        report = crash.read_text()
        assert report.startswith(why + '\n') and 'events sentinel' in report
        reporter, target = report.split('-- host thread ', 1)
        assert '-- reporting thread --' in reporter and 'crash_signal' in reporter
        assert 'main' in target
        complete = (out / 'complete.txt').read_text()
        result = complete.splitlines()[1].split(' attachment=')[0]
        print(f'{image} {label} fatal boundary: {result} report_complete=1 exit={run.returncode}')
        assert complete == f'{why}\nsteps={expected} lock_available={int(not expected)} attachment={crash}\n', complete


def main():
    assert hashlib.sha256(OLD.encode()).hexdigest() == OLD_SHA
    shared = (ROOT / 'runtime/diag_threads.h').read_text()
    private = (ROOT / 'recomp/private_runtime/game_diagnostics.h').read_text()
    mw = (ROOT / 'runtime/diag.c').read_text()
    for source in (private, mw):
        assert '#include "diag_threads.h"' in source
    init = function(private, 'void diag_init(')
    assert init.index('signal(SIGSEGV, crash_signal);') < init.index('if (!diag_dir) return;')
    assert init.index('if (!diag_dir) return;') < init.index('pthread_create(')
    with tempfile.TemporaryDirectory(prefix='diag-threads-') as tmp:
        tmp = Path(tmp)
        event_rings(tmp, mw)
        for name, diagnostics in [('carbon', private), ('mw', mw)]:
            fatal_boundary(tmp / ('boundary-' + name), shared, diagnostics, name)
        for name, source in [('carbon', private), ('mw', mw), ('original', None)]:
            report = function(source, 'void diag_report(') if source else OLD
            fixture = tmp / 'fixture.c'
            fixture.write_text(PRE + shared + '\n' + REPORT_STUB + report + '\n' + MAIN)
            binary = tmp / 'fixture'
            build = subprocess.run(['clang', '-O1', '-g', '-fno-omit-frame-pointer',
                                    '-I'+str(ROOT / 'runtime'), str(fixture), str(ROOT / 'runtime/blackbox.c'), '-o', str(binary)], capture_output=True, text=True)
            assert build.returncode == 0, build.stderr[:3000]
            out = tmp / name
            out.mkdir()
            run = subprocess.run([str(binary), str(out)], capture_output=True, text=True, timeout=40)
            assert run.returncode == 0, run.stderr[:3000]
            text = (out / 'hang_1.txt').read_text()
            sections = text.count('-- host thread ')
            print(f'{name}: host_sections={sections}, expected=3')
            assert sections == (0 if name == 'original' else 3)
            assert 'events sentinel' in text
            if name != 'original':
                targets = [line[len('target='):] for line in run.stdout.splitlines()]
                assert len(targets) == len(set(targets)) == 3
                for target in targets:
                    assert text.count('-- host thread ' + target + ' --') == 1
                assert text.count('-- reporting thread --') == 1
                assert not (out / 'hang_exit.txt').exists()
                assert not (out / 'stall_exit.txt').exists()
                assert (out / 'crash.txt').read_text().count('-- host thread ') == 3
            else:
                assert sections != 3, 'reporting-only control must fail completeness'
    print('DIAG THREADS PASS: Carbon/MW=3, original=0; exit hang/stall suppressed')


if __name__ == '__main__':
    main()
