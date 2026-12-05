"""Report save regression: production F10 action, snapshot, export and a fake guest sound writer.

A 650 ms export models slow filesystem/privacy work. Maximum permitted write gap: 200 ms.
Pinned original: request 1069.00 ms / sound gap 1070.54 ms (40 checks / 2 failures).
Queued writer with report capture: request 0.92 ms / sound gap 45.02 ms (84 checks / 0 failures).
Large offline report on main: menu 30.64 ms, quit 23.05 s. Bounded writer: menu 1.06 ms, quit 2.01 s.
Six-second staging stall: bounded quit 2.02 s with private staging, original join 6.12 s.
Log budget: unbounded 11 checks / 1 failure; bounded 11 / 0.
Regex resource error: unchecked 1 / 1 failure; fail-closed 1 / 0.
The same fixture compares every bundle attachment byte for byte except the added position line; no game or audio device needed.
Private attachment exclusion yields 0 key matches across 2 bundles (2 matches with the exclusion removed).
"""
import hashlib
import os
from pathlib import Path
import re
import runpy
import select
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / 'runtime'
ORIGINAL = r'''// ---------------- writing a report ----------------
static void copy_tail(const char *from, const char *to, long max) {
    if (max > 0) { ReportPrivacyCopyLog(from, to, max); return; }
    FILE *in = fopen(from, "rb");
    if (!in) return;
    FILE *out = fopen(to, "wb");
    if (!out) { fclose(in); return; }
    char buf[65536];
    size_t got;
    while ((got = fread(buf, 1, sizeof buf, in)) > 0) fwrite(buf, 1, got, out);
    fclose(in);
    fclose(out);
}
static const char *flow_name(uint32_t f) {
    switch (f) {
    case 3: return "front end";
    case 4: return "loading";
    case 6: return "racing / free roam";
    default: return "starting";
    }
}

static char last_report[1200];
const char *report_last_path(void) { return last_report; }

// Writes a report folder; returns its path ("" on failure). safe: called from a normal thread (not a signal handler).
const char *report_write(const char *category, const char *note, const char *why, const char *attach) {
    time_t now = time(NULL);
    struct tm tm;
    localtime_r(&now, &tm);
    char stamp[32], dir[1200];
    strftime(stamp, sizeof stamp, "%Y%m%d-%H%M%S", &tm);
    snprintf(dir, sizeof dir, "%s/%s", reports_dir(), stamp);
    for (int k = 2; mkdir(dir, 0755) != 0 && k < 10; ++k) snprintf(dir, sizeof dir, "%s/%s-%d", reports_dir(), stamp, k);
    char path[1400];
    // settings.txt
    snprintf(path, sizeof path, "%s/settings.txt", dir);
    FILE *f = fopen(path, "w");
    char vbuf[96];
    if (f) {
        fprintf(f, "# id = value (source)\n");
        for (int i = 0; i < settings_count(); ++i) {
            Setting *s = settings_at(i);
            if (s->type != SET_TOGGLE && s->type != SET_CHOICE && s->type != SET_SLIDER) continue;
            int v = s->get ? s->get() : s->value;
            fprintf(f, "%s = %s (%s%s%s)%s\n", s->id, settings_value_name(s, v, vbuf, sizeof vbuf), settings_source(s),
                    s->locked ? "=" : "", s->locked ? s->env_text : "", s->restart && v != s->boot_value ? " [after restart]" : "");
        }
        fclose(f);
    }
    // stats.txt
    snprintf(path, sizeof path, "%s/stats.txt", dir);
    if ((f = fopen(path, "w"))) {
        fprintf(f, "# t(s)     frame     fps   p50ms  p99ms  maxms  busyms  gpums  flow  mixrms FL FR C LFE BL BR\n");
        uint64_t first = nsecs > SECS ? nsecs - SECS : 0;
        for (uint64_t i = first; i < nsecs; ++i) {
            const Sec *s = &secs[i % SECS];
            fprintf(f, "%9.1f %9llu %6.1f %6.2f %6.2f %6.2f %7.2f %6.2f %5u  ", s->t, (unsigned long long)s->frame, s->fps, s->p50, s->p99,
                    s->max, s->busy, s->gpu, s->flow);
            if (s->have_rms) fprintf(f, "%.3f %.3f %.3f %.3f %.3f %.3f\n", s->rms[0], s->rms[1], s->rms[2], s->rms[3], s->rms[4], s->rms[5]);
            else fprintf(f, "n/a\n");
        }
        fclose(f);
    }
    // events.txt
    snprintf(path, sizeof path, "%s/events.txt", dir);
    if ((f = fopen(path, "w"))) {
        fprintf(f, "# notable events (time since start, frame), oldest first\n");
        uint32_t head = notes_head, start = head > NOTES ? head - NOTES : 0;
        for (uint32_t i = start; i < head; ++i) fprintf(f, "%s\n", notes[i % NOTES]);
        diag_ring_dump(f, 400);
        fclose(f);
    }
    // log.txt: this run's stderr when it goes to a file
    char logp[1024] = "";
    if (fcntl(2, F_GETPATH, logp) == 0 && logp[0]) {
        snprintf(path, sizeof path, "%s/log.txt", dir);
        copy_tail(logp, path, 256 * 1024);
    }
    // screenshot.png: the frame when the menu opened (a user report while the menu is open)
    int have_shot = 0;
    if (!attach && shot_file[0] && host_ticks() / 1e9 - shot_at < 600 && access(shot_file, R_OK) == 0) {
        snprintf(path, sizeof path, "%s/screenshot.png", dir);
        copy_tail(shot_file, path, 0);
        have_shot = 1;
    }
    if (attach) {
        snprintf(path, sizeof path, "%s/crash.txt", dir);
        copy_tail(attach, path, 0);
    }
    // report.txt, the summary on top
    snprintf(path, sizeof path, "%s/report.txt", dir);
    if ((f = fopen(path, "w"))) {
        char when[64];
        strftime(when, sizeof when, "%Y-%m-%d %H:%M:%S %Z", &tm);
        uint32_t flow = M32(GAMEFLOW_STATE);
        fprintf(f, "NFSMW port problem report\n\n");
        fprintf(f, "when:       %s\n", when);
        fprintf(f, "category:   %s\n", category && *category ? category : "Other");
        fprintf(f, "note:       %s\n", note && *note ? note : "(none)");
        fprintf(f, "reason:     %s\n", why && *why ? why : "reported from the F10 menu");
        fprintf(f, "build:      %s (speed.exe code %.12s)\n", port_build_id(), speed_exe_fingerprint);
        fprintf(f, "macOS:      %s\n", sys_os);
        fprintf(f, "Mac model:  %s\n", sys_model);
        fprintf(f, "game:       %s (game-flow %u), frame %llu, %.0f s since start%s\n", flow_name(flow), flow,
                (unsigned long long)diag_current_frame(), uptime(), diag_on ? ", BOOT_DIAG on" : "");
        fprintf(f, "display:    %s\n", sys_display);
        fprintf(f, "display:    %s\n", sys_edr);
        fprintf(f, "render:     ");
        print_render(f);
        fprintf(f, "\n");
        const char *mode = NULL;
        int live = -2;
        uint64_t under = 0;
        if (dsound_output_info(&mode, &live, &under))
            fprintf(f, "audio:      %s (%s, %llu underruns); macOS default output %s\n", mode ? mode : "?",
                    live > 0 ? "playing" : live == 0 ? "silent: NFS_AUDIO=null" : "waiting for a device", (unsigned long long)under,
                    sys_device);
        else fprintf(f, "audio:      no sound device yet (default output %s)\n", sys_device);
        fprintf(f, "controller: %s, %s layout\n", sys_pad, user32_pad_layout_xbox() ? "Xbox" : "PlayStation");
        // the last minute
        float fmin = 1e9f, fsum = 0, p99max = 0, gsum = 0;
        int n = 0;
        for (uint64_t i = nsecs > 60 ? nsecs - 60 : 0; i < nsecs; ++i) {
            const Sec *s = &secs[i % SECS];
            if (s->fps <= 0) continue;           // before the first frame
            ++n;
            fmin = fminf(fmin, s->fps); fsum += s->fps; p99max = fmaxf(p99max, s->p99); gsum += s->gpu;
        }
        if (n) fprintf(f, "last %ds:   fps mean %.1f min %.1f, worst p99 %.2f ms, GPU mean %.2f ms\n", n, fsum / n, fmin, p99max, gsum / n);
        else fprintf(f, "last 60s:   no frame samples yet (fps / p99 / GPU unavailable)\n");
        fprintf(f, "\nsettings that differ from their defaults or are set by a switch:\n");
        int any = print_nondefault(f);
        if (!any) fprintf(f, "  (none)\n");
        fprintf(f, "\nfiles: report.txt%s, stats.txt, events.txt%s, settings.txt%s\n", have_shot ? ", screenshot.png" : "",
                logp[0] ? ", log.txt" : "", attach ? ", crash.txt" : "");
        fclose(f);
    }
    ReportRedactBundle([NSString stringWithUTF8String:dir]);
    snprintf(last_report, sizeof last_report, "%s", dir);
    report_note("report written: %s (%s)", dir, category ? category : "?");
    fprintf(stderr, "boot: problem report written: %s\n", dir);
    if (diag_on) diag_event("report: %s (%s)", dir, category ? category : "?");
    return last_report;
}

'''
ORIGINAL_SAVE = r'''static void report_save(int v) {
    (void)v;
    Setting *c = settings_find("diag.report_category");
    const char *p = report_write(c ? kCatV[c->get ? c->get() : c->value] : "Other", settings_text("diag.report_note"), NULL, NULL);
    if (p && *p) portmenu_status("Report saved: %s", p);
    else portmenu_status("Couldn't write the report");
}
'''
assert hashlib.sha256(ORIGINAL.encode()).hexdigest() == '163318de6d9cf0d8025c589eefaa61645349900c206579040ce5283ce8c13218'
assert hashlib.sha256(ORIGINAL_SAVE.encode()).hexdigest() == '04ed1585e4c8bcc36baf6dc0bd5c5ee949869bf007da4eff288b0f23362a3bf3'
ORIGINAL_DRAIN = 'static void report_drain(void) { if (report_queue) dispatch_sync(report_queue, ^{}); }\n'
assert hashlib.sha256(ORIGINAL_DRAIN.encode()).hexdigest() == '0f680760d52afcb8928ac63d7b02a889fe35b64a387ecbe6bd1ec9fcd9dd87db'


