#!/usr/bin/env python3
"""Offline production hd_read: byte parity, cache hits/invalidation/eviction,
GIL ownership, concurrent readers, failures and host timings. No game launch.
Optional --baseline <old x360_textures.m> must fail the cache/GIL assertions.
"""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORLD_HARNESS = r'''
#include <stdio.h>
#include <dispatch/dispatch.h>
#include "hd_file_cache.h"
typedef struct { uint32_t hash; const char *path; } HdTex;
static HdTex texture, *hd = &texture;
static int nhd_world = 1;
@COMPARE@
@VERDICT@
static HdVerdict stored;
static void hv_add(const HdVerdict *v) { stored = *v; hv = &stored; nhv = 1; }
@KEY@
@DDS@
@PACK@
int main(int argc, char **argv) {
    uint8_t bytes[512];
    FILE *pack = fopen(argv[1], "rb");
    if (!pack) return 2;
    size_t size = fread(bytes, 1, sizeof bytes, pack);
    fclose(pack);
    texture = (HdTex){0x12345678, argv[2]};
    HdScratch scratch = {0};
    hd_prepare_pack((HdChunk){bytes, size}, bytes, &scratch);
    for (int i = 0; i < 3; ++i) free(scratch.buf[i]);
    struct stat stamp;
    if (stat(texture.path, &stamp)) return 2;
    HdPcLevel pc = {bytes + size - 8, NULL, 4, 4, 0x31545844};
    HdVerdict key, hit;
    int matched = hv_key_level(&key, texture.hash, pc, &stamp) &&
                  hv_find(&key, &hit) && hit.verdict == 1 && hit.drgb == 0 && hit.da == 0;
    bytes[size - 8] ^= 0x01;
    int stale = hv_key_level(&key, texture.hash, pc, &stamp) && hv_find(&key, &hit);
    while (hd_files) hd_file_remove(&hd_files);
    printf("world pack verdict: matching=%d changed=%d\n", matched, stale);
    return !matched || stale;
}
'''
HARNESS = r'''
#include <stdio.h>
#include <time.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
static unsigned checks, failures, reads, locked_reads;
static int held = 1, interrupt_read;
#define CHECK(x) do { checks++; if (!(x)) { failures++; fprintf(stderr,"FAIL %d: %s\n",__LINE__,#x); } } while (0)
static ssize_t test_read(int fd, void *p, size_t n) {
    reads++; locked_reads += held;
    if (interrupt_read) { interrupt_read = 0; errno = EINTR; return -1; }
    return read(fd,p,n);
}
#define read test_read
#include "hd_file_cache.h"
static uint8_t *G;
static uint32_t gmalloc(uint32_t size) { CHECK(held && size <= (64u << 20)); return 4096; }
static void gfree(uint32_t g) { CHECK(held && g == 4096); }
static void gil_release(void) { CHECK(held); held = 0; }
static void gil_acquire(void) { CHECK(!held); held = 1; }
@WRAPPER@
#undef read
static double ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec*1e3+t.tv_nsec/1e6; }
static void fixture(const char *path, unsigned n, uint8_t v) {
    FILE *f=fopen(path,"wb"); CHECK(f);
    for (unsigned i=0;i<n;i++) fputc((i*37+v)&255,f);
    CHECK(!fclose(f));
}
static void *reader(void *arg) {
    for (unsigned i=0;i<100;i++) {
        HdFile *f=hd_file_get(arg);
        if (!f || f->size!=98304 || f->bytes[100]!=(uint8_t)(100*37+7)) abort();
        hd_file_release(f);
    }
    return NULL;
}
int main(int argc, char **argv) {
    G=malloc((64u << 20)+4096); CHECK(G);
    if (argc>2 && !strcmp(argv[1],"perf")) {
        double cold=0,warm=0; size_t bytes=0; unsigned files=0;
        for (int i=2;i<argc;i++) {
            uint32_t n=0,m=0; double t=ms(); uint32_t a=hd_read(argv[i],&n); cold+=ms()-t;
            CHECK(a); uint8_t *ref=malloc(n); memcpy(ref,G+a,n); gfree(a);
            unsigned before=reads; t=ms(); a=hd_read(argv[i],&m); warm+=ms()-t;
            CHECK(a && n==m && !memcmp(ref,G+a,n)); CHECK(reads==before);
            bytes+=n; files++; free(ref); if(a) gfree(a);
        }
        printf("hd_read %u files, %zu bytes: first %.3f ms; cached %.3f ms; host reads %u, under GIL %u\n",files,bytes,cold,warm,reads,locked_reads);
    } else {
        char a[4096],b[4096],missing[4096];
        snprintf(a,sizeof a,"%s/a.dds",argv[1]); snprintf(b,sizeof b,"%s/b.dds",argv[1]);
        snprintf(missing,sizeof missing,"%s/missing.dds",argv[1]);
        fixture(a,98304,7); fixture(b,98304,9);
        uint32_t n=42; CHECK(!hd_read(missing,&n) && n==42);
        uint32_t g=hd_read(a,&n); CHECK(g && n==98304);
        for (unsigned i=0;g && i<n;i++) CHECK(G[g+i]==(uint8_t)(i*37+7));
        if (g) gfree(g);
        unsigned before=reads; g=hd_read(a,&n); CHECK(g && reads==before); if(g) gfree(g);
        held=0; HdFile *pinned=hd_file_get(a); held=1; CHECK(pinned);
        g=hd_read(b,&n); CHECK(g && hd_file_bytes<=HD_FILE_CACHE_LIMIT); if(g) gfree(g);
        CHECK(pinned && pinned->bytes[123]==(uint8_t)(123*37+7)); hd_file_release(pinned);
        before=reads; g=hd_read(a,&n); CHECK(g && reads>before); if(g) gfree(g); // LRU eviction
        hd_file_cache_limit(2 * HD_FILE_CACHE_LIMIT);
        held=0;
        hd_file_release(hd_file_get(a));
        hd_file_release(hd_file_get(b));
        held=1;
        before=reads;
        g=hd_read(a,&n); CHECK(g && G[g]==7); if(g) gfree(g);
        g=hd_read(b,&n); CHECK(g && G[g]==9); if(g) gfree(g);
        CHECK(reads==before && hd_file_bytes==2*98304);
        hd_file_cache_limit(HD_FILE_CACHE_LIMIT);
        CHECK(hd_file_bytes==98304);
        before=reads; g=hd_read(b,&n); CHECK(g && reads==before); if(g) gfree(g);
        g=hd_read(a,&n); CHECK(g); if(g) gfree(g);
        fixture(a,98304,11); before=reads; g=hd_read(a,&n);
        CHECK(g && reads>before && G[g]==11); if(g) gfree(g); // same-size rewrite invalidates
        fixture(a,127,0); n=42; CHECK(!hd_read(a,&n) && n==42);
        fixture(a,98304,7); interrupt_read=1; g=hd_read(a,&n); CHECK(g); if(g) gfree(g);
        // Concurrent host-only callers can pin and evict while another copies.
        held=0; pthread_t workers[4];
        for (unsigned i=0;i<4;i++) CHECK(!pthread_create(&workers[i],NULL,reader,a));
        for (unsigned i=0;i<4;i++) CHECK(!pthread_join(workers[i],NULL));
        held=1;
        FILE *large=fopen(b,"wb"); CHECK(large && !ftruncate(fileno(large),(64u<<20)+1)); fclose(large);
        n=42; CHECK(!hd_read(b,&n) && n==42);
        printf("host reads %u, under GIL %u; cache %zu/%u bytes\n",reads,locked_reads,hd_file_bytes,HD_FILE_CACHE_LIMIT);
    }
    CHECK(!locked_reads); CHECK(held);
    while(hd_files) hd_file_remove(&hd_files);
    CHECK(!hd_file_bytes); free(G);
    printf("%s: %u checks, %u failures\n",failures?"FAIL":"PASS",checks,failures);
    return failures!=0;
}
'''


