"""Timing diagnostics retain priority events and omit routine COM records.

Removing the timing guards leaves one routine ring record, one GIL record
lookup and one draw-dump query. The timing path performs zero of each.
"""

from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent
HARNESS = r'''
#include "host.h"
#include "blackbox_errors.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint8_t guest[256];
uint8_t *G = guest;
int diag_on = 1;
int boot_trace;
static int boot_com_timing, boot_com_dump;
static unsigned ring_count, events, failures, dump_queries, dumps, gil_records;
static unsigned host_fn_count = 2;
static uint64_t host_fn_calls_n[4096];
static uint32_t result;
static const char *host_fn_names[] = {"IDirect3DDevice9::DrawPrimitive", "IDirect3DDevice9::CreateTexture"};

static int call(Cpu *c) {
    c->eax = result;
    c->esp += 28;
    return 1;
}
static HostFn host_fns[] = {call, call};
static void die(const char *format, ...) { (void)format; abort(); }
uint64_t host_ticks(void) { return 1; }
GilRec *gil_rec_self(void) { ++gil_records; return NULL; }
void diag_event(const char *format, ...) { (void)format; ++events; }
void diag_call_ring(const char *name, int nargs, const uint32_t *a, uint32_t ret, uint32_t ra) {
    (void)name; (void)nargs; (void)a; (void)ret; (void)ra;
    ++ring_count;
}
void blackbox_error_hresult(const char *name, uint32_t ret, uint32_t ra) {
    (void)name; (void)ret; (void)ra;
    ++failures;
}
int render_dump_active(void) { ++dump_queries; return boot_com_dump; }
void render_dump_call(const char *line) { (void)line; ++dumps; }

static void configure(void) {
CONFIG
}
static void dispatch_com(Cpu *c, uint32_t t) {
DISPATCH
}

static void invoke(unsigned method, uint32_t code) {
    Cpu c = {.esp = 32};
    result = code;
    dispatch_com(&c, HOSTFN_BASE + 4 * method);
    if (c.eax != code || c.esp != 60) abort();
}

int main(int argc, char **argv) {
    if (argc != 2) abort();
    const char *mode = argv[1];
    int timing = !strcmp(mode, "timing") || !strcmp(mode, "dump");
    int all = !strcmp(mode, "all");
    int dump = !strcmp(mode, "dump");
    if (timing || all) setenv("BOOT_DIAG_EVENTS", timing ? "timing" : "all", 1);
    else unsetenv("BOOT_DIAG_EVENTS");
    if (dump) setenv("BOOT_DIAG_DRAWS", "10", 1);
    else unsetenv("BOOT_DIAG_DRAWS");
    configure();
    invoke(0, 0);
    printf("%s routine ring=%u GIL lookups=%u draw queries=%u\n",
           mode, ring_count, gil_records, dump_queries);
    if (ring_count != (unsigned)(!timing && !all) || gil_records != (unsigned)!timing ||
        events != (unsigned)all || dump_queries != (unsigned)(!timing || dump))
        return 1;
    invoke(0, 0x8876086c);
    invoke(1, 0);
    if (events != (unsigned)(2 + all) || failures != 1 || dumps != (unsigned)(dump ? 3 : 0) ||
        host_fn_calls_n[0] != 2 || host_fn_calls_n[1] != 1)
        return 2;
    return 0;
}
'''


def main():
    source = (ROOT / 'boot.c').read_text()
    dispatch_start = source.index('    if (t >= HOSTFN_BASE && t < HOSTFN_BASE + 4 * host_fn_count) {')
    dispatch_end = source.index('    // Indirect calls', dispatch_start)
    dispatch = source[dispatch_start:dispatch_end]
    config_start = source.index('    const char *diag_events = getenv("BOOT_DIAG_EVENTS");')
    config_end = source.index('    deadline_start();', config_start)
    config = source[config_start:config_end]
    removed = dispatch.replace('diag_on && !boot_com_timing ?', 'diag_on ?')
    removed = removed.replace('else if (!boot_com_timing)', 'else')
    removed = removed.replace('(!boot_com_timing || boot_com_dump) && ', '')
    with tempfile.TemporaryDirectory(prefix='com-timing-') as tmp:
        fixture = Path(tmp) / 'fixture.c'
        binary = Path(tmp) / 'fixture'
        for body, modes in (
            (removed, (('timing', 1),)),
            (dispatch, (('timing', 0), ('dump', 0), ('all', 0), ('default', 0))),
        ):
            fixture.write_text(HARNESS.replace('CONFIG', config).replace('DISPATCH', body))
            subprocess.run(['clang', '-I', str(ROOT), '-I', str(ROOT.parent / 'recomp'),
                            str(fixture), '-o', str(binary)], check=True)
            for mode, expected in modes:
                run = subprocess.run([str(binary), mode], capture_output=True, text=True)
                assert run.returncode == expected, (mode, expected, run.returncode, run.stdout, run.stderr)
                print(('removed guard: ' if expected else '') + run.stdout.strip())


if __name__ == '__main__':
    main()