def private_attachments(exe, profile, broken):
    store = profile / '.stream-key'
    store.mkdir(parents=True, mode=0o700)
    # A stable key-shaped record keeps this control independent of the text decoder.
    sentinel = hashlib.sha512(b'synthetic stream key fixture').hexdigest().encode()
    record = hashlib.sha256(sentinel).digest() + sentinel
    for name in ('stream-key', 'stream-key.tmp'):
        path = store / name
        path.touch(mode=0o600)
        path.write_bytes(record)
    result = subprocess.run([str(exe), str(profile), '--private-attachments'], capture_output=True,
                            timeout=10, env=dict(os.environ, ASAN_OPTIONS='detect_leaks=0'))
    assert result.returncode == 0, 'private attachment report failed to build'
    bundles = list((profile / 'reports').iterdir())
    assert len(bundles) == 2 and all((bundle / 'report.txt').is_file() for bundle in bundles)
    attachments = [path for bundle in bundles for path in bundle.rglob('*') if path.is_file()]
    hits = sum(sentinel in path.read_bytes() for path in attachments)
    print(f'private attachments: broken={int(broken)} bundles={len(bundles)} key_matches={hits}', flush=True)
    assert hits == (2 if broken else 0)


def run(work, baseline, *, budget=False, unbounded=False, unsafe_regex=False, regex_error=False, private_fault=False, staging_source=None):
    work.mkdir()
    source = staging_source if staging_source is not None else (RUNTIME / 'report.m').read_text()
    fixture = (RUNTIME / 'report_lock_test.m').read_text()
    (work / 'report_lock_test.m').write_text(fixture)
    privacy = (RUNTIME / 'report_privacy.h').read_text()
    if unbounded:
        start = privacy.index('    // Do not read an ever-growing session log')
        end = privacy.index('    NSString *text = ReportPrivacyDecodeData(data);', start)
        privacy = privacy[:start] + '    NSData *data = [NSData dataWithContentsOfFile:source];\n' + privacy[end:]
    if unsafe_regex:
        line = '    if (!valid) return nil;  // ICU resource errors must not silently leave a credential unchanged.'
        assert privacy.count(line) == 1
        privacy = privacy.replace(line, '    (void)valid;')
    (work / 'report_privacy.h').write_text(privacy)
    shot_start = source.index('// ---------------- the screenshot:')
    writer_start = source.index('// ---------------- writing a report ----------------')
    writer_end = source.index('// diag.c diag_report:', writer_start)
    writer = ORIGINAL if baseline else source[writer_start:writer_end]
    if private_fault:
        exclusion = ' && !report_private_attachment(r->attach)'
        assert writer.count(exclusion) == 1
        writer = writer.replace(exclusion, '')
    shot = (runpy.run_path(str(RUNTIME / 'report_shot_test.py'))['ORIGINAL']
            if baseline else source[shot_start:writer_start])
    (work / 'report_writer.inc').write_text(shot + writer)
    sec = next(line for line in source.splitlines() if line.startswith('typedef struct { double t;'))
    (work / 'report_sec.inc').write_text(sec + '\n')
    a = source.index('static void print_render(')
    b = source.index('static void refresh_power_thermal(void) {', a)
    (work / 'report_format.inc').write_text(source[a:b])
    diag = (RUNTIME / 'diag.c').read_text()
    a = diag.index('int diag_png(')
    b = diag.index('\nconst char *diag_symbol', a)
    (work / 'report_png.inc').write_text(diag[a:b])
    settings = (RUNTIME / 'settings_port.c').read_text()
    a = settings.index('static void report_save(int v) {')
    b = settings.index('static void report_saved_text(', a)
    (work / 'report_save.inc').write_text(ORIGINAL_SAVE if baseline else settings[a:b])
    command = ['clang', '-O1', '-g', '-Wall', '-Wextra', '-Werror', '-Wno-unused-function',
               '-Wno-unused-variable', '-Wno-deprecated-declarations', '-fsanitize=address,undefined', '-fobjc-arc',
               '-DREPORT_LOCK_BASELINE=' + str(int(baseline)),
               '-I' + str(ROOT / 'recomp'), '-I' + str(ROOT / 'recomp/out'), '-I' + str(RUNTIME), '-I' + str(work),
               str(work / 'report_lock_test.m'), str(RUNTIME / 'blackbox.c'), '-framework', 'Cocoa', '-framework', 'Metal',
               '-framework', 'QuartzCore', '-framework', 'IOKit', '-framework', 'SystemConfiguration', '-framework', 'ImageIO',
               '-o', str(work / 'check')]
    compiled = subprocess.run(command, capture_output=True, text=True, timeout=90)
    (work / 'compile.log').write_text(compiled.stdout + compiled.stderr)
    assert compiled.returncode == 0, compiled.stderr[-5000:]
    if staging_source is not None:
        return work / 'check'
    if private_fault or not (baseline or budget or regex_error):
        private_attachments(work / 'check', work / 'private-profile', private_fault)
        if private_fault:
            return
    result = subprocess.run([str(work / 'check'), str(work / 'profile')] + (['--budget'] if budget else ['--regex-error'] if regex_error else []), capture_output=True, text=True, timeout=30,
                            env=dict(os.environ, ASAN_OPTIONS='detect_leaks=0'))
    (work / 'result.log').write_text(result.stdout + result.stderr)
    print(('unsafe_regex' if unsafe_regex else 'unbounded' if unbounded else 'original' if baseline else 'fixed') + ': ' + result.stdout.split('bundle=', 1)[0].strip(), flush=True)
    if budget or regex_error:
        assert result.returncode == int(unbounded or unsafe_regex), result.stdout + result.stderr
        if unbounded:
            assert 'out hasPrefix:@"Log omitted:"' in result.stdout, result.stdout
        if unsafe_regex:
            assert 'out == nil' in result.stdout, result.stdout
        return
    if baseline:
        assert result.returncode == 1 and 'sound_gap <= 200' in result.stdout, result.stdout + result.stderr
    else:
        assert result.returncode == 0 and '0 failures' in result.stdout, result.stdout + result.stderr
    if not baseline:
        for capture in (True, False):
            drained = work / ('exit-profile' if capture else 'exit-no-frame-profile')
            action = '--exit' if capture else '--exit-no-frame'
            result_exit = subprocess.run([str(work / 'check'), str(drained), action],
                                         capture_output=True, text=True, timeout=10,
                                         env=dict(os.environ, ASAN_OPTIONS='detect_leaks=0'))
            assert result_exit.returncode == 0, result_exit.stdout + result_exit.stderr
            bundles = list((drained / 'reports').iterdir())
            assert len(bundles) == 1 and not bundles[0].name.startswith('.')
            assert (bundles[0] / 'screenshot.png').exists() == capture
            assert (bundles[0] / 'blackbox.txt').is_file()
        print('PASS: quit completes a small report both with and without a captured frame', flush=True)
    match = re.search(r'^bundle=(.+)$', result.stdout, re.M)
    assert match, result.stdout + result.stderr
    return Path(match[1])