def run(source, directory, limit, args, expected=0):
    wrapper = source.split('static uint32_t hd_read(', 1)[1].split('// ---- verdict cache:', 1)[0]
    code = Path(directory) / 'hd_test.c'
    code.write_text(HARNESS.replace('@WRAPPER@', 'static uint32_t hd_read(' + wrapper))
    binary = Path(directory) / 'hd_test'
    subprocess.run(['clang', '-std=c11', '-D_DARWIN_C_SOURCE', f'-DHD_FILE_CACHE_LIMIT={limit}',
                    '-O2', '-g', '-fsanitize=address,undefined', '-I', str(ROOT / 'runtime'),
                    str(code), '-o', str(binary)], check=True, capture_output=True)
    result = subprocess.run([str(binary), *map(str, args)], capture_output=True, text=True)
    print(result.stdout, end='')
    if result.returncode != expected:
        print(result.stderr[-3000:])
        raise AssertionError(f'exit {result.returncode}, expected {expected}')
    assert 'AddressSanitizer' not in result.stderr and 'runtime error:' not in result.stderr, result.stderr[-3000:]
    if expected:
        assert 'reads==before' in result.stderr and '!locked_reads' in result.stderr
        print('old implementation: cache/GIL assertions rejected as expected')


def world_pack_check(source, directory):
    """The aligned PC level reuses the staged verdict, while a changed level misses."""
    def chunk(kind, data):
        return struct.pack('<II', kind, len(data)) + data

    def excerpt(start, end):
        return source[source.index(start):source.index(end, source.index(start))]

    dxt1 = 0x31545844
    level = struct.pack('<HHI', 0xf800, 0, 0)
    info, platform = bytearray(124), bytearray(32)
    struct.pack_into('<I', info, 0x24, 0x12345678)
    struct.pack_into('<I', info, 0x38, len(level))
    struct.pack_into('<HH', info, 0x44, 4, 4)
    struct.pack_into('<I', platform, 0x14, dxt1)
    header = chunk(0xb3310000, chunk(0x33310001, struct.pack('<I', 5)) +
                   chunk(0x33310004, info) + chunk(0x33310005, platform))
    padding = bytes([0x11]) * (-(len(header) + 16) & 127)
    pack = directory / 'world.pack'
    pack.write_bytes(header + chunk(0xb3320000, chunk(0x33320002, padding + level)))
    words = [0] * 32
    words[0], words[1], words[3], words[4], words[7] = 0x20534444, 124, 4, 4, 1
    words[19:22] = 32, 4, dxt1
    dds = directory / 'world.dds'
    dds.write_bytes(struct.pack('<32I', *words) + level)

    harness = WORLD_HARNESS
    for marker, implementation in {
        'COMPARE': excerpt('static void rgb565(', '// Diag: <dir>/hd_compare/') +
                   excerpt('typedef struct {\n    uint8_t *buf[3];', 'static HdPcLevel hd_pc_level('),
        'VERDICT': excerpt('typedef struct { uint32_t hash; uint64_t xsize;', 'static void hv_write('),
        'KEY': excerpt('static size_t hd_pc_level_size(', '// The key of ti') +
               excerpt('static int hv_find(', 'void f_006DDD90_orig('),
        'DDS': excerpt('static int hd_compressed_layout(', '// Obj owns each appended allocation'),
        'PACK': excerpt('typedef struct { const uint8_t *data; size_t size; } HdChunk;',
                        'static void hd_prepare_section('),
    }.items():
        harness = harness.replace('@' + marker + '@', implementation)
    code, binary = directory / 'world_test.c', directory / 'world_test'
    misaligned = harness.replace('size_t pad = (-(size_t)(pixels.data - section)) & 127;', 'size_t pad = 0;')
    assert misaligned != harness
    # Real parser matching=1, changed=0. Ignoring pixel alignment matching=0, changed=0.
    for variant, expected in ((harness, 0), (misaligned, 1)):
        code.write_text(variant)
        build = subprocess.run(['clang', '-std=c11', '-D_DARWIN_C_SOURCE', '-fblocks', '-O2',
                                '-fsanitize=address,undefined', '-I', str(ROOT / 'runtime'),
                                str(code), '-o', str(binary)], capture_output=True, text=True)
        assert build.returncode == 0, build.stderr
        result = subprocess.run([str(binary), str(pack), str(dds)], capture_output=True, text=True)
        print(result.stdout, end='')
        assert result.returncode == expected, result.stderr
        assert f'matching={1 - expected} changed=0' in result.stdout, result.stdout + result.stderr


def main():
    source = (ROOT / 'runtime/x360_textures.m').read_text()
    with tempfile.TemporaryDirectory(prefix='nfsmw-hd-read-') as directory:
        run(source, directory, 128 << 10, [directory])
        world_pack_check(source, Path(directory))
        files = sorted((ROOT.parent / 'x360/hd_textures_mips_alpha').glob('*.dds'))[:64]
        # Absent-DDS proof: old assertion exits 1; synthetic checks + SKIP exit 3.
        if not files:
            print('SKIP: real DDS performance fixtures are absent (synthetic checks passed)')
            sys.exit(3)
        run(source, directory, 64 << 20, ['perf', *files])
        if len(sys.argv) == 3 and sys.argv[1] == '--baseline':
            run(Path(sys.argv[2]).read_text(), directory, 64 << 20, ['perf', *files], expected=1)


if __name__ == '__main__':
    main()
