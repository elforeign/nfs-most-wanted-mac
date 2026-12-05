#!/usr/bin/env python3
"""MW Present intervals: exact-threshold fixture and real frames.log cross-check.

The three complete windows give 4/1, 3/3, and 0/0 in both diagnostic modes.
The inclusive-threshold control gives 5/2, 4/3, and 1/0 and fails the same check.
Pass frames.log and perf.tsv paths to compare all complete rows of a live trace.
"""
import csv
from pathlib import Path
import re
import subprocess
import sys
import tempfile

RT = Path(__file__).resolve().parent
COLUMNS = ('present_over_12_5_ms', 'present_over_16_7_ms')
STAMP = re.compile(r'^frame (\d+) draws \d+ t (\d+)\.(\d{9}) ')
EXPECTED = [(0, 0), (4, 1), (3, 3), (0, 0)]


def rows(path):
    with path.open() as stream:
        for row in csv.DictReader(stream, delimiter='\t'):
            yield int(row['frame']), tuple(int(row[key]) for key in COLUMNS)


def compare_trace(frame_path, perf_path):
    stamps = {}
    with frame_path.open() as stream:
        for line in stream:
            if match := STAMP.match(line):
                frame, seconds, ns = map(int, match.groups())
                stamps[frame] = seconds * 10**9 + ns
    assert stamps and min(stamps) == 1, 'missing Present timestamps from frame 1'
    last_stamp = max(stamps)
    previous_frame, total_12_5, total_16_7, checked = 0, 0, 0, 0
    for frame, counts in rows(perf_path):
        assert frame > previous_frame, (previous_frame, frame)
        # perf.tsv is flushed before the current frame is written to frames.log.
        if frame == last_stamp + 1:
            continue
        intervals = [stamps[n] - stamps[n - 1] for n in range(max(2, previous_frame + 1), frame + 1)]
        expected = (sum(ns > 12_500_000 for ns in intervals), sum(ns > 16_700_000 for ns in intervals))
        assert counts == expected, (previous_frame, frame, counts, expected)
        total_12_5 += counts[0]
        total_16_7 += counts[1]
        previous_frame = frame
        checked += 1
    assert checked > 1, 'no complete Present windows'
    print(f'frames.log agrees through frame {previous_frame}: {checked} rows, {total_12_5}/{total_16_7} hitches')


def between(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin + len(start))]


def fixture_source(counter):
    diag = (RT / 'diag.c').read_text()
    report = (RT / 'report.m').read_text()
    frame_start = between(diag, 'void diag_frame(', '    static uint32_t state = ')
    frame_log = between(diag, '        fprintf(frames_f, "frame ', '    }\n    if (!stats_f) return;')
    frame_open = between(diag, '    frames_f = fopen(path, "w");', '    snprintf(path, sizeof path, "%s/stats.log"')
    report_frame = between(report, 'void report_frame(', 'void report_live(')
    cadence = between(report_frame, '    double now = host_ticks() / 1e9;', '    if (diag_on) present_image_diag_second')
    header = between(report, '                        "\\tpresent_over_12_5_ms', '\n')
    report_counts = between(report_frame, '            uint64_t over_12_5_ms', '#endif')

    return r'''
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static uint64_t mock_ns = 1ull << 54, frame_now, last_frame_ns;
static FILE *frames_f, *perf_f;
static int frames_line_buffered;
static int rows_written;
static uint64_t host_ticks(void) { return mock_ns; }
static int temporal_state_requested;
static void temporal_guest_frame(uint64_t frame) { (void)frame; }
// Simulate a watchdog rebase on waking while keeping the Present clock intact.
static void diag_idle(int idle) { (void)idle; last_frame_ns = mock_ns - 1; }
static unsigned galloc_used(void) { return 0; }
static unsigned view_hash(void) { return 0; }
static double diag_car_speed(void) { return 0; }
static int mat_water_reflection_requested(void) { return 0; }
#define M32(a) 0u
''' + counter + r'''
static void report_frame_fixture(uint64_t frame) {
    static double next;
''' + cadence + r'''
    ++rows_written;
    fprintf(perf_f, "%llu", (unsigned long long)frame);
''' + report_counts + r'''
    fputc('\n', perf_f);
}
''' + frame_start + r'''
    (void)prev;
    report_frame_fixture(frame);
    if (frames_f) {
        float simtime = 0, simspeed = 1, camrate = 1, cp[3] = {0};
        unsigned ticks = 0, diag_car1[4] = {0};
''' + frame_log + r'''
    }
}
static void tick(uint64_t ns) {
    mock_ns += ns;
    diag_frame(frame_now + 1, 0);
}
int main(int argc, char **argv) {
    perf_f = fopen(argv[1], "w");
    if (argc > 2) {
        const char *path = argv[2];
''' + frame_open + r'''
    }
    if (!perf_f || (argc > 2 && !frames_f)) return 1;
    fprintf(perf_f, "frame"
''' + header + r'''
    uint64_t first_ns = mock_ns;
    tick(0);
    tick(12499999); tick(12500000); tick(12500001);
    tick(16699999); tick(16700000);
    while (mock_ns - first_ns < 990000000ull) tick(8000000);
    tick(16700001);  // closes this window
    tick(16700001);  // opens the next window
    tick(12500000); tick(16700002); tick(17000000);
    while (rows_written < 3) tick(8000000);
    tick(12500000);
    while (rows_written < 4) tick(8000000);
    return 0;
}
'''


def main():
    if len(sys.argv) == 3:
        compare_trace(Path(sys.argv[1]), Path(sys.argv[2]))
        return
    counter = between((RT / 'diag.c').read_text(), 'static uint64_t last_present_ns,', 'void diag_frame(')
    inclusive = counter.replace('interval > ', 'interval >= ')
    assert inclusive != counter
    with tempfile.TemporaryDirectory(prefix='present-hitch-') as scratch:
        root = Path(scratch)
        src, binary = root / 'fixture.c', root / 'fixture'
        off, on, log = root / 'off.tsv', root / 'on.tsv', root / 'frames.log'
        for code in (counter, inclusive):
            src.write_text(fixture_source(code))
            subprocess.run(['clang', '-std=c11', '-Wall', '-Wextra', '-Werror', str(src), '-o', str(binary)], check=True)
            subprocess.run([str(binary), str(off)], check=True, timeout=15)
            assert not log.exists()
            subprocess.run([str(binary), str(on), str(log)], check=True, timeout=15)
            assert off.read_bytes() == on.read_bytes()
            counts = [counts for _, counts in rows(on)]
            if code == counter:
                assert counts == EXPECTED, counts
                compare_trace(log, on)
                print(f'strict counts in both modes: {counts}')
            else:
                assert counts == [(0, 0), (5, 2), (4, 3), (1, 0)], counts
                try:
                    assert counts == EXPECTED, counts
                except AssertionError:
                    print(f'inclusive control failed the strict count check: {counts}')
                else:
                    raise AssertionError('inclusive control passed')
            log.unlink()


if __name__ == '__main__':
    main()