def shot_hook(source):
    start = source.index('    if (report_generation) {')
    end = source.index('    } else if (shot) png_after(', start)
    block = source[start:end]
    shot_ready_at = block.index('report_shot_ready(report_generation, ^int(')
    assert block.index('addCompletedHandler:') < shot_ready_at < block.index('return diag_png(')
    assert 'png_after(' not in block
    assert 'report_shot_ready' not in source[source.index('static void png_after('):source.index('// ---------------- presenting')]


def slow_exit(exe, profile, broken):
    with subprocess.Popen([str(exe), str(profile), '--slow-exit'], stdout=subprocess.PIPE, text=True,
                          env=dict(os.environ, ASAN_OPTIONS='detect_leaks=0')) as proc:
        try:
            assert select.select([proc.stdout], [], [], 15)[0], 'writer never reached the staging barrier'
            line = proc.stdout.readline()
            started = time.monotonic()
            out, _ = proc.communicate(timeout=15)
            elapsed_ms = (time.monotonic() - started) * 1000
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.communicate()
        assert proc.returncode == 0 and line.startswith('quit menu_ms='), line + out
    folders = list((profile / 'reports').iterdir())
    assert len(folders) == 1 and folders[0].name.startswith('.report-') == (not broken), folders
    png = folders[0] / 'screenshot.png'
    blackbox = folders[0] / 'blackbox.txt'
    with png.open('rb') as image:
        header = image.read(24)
        assert header[:8] == b'\x89PNG\r\n\x1a\n' and int.from_bytes(header[16:20], 'big') == 3336
        assert int.from_bytes(header[20:24], 'big') == 2160
        image.seek(-12, os.SEEK_END)
        assert image.read(8) == b'\0\0\0\0IEND'
    with blackbox.open() as history:
        assert 'snapshot=menu' in history.readline()
    assert png.stat().st_size > 6_000_000 and blackbox.stat().st_size > 3_500_000
    print(f"{'original join' if broken else 'bounded quit'}: {line.strip()}, quit_ms={elapsed_ms:.2f}, "
          f"PNG={png.stat().st_size} bytes blackbox={blackbox.stat().st_size} bytes", flush=True)
    if broken:
        assert elapsed_ms > 5000
    else:
        assert elapsed_ms < 2750


