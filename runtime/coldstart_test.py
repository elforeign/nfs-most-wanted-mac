#!/usr/bin/env python3
"""The device wait keeps the startup status current during a blocked compile.

Simulated 40,000 ms compiler barrier: the original join leaves 40,000 ms of
blank startup, while the timed join reports progress at 500 ms. The warm
300 ms barrier completes without showing the status.

The skewed compile fixture finishes in 21 units with longest-first dispatch.
Without sorting it takes 25 units, which fails the same 21-unit limit.
Grouping the final sources dispatches 3 groups and publishes 4 entries.
The ungrouped control dispatches 4 groups and fails.
"""

import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile


RENDER = Path(__file__).with_name("render.m")

FIXTURE = r"""
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define MS 1000000ull
#define DISPATCH_TIME_NOW 0
#define DISPATCH_TIME_FOREVER UINT64_MAX
typedef int dispatch_group_t;
static int shader_workers[4];
static int jobs, updates, worker_done, last_ready = -1;
static uint64_t now, finish, first_update, graphics_progress_at;
static struct { uint32_t hwnd; } dev = {1};
static struct Shader { int pending; } entry = {1}, *shaders[] = {&entry};
static int nshaders = 1;
static uint64_t host_ticks(void) { return now; }
static int user32_graphics_progress(uint32_t hwnd, int ready, int total) {
    if (hwnd != 1 || total != 1 || worker_done || ready < last_ready) return 0;
    if (!updates++) first_update = now;
    last_ready = ready;
    return 1;
}
static dispatch_group_t dispatch_group_create(void) { return 1; }
static void dispatch_group_async(dispatch_group_t g, int q, void (^mark)(void)) {
    (void)g; (void)q; (void)mark;
    ++jobs;
}
static uint64_t dispatch_time(uint64_t base, int64_t delay) {
    (void)base;
    return now + (uint64_t)delay;
}
static int dispatch_group_wait(dispatch_group_t g, uint64_t until) {
    (void)g;
    if (jobs != 4 || now > finish || until < now) __builtin_trap();
    if (until < finish) {
        now = until;
        if (now >= finish / 2) entry.pending = 0;
        return 1;
    }
    now = finish;
    worker_done = 1;
    return 0;
}
static void dispatch_sync(int q, void (^mark)(void)) {
    ++jobs;
    if (jobs == 4) dispatch_group_wait(1, DISPATCH_TIME_FOREVER);
    (void)q; (void)mark;
}
"""

MAIN = r"""
int main(int argc, char **argv) {
    int warm = argc > 1 && !strcmp(argv[1], "warm");
    now = 250 * MS;
    finish = (warm ? 300 : 40000) * MS;
    graphics_progress_at = 500 * MS;
    wait_startup_shaders(dispatch_group_create());
    printf("%s: blank_ms=%llu, updates=%d, ready=%d, join_finished=%d\n",
        warm ? "warm" : "cold", (unsigned long long)(updates ? first_update : now) / MS,
        updates, last_ready, worker_done);
    if (!worker_done || now != finish) return 1;
    if (warm) return updates != 0;
    return !updates || first_update > 2000 * MS || last_ready != 1;
}
"""


def test_wait(source):
    helpers = re.search(
        r"static int graphics_warm_progress\(.*?\n}\n\n"
        r"static void wait_startup_shaders\(dispatch_group_t shader_jobs\) \{.*?\n}", source, re.S
    )
    if helpers:
        code = helpers[0]
    else:
        join = re.search(r"^    for .* dispatch_sync\(shader_workers.*$", source, re.M)
        if not join:
            raise ValueError("missing CreateDevice shader wait")
        code = "static void wait_startup_shaders(dispatch_group_t shader_jobs) {\n" + join[0] + "\n}"

    with tempfile.TemporaryDirectory(prefix="coldstart-test-") as temp:
        fixture = Path(temp) / "wait.c"
        binary = fixture.with_suffix("")
        fixture.write_text(FIXTURE + code + MAIN)
        subprocess.run(["clang", "-fblocks", str(fixture), "-o", str(binary)], check=True)
        cold = subprocess.run([str(binary)], check=False)
        if cold.returncode == 0:
            subprocess.run([str(binary), "warm"], check=True)
        return cold.returncode


