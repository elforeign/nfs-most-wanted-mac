#!/usr/bin/env python3
"""Section flare lifetime/ABI proof using the translated retail light loaders.

The synthetic PC stream has a luminous mesh and an upper-arm mesh. With the
public build enabled, both bulb placements queue and draw at midnight (2 / 2)
and neither draws at noon (2 / 0). Off and a deliberately disabled load draw 0.
The archive is opened once before scenery loads and zero times with lamps Off.
After a 20-tick override pulse in camera range, the old list and glow return
1/1. The fixed path returns 0/0 until the cameras leave range.
Delaying the scan to the first scenery load gives zero startup reads and fails.
The broken loader fails the same positive oracle. No translated game loaders
means exit 3. --generate retains the optional private bundle fallback.
--proof OFF_EVENTS ON_EVENTS ZERO_EVENTS FRAME checks one fixed game frame:
queued gain must cover every pack in view, actual draws must increase, and
the deliberately broken loader must equal Off with zero loads.
Race 21.1.1 at midnight, frame 1980: original/public On/public Off
queued 0/57/0, lamp_drawn 0/10/0, On packs in view 4. The zero-pack
control substituted for On fails the same oracle.
"""
from pathlib import Path
import math
import os
import re
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / 'runtime'
SOURCE = RUNTIME / 'daynight_lamps.c'


def count_oracle(off, on, zero):
    packs = on['packs_in_view']
    assert packs > 0 and on['world_queued']-off['world_queued'] >= packs, 'no queued lamp gain'
    assert on['lamp_drawn'] > off['lamp_drawn'], 'no visible street-lamp submissions'
    assert all(zero[key] == off[key] for key in ('world_queued', 'world_drawn', 'lamp_drawn')), 'zero-pack control differs from Off'
    assert off['loads'] == zero['loads'] == 0 and on['loads'] > 0, 'pack load control'