def main():
    presenter = (RUNTIME / 'render_present.m').read_text()
    shot_hook(presenter)
    try:
        shot_hook(presenter.replace('report_shot_ready(report_generation, ^int(', 'other_sink(report_generation, ^int('))
    except ValueError:
        print('PASS: removed report screenshot completion step rejected')
    else:
        raise AssertionError('removed report screenshot completion step escaped detection')
    scratch = ROOT / '.metal-cache'
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='report-lock-', dir=scratch) as temporary:
        work = Path(temporary)
        source = (RUNTIME / 'report.m').read_text()
        drain = source.index('static void report_drain(')
        next_fn = source.index('void portmenu_status(', drain)
        unbounded = source[:drain] + ORIGINAL_DRAIN + source[next_fn:]
        for broken, variant in ((False, source), (True, unbounded)):
            case = work / ('original-join' if broken else 'bounded-quit')
            exe = run(case, False, staging_source=variant)
            slow_exit(exe, case / 'profile', broken)
        original = run(work / 'original', True)
        fixed = run(work / 'fixed', False)
        run(work / 'private_fault', False, private_fault=True)
        names = sorted(path.name for path in original.iterdir())
        assert sorted(names + ['blackbox.txt']) == sorted(path.name for path in fixed.iterdir()), names
        assert 'blackbox v1' in (fixed / 'blackbox.txt').read_text()
        for name in names:
            old, new = (original / name).read_bytes(), (fixed / name).read_bytes()
            if name == 'report.txt':
                new = re.sub(rb'^position:.*\n', b'', new, flags=re.M)
                new = re.sub(rb'^blackbox:.*\n', b'', new, flags=re.M)
                new = new.replace(b', blackbox.txt', b'')
            assert old == new, name + ' differs'
        print(f'PASS: {len(names)} original attachments unchanged apart from position; blackbox attachment added; old save stalls sound, queued save stays below 200 ms')
        run(work / 'budget', False, budget=True)
        run(work / 'unbounded', False, budget=True, unbounded=True)
        run(work / 'regex_error', False, regex_error=True)
        run(work / 'unsafe_regex', False, regex_error=True, unsafe_regex=True)


if __name__ == '__main__':
    main()