ORDER_FIXTURE = r"""
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct { size_t source_length; } ShaderCompile;
static ShaderCompile jobs[] = {{2}, {2}, {2}, {2}, {2}, {2}, {2}, {2}, {2},
    {2}, {2}, {2}, {2}, {19}, {15}, {12}, {11}};
static ShaderCompile *startup_shaders = jobs;
static unsigned startup_shader_count = sizeof jobs / sizeof *jobs;
static unsigned startup_shader_next;
"""

ORDER_MAIN = r"""
int main(void) {
    order_startup_shaders();
    size_t finish[4] = {0};
    unsigned count = 0;
    for (unsigned index; (index = take_startup_shader_index()) < startup_shader_count; ++count) {
        ShaderCompile *job = &startup_shaders[index];
        unsigned idle = 0;
        for (unsigned i = 1; i < 4; ++i)
            if (finish[i] < finish[idle]) idle = i;
        finish[idle] += job->source_length;
    }
    size_t last = 0;
    for (unsigned i = 0; i < 4; ++i)
        if (finish[i] > last) last = finish[i];
    printf("shader scheduling: %u jobs, finishes at %zu (limit 21)\n", count, last);
    return count != startup_shader_count || last > 21;
}
"""


def test_order(source):
    ordering = source.split("// BEGIN offline startup shader ordering test\n")[1]
    ordering = ordering.split("// END offline startup shader ordering test")[0]
    unsorted = ordering.replace(
        "qsort(startup_shaders, startup_shader_count, sizeof *startup_shaders, longest_shader_first);", ""
    )
    assert unsorted != ordering, "missing sort mutation"
    with tempfile.TemporaryDirectory(prefix="coldstart-order-") as temp:
        fixture = Path(temp) / "order.c"
        binary = fixture.with_suffix("")
        for code, expected in ((unsorted, 1), (ordering, 0)):
            fixture.write_text(ORDER_FIXTURE + code + ORDER_MAIN)
            subprocess.run(["clang", str(fixture), "-o", str(binary)], check=True)
            assert subprocess.run([str(binary)], check=False).returncode == expected


GROUP_FIXTURE = r"""
#import <Foundation/Foundation.h>
typedef struct { const char *translated_source, *replacement; int translated, index; } ShaderCompile;
static ShaderCompile startup_shaders[] = {
    {"base A", "shared", 1, 0}, {"other", NULL, 1, 1},
    {"base B", "shared", 1, 2}, {NULL, NULL, 0, 3},
};
static unsigned startup_shader_count = sizeof startup_shaders / sizeof *startup_shaders;
static int hdrclip_on;
static unsigned published;
static NSString *shader_primary_source(ShaderCompile job) {
    return @(job.replacement ?: job.translated_source);
}
static void compile_metal(ShaderCompile job, NSString *source) {
    if ((job.translated && ![source isEqual:shader_primary_source(job)]) ||
        (published & (1u << job.index))) abort();
    published |= 1u << job.index;
}
"""

GROUP_MAIN = r"""
int main(void) { @autoreleasepool {
    NSArray<dispatch_block_t> *groups = group_startup_shaders();
    for (dispatch_block_t run in groups) run();
    printf("startup source groups: %lu, published entries: %d\n",
           (unsigned long)groups.count, __builtin_popcount(published));
    return groups.count != 3 || published != 15;
}}
"""


def test_source_groups(source):
    grouping = source[source.index("static NSArray<dispatch_block_t> *group_startup_shaders(void)"):]
    grouping = grouping.split("static dispatch_group_t submit_startup_shaders(void)", 1)[0]
    ungrouped = grouping.replace("source ? followers[source] : nil", "nil")
    assert ungrouped != grouping
    with tempfile.TemporaryDirectory(prefix="coldstart-groups-") as temp:
        fixture = Path(temp) / "groups.m"
        binary = fixture.with_suffix("")
        for code, expected in ((ungrouped, 1), (grouping, 0)):
            fixture.write_text(GROUP_FIXTURE + code + GROUP_MAIN)
            subprocess.run(["clang", "-fobjc-arc", str(fixture), "-framework", "Foundation",
                            "-o", str(binary)], check=True)
            assert subprocess.run([str(binary)], check=False).returncode == expected


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=argparse.FileType(), help="run the cold check against this render.m")
    args = parser.parse_args()
    if args.source:
        sys.exit(test_wait(args.source.read()))
    old_join = "    for (int i = 0; i < 4; ++i) dispatch_sync(shader_workers[i], ^{});"
    assert test_wait(old_join) == 1, "blocking join must fail the cold check"
    render = RENDER.read_text()
    assert test_wait(render) == 0
    test_order(render)
    test_source_groups(render)