def game_proof(paths, frame):
    rows = []
    for path in paths:
        with Path(path).open() as stream:
            matches = [line for line in stream if f'daynight_lamps: frame={frame} ' in line]
        assert len(matches) == 1, 'missing/duplicate fixed-frame diagnostic: '+str(path)
        rows.append({k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',matches[0])})
    count_oracle(*rows)
    print('PASS game frame %d: Off/On/zero queued=%s drawn=%s; On packs=%d' %
          (frame, '/'.join(str(r['world_queued']) for r in rows),
           '/'.join(str(r['lamp_drawn']) for r in rows), rows[1]['packs_in_view']))


def decode(data, section):
    if len(data) < 8 or struct.unpack_from('<II', data) != (0x80135100, len(data)-8):
        raise ValueError('outer flare envelope')
    children = []
    p = 8
    while p < len(data):
        if p+8 > len(data):
            raise ValueError('truncated child')
        kind, size = struct.unpack_from('<II', data, p)
        start, end = (p+23)&~15, p+8+size
        if end > len(data) or start > end:
            raise ValueError('child extent')
        children.append((kind, data[start:end]))
        p = end
    if [c[0] for c in children] != [0x135101, 0x135102]:
        raise ValueError('flare child order')
    header, records = children[0][1], children[1][1]
    if len(header) != 96 or struct.unpack_from('<I', header, 8)[0] != 3:
        raise ValueError('flare header version/size')
    count = struct.unpack_from('<H', header, 0x50)[0]
    if not count or struct.unpack_from('<I', header, 0x54)[0] != section or not 0 <= section < 2800:
        raise ValueError('flare count/section binding')
    if len(records) != count*48 or any(header[:8]) or any(header[0x58:]):
        raise ValueError('flare record stride/runtime links')
    bounds = [struct.unpack_from('<3f', header, off) for off in (0x30, 0x40)]
    if not all(math.isfinite(v) for b in bounds for v in b) or any(a>b for a,b in zip(*bounds)):
        raise ValueError('flare bounds')
    for p in range(0, len(records), 48):
        row = records[p:p+48]
        xyz = struct.unpack_from('<3f', row, 0x10)
        if any(row[:16]) or struct.unpack_from('<f', row, 0x1c)[0] != 999.:
            raise ValueError('flare links/reflection cache')
        if row[0x20:] != bytes(12)+bytes([13,0,0,0]):
            raise ValueError('flare type/flags/direction')
        if not all(math.isfinite(v) and a<=v<=b for v,a,b in zip(xyz,*bounds)):
            raise ValueError('flare position/bounds')
    return count


def emit(packs):
    rows, blob = [], bytearray()
    for section, data in packs:
        decode(data, section)
        rows.append((section,len(blob),len(data)))
        blob.extend(data)
    return ('// Generated private section packs.\n'
            'static const unsigned char lamp_bytes[] = {\n'+
            '\n'.join(','.join(str(b) for b in blob[p:p+32])+',' for p in range(0,len(blob),32))+
            '\n};\nstatic const LampPack lamp_packs[] = {\n'+
            '\n'.join('{%d,%d,%d},'%r for r in rows)+
            '\n};\n#define LAMP_PACK_COUNT %d\n'%len(rows))


def generate(output):
    output = Path(output).resolve()
    if not output.is_relative_to(ROOT / 'recomp/out'):
        raise ValueError('private lamp output must be under recomp/out')
    if os.environ.get('NFS_PUBLIC') == '1':
        print('daynight lamps: public build uses runtime placement')
        return
    include = output / 'daynight_lamps_private.inc'
    bundle = ROOT / '.metal-cache/daynight-lamps/export/rockport'
    files = sorted(bundle.glob('section-*.bun'))
    if not files:
        include.unlink(missing_ok=True)
        print('daynight lamps: private fallback absent')
        return
    packs = sorted((int(p.stem.removeprefix('section-')),p.read_bytes()) for p in files)
    text = emit(packs)
    output.mkdir(parents=True, exist_ok=True)
    if not include.is_file() or include.read_text() != text:
        include.write_text(text)
    print('daynight lamps: %d Rockport packs, %d flares, %d bytes' %
          (len(packs),sum(decode(b,s) for s,b in packs),sum(len(b) for _,b in packs)))


def fixture():
    header = bytearray(96)
    struct.pack_into('<I',header,8,3)
    struct.pack_into('<3f',header,0x30,-10,-10,-10)
    struct.pack_into('<3f',header,0x40,10,10,10)
    struct.pack_into('<H',header,0x50,2)
    struct.pack_into('<I',header,0x54,4)
    records = bytearray(96)
    for i in range(2):
        struct.pack_into('<3ff',records,48*i+16,i,2,3,999)
        records[48*i+44] = 13
    payload = struct.pack('<II',0x135101,96)+header
    payload += struct.pack('<II',0x135102,104)+bytes([17])*8+records
    return struct.pack('<II',0x80135100,len(payload))+payload


def geometry_fixture():
    stream = bytearray()

    def chunk(kind, payload, alignment=1):
        begin = len(stream)
        stream.extend(struct.pack('<II', kind, 0))
        stream.extend(b'\x11' * (-len(stream) % alignment))
        if callable(payload):
            payload()
        else:
            stream.extend(payload)
        struct.pack_into('<I', stream, begin + 4, len(stream) - begin - 8)

    def solid(key, material, points):
        header = bytearray(160)
        struct.pack_into('<II', header, 12, 22, key)
        info = bytearray(48)
        struct.pack_into('<3I', info, 16, 1, 0, 1)
        record = bytearray(104)
        struct.pack_into('<I', record, 60, len(points))
        vertices = b''.join(struct.pack('<3f', *p) + bytes(24) for p in points)

        def mesh():
            chunk(0x134900, info, 16)
            chunk(0x134b02, record, 16)
            chunk(0x134b01, vertices, 128)
            chunk(0x134c02, material + b'\0')

        def children():
            chunk(0x134011, header + b'StreetlightPost\0', 16)
            chunk(0x80134100, mesh)

        chunk(0x80134010, children)

    def solids():
        solid(0x1234, b'Obj_LightGlobe_Test', [(1, 2, 3), (3, 4, 5)])
        solid(0x5678, b'Iron', [(0, 0, 0), (0, 0, 1), (1, 0, 3), (4, 0, 4)])

    chunk(0x80134000, solids)
    return stream


HARNESS = r'''
#include "host.h"
#include "auxlights.h"
#include "night_lamps.h"
#include <assert.h>
#include <stdarg.h>
#include <stdlib.h>
uint8_t *G;
int diag_on=1;
const char *game_dir;
static float level = 1, last_intensity;
float daynight_lamp_level(void) { return level; }
int diag_shot_due(uint64_t f) { return f==60; }
uint64_t host_ticks(void) { return 0; }
int auxlights_enabled(void) { return 0; }
const AuxLightContext *auxlights_find(uint32_t id, const uint8_t *bbox) { abort(); }
unsigned materials_aux_serial(void) { return 0; }
int materials_aux_section(unsigned slot, uint32_t *id, uint32_t *instances, uint32_t *count) { abort(); }
static unsigned archive_reads;
int x360audio_case_find(const char *root, const char *rel, char *out, size_t n) {
    ++archive_reads;
    return snprintf(out, n, "%s", root) < n;
}
volatile uint64_t perf_nframes=59;
static unsigned allocs, frees, render_calls, original_loads, original_unloads, log_lines;
static int exhausted;
static HostFn callbacks[2];
void diag_event(const char *fmt,...) { va_list ap; va_start(ap,fmt); vprintf(fmt,ap); puts(""); va_end(ap); ++log_lines; }
uint32_t host_fn(HostFn fn,const char *s) { static int n; assert(n<2); callbacks[n]=fn; return HOSTFN_BASE+4*n++; }
uint32_t gmalloc_try(uint32_t n) { if(exhausted)return 0; ++allocs; memset(G+0x100000,0,n); return 0x100000; }
void gfree(uint32_t a) { assert(a==0x100000); ++frees; }
void f_0045D650_orig(Cpu *c) { c->eax=0x60000; c->esp+=4; }
void dispatch(Cpu *c,uint32_t target) {
    uint32_t chunk=arg(c,0); assert(chunk==0x40000 || chunk==0x41000);
    if(target==0x007311F0) { ++original_loads; c->eax=1; }
    else { assert(target==0x007307E0); ++original_unloads; c->eax=7; }
    c->esp+=4; c->edx=0x12345678;
}
void abi_violation(Cpu *c,uint32_t fn,uint32_t b,uint32_t s,uint32_t d,uint32_t p,uint32_t sp) { fprintf(stderr,"ABI %08x\n",fn); abort(); }
void f_006BE180(Cpu *c) { abort(); }
void f_006BE1B0(Cpu *c) { abort(); }
void f_00651030(Cpu *c) { abort(); }
#include "retail_loaders.inc"
uint32_t call_guest(Cpu *c,uint32_t fn,int n,const uint32_t *args) {
    uint32_t sp=c->esp; for(int i=n-1;i>=0;--i) { c->esp-=4; M32(c->esp)=args[i]; }
    c->esp-=4; M32(c->esp)=0x77777777;
    if(fn==0x00501A10) f_00501A10(c);
    else { assert(fn==0x00501BF0); f_00501BF0(c); }
    c->esp=sp; return c->eax;
}
#include "night_lamps.c"
#include TEST_SOURCE
static Cpu cpu(uint32_t value) {
    Cpu c={.esp=0xe00000,.ebx=11,.esi=22,.edi=33,.ebp=44};
    M32(c.esp)=0x33333333; M32(c.esp+4)=value; return c;
}
static void check_cpu(Cpu c,int result) {
    assert(c.esp==0xe00004 && c.eax==result && c.edx==0x12345678);
    assert(c.ebx==11 && c.esi==22 && c.edi==33 && c.ebp==44);
}
static void render(Cpu *c) {
    ++render_calls; last_intensity=argf(c,3); c->eax=1; c->esp+=4;
}
static void scenery(void) {
    uint32_t header=0x40010, models=0x80000, instances=0x81000;
    M32(header+0x18)=models; M32(header+0x1c)=2;
    M32(header+0x20)=instances; M32(header+0x24)=2;
    memcpy(G+models,"a_streetlight",13); memcpy(G+models+72,"a_lightpost",11);
    M32(models+24)=0xabc; M32(models+28)=0x1234; M32(models+72+24)=0x5678;
    M16(instances+62)=0; M16(instances+64+62)=1;
    int16_t axes[9]={0,8192,0,-8192,0,0,0,0,8192};
    memcpy(G+instances+44,axes,sizeof axes);
    MF32(instances+32)=10; MF32(instances+36)=20; MF32(instances+40)=30;
    M32(instances+64+0x18)=0x200;
}
static Cpu flare_cpu(uint32_t flare) {
    Cpu c=cpu(0x50000);
    M32(c.esp)=0x00505F3D; M32(c.esp+8)=flare; MF32(c.esp+16)=1;
    return c;
}
int main(int argc,char **argv) {
    G=calloc(1,0x1000000); assert(G);
    int expect=atoi(argv[1]);
    if(argc>3) game_dir=argv[3];
    if(argc>2) setenv("NFS_DAYNIGHT_LAMPS",argv[2],1); else unsetenv("NFS_DAYNIGHT_LAMPS");
    daynight_lamps_prewarm();
    daynight_lamps_wait();
    assert(archive_reads==(game_dir && daynight_lamps_active ? 1u : 0u));
    assert(head_count==(archive_reads ? 2u : 0u));
    M32(0x60008)=0x007311F0; M32(0x6000c)=0x007307E0;
    uint32_t slot=0x009A3B50+0x60+4*4, info=0x70000;
    M32(slot)=info; M32(info)=1; M32(info+4)=0x40010;
    M32(0x91757c)=0x91757c; M32(0x917580)=0x91757c;
    M32(0x40000)=0x80034100; M32(0x40004)=56;
    M32(0x40008)=0x34101; M32(0x4000c)=48; M32(0x4001c)=4;
    if(game_dir) scenery();
    Cpu c=cpu(0x80034100); f_0045D650(&c);
    assert(c.eax==0x60000 && c.esp==0xe00004);
    if(M32(0x60008)==0x007311F0) {
        assert(!expect && !allocs); puts("PASS original fallback: queued=0 packs=0"); free(G); return 0;
    }
    c=cpu(0x40000); callbacks[0](&c); check_cpu(c,1);
    assert(original_loads==1);
    assert(archive_reads==(game_dir ? 1u : 0u));
    uint32_t head=M32(info+8);
    if(!expect) { assert(!head && !allocs); puts("PASS zero-pack control: queued=0 packs=0"); free(G); return 0; }
    assert(head==0x100010 && M32(info)==2 && allocs==1);
    assert(M32(head+0x54)==4 && M16(head+0x50)==2);
    unsigned n=0; for(uint32_t p=M32(head+0x58);p!=head+0x58;p=M32(p)) { assert(M8(p+44)==13); ++n; assert(n<=2); }
    assert(n==2);
    if (expect==2) {
        unsigned count=0;
        const NightLamp *night=night_lamps_current(&count);
        const float a[3]={7,22,34}, b[3]={4,0,4};
        assert(count==2);
        assert(!memcmp(night[0].position,a,sizeof a) && !memcmp(night[1].position,b,sizeof b));
        assert(night[0].fixture==((4u<<16)|1u) && night[1].fixture==((4u<<16)|2u));
        assert(!daynight_lamps_fixture(head,M32(head+0x58)+1));
    }
    c=cpu(0x40000); callbacks[0](&c); assert(allocs==1 && M32(info)==2);
    M32(0x50004)=1;
    for(uint32_t p=M32(head+0x58);p!=head+0x58;p=M32(p)) {
        c=flare_cpu(p);
        daynight_lamps_render(&c,render); assert(c.eax==1 && c.esp==0xe00004);
    }
    assert(world_queued==2 && world_drawn==2 && lamp_queued==2 && lamp_drawn==2 && packs_in_view==1);
    daynight_lamps_frame(61); assert(!world_queued && !packs_in_view);
    uint32_t flare=M32(head+0x58);
    c=flare_cpu(flare); level=0;
    daynight_lamps_render(&c,render);
    assert(c.eax==0 && c.esp==0xe00004 && lamp_drawn==0 && render_calls==2);
    c=flare_cpu(flare); level=.5f;
    daynight_lamps_render(&c,render);
    assert(c.eax==1 && last_intensity==.5f && MF32(0xe00010)==1 && render_calls==3);
    if (expect==2) {
        level=1;
        for (unsigned hit=1;;--hit) {
            // Hit records/glow before 1/1, fixed 0/0. Restored and neighbour 1/1.
            // AssignOverrides copies the low flags into the live placement.
            M16(0x81000+0x18)=hit ? 0x10 : 0;
            ++perf_nframes;
            unsigned count, post=0, neighbour=0;
            const NightLamp *lights=night_lamps_current(&count);
            for (unsigned i=0;i<count;++i) {
                post+=lights[i].fixture==0x40001;
                neighbour+=lights[i].fixture==0x40002;
            }
            c=flare_cpu(flare); daynight_lamps_render(&c,render);
            unsigned glow=c.eax;
            c=flare_cpu(M32(flare)); daynight_lamps_render(&c,render);
            printf("hit=%u records=%u glow=%u neighbour=%u/%u\n",hit,post,glow,neighbour,c.eax);
            fflush(stdout);
            assert(post==1-hit && glow==1-hit && neighbour==1 && c.eax==1 && count==2-hit);
            if (!hit) break;
        }
        // A knocked-down pole's scenery bit clears 20 ticks after impact.
        // Before: 1 record and 1 glow return in reach. Fixed: 0 and 0.
        uint32_t camera=0x82000;
        M32(0x919690)=camera;
        memcpy(G+camera+0x40,G+0x81000+32,12);
        unsigned live;
        NightLamp steady[2];
        const NightLamp *original=night_lamps_current(&live);
        assert(live==2);
        memcpy(steady,original,sizeof steady);
        M16(0x81000+0x18)=0x10;
        ++perf_nframes;
        night_lamps_current(&live); assert(live==1);
        M16(0x81000+0x18)=0;
        perf_nframes+=20;
        const NightLamp *remaining=night_lamps_current(&live);
        c=flare_cpu(flare); daynight_lamps_render(&c,render);
        printf("nearby relight records=%u glow=%u\n",live-1,c.eax);
        fflush(stdout);
        assert(live==1 && !memcmp(remaining,&steady[1],sizeof *remaining) && !c.eax);
        M32(0x919700)=0x83000;
        MF32(camera+0x40)+=250;
        ++perf_nframes;
        night_lamps_current(&live); assert(live==1);
        M32(0x919700)=0;
        ++perf_nframes;
        remaining=night_lamps_current(&live);
        assert(live==2 && !memcmp(remaining,steady,sizeof steady));
        c=flare_cpu(flare); daynight_lamps_render(&c,render); assert(c.eax==1);
    }
    // A different owner must not unload this section's pack.
    c=cpu(0x41000); callbacks[1](&c); check_cpu(c,7); assert(!frees);
    c=cpu(0x40000); callbacks[1](&c); check_cpu(c,7);
    assert(frees==1 && !M32(info+8) && M32(info)==1 && !held);
    assert(!daynight_lamps_fixture(head,flare));
    assert(M32(0x91757c)==0x91757c && M32(0x917580)==0x91757c);
    unsigned count;
    night_lamps_current(&count); assert(!count);
    c=cpu(0x40000); callbacks[0](&c); assert(allocs==2 && M32(info)==2);
    c=cpu(0x40000); callbacks[1](&c); assert(frees==2 && M32(info)==1);
    // Authored section flares and allocation exhaustion are safe fallbacks.
    M32(info+8)=0x7654321;
    c=cpu(0x40000); callbacks[0](&c); assert(allocs==2 && M32(info+8)==0x7654321);
    M32(info+8)=0; exhausted=1;
    c=cpu(0x40000); callbacks[0](&c); assert(allocs==2 && !M32(info+8));
    puts("PASS retail loader: 2 queued/2 drawn, 1 pack; unload/reload, refs, ABI, duplicate, authored and exhausted controls");
    free(G); return 0;
}
'''


def retail_loaders():
    names = ['00501A10','00501BF0','007299E0','00729A30']
    found = {}
    for path in (ROOT / 'recomp/out').glob('speed_*.c'):
        text = path.read_text()
        for name in names:
            match = re.search(r'void f_'+name+r'\(Cpu \*restrict c\) \{.*?\n\}',text,re.S)
            if match:
                found[name]=match.group()
        if len(found)==len(names):
            return '\n'.join('void f_'+n+'(Cpu *c);' for n in names)+'\n'+'\n'.join(found[n] for n in names)
    return None


def run():
    zero = dict(world_queued=0, world_drawn=0, lamp_drawn=0, packs_in_view=0, loads=0)
    good = dict(world_queued=2, world_drawn=2, lamp_drawn=2, packs_in_view=1, loads=1)
    count_oracle(zero,good,zero)
    try:
        count_oracle(zero,zero,zero)
    except AssertionError:
        pass
    else:
        raise AssertionError('zero-pack control passed game count oracle')
    raw=fixture()
    assert decode(raw,4)==2
    for offset,value in [(4,len(raw)),(16+8,2),(16+0x50,3),(16+0x54,5),(128+44,14)]:
        bad=bytearray(raw)
        struct.pack_into('<I' if offset!=128+44 else '<B',bad,offset,value)
        try:
            decode(bad,4)
        except ValueError:
            continue
        raise AssertionError('malformed pack accepted')
    retail=retail_loaders()
    if retail is None:
        print('SKIP: translated retail light loaders absent')
        return 3
    with tempfile.TemporaryDirectory(prefix='daynight-lamps-') as tmp:
        temp=Path(tmp)
        (temp/'retail_loaders.inc').write_text(retail)
        (temp/'harness.c').write_text(HARNESS)
        archive = temp/'stream.bun'
        archive.write_bytes(geometry_fixture())
        (temp/'daynight_lamps_private.inc').write_text(emit([(4,raw)]))
        cmd=['clang','-w','-std=c11','-DRECOMP_ABICHECK','-I'+str(temp),'-I'+str(RUNTIME),'-I'+str(ROOT/'recomp'),
             '-include',str(ROOT/'recomp/out/funcs.h'),str(temp/'harness.c')]
        for label,flags,source in [('normal',[],SOURCE),('public',['-DNFS_PUBLIC=1'],SOURCE),
                                   ('broken',[],temp/'broken.c'),('missing',[],SOURCE)]:
            if label=='broken':
                text = SOURCE.read_text()
                live = 'if (!info || M32(info + 8)) return;'
                assert text.count(live) == 1
                source.write_text(text.replace(live, 'return;'))
            if label=='missing':
                (temp/'daynight_lamps_private.inc').unlink()
            binary=temp/label
            subprocess.run(cmd+flags+['-DTEST_SOURCE="'+str(source)+'"','-o',str(binary)],check=True,capture_output=True)
            cases = [(None, 0, None), ('0', 0, archive), ('on', 0, None),
                     ('1', int(label == 'normal'), None)]
            if label == 'normal': cases[2] = ('on', 1, None)
            cases[0] = (None, cases[2][1], None)  # unset behaves like on (default on)
            if label in ('public', 'missing'): cases.append(('1', 2, archive))
            for switch, expect, track in cases:
                args = [str(binary), str(expect)]
                if switch is not None: args.append(switch)
                if track is not None: args.append(str(track))
                result=subprocess.run(args,capture_output=True,text=True)
                if result.returncode:
                    raise AssertionError(label+': '+result.stdout+result.stderr)
                print(label, switch, result.stdout.strip())
            if label=='broken':
                result=subprocess.run([str(binary),'2','1',str(archive)],capture_output=True)
                assert result.returncode!=0, 'zero-pack hook passed the positive oracle'
    print('PASS daynight_lamps: native retail load/unload, Off/public/missing, broken positive oracle; 0 FAIL')
    return 0


if __name__=='__main__':
    if len(sys.argv)==3 and sys.argv[1]=='--generate':
        generate(sys.argv[2])
    elif len(sys.argv)==6 and sys.argv[1]=='--proof':
        game_proof(sys.argv[2:5],int(sys.argv[5]))
    else:
        try:
            raise SystemExit(run())
        except subprocess.CalledProcessError as exc:
            print(exc.stderr.decode() if isinstance(exc.stderr,bytes) else exc.stderr,file=sys.stderr)
            raise
