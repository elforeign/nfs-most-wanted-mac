#!/usr/bin/env python3
"""Stock player regression: original native identities 0/62 (exit 1);
legacy-CarID resolver control 10/62 (exit 1); fixed 62/62 through both constructors.

Retained v4 Veyron playback regression, null transport and real Ginsu synthesis.
Stock SWTN: v5 has 0/31 selections, v8 has 31/31. Both retain 62/62 TMXs.
Stock shift: v9 selects 29/29 authored banks and calls the donor for 2/2 absent cars.
Installed engine level: original Off 163/163, On 97/163 (exit 1), including
the missed Civic HB L2, 997GT2 L2 and Silvia L1 pairs. Fixed Off and On 163/163
each, including 31 turbo-only configurations per switch state.
With the switch unset, the former default gives 97/163 (exit 1) and the current
default gives 163/163. Explicit =0 gives the stock pair 163/163 in both.
CAR_033 exhaust: 0/4 tracks before the rate allowance, 4/4 after, including
the original 64 kHz GIN (323962 frames). Both parsers reject 64001 Hz.
McLaren F1 selects its own pair 114/127 from the retail and the repack file: [47, 63] with
the former references (FAIL), [114, 127] now; the two v9 packages match byte for byte.
Veyron upshift plays slot 2 at 32000 Hz; stripping its bank drops selection to 28/29.
Veyron release starts slot 0 at 44100 Hz, engage starts slot 1, and authored
row 2 starts zero voices. Source byte 0x18d0 changed from 01 to 00 is rejected.

Idle RPM regression: original attribute mapping gives exhaust gain 0 at 1056 RPM;
fixed idle exhaust gain 0.638338685 at 1087 RPM;
source 00509680 intersects serialized TMX bounds (886..6761 / 1086..8840),
mapping idle to 1087 and the top to 6759 RPM for both layers. The original
mapping mutant fails the nonzero exhaust idle check on both engine lifecycles.

Original has no admitted ProStreet sidecar: 0/2 source layers, 0/5 GINs.
Fixed serves engine bank 68 / exhaust bank 62: 2/2 TMX layers and 5/5 original GIN recordings, produces nonzero
idle/Ginsu PCM, and release every allocation on both native engine lifecycles.
Removing the ProStreet package pin reproduces the old rejection (exit 1).
Race level: with the engine's mix group at 11192/32767 and the native full-throttle controller word (-24627), the
main Ginsu voice plays at native level 24 of 127. Restoring the former second group gain plays it at 8 and fails.
The original ProStreet TMX evaluator is a separately SHA-checked numeric oracle;
its voice start/stop callback is stubbed, after its track gains are calculated.
"""
import ctypes as ct
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT/'tools'), str(ROOT/'recomp')]
from setup_kit import car_audio, car_audio_pack, car_audio_prostreet as ps
from setup_kit.input_paths import input_path


def module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    result = importlib.util.module_from_spec(spec); spec.loader.exec_module(result)
    return result


# Carrera GT engine and Diablo exhaust, as the repack assigns them; comparison only.
FORMER_MCLARENF1_NG = {0x9aed4ffe: 0xd7710154, 0xb3186761: 0xd2673aa2}


class Boundaries(unittest.TestCase):
    def test_prostreet_admission_is_narrow(self):
        with self.assertRaisesRegex(ValueError, 'unsupported ProStreet'):
            car_audio.graph(b'unknown', 'veyron', {}, game='prostreet')
        with self.assertRaisesRegex(ValueError, 'unsupported ProStreet'):
            car_audio_pack.build(b'unknown', 'veyron', {}, game='prostreet')
        with self.assertRaisesRegex(ValueError, 'unsupported ProStreet'):
            car_audio_pack.resource_paths(b'unknown', 'veyron', (), game='prostreet')
        with self.assertRaises(ValueError):
            ps.tmx(bytes(96))

    def test_mclaren_uses_its_own_audio(self):
        # Selected engine/exhaust banks: [114, 127]; with the former references [47, 63] (FAIL).
        source = input_path('Need for Speed ProStreet')
        repack, retail = (source / 'GLOBAL' / name for name in ('ATTRIBUTES.BIN', 'attributes.bak'))
        if not repack.is_file() or not retail.is_file():
            self.skipTest('repack and retail ProStreet attributes required')
        paths = ('SOUND/ENGINE/CAR_114-ENGINE.TMX', 'SOUND/ENGINE/CAR_127-EXHAUST.TMX',
                 'SOUND/ENGINE/SWTN_CAR_068.ABK', 'SOUND/SHIFTING/GEAR_LRG_BASE.ABK')
        resources = {path: (source / path).read_bytes() for path in paths}
        packages = []
        for path in (repack, retail):
            attributes = path.read_bytes()
            graph = ps.graph(attributes, 'MCLARENF1', resources)
            self.assertEqual([layer['bank'] for layer in graph['selection']['layers']], [114, 127], path.name)
            self.assertEqual(graph['source']['attributes_sha256'], hashlib.sha256(attributes).hexdigest())
            packages.append(ps.build(attributes, 'MCLARENF1', resources))
        self.assertTrue(packages[0] == packages[1], 'retail and repack v9 bytes differ')
        # The retail file names the pair itself, so its own references need no override.
        with mock.patch.dict(ps.MCLARENF1_NG, FORMER_MCLARENF1_NG):
            former = ps.describe(repack.read_bytes(), 'MCLARENF1')
        self.assertEqual([layer['bank'] for layer in former['layers']], [47, 63])

    def test_namespace_emits_required_audio(self):
        from setup_kit import ps_namespace
        source = {'GLOBAL/GLOBALB.LZC': b'', 'GLOBAL/INGAMEA.BUN': b'', 'GLOBAL/ATTRIBUTES.BIN': b'attrs',
                  'CARS/VEYRON/GEOMETRY.BIN': b'', 'CARS/VEYRON/TEXTURES.BIN': b'', 'SOUND/ENGINE/SOURCE.TMX': b'sound'}
        mw = {p: b'' for p in ('CARS/MURCIELAGO/GEOMETRY.BIN', 'CARS/MURCIELAGO/TEXTURES.BIN',
                               'CARS/FORDGT/GEOMETRY.BIN', 'CARS/FORDGT/TEXTURES.BIN',
                               'GLOBAL/GLOBALB.LZC', 'GLOBAL/ATTRIBUTES.BIN')}
        with mock.patch.object(ps_namespace.cc, 'unpack_file', side_effect=lambda b: b), \
             mock.patch.object(ps_namespace, 'stock_packs', return_value={}), \
             mock.patch.object(ps_namespace.ps_attrib, 'sidecars', return_value={}), \
             mock.patch.object(ps_namespace.cc, 'collision_sidecar', return_value=None), \
             mock.patch.object(ps, 'admitted', return_value=True), \
             mock.patch.object(car_audio_pack, 'resource_paths', return_value=['SOUND/ENGINE/SOURCE.TMX']), \
             mock.patch.object(car_audio_pack, 'build', return_value=b'source package') as build:
            output = ps_namespace.convert('VEYRON', 'MURCIELAGO', source, mw)
        self.assertEqual(output['AUDIO.BIN'], b'source package')
        build.assert_called_once_with(b'attrs', 'VEYRON', {'SOUND/ENGINE/SOURCE.TMX': b'sound'}, game='prostreet')

    def test_64khz_exhaust_gin(self):
        source = input_path('Need for Speed ProStreet') / 'SOUND/ENGINE/CAR_033-EXHAUST.TMX'
        if not source.is_file():
            self.skipTest('ProStreet CAR_033 exhaust required')
        data = source.read_bytes()
        rate_offset = 0x4e950
        self.assertEqual(struct.unpack_from('<2I', data, rate_offset-4), (323962, 64000))
        off_rate = data[:rate_offset] + struct.pack('<I', 64001) + data[rate_offset+4:]
        plan = ps.tmx(data)
        self.assertEqual(len(plan['tracks']), 4)
        self.assertIn(rate_offset-28, [t['offset'] for t in plan['tracks'] if t['kind']=='gin'])
        with self.assertRaisesRegex(ValueError, 'TMX GIN rate'):
            ps.tmx(off_rate)
        with tempfile.TemporaryDirectory(prefix='prostreet-gin-rate-') as work:
            folder = Path(work)
            wrapper = folder/'rate.c'
            wrapper.write_text(r'''
#include "car_audio_tmx.h"
int probe_rate(const uint8_t *data,size_t size) {
    CarAudioTmx t;
    if(car_audio_tmx_parse(&t,data,size)) return 0;
    for(unsigned i=0;i<t.track_count;i++)
        if(t.tracks[i].gin && t.tracks[i].rate==64000 && t.tracks[i].frames==323962)
            return t.track_count;
    return -1;
}
''')
            binary = folder/'rate.dylib'
            result = subprocess.run(['clang', '-shared', '-std=c11', '-I'+str(ROOT/'runtime'),
                                     str(wrapper), str(ROOT/'runtime/car_audio_tmx.c'), '-o', str(binary)],
                                    capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            probe = ct.CDLL(str(binary)).probe_rate
            probe.argtypes = [ct.c_char_p, ct.c_size_t]
            self.assertEqual(probe(data, len(data)), 4)
            self.assertEqual(probe(off_rate, len(off_rate)), 0)


MAIN = r'''
int main(int argc,char **argv) {
    assert(argc==5); G=calloc(1,0x2000000); assert(G); diag_on=1;
    M32(0x9c21f4)=0x80000; M16(0x9c218c)=128; M8(0x9c204a)=128;
    for(unsigned i=0;i<2;i++) {
        FILE *f=fopen(argv[3+i],"rb"); assert(f); assert(!fseek(f,0,SEEK_END)); long n=ftell(f); rewind(f);
        assert(n>0 && n<4000000); stock_size[i]=(uint32_t)n; stock_source[i]=malloc((size_t)n); assert(stock_source[i]);
        assert(fread(stock_source[i],1,(size_t)n,f)==(size_t)n); fclose(f);
        uint8_t sha[32]; char id[65]; digest(stock_source[i],stock_size[i],sha); hex(sha,id);
        printf("old Murcielago %s=%s\n",i?"deceleration":"acceleration",id);
    }
    FILE *mem=fopen(argv[2],"rb"); assert(mem); uint32_t spans; assert(fread(&spans,4,1,mem)==1);
    while(spans--) { uint32_t at,n; assert(fread(&at,4,1,mem)==1 && fread(&n,4,1,mem)==1); assert(at+n<0x1000000); assert(fread(G+at,1,n,mem)==n); } fclose(mem);
    MF32(0x9c1b54)=10; memset(G+0x9c1fe8,0,24); M32(0x9c2528)=0x825310;
    Cpu c={0}; c.esp=0x1f00000; c.cw=0x37f;
    unsetenv("NFS_ADDCAR_AUDIO");
    if(car_audio_load(77,1,"veyron",argv[1])!=1) {
        puts("{\"layers\":0,\"gins\":0}"); return 1;
    }
    assert(car_audio_load(78,1,"murcielago",argv[1])<0);
    FILE *wrong=fopen(argv[1],"rb"); assert(wrong);
    assert(car_audio_load_stream(78,1,"veyron",2,wrong)<0); fclose(wrong);
    unsigned layers=0,gins=0;
    for(unsigned cycle=0;cycle<2;cycle++) {
        if(cycle) assert(car_audio_load(77,1,"veyron",argv[1])==1);
        /* Live constructors run before the first update writes the pitch
         * multiplier: a guarded race read 0 at both attach points. */
        setup(77); MF32(0x20000+0x3c)=0; c.ecx=0x20000; f_004EE3E0_orig(&c); c.esp=0x1f00000;
        if(!cycle) f_004EE1C0(&c); else f_004DC360(&c);
        MF32(0x20000+0x3c)=1;
        Engine *e=engine(0x20000); assert(e && e->replaced && e->package->version==4);
        Package *p=e->package;
        unsigned voice=0;
        for(unsigned k=0;k<2;k++) {
            Resource *r=p->resource+e->tier->layer[k][0];
            char name[192],pid[65],rid[65]; hex(p->digest,pid); hex(r->digest,rid);
            snprintf(name,sizeof name,"SOUND/ADDCAR_AUDIO/%s/%s",pid,rid);
            int fd=car_audio_open(name); assert(fd>=0); uint8_t *bytes=malloc(r->size); assert(bytes);
            size_t at=0; while(at<r->size) { ssize_t n=read(fd,bytes+at,r->size-at); assert(n>0); at+=(size_t)n; }
            close(fd); assert(!memcmp(bytes,r->source,r->size)); free(bytes); ++layers;
            assert(r->samples && r->samples->loop && r->samples->rate==48000);
            for(unsigned j=0;j<e->tier->tmx[k].track_count;j++) {
                const CarAudioTmxTrack *track=e->tier->tmx[k].tracks+j;
                if(!track->gin) continue;
                assert(!memcmp(G+e->ginsu[voice].gin,r->source+track->offset,track->size));
                assert(M32(e->ginsu[voice].data+0x1c)==e->ginsu[voice].gin+0x20);
                ++gins; ++voice;
            }
        }
        for(unsigned tick=0;tick<28;tick++) {
            raw_rpm=1000+(tick%14)*600; M32(0x28000+0xb8)=float_word((float)raw_rpm);
            c.ecx=0x20000; f_004EE3E0_orig(&c); M32(0x24000+0x10)=tick%2?1024:0;
            c.esp=0x1f00000; car_audio_tick(&c,0x20000); assert(engine(0x20000));
            if(!tick) {
                printf("idle exhaust gain %.9g\n",e->tmx_gains[1][2]); fflush(stdout);
                assert(fabsf(e->tmx_gains[1][2]-0.638338685f)<0.000004f);
            }
            for(unsigned k=0;k<4;k++) pump(&c);
        }
        assert(nonzero_ginsu && nonzero_bank);
        /* A live race holds the engine's NFSMix group near 11192/32767 and
         * the full-throttle controller volume (state+0x38) near 23837. Native
         * 004EE3E0 writes member+0x18 from their product, so that word already
         * carries the group: every source level follows it exactly once. The
         * fixture's stand-in writes 0 there, hence the explicit native value. */
        M32(0x27000)=11192u<<16|16384; M32(0x27000+4)=11192;
        raw_rpm=6000; M32(0x28000+0xb8)=float_word(6000);
        c.ecx=0x20000; f_004EE3E0_orig(&c); M32(0x24000+0x10)=1024;
        M32(0x24000+0x18)=(uint32_t)(((23837*11192>>15)*0x7fff>>15)-0x7fff);
        c.esp=0x1f00000; car_audio_tick(&c,0x20000); car_audio_tick(&c,0x20000);
        float race_control=(32767+(int32_t)M32(0x24000+0x18))*(1.0f/32767);
        assert((int32_t)M32(0x24000+0x18)==-24627);
        unsigned race_levels=0,race_main=0;
        for(unsigned k=0;k<5;k++) {
            int race_level=(int)(e->tmx_gains[e->ginsu[k].layer][e->ginsu[k].track]*127.0f*race_control);
            int played=(int)lroundf(transport[(unsigned)e->ginsu[k].voice-1000].gain*127);
            if(!k) { race_main=(unsigned)played; printf("race mix 11192: main Ginsu level %d of 127, single group gain %d\n",played,race_level); }
            assert(played==race_level); race_levels+=race_level>0;
        }
        assert(race_main && race_levels);
        for(unsigned k=0;k<2;k++) for(unsigned j=0;j<e->tier->tmx[k].track_count;j++) if(!e->tier->tmx[k].tracks[j].gin) {
            float race_volume=(float)(int32_t)(e->tmx_gains[k][j]*race_control*32767)*(1.0f/32767.0f),played=-1;
            for(unsigned v=0;v<512;v++) if(voices[v].owned && voices[v].handle==e->resident[k][j]) played=voices[v].volume;
            assert(played==race_volume);
        }
        M32(0x27000)=32767u<<16|16384; M32(0x27000+4)=32767; M32(0x24000+0x18)=0;
        car_audio_tick(&c,0x20000);
        M32(0x27000)=16384; car_audio_tick(&c,0x20000);
        for(unsigned k=0;k<5;k++) assert(transport[(unsigned)e->ginsu[k].voice-1000].gain==0);
        double muted=total_energy;
        for(unsigned k=0;k<4;k++) pump(&c);
        assert(total_energy==muted);
        M32(0x27000)=32767u<<16|16384; car_audio_tick(&c,0x20000);
        M32(0x24000+0x18)=(uint32_t)-32767; car_audio_tick(&c,0x20000);
        for(unsigned k=0;k<5;k++) assert(transport[(unsigned)e->ginsu[k].voice-1000].gain==0);
        muted=total_energy;
        for(unsigned k=0;k<4;k++) pump(&c);
        assert(total_energy==muted);
        M32(0x24000+0x18)=0; car_audio_tick(&c,0x20000);
        M8(0x20000+8)=0; car_audio_tick(&c,0x20000);
        if(!cycle) for(unsigned k=0;k<5;k++) assert(transport[(unsigned)e->ginsu[k].voice-1000].gain==0);
        M8(0x20000+8)=1; car_audio_tick(&c,0x20000);
        car_audio_unload(1); assert(p->retiring && p->bytes);
        c.ecx=0x20000; if(!cycle) f_004DC670(&c); else f_004F5CD0(&c);
        assert(!engine(0x20000) && !bridge.live && !p->key);
        if(!cycle) { c.ecx=0x20000; f_004F5D60(&c); }
        assert(allocated==freed && packets_created==packets_destroyed);
    }
    setenv("NFS_ADDCAR_AUDIO","off",1); assert(car_audio_load(77,2,"veyron",argv[1])==0);
    printf("{\"layers\":%u,\"gins\":%u,\"nonzero_idle_pcm\":%u,\"nonzero_ginsu_pcm\":%u,\"allocations\":%u,\"freed\":%u,\"packets\":%u}\n",
        layers/2,gins/2,nonzero_bank,nonzero_ginsu,allocated,freed,packets_created);
    free(stock_source[0]); free(stock_source[1]); free(G); return 0;
}
'''


ALL_MAIN = r'''
static uint32_t shift_handle,shift_token;
static void shift_hook(Cpu *c,void (*fn)(Cpu *),uint32_t object,unsigned n,const uint32_t *args) {
    Cpu saved=*c; c->ecx=object;
    for(unsigned i=n;i;i--) { c->esp-=4; M32(c->esp)=args[i-1]; }
    c->esp-=4; M32(c->esp)=0xfeedf00d; fn(c); *c=saved;
}
static void fixture_shift_update(Cpu *c) {
    const uint32_t args[]={shift_handle,0x2e000,0x2f000};
    shift_hook(c,f_00831A8A,0,3,args); shift_token=M32(0x2f000);
    c->eax=0; c->esp+=8;
}
static void sweetener_proof(Cpu *c,Engine *e) {
    const uint32_t sfx=0x2c000,members=0x2e000,time=0;
    M32(sfx+0x14)=M32(e->object+0x14);
    shift_handle=0x9147ec;
    /* Index, target CarID, RPM, volume, angle, rate adjustment, reserved. */
    const int32_t values[7]={0,11,0,32767,0,0,0};
    memcpy(G+members,values,sizeof values);
    if(e->package->version==5) {
        shift_hook(c,f_004F33B0,sfx,1,&time);
        assert(!shift_token);
        return;
    }
    Resource *r=e->package->resource+e->tier->secondary[1];
    assert(r->event_identity==68);
    for(unsigned row=0;row<3;row++) {
        M32(members)=row;
        M32(members+4)=11;
        shift_hook(c,f_004F33B0,sfx,1,&time);
        Secondary *s=secondary_token(shift_token);
        assert(s && s->owner==e && s->instance.bank==&r->bank);
        const CarAudioRuntimePlayerPlan *player=s->instance.module->players;
        shift_hook(c,f_0083179C,s->token,1,&members);
        uint32_t starts=backend.next_handle;
        car_audio_tick(c,e->object);
        const uint32_t refs=0x2f004;
        shift_hook(c,f_008311AA,s->token,1,&refs);
        if(row==2) {
            assert(backend.next_handle==starts && !s->instance.bank && M32(refs)==1);
        } else {
            assert(s->instance.bank && M32(s->state+player->offset+20)==row && M32(refs)==2);
            const CarAudioPlayer *p=s->instance.players;
            assert(p->owned && p->voice>=0);
            const CarAudioVoice *voice=NULL;
            for(unsigned i=0;i<512;i++) if(voices[i].owned && voices[i].handle==p->voice) voice=voices+i;
            assert(voice && voice->sample.pcm==r->samples[row].pcm && voice->sample.rate==44100);
            assert(voice->sample.frames==(row==0?5167u:5651u) && voice->volume>0);
            if(!row) {
                char hash[65]; uint8_t bytes[32];
                digest(r->sample_source+16,5167*2,bytes);hex(bytes,hash);
                assert(!strcmp(hash,"17f0a47cb79d731eefa0b59bcbd346d96fe9c6be9700af294fcee83b60e87223"));
            }
        }
        shift_hook(c,f_00831782,s->token,0,NULL);
        assert(!secondary_token(shift_token));
    }
    shift_handle=0x91488c;
    shift_hook(c,f_004F33B0,sfx,1,&time);
    assert(!shift_token);
}
static int gear_proof(Cpu *c,Engine *e,const char *expected) {
    const uint32_t sfx=0x2c000,members=0x2e000,time=0;
    M32(sfx+0x14)=M32(e->object+0x14);
    shift_handle=0x914874;
    /* The same upshift member values as the Undercover controller fixture. */
    const int32_t values[6]={2,20000,4096,16384,0,1};
    memcpy(G+members,values,sizeof values);
    unsigned calls=donor_shift_calls;
    shift_hook(c,f_004F33B0,sfx,1,&time);
    if(!shift_token) {
        assert(donor_shift_calls==calls+1);
        return !strcmp(expected,"-");
    }
    assert(donor_shift_calls==calls && strcmp(expected,"-"));
    Secondary *s=secondary_token(shift_token);
    assert(s && s->owner==e && s->instance.bank);
    Resource *r=e->package->resource+e->tier->secondary[3];
    assert(s->instance.bank==&r->bank);
    char bank[65]; hex(r->digest,bank);
    if(!strcmp(e->package->name,"veyron")) {
        shift_hook(c,f_0083179C,s->token,1,&members);
        car_audio_tick(c,e->object);
        const CarAudioRuntimePlayerPlan *player=s->instance.module->players;
        const CarAudioVoice *voice=NULL;
        assert(s->instance.bank && M32(s->state+player->offset+20)==2);
        for(unsigned i=0;i<512;i++)
            if(voices[i].owned && voices[i].handle==s->instance.players[0].voice) voice=voices+i;
        assert(voice && voice->sample.pcm==r->samples[2].pcm && voice->sample.rate==32000 && voice->volume>0);
        puts("Veyron stock upshift: slot 2, 32000 Hz");
    }
    shift_hook(c,f_00831782,s->token,0,NULL);
    assert(!secondary_token(shift_token));
    return !strcmp(bank,expected);
}
int main(int argc,char **argv) {
    assert(argc==5); G=calloc(1,0x2000000); assert(G);
    M32(0x9c21f4)=0x80000; M16(0x9c218c)=128; M8(0x9c204a)=128;
    for(unsigned i=0;i<2;i++) {
        FILE *f=fopen(argv[3+i],"rb"); assert(f); fseek(f,0,SEEK_END); long n=ftell(f); rewind(f);
        stock_size[i]=(uint32_t)n; stock_source[i]=malloc((size_t)n); assert(stock_source[i]);
        assert(fread(stock_source[i],1,(size_t)n,f)==(size_t)n); fclose(f);
    }
    FILE *mem=fopen(argv[2],"rb"); assert(mem); uint32_t spans; assert(fread(&spans,4,1,mem)==1);
    while(spans--) { uint32_t at,n; assert(fread(&at,4,1,mem)==1 && fread(&n,4,1,mem)==1); assert(at+n<0x1000000); assert(fread(G+at,1,n,mem)==n); } fclose(mem);
    MF32(0x9c1b54)=10; M32(0x9c2528)=0x825310;
    FILE *manifest=fopen(argv[1],"r"); assert(manifest);
    char car[16],path[1024],expected[2][65],swtn[65],gear[65];
    unsigned matches[2]={0},cars=0,selections=0,version,shifts=0,donors=0,authored=0;
    int gear_ok=1;
    while(fscanf(manifest,"%15s %1023s %u %64s %64s %64s %64s",car,path,&version,expected[0],expected[1],swtn,gear)==7) {
        authored+=strcmp(gear,"-")!=0;
        for(unsigned cycle=0;cycle<2;cycle++) {
            /* Each constructor starts with a fresh freed guest heap. */
            assert(allocated==freed && packets_created==packets_destroyed);
            allocated=freed=0; heap=0x1000000;
            FILE *bin=fopen(path,"rb"); assert(bin);
            assert(car_audio_load_stream(77,1,car,version,bin)==1); fclose(bin);
            setup(77); MF32(0x20000+0x3c)=0;
            Cpu c={0}; c.esp=0x1f00000;c.cw=0x37f;c.ecx=0x20000;
            f_004EE3E0_orig(&c); c.esp=0x1f00000;
            if(!cycle) f_004EE1C0(&c); else f_004DC360(&c);
            MF32(0x20000+0x3c)=1;
            Engine *e=engine(0x20000); assert(e && e->replaced && e->package->version==version);
            Package *p=e->package; unsigned voice=0;
            if(has_prostreet_swtn(version)) {
                char bank[65]; hex(p->resource[e->tier->secondary[1]].digest,bank);
                assert(!strcmp(bank,swtn));
                if(!cycle) ++selections;
            }
            float low=0,high=100000;
            for(unsigned role=0;role<2;role++) {
                Resource *r=p->resource+e->tier->layer[role][0];unsigned bounds=rd(r->source+0x4c);
                assert(e->tier->minimum_rpm[role]==rf(r->source+bounds));
                assert(e->tier->maximum_rpm[role]==rf(r->source+bounds+4));
                low=fmaxf(low,e->tier->minimum_rpm[role]);high=fminf(high,e->tier->maximum_rpm[role]);
            }
            assert(e->tier->tmx_minimum_rpm==low+1 && e->tier->tmx_rpm_span==high-low-3);
            for(unsigned role=0;role<2;role++) {
                Resource *r=p->resource+e->tier->layer[role][0];
                char name[192],pid[65],rid[65]; hex(p->digest,pid); hex(r->digest,rid);
                snprintf(name,sizeof name,"SOUND/ADDCAR_AUDIO/%s/%s",pid,rid);
                int fd=car_audio_open(name); assert(fd>=0); uint8_t *bytes=malloc(r->size); assert(bytes);
                size_t at=0; while(at<r->size) { ssize_t n=read(fd,bytes+at,r->size-at); assert(n>0);at+=(size_t)n; }
                close(fd); uint8_t hash[32];char served[65];digest(bytes,r->size,hash);hex(hash,served);
                assert(!memcmp(bytes,r->source,r->size));free(bytes);
                matches[cycle]+=!strcmp(served,expected[role]);
                const uint8_t *pcm=r->sample_source;
                unsigned sample=0;
                for(unsigned j=0;j<e->tier->tmx[role].track_count;j++) {
                    const CarAudioTmxTrack *t=e->tier->tmx[role].tracks+j;
                    if(t->gin) {
                        assert(!memcmp(G+e->ginsu[voice].gin,r->source+t->offset,t->size));
                        assert(M32(e->ginsu[voice].data+0x1c)==e->ginsu[voice].gin+0x20);++voice;
                    } else {
                        assert(r->samples[sample].rate==t->rate && rd(pcm+4)==t->rate);
                        ++sample;pcm+=16+rd(pcm+12);
                    }
                }
            }
            assert(voice==ginsu_count(e) && voice<=6);
            unsigned prior_gin=nonzero_ginsu,prior_bank=nonzero_bank;
            for(unsigned tick=0;tick<28;tick++) {
                raw_rpm=1000+(tick%14)*600;M32(0x28000+0xb8)=float_word((float)raw_rpm);
                c.ecx=0x20000;f_004EE3E0_orig(&c);M32(0x24000+0x10)=tick%2?1024:0;
                c.esp=0x1f00000;car_audio_tick(&c,0x20000);assert(engine(0x20000));
                for(unsigned k=0;k<4;k++)pump(&c);
            }
            assert(nonzero_ginsu>prior_gin && nonzero_bank>prior_bank);
            if(!strcmp(car,"veyron") && matches[cycle]==2*(cars+1)) sweetener_proof(&c,e);
            int selected=gear_proof(&c,e,gear);
            gear_ok &= selected;
            if(!cycle) {
                if(strcmp(gear,"-")) shifts+=selected;
                else donors+=selected;
            }
            M32(0x27000)=16384;car_audio_tick(&c,0x20000);
            for(unsigned k=0;k<voice;k++)assert(transport[(unsigned)e->ginsu[k].voice-1000].gain==0);
            double muted=total_energy;for(unsigned k=0;k<4;k++)pump(&c);assert(total_energy==muted);
            car_audio_unload(1);assert(p->retiring && p->bytes);c.ecx=0x20000;
            if(!cycle)f_004DC670(&c);else f_004F5CD0(&c);
            assert(!engine(0x20000) && !bridge.live && !p->key);
            if(!cycle){c.ecx=0x20000;f_004F5D60(&c);}
            assert(allocated==freed && packets_created==packets_destroyed);
        }
        ++cars;
    }
    fclose(manifest);printf("stock native player identities: %u/62, %u/62; cars=%u\n",matches[0],matches[1],cars);
    printf("stock SWTN selections: %u/31\n",selections);
    printf("stock shift selections: %u/%u; donor fallbacks: %u/%u\n",shifts,authored,donors,cars-authored);
    free(stock_source[0]);free(stock_source[1]);free(G);
    return matches[0]==62 && matches[1]==62 && cars==31 && gear_ok?0:1;
}
'''

def stock_controller(harness):
    stub = 'void f_004F33B0_orig(Cpu *c) { c->eax=0; c->esp+=8; }'
    assert harness.count(stub)==1
    native_create = 'void f_00831A8A_orig(Cpu *c) { M32(arg(c,2))=0; c->eax=0; c->esp+=4; }'
    assert harness.count(native_create)==1
    return harness.replace(stub, 'static void fixture_shift_update(Cpu *);\n'
                           'void f_004F33B0_orig(Cpu *c) { fixture_shift_update(c); }').replace(
        native_create, 'static unsigned donor_shift_calls;\n'
        'void f_00831A8A_orig(Cpu *c) { if(arg(c,0)==0x914874) ++donor_shift_calls; '
        'M32(arg(c,2))=0; c->eax=0; c->esp+=4; }')


def live(folder, package, *, original=False, broken_mix=False, double_mix=False, broken_rpm=False, stock=False, control=False,
         harness_main=None, implementation=None, check=None, harness_transform=None, console=False, overrides=None,
         capture_pcm=False):
    proof = module(ROOT/'runtime/car_audio_runtime_test.py', 'ps_native_proof')
    driver = module(ROOT/'runtime/car_audio_test.py', 'ps_live_proof')
    source = input_path('NFSC/NFSC.exe').read_bytes()
    native = Path(os.environ.get('NFS_SPEED_EXE', ROOT.parent/'Need For Speed Most Wanted Black Edition/speed.exe'))
    (folder/'memory.bin').write_bytes(proof.memory_bytes(native.read_bytes()))
    code, declarations, dispatch, stubs = driver.native_fragments(proof, source)
    (folder/'native.c').write_text(code)
    if implementation is None:
        implementation = (ROOT/'runtime/car_audio.c').read_text()
    if control:
        for car, pin in json.loads((folder/'control_pins.json').read_text()).items():
            implementation=re.sub(r'(\{"'+car+r'",")[0-9a-f]{64}("\})', lambda m: m[1]+pin+m[2], implementation)
    if original:
        implementation = implementation.replace('if(version==4 && !strcasecmp(name,"veyron"))',
                                                'if(0 && version==4 && !strcasecmp(name,"veyron"))')
    if broken_rpm:
        old = ('        float rpm=(float)(e->tier->minimum_rpm[layer]+(e->tier->maximum_rpm[layer]-e->tier->minimum_rpm[layer])*(normalized-1000)/9000);\n'
               '        rpm=fmaxf(e->tier->minimum_rpm[layer],fminf(e->tier->maximum_rpm[layer],rpm));')
        # Tier storage moved; the frozen per-layer RPM formula is unchanged.
        assert hashlib.sha256(old.replace('e->tier->','p->').encode()).hexdigest() == 'b3576eb9d998c8d40a076bde6160d77459500313eaa800f2fd9655e5bfb088d0'
        current='    float rpm=(float)(e->tier->tmx_minimum_rpm+e->tier->tmx_rpm_span*fmax(0,fmin(1,(normalized-1000)/9000)));'
        assert implementation.count(current)==1
        implementation=implementation.replace(current,'')
        marker='    for(unsigned layer=0;layer<2;layer++) {'
        # Restrict the mutation to the production updater.
        at=implementation.index('static int update_tmx(')
        implementation=implementation[:at]+implementation[at:].replace(marker,marker+'\n'+old,1)
    if broken_mix:
        guard='float changed=e->mix_gain?(float)engine_mix_gain(e)/e->mix_gain:0;'
        assert implementation.count(guard) == 1
        implementation=implementation.replace(guard,'float changed=1;')
    if double_mix:
        for fixed, former in (
                ('(int32_t)(base?e->tmx_gains[e->ginsu[k].layer][e->ginsu[k].track]*127.0f*source_gain:0)',
                 '(int32_t)(e->tmx_gains[e->ginsu[k].layer][e->ginsu[k].track]*base*(127.0f/32767)*source_gain)'),
                ('float gain=spatial?tmx_controller_gain(e):0;',
                 'float gain=spatial?(M32(spatial+4)&32767)*(1.0f/32767)*tmx_controller_gain(e):0;')):
            assert implementation.count(fixed) == 1
            implementation=implementation.replace(fixed,former)
    (folder/'car_audio.c').write_text(implementation)
    posaudio = (ROOT/'runtime/posaudio.c').read_text()
    wrappers = posaudio[posaudio.index('#define VOICE_HOOK'):posaudio.index('\nvoid posaudio_diag_second')]
    harness = driver.HARNESS[:driver.HARNESS.index('int main(int argc,char **argv)')] + (harness_main or (ALL_MAIN if stock else MAIN))
    harness = harness.replace('NATIVE_DECLARATIONS', declarations).replace('NATIVE_DISPATCH', dispatch)
    harness = harness.replace('NATIVE_STUBS', stubs).replace('VOICE_WRAPPERS', wrappers)
    harness = harness.replace('void diag_event(const char *fmt,...) { (void)fmt; }',
        'void diag_event(const char *fmt,...) { va_list args; va_start(args,fmt); vprintf(fmt,args); putchar(10); va_end(args); }')
    if stock:
        harness = stock_controller(harness)
    if harness_transform is not None:
        harness=harness_transform(harness)
    (folder/'harness.c').write_text(harness)
    overrides=overrides or {}
    for name,text in overrides.items():
        (folder/name).write_text(text)
    cmd = ['clang', '-std=c11', '-D_DARWIN_C_SOURCE', '-O1', '-g', '-Wall', '-Wextra', '-Werror',
           '-Wno-unused-function', '-Wno-unused-variable', '-Wno-parentheses-equality', '-Wno-deprecated-declarations',
           '-ffp-contract=off', '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
           '-I'+str(folder), '-I'+str(ROOT/'runtime'), '-I'+str(ROOT/'recomp'),
           str(folder/'harness.c'), str(folder/'native.c'), str(ROOT/'runtime/interp.c'),
           *[str(folder/f'car_audio_{n}.c' if f'car_audio_{n}.c' in overrides else ROOT/f'runtime/car_audio_{n}.c')
             for n in ('runtime','csis','engine_class','player','backend','filter','tmx')],
           *driver.xma_link(folder,real=console), '-o', str(folder/'live')]
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=90)
    assert result.returncode == 0, result.stderr[-5000:]
    stock_dir = native.parent/'SOUND/ENGINE'
    result = subprocess.run([str(folder/'live'),str(package),str(folder/'memory.bin'),
                             str(stock_dir/'GIN_Murcielago.gin'),str(stock_dir/'GIN_Murcielago_DCL.gin')],
                            capture_output=True, text=not capture_pcm, timeout=40)
    if capture_pcm:
        assert result.returncode == 0, result.stderr[-2000:]
        return result.stdout
    print(result.stdout[-10000:], end='')
    if check is not None:
        check(result)
    elif stock:
        assert result.returncode == (1 if control else 0), result.stderr[-5000:]+result.stdout[-1000:]
        expected=10 if control else 62
        assert f'{expected}/62, {expected}/62; cars=31' in result.stdout
    elif broken_rpm:
        assert result.returncode != 0 and 'e->tmx_gains[1][2]-0.638338685f' in result.stderr, result.stderr[-3000:]
        print('original attribute RPM mapping rejected: exhaust gain 0 at 1056 RPM')
    elif double_mix:
        assert result.returncode != 0 and 'played==race_level' in result.stderr, result.stderr[-3000:]
        print('second NFSMix group gain rejected (a race-level engine must not be attenuated twice)')
    elif broken_mix:
        assert result.returncode != 0 and 'Assertion failed' in result.stderr, result.stderr[-3000:]
        print('broken ProStreet mix control rejected (native voices must mute with their group)')
    elif original:
        assert result.returncode == 1 and '"layers":0' in result.stdout, result.stderr[-3000:]
        print('original ProStreet rejection: 0/2 source layers, 0/5 GINs (exit 1)')
    else:
        assert result.returncode == 0, result.stderr[-5000:]
        report = json.loads(result.stdout.splitlines()[-1])
        assert report['layers'] == 2 and report['gins'] == 5
        assert report['nonzero_idle_pcm'] and report['nonzero_ginsu_pcm']
        assert report['allocations'] == report['freed']
    return result.stdout


def gain_oracle(folder, executable, resources):
    """Compile pinned range and gain functions; supplement the translator's SSE subset.

    These scalar SSE moves/comparisons have no audio semantics. The table and
    branch decisions still come from the separately supplied source executable.
    """
    import capstone
    import recomp
    proof = module(ROOT/'runtime/car_audio_runtime_test.py', 'ps_gain_pe')
    pe = proof.SourcePE(executable)
    functions = {
        0x509680: (0xc4, '8fae6a4d1f01048d51c22531664ca42a220c86410610ceba5ab33ff2cb0a0477'),
        0x510620: (0x5d4, '718a4469bb76115b64c4c7048ed513b9cd1c668fd295ce69f087377bb866a70d'),
        0x508210: (0x2cc, 'fae13de92a8e8a9f941d86411226b24b55da1f80dcfcd42e4f303b8072295e40')}
    bounds = {a: a+n for a, (n, _) in functions.items()} | {0x507da0: 0x507da1, 0x828710: 0x828711}
    rc = recomp.Recompiler(pe, bounds); rc.calls = True
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32); md.detail = True
    bodies = []
    for address, (size, digest) in functions.items():
        raw = pe.read(address, size)
        assert hashlib.sha256(raw).hexdigest() == digest
        code, error = rc.translate(address, address+size)
        assert code and not error
        instructions = {i.address: i for i in md.disasm(raw, address)}
        def supplement(match):
            instruction = instructions[int(match[1],16)]
            def operand(op):
                if op.type == capstone.x86.X86_OP_REG:
                    name = instruction.reg_name(op.reg)
                    assert name.startswith('xmm')
                    return f'c->xmm[{int(name[3:])}][0]'
                assert op.type == capstone.x86.X86_OP_MEM
                m = op.mem; parts = [str(m.disp)]
                if m.base: parts.append('c->'+instruction.reg_name(m.base))
                if m.index: parts.append(f'c->{instruction.reg_name(m.index)}*{m.scale}')
                return 'M32((uint32_t)('+'+'.join(parts)+'))'
            ops = instruction.operands
            if instruction.mnemonic in ('movss','movaps'):
                return operand(ops[0])+'='+operand(ops[1])+';'
            if instruction.mnemonic == 'xorps':
                assert ops[0].reg == ops[1].reg
                return operand(ops[0])+'=0;'
            if instruction.mnemonic in ('comiss','ucomiss'):
                left,right=(operand(o) for o in ops)
                return ('{ float a=xmm_float('+left+'), b=xmm_float('+right+'); '
                        'pf=isnan(a)||isnan(b); zf=pf||a==b; cf=pf||a<b; of=sf=af=0; }')
            raise AssertionError('unhandled oracle instruction: '+instruction.mnemonic)
        code = re.sub(r'untranslated\(c, 0x([A-F0-9]+)u\); return; /\* [^\n]+? \*/', supplement, code)
        assert 'untranslated(' not in code
        bodies.append(code)
    header = r'''
#include "runtime.h"
#include "car_audio_tmx.h"
#include <assert.h>
#include <stdlib.h>
uint8_t *G;
static float xmm_float(uint32_t n) { float f; memcpy(&f,&n,4); return f; }
void f_00510620(Cpu *); void f_00508210(Cpu *); void f_00509680(Cpu *);
void f_00507DA0(Cpu *c) { c->esp+=8; }
void f_00828710(Cpu *c) { int64_t n=(int64_t)c->st[c->top]; x87_pop(c); c->eax=(uint32_t)n; c->edx=(uint32_t)((uint64_t)n>>32); c->esp+=4; }
void bad_jump(Cpu *c,uint32_t at) { (void)c;(void)at;abort(); }
void untranslated(Cpu *c,uint32_t at) { (void)c;(void)at;abort(); }
'''
    wrapper = r'''
static CarAudioTmx parsed;
void oracle_range(const float *bounds,float *range,const uint8_t *constants) {
    free(G); G=calloc(1,0xb00000); assert(G);
    memcpy(G+0x9fa7c0,constants,8); memcpy(G+0x9fa7e8,constants+8,8);
    M32(0x1000+0x15c)=0x4000; M32(0x1000+0x2b8)=0x4008;
    memcpy(G+0x4000,bounds,16);
    Cpu c={0}; c.esp=0x180000; c.ecx=0x1000; c.cw=0x37f;
    f_00509680(&c); assert(c.esp==0x180004);
    range[0]=MF32(0x1000+0x334); range[1]=MF32(0x1000+0x338);
}
void oracle_init(const uint8_t *data,size_t n,const uint8_t *constants) {
    free(G); G=calloc(1,0xb00000); assert(G && n<0x200000);
    memcpy(G+0x96a500,constants,16); memcpy(G+0x96dcf8,constants+16,8);
    memcpy(G+0xa4eb40,constants+24,2048);
    assert(!car_audio_tmx_parse(&parsed,data,n)); memcpy(G+0x20000,data,n);
    uint32_t d=0x20000,i=0x1000;
    M32(i+0xc)=d; M32(i+0x18)=d+M32(d+60); M32(i+0x1c)=d+M32(d+64);
    M32(i+0x24)=d+M32(d+68); M32(i+0x2c)=d+M32(d+88); M32(i+0x3c)=0x3000;
    uint32_t at=M32(i+0x18);
    for(unsigned j=0;j<4;j++) { M32(at+20)=0x2000+4*M32(at+12); at+=44; if(j&1) at+=16; }
    at=M32(i+0x1c);
    for(unsigned j=0;j<4;j++) {
        unsigned pairs=M32(at+4); M32(at+24)=0x2000+4*M32(at+16); at+=M32(at+8);
        for(unsigned k=0;k<2*pairs;k++,at+=32) M32(at+28)=0x3000+4*M32(at+4);
    }
    at=M32(i+0x2c);
    for(unsigned j=0;j<M32(d+40);j++,at+=36) M32(at+32)=0x3000+4*M32(at+4);
}
void oracle_gain(const float *input,float *original,float *adapted) {
    memcpy(G+0x2000,input,20); Cpu c={0}; c.esp=0x180000; c.ecx=0x1000; c.cw=0x37f;
    M32(c.esp)=0xfeedf00d; MF32(c.esp+4)=1.0f/60;
    f_00510620(&c); assert(c.esp==0x180008); memcpy(original,G+0x3000,24);
    assert(!car_audio_tmx_gains(&parsed,input,adapted));
}
'''
    (folder/'gain_oracle.c').write_text(header+'\n'.join(bodies)+wrapper)
    result=subprocess.run(['clang','-shared','-fPIC','-std=c11','-O1','-ffp-contract=off',
        '-Wno-parentheses-equality','-I'+str(ROOT/'recomp'),'-I'+str(ROOT/'runtime'),
        str(folder/'gain_oracle.c'),str(ROOT/'runtime/car_audio_tmx.c'),'-o',str(folder/'gain_oracle.dylib')],
        capture_output=True,text=True,timeout=60)
    assert result.returncode==0,result.stderr[-3000:]
    lib=ct.CDLL(str(folder/'gain_oracle.dylib'))
    lib.oracle_init.argtypes=[ct.c_void_p,ct.c_size_t,ct.c_void_p]
    lib.oracle_gain.argtypes=[ct.POINTER(ct.c_float)]*3
    constants=b''
    for address,size,digest in (
        (0x96a500,16,'fbeb0331fbb8b07aa8e0b39f5cb84dea76b0d6d2ddc6035c01ab8332be309d61'),
        (0x96dcf8,8,'5b82b9fbf7471f0fc00080bc7322947be992914f7df0eb48a771ce6dc9e39432'),
        (0xa4eb40,2048,'72f1e763a5500c460dd69270d645a5f86fb89962b3c22f84b210e3febadaf670')):
        raw=pe.read(address,size); assert hashlib.sha256(raw).hexdigest()==digest
        constants+=raw
    lib.car_audio_tmx_parse.argtypes=[ct.c_void_p,ct.c_void_p,ct.c_size_t]
    malformed=0
    for path,data in resources.items():
        if not path.lower().endswith('.tmx'): continue
        for at in (12,16,20,24,40,48,56,60,64,88,92):
            changed=bytearray(data);changed[at]^=0x80;changed=bytes(changed)
            with unittest.TestCase().assertRaises((ValueError,struct.error)):ps.tmx(changed)
            assert lib.car_audio_tmx_parse(ct.create_string_buffer(4096),changed,len(changed))<0,(path,at)
            malformed+=1
    print(f'TMX malformed topology refusals: {malformed} Python + native')
    # Source 00502560 binds the TMX input's bounds pointer to player+13c;
    # 00509680 intersects engine/exhaust. Serialized bounds begin at header+4c.
    bounds=[]
    for role in ('engine','exhaust'):
        data=next(data for path,data in resources.items() if path.lower().endswith('-'+role+'.tmx'))
        bounds.extend(struct.unpack_from('<2f',data,struct.unpack_from('<I',data,0x4c)[0]))
    lib.oracle_range.argtypes=[ct.POINTER(ct.c_float),ct.POINTER(ct.c_float),ct.c_void_p]
    range_constants=pe.read(0x9fa7c0,8)+pe.read(0x9fa7e8,8)
    assert range_constants==struct.pack('<2d',1,2)
    mapped=(ct.c_float*2)();lib.oracle_range((ct.c_float*4)(*bounds),mapped,range_constants)
    assert list(mapped)==[max(bounds[::2])+1, min(bounds[1::2])-max(bounds[::2])-3],list(mapped)
    # The source updater writes one mapped RPM to both TMX players.
    for address,size,digest in (
        (0x521a21,0x19,'ae8557f0e539072ded1d85528e6f5e669c6693ae0fea3ec27ac10a240319bc07'),
        (0x521b31,0xd,'8f7b435300ab99fe363842b49a77ea0631ad52b49a1a4672bad9bd6081df1c3e'),
        (0x521b8c,0xe,'1a2e868272bdc6db2afbc0e308789429fe5c37e41b3577030b810284f603452c')):
        assert hashlib.sha256(pe.read(address,size)).hexdigest()==digest
    print(f'original source RPM bounds {bounds}: idle {mapped[0]}, maximum {sum(mapped)}')
    maximum=0; comparisons=0; silent_control=0
    for path,data in resources.items():
        if not path.lower().endswith('.tmx'): continue
        lib.oracle_init(data,len(data),constants)
        track_count=len(ps.tmx(data)['tracks'])
        if path.lower().endswith('car_062-exhaust.tmx'):
            for idle in (1056,mapped[0]):
                inputs=(ct.c_float*5)(idle,1,0,0,0)
                original,adapted=(ct.c_float*6)(),(ct.c_float*6)()
                lib.oracle_gain(inputs,original,adapted)
                print(f'original exhaust at {idle} RPM: {list(original)[:track_count]}')
                assert (original[2]>0) if idle==mapped[0] else not any(original)
                difference=max(abs(a-b) for a,b in zip(original,adapted))
                maximum=max(maximum,difference); comparisons+=track_count
                silent_control+=sum(abs(value)>0.000004 for value in original)
                assert difference<0.000004
        for rpm in (886,900,1086,1100,1205,1538,1582,1740,1841,3000,3067,5000,5383,5703,6683,6761,7000,7687,8732,8840):
            for load in (0,.1,.2,.237172,.5,.90669,.936337,1):
                for throttle in (0,.2,.5,1):
                    inputs=(ct.c_float*5)(rpm,1,load,0,throttle)
                    original,adapted=(ct.c_float*6)(),(ct.c_float*6)()
                    lib.oracle_gain(inputs,original,adapted)
                    difference=max(abs(a-b) for a,b in zip(original,adapted))
                    maximum=max(maximum,difference);comparisons+=track_count
                    silent_control+=sum(abs(value)>0.000004 for value in original)
                    assert difference<0.000004,(path,rpm,load,throttle,list(original),list(adapted))
    print(f'ProStreet original TMX gain oracle: {comparisons} tracks; maximum absolute error {maximum:.9g}')
    assert silent_control>0
    print(f'zeroed source blend control: {silent_control}/{comparisons} source track values fail')


def catalog_proof(folder, source):
    """Exercise real conversion/admission with a disposable test trust root.

    Packaged pins come from the exported payload under Setup's locked interpreter, so the
    private checkout cannot match them; this proves the Python/native boundary without
    installing approvals in the checkout.
    """
    from setup_kit import car_catalog as catalog, car_import, car_selection
    before=next(r for r in car_selection.load() if r['origin']['folder']=='CIVICHB')
    mw=Path(os.environ.get('NFS_GAME',ROOT.parent/'Need For Speed Most Wanted Black Edition')).resolve()
    engine=car_import.CarImporter(folder/'catalog',folder/'work')
    plan=engine.plan(source,mw_pc=mw,cars=[car_selection.spec(before)],measure=True)
    after=plan['cars'][0]['contract']
    assert before['inputs']['source']==after['inputs']['source']
    assert before['outputs']==after['outputs']
    assert {n for n in after['inputs']['source'] if n.endswith('.TMX')}=={
        f'SOUND/ENGINE/CAR_{bank:03d}-{role}.TMX' for bank in (119,3) for role in ('ENGINE','EXHAUST')}
    rows=car_selection.load()
    rows=[after if r['slot']==before['slot'] and r['origin']==before['origin'] else r for r in rows]
    doc=json.loads(catalog.packaged_policy().data)
    variants=doc['slots'][after['slot']]['variants']
    old=catalog.contract_hash(before)
    for v in variants:
        if v['contract']==old: v['legacy']=12
    if not any(v['contract']==catalog.contract_hash(after) for v in variants):
        variants.append(dict(contract=catalog.contract_hash(after),compatibility=catalog.slot_compatibility(after)))
    doc['revision']=15
    wire=catalog.encoded(doc);policy=catalog.Policy(wire,hashlib.sha256(wire).hexdigest())
    with mock.patch.object(catalog,'packaged_policy',return_value=policy), \
         mock.patch.object(car_selection,'load',return_value=rows):
        engine.import_cars(source,mw_pc=mw,cars=[car_selection.spec(after)])
        verified=catalog.verify_current(engine.root,policy=policy)
        assert not verified.error and len(verified.selected)==1,verified.error
        assert verified.selected[0]['outputs']['AUDIO.BIN']==after['outputs']['AUDIO.BIN']
    (folder/'proof_policy.h').write_text('#define CAR_CATALOG_POLICY_JSON '+json.dumps(wire.decode())+
        '\n#define CAR_CATALOG_POLICY_SHA256 "'+policy.sha256+'"\n')
    main=folder/'catalog_main.c'
    main.write_text(r'''
#include "car_catalog.h"
#include <assert.h>
#include <string.h>
int main(int argc,char **argv) {
    assert(argc==2); int n=car_catalog_init(argv[1],1);
    if(n<0) { fprintf(stderr,"%s\n",car_catalog_error()); return 1; }
    assert(n==1 && car_catalog_count()==1);
    const CarCatalogSlot *s=car_catalog_get(0); assert(s && !strcmp(s->source_folder,"CIVICHB"));
    assert(s->outputs[CAR_CATALOG_AUDIO].present && s->outputs[CAR_CATALOG_AUDIO].version==10);
    FILE *f=car_catalog_open_sidecar(s->slot,CAR_CATALOG_AUDIO); assert(f);
    unsigned char h[8]; const unsigned char expected[]={'A','7','C','A',10,0,0,0};
    assert(fread(h,1,sizeof h,f)==sizeof h && !memcmp(h,expected,sizeof h)); fclose(f);
    puts("native Civic HB AUDIO.BIN admission 1/1, version 10"); return 0;
}
''')
    original=(ROOT/'runtime/car_catalog.c').read_text()
    guard='NEED(kind!=CAR_CATALOG_AUDIO || carbon ||\n             (pc && (equal(j,game,"prostreet") || equal(j,game,"undercover"))),'
    assert original.count(guard)==1
    for broken in (True,False):
        implementation=folder/'catalog_impl.c'
        implementation.write_text(original.replace(guard,'NEED(kind!=CAR_CATALOG_AUDIO || carbon,') if broken else original)
        command=['clang','-std=c11','-Werror','-Wno-deprecated-declarations','-DNFS_PUBLIC=1',
                 '-DCAR_CATALOG_APPROVAL_HEADER="proof_policy.h"','-I'+str(folder),'-I'+str(ROOT/'runtime'),
                 str(main),str(implementation),str(ROOT/'runtime/car_grip.c'),str(ROOT/'runtime/car_performance.c'),
                 '-o',str(folder/'catalog_reader')]
        built=subprocess.run(command,capture_output=True,text=True,timeout=60)
        assert built.returncode==0,built.stderr[-3000:]
        result=subprocess.run([str(folder/'catalog_reader'),str(engine.root)],capture_output=True,text=True,timeout=15)
        assert result.returncode==(1 if broken else 0),result.stderr[-3000:]
        print('original Carbon-only catalog admission 0/1 (exit 1)' if broken else result.stdout.strip())
    print('Civic HB converter: both engine/exhaust pairs admitted under a disposable trust root')


def player_expectations(attributes, source):
    """Independent roster, typed NG refs and shift bank field."""
    from setup_kit.car_convert import hash32
    from setup_kit.ps_attrib import pvehicle_key
    rows=json.loads((ROOT/'tools/setup_kit/car_selections.json').read_text())
    cars=sorted(r['origin']['folder'] for r in rows if r['origin']['game']=='prostreet')
    assert len(cars)==31 and len(set(cars))==31
    attrib=car_audio.AudioAttributes(attributes)
    files={p.name.casefold():p for p in (source/'SOUND/ENGINE').iterdir() if p.is_file()}
    shift_files={p.name.casefold():p for p in (source/'SOUND/SHIFTING').iterdir() if p.is_file()}
    expected,sweeteners,shifts={},{},{}
    for car in cars:
        vehicle=attrib.field(hash32('pvehicle'),pvehicle_key(attrib,car),hash32('vehicle'))['values'][0]
        audio=attrib.field(int(vehicle['class'],16),int(vehicle['key'],16),hash32('CARAUDIO'))['values'][0]
        layers=[]
        for field in (0x9aed4ffe,0xb3186761):
            ref=attrib.field(int(audio['class'],16),int(audio['key'],16),field)['values'][0]
            assert ref['class']=='6d483f8f'
            if car=='MCLARENF1':  # the retail file's own values
                ref=dict(ref,key={0x9aed4ffe:'edc60124',0xb3186761:'018a6658'}[field])
            name=attrib.field(0x6d483f8f,int(ref['key'],16),0x0eb1c9d2)['values'][0]['text']
            layers.append(files[name.casefold()])
        expected[car]=layers
        bank=attrib.field(0x6d483f8f,int(ref['key'],16),0xa7468316)['values'][0]['text']
        sweeteners[car]=files[bank.casefold()]
        field=attrib.field(int(audio['class'],16),int(audio['key'],16),0x364efa6a)
        name=field['values'][0]['text'] if field and field['values'] else None
        if name:
            shifts[car]=shift_files[name.casefold()]
    assert [p.name.lower() for p in expected['MCLARENF1']]==['car_114-engine.tmx','car_127-exhaust.tmx']
    assert len(sweeteners)==31 and len(set(sweeteners.values()))==20
    assert set(cars)-shifts.keys()=={'GTO65','MUSTANG03'} and len(set(shifts.values()))==3
    assert shifts['VEYRON'].name.casefold()=='gear_med_base.abk'
    return attrib,files,expected,sweeteners,shifts


def legacy_description(attrib, car):
    """Deliberately broken CarID selector, preserving its original field offsets."""
    from setup_kit.car_convert import hash32
    from setup_kit.ps_attrib import pvehicle_key
    value=lambda cls,key,field:attrib.field(cls,key,field)['values'][0]
    v=value(hash32('pvehicle'),pvehicle_key(attrib,car),hash32('vehicle'))
    audio=value(int(v['class'],16),int(v['key'],16),hash32('CARAUDIO'))
    layers=[]
    for field,role in ((car_audio.ENGINE,'engine'),(hash32('exhaustaudio'),'exhaust')):
        ref=value(car_audio.CAR,int(audio['key'],16),field)
        key=int(ref['key'],16);bank=value(car_audio.ENGINE,key,0x0c35b607)
        layers.append(dict(role=role,paths=[f'SOUND/ENGINE/CAR_{bank:03d}-{role.upper()}.TMX']))
    return dict(layers=layers)


UPGRADE_MAIN = r'''
int main(int argc,char **argv) {
    assert(argc==5); G=calloc(1,0x2000000); assert(G);
    M32(0x9c21f4)=0x80000; M16(0x9c218c)=128; M8(0x9c204a)=128;
    FILE *mem=fopen(argv[2],"rb"); assert(mem); uint32_t spans; assert(fread(&spans,4,1,mem)==1);
    while(spans--) { uint32_t at,n; assert(fread(&at,4,1,mem)==1 && fread(&n,4,1,mem)==1);
        assert(at+n<0x1000000 && fread(G+at,1,n,mem)==n); }
    fclose(mem);
    MF32(0x9c1b54)=10; M32(0x9c2528)=0x825310;
    unsetenv("NFS_ADDCAR_AUDIO"); unsetenv("NFS_TEST_UPGRADE_INTERVAL");
    FILE *rows=fopen(argv[1],"r"); assert(rows);
    char car[16],path[1024],expected[2][65];
    unsigned enabled,engine_level,turbo_level,checked[2]={0},matched[2]={0};
    while(fscanf(rows,"%15s %1023s %u %u %u %64s %64s",car,path,&enabled,&engine_level,&turbo_level,
                 expected[0],expected[1])==7) {
        assert(enabled<2 && engine_level<=4);
        if(enabled) unsetenv("NFS_A10_UPGRADE_AUDIO");
        else setenv("NFS_A10_UPGRADE_AUDIO","0",1);
        assert(allocated==freed && packets_created==packets_destroyed);
        allocated=freed=0; heap=0x1000000;
        assert(car_audio_load(77,1,car,path)==1);
        setup(77);
        if(engine_level || turbo_level) {
            M32(0x22000+0x204)=0x23100;
            M32(0x23100+0x10)=0x23000; M32(0x23100+0x20)=99;
        }
        M32(0x23000+0x24)=1; M32(0x22000+0x234)=77;
        M32(0x2a000)=0x2a100; M32(0x2a100+0x44)=0x00686a40;
        installed_engine=engine_level;
        Cpu c={0}; c.esp=0x1f00000; c.cw=0x37f; c.ecx=0x20000;
        f_004EE3E0_orig(&c); c.esp=0x1f00000;
        f_004DC360(&c);
        Engine *e=engine(0x20000);
        if(!e || !e->replaced) {
            fprintf(stderr,"attach failed: %s switch %u level %u turbo %u\n",car,enabled,engine_level,turbo_level);
            return 1;
        }
        int same=1;
        for(unsigned k=0;k<2;k++) {
            Resource *r=e->package->resource+e->tier->layer[k][0]; char id[65];
            hex(r->digest,id); same &= !strcmp(id,expected[k]);
        }
        matched[enabled]+=same; ++checked[enabled];
        if(!same && ((!strcmp(car,"civichb") && engine_level==2) ||
                     (!strcmp(car,"997gt2") && engine_level==2) ||
                     (!strcmp(car,"silvia") && engine_level==1)))
            printf("unexpected pair: %s level %u\n",car,engine_level);
        c.ecx=0x20000;
        f_004F5CD0(&c);
        car_audio_unload(1);
        assert(!engine(0x20000) && !bridge.live && allocated==freed && packets_created==packets_destroyed);
    }
    fclose(rows); free(G);
    printf("upgrade engine pairs: =0 %u/%u; unset %u/%u\n",matched[0],checked[0],matched[1],checked[1]);
    return matched[0]==checked[0] && matched[1]==checked[1]?0:1;
}
'''


def upgrade_fixture(harness):
    original = 'assert(arg(c,0)==0x2a038 && arg(c,1)==4); c->eax=2;'
    assert harness.count(original) == 1
    return 'static unsigned installed_engine;\n' + harness.replace(
        original, 'assert(arg(c,0)==0x2a038 && arg(c,1)==4); c->eax=installed_engine;')


def upgrade_pairs(folder, attributes, source, expected):
    # MW cap, first and last MW level using the ProStreet variant, engine, exhaust.
    # The stock resource identities come from independently decoded typed NG fields.
    oracle = '''
997GT2 3 2 3 041 041
997GT3 3 2 3 041 041
BMWM3E92 3 2 3 107 107
BMWMZ4 4 3 4 051 051
CIVICHB 4 2 4 003 003
CIVICSI 4 2 4 003 003
CORVETTE67 2 1 2 012 012
COSWORTH 3 1 3 081 081
CTSV 4 3 4 082 073
DBR9 3 0 0 130 130
FOCUSST 4 1 1 116 032
GTO65 0 0 0 121 121
GTRPROTO 3 2 3 104 009
INTEGRALS 4 2 4 033 033
INTEGRATYPER 4 2 4 008 033
IS350 4 2 4 025 025
LANCEREVOX 3 1 3 116 116
LEONCUPRA 4 2 4 019 125
MCLARENF1 1 0 0 114 127
MUSTANG03 3 1 3 012 035
NSX 3 2 3 112 112
RS4 4 3 4 107 107
RSX 4 2 4 033 033
S2000 4 2 4 116 003
S3 4 3 4 116 116
S4 4 3 4 107 107
SILVIA 3 1 3 019 125
SKYLINER35 3 2 3 104 009
SOLSTICEGXP 4 2 4 116 006
TTN 4 3 4 116 116
VEYRON 1 0 0 106 126
'''
    candidates = {p.relative_to(source).as_posix():p for sub in ('ENGINE', 'SHIFTING')
                  for p in (source/'SOUND'/sub).iterdir() if p.is_file()}
    by_name = {name.upper():path for name,path in candidates.items()}
    manifest = []
    for car, cap, first, last, eng, exhaust in (row.split() for row in oracle.strip().splitlines()):
        path = folder/f'{car}-current.bin'
        selected = ps.resource_paths(attributes, car, candidates)
        path.write_bytes(ps.build(attributes, car, {p:candidates[p].read_bytes() for p in selected}))
        stock = [hashlib.sha256(p.read_bytes()).hexdigest() for p in expected[car]]
        alternate = [hashlib.sha256(by_name[f'SOUND/ENGINE/CAR_{bank}-{role}.TMX'].read_bytes()).hexdigest()
                     for bank,role in ((eng,'ENGINE'),(exhaust,'EXHAUST'))]
        for enabled in (0,1):
            for level,turbo in [*((n,0) for n in range(int(cap)+1)),(0,1)]:
                use_alternate = enabled and int(first) <= level <= int(last)
                identities = ' '.join(alternate if use_alternate else stock)
                manifest.append(f'{car.lower()} {path} {enabled} {level} {turbo} {identities}\n')
    assert len(manifest) == 2*(132+31)
    rows = folder/'upgrade-pairs.txt'; rows.write_text(''.join(manifest))

    def check(result):
        assert result.returncode == 0, result.stdout[-3000:] + result.stderr[-3000:]
        assert ' =0 163/163; unset 163/163' in result.stdout

    live(folder, rows, harness_main=UPGRADE_MAIN, harness_transform=upgrade_fixture, check=check)


def primary_package(car, resources, paths, *, version=5):
    """Rebuild primary-only v5 and the released Veyron v4 wire fixtures."""
    from setup_kit import car_audio_codec as codec
    rows=[]
    for path,data in sorted(resources.items()):
        sounds=[t['sound'] for t in ps.tmx(data)['tracks'] if t['sound']] if path.endswith('.TMX') else []
        rows.append((path,data,sounds))
    indices={p:i for i,(p,_,_) in enumerate(rows)}
    bounds=(900,6683,1056,8732) if version==4 else [v for p in paths for v in ps.tmx(resources[p])['rpm']]
    payload=bytearray(struct.pack('<2I4f',*(indices[p] for p in paths),*bounds))+bytes.fromhex(ps.ATTRIBUTES[0])
    for path,data,sounds in rows:
        payload+=struct.pack('<4I',3 if path.endswith('.TMX') else 2,len(data),0,len(sounds))
        payload+=hashlib.sha256(data).digest()+data
        for sound in sounds:
            pcm=codec.decode_sound(sound).pcm
            payload+=struct.pack('<4I',sound.frames,sound.rate,
                                 0 if sound.loop_start is None else sound.loop_start+1,len(pcm))+pcm
    return car_audio_pack.HEADER.pack(b'A7CA',version,68+len(payload),len(rows),1,
        car.lower().encode().ljust(16,b'\0'),hashlib.sha256(payload).digest())+payload


def without_shift(package, *, version):
    """Project v9 to the v8 wire or emulate an absent bank on the v9 wire."""
    header=car_audio_pack.HEADER
    magic,original,_,count,layout,name,_=header.unpack_from(package)
    assert original==9 and count in (3,4)
    gear_at=header.size+60
    gear,=struct.unpack_from('<I',package,gear_at)
    assert gear==(3 if count==4 else 0xffffffff)
    start=end=gear_at+4
    # Sorted SOUND/ENGINE resources precede the optional SOUND/SHIFTING bank.
    for _ in range(3):
        _,size,plan,samples=struct.unpack_from('<4I',package,end)
        end+=48+size+plan
        for _ in range(samples):
            end+=16+struct.unpack_from('<I',package,end+12)[0]
    payload=package[header.size:gear_at]+(b'\xff'*4 if version==9 else b'')+package[start:end]
    return header.pack(magic,version,header.size+len(payload),3,layout,name,hashlib.sha256(payload).digest())+payload


def f1_comparison(destination):
    """Offline mono player mix. Pass None to measure without writing WAVs."""
    import numpy as np
    import wave
    root = input_path('Need for Speed ProStreet')
    attributes = (root/'GLOBAL/attributes.bak').read_bytes()
    candidates = [str(p.relative_to(root)) for p in (root/'SOUND').rglob('*')]
    names = ['047-063', '114-127', '106-106']
    # Reuse the stock fixture's guest memory, package loader and second constructor.
    main = ALL_MAIN.split('            Package *p=e->package;')[0].replace(
        'cycle=0;cycle<2', 'cycle=1;cycle<2') + r'''
            if(cars==1) assert(e->tier->tmx_minimum_rpm==1842 && e->tier->tmx_rpm_span==6417);
            for(int tick=0;tick<1200;tick++) {
                double rpm=tick<200?800:tick<900?1000+6500*(tick-200)/700.:7500-6700*(tick-900)/300.;
                raw_rpm=1000+9000*(rpm-800)/7000;
                M32(0x28000+0xb8)=float_word((float)rpm);
                c.ecx=0x20000; f_004EE3E0_orig(&c); c.esp=0x1f00000;
                M32(0x24000+0x10)=tick>=200 && tick<900?1024:0;
                car_audio_tick(&c,0x20000);
                float mix[441]={0};
                for(unsigned p=0;p<128;p++) if(transport[p].live && transport[p].playing) {
                    unsigned frames=441;
                    for(unsigned k=0;k<ginsu_count(e);k++) if(e->ginsu[k].voice==(int)p+1000)
                        frames=e->tier->tmx[e->ginsu[k].layer].tracks[e->ginsu[k].track].rate/100;
                    float samples[641]; assert(frames && frames<=640);
                    for(unsigned at=0;at<frames;) {
                        uint32_t r=transport[p].reader,n=frames-at,available=M32(r+0x20)-M32(r+0x24);
                        if(n>128) n=128;
                        if(available && n>available) n=available;
                        uint32_t args[]={r,n,0,0x50000};
                        assert(native_call(&c,0x827182,0,4,args)==n);
                        for(unsigned j=0;j<n;j++) samples[at++]=MF32(0x50000+4*j);
                    }
                    samples[frames]=samples[frames-1];
                    float gain=transport[p].gain*(transport[p].dry+transport[p].wet);
                    for(unsigned j=0;j<441;j++) {
                        double x=j*frames/441.; unsigned i=(unsigned)x;
                        mix[j]+=gain*(samples[i]+(x-i)*(samples[i+1]-samples[i]));
                    }
                }
                assert(fwrite(mix,sizeof mix,1,stdout)==1);
            }
            car_audio_unload(1); c.ecx=0x20000; f_004F5CD0(&c);
        }
        ++cars;
    }
    fclose(manifest); free(stock_source[0]); free(stock_source[1]); free(G);
    return cars!=3 || authored!=0;
}
'''
    with tempfile.TemporaryDirectory() as work:
        folder = Path(work)
        manifest = folder/'pairs'
        references = {'047-063': FORMER_MCLARENF1_NG, '114-127': {},
                  '106-106': {0x9aed4ffe: 0x9143da10, 0xb3186761: 0x48f57761}}
        with manifest.open('w') as rows:
            for name in names:
                with mock.patch.dict(ps.MCLARENF1_NG, references[name]):
                    paths = ps.resource_paths(attributes, 'MCLARENF1', candidates)
                    data = ps.build(attributes, 'MCLARENF1', {p:(root/p).read_bytes() for p in paths})
                path = folder/name
                path.write_bytes(data)
                print('mclarenf1', path, '9 - - - -', file=rows)
        # Only the temporary test binary admits the last package (106/106).
        implementation = (ROOT/'runtime/car_audio.c').read_text().replace(
            'if(!admitted) goto fail;', 'if(!admitted && strcmp(package_id,"'+hashlib.sha256(data).hexdigest()+'")) goto fail;')
        raw = live(folder, manifest, stock=True, harness_main=main, implementation=implementation, capture_pcm=True)
    clips = np.frombuffer(raw, '<f4').reshape(3, 12*44100).astype(float)
    fade = np.linspace(0, 1, 441)
    clips[:, :441] *= fade
    clips[:, -441:] *= fade[::-1]
    rms = np.sqrt(np.mean(clips**2, axis=1))
    assert np.all(np.isfinite(rms)) and np.all(rms>0)
    clips /= rms[:, None]
    clips = np.rint(clips * (30000/np.max(np.abs(clips)))).astype('<i2')
    joined = np.concatenate([clips[0], np.zeros(44100,'<i2'), clips[1], np.zeros(44100,'<i2'), clips[2]])
    for name, pcm in zip(names+['joined'], [*clips, joined]):
        print(name, len(pcm)/44100, 's, RMS', round(np.mean(pcm.astype(float)**2)**.5, 2),
              'idle peak', np.max(np.abs(pcm[44100:88200])))
        if destination:
            destination.mkdir(parents=True, exist_ok=True)
            with wave.open(str(destination/(name+'.wav')), 'wb') as out:
                out.setparams((1, 2, 44100, 0, 'NONE', ''))
                out.writeframes(pcm.tobytes())


def private(*, upgrade_only=False):
    source = input_path('Need for Speed ProStreet')
    native = Path(os.environ.get('NFS_SPEED_EXE', ROOT.parent/'Need For Speed Most Wanted Black Edition/speed.exe'))
    required = (source/'GLOBAL/ATTRIBUTES.BIN', source/'nfs.exe', input_path('NFSC/NFSC.exe'), native,
                *(ROOT/f'recomp/out/speed_{n}.c' for n in (13,14,55)))
    if not all(p.is_file() for p in required):
        print('SKIP private ProStreet/native synthesis inputs absent'); return False
    attributes=(source/'GLOBAL/ATTRIBUTES.BIN').read_bytes()
    attrib,files,expected,sweeteners,shifts=player_expectations(attributes,source)
    with tempfile.TemporaryDirectory(prefix='prostreet-upgrade-') as work:
        upgrade_pairs(Path(work).resolve(), attributes, source, expected)
    if upgrade_only:
        return True
    primary={f'SOUND/ENGINE/{p.name.upper()}':p.read_bytes() for paths in expected.values() for p in paths}
    secondary={f'SOUND/ENGINE/{p.name.upper()}':p.read_bytes() for p in set(sweeteners.values())}
    assert len(primary)==42
    # The former F1 pair stays playable in earlier imports; 063 alone has three tracks, curve 4 and an empty bin.
    primary.update((f'SOUND/ENGINE/{n}',files[n.casefold()].read_bytes()) for n in ('CAR_047-ENGINE.TMX','CAR_063-EXHAUST.TMX'))
    shift_resources={f'SOUND/SHIFTING/{p.name.upper()}':p.read_bytes() for p in set(shifts.values())}
    resources=primary|secondary|shift_resources
    counts=set();gin_rates=set();snr_rates=set();curves=set();empty=False
    for data in primary.values():
        plan=ps.tmx(data);counts.add(len(plan['tracks']))
        curves.update(c['curve'] for c in plan['controls'])
        for b in plan['bins']:
            empty |= not b['ends']
            curves.update(e['curve'] for e in b['ends'])
        for t in plan['tracks']:
            if t['kind']=='gin':gin_rates.add(struct.unpack_from('<I',data,t['offset']+28)[0])
            else:snr_rates.add(t['sound'].rate)
    assert counts=={3,4,5,6} and curves=={0,1,4,8,9} and empty
    assert gin_rates=={24000,32000,36000,44100,48000} and snr_rates=={32000,44000,48000}
    print('stock TMX coverage: tracks',sorted(counts),'curves',sorted(curves),
          'GIN rates',sorted(gin_rates),'SNR rates',sorted(snr_rates),'empty bins',empty)
    with tempfile.TemporaryDirectory(prefix='prostreet-audio-') as work:
        folder=Path(work).resolve()
        gain_oracle(folder,(source/'nfs.exe').read_bytes(),primary)
        pins={};manifest=[];v8=[];legacy=[];control=[]
        with mock.patch.dict(ps.MCLARENF1_NG,FORMER_MCLARENF1_NG):
            selected=ps.resource_paths(attributes,'MCLARENF1',(p.relative_to(source).as_posix() for p in (source/'SOUND').rglob('*')))
            former=ps.build(attributes,'MCLARENF1',{p:(source/p).read_bytes() for p in selected})
        former_paths=[files['car_047-engine.tmx'],files['car_063-exhaust.tmx']]
        for car,paths in expected.items():
            layer_paths=[f'SOUND/ENGINE/{p.name.upper()}' for p in paths]
            bank=f'SOUND/ENGINE/{sweeteners[car].name.upper()}'
            gear=f'SOUND/SHIFTING/{shifts[car].name.upper()}' if car in shifts else None
            selected=ps.resource_paths(attributes,car,resources,upgrades=False)
            actual={p:resources[p] for p in selected}
            assert set(selected)=={*layer_paths,bank}|({gear} if gear else set())
            for missing in selected:
                with unittest.TestCase().assertRaises(ValueError):
                    ps.build(attributes,car,{p:b for p,b in actual.items() if p!=missing},upgrades=False)
            if car=='VEYRON':
                data=actual[bank]
                assert hashlib.sha256(data).hexdigest()=='8e70a0d06361512dd3db2fa0e9e6fae0a205e00b995e0401071a562cc26adb04'
                assert data[0x18cc:0x18d8].hex()=='00003c0001000000ffffffff'
                assert data[0x18e4:0x18f0].hex()=='ffff00000000000000000000'
                assert data[0x1b8c:0x1b94].hex()=='0400ac440000142f'
                changed=bytearray(data); changed[0x18d0]=0
                with unittest.TestCase().assertRaisesRegex(ValueError,'source selector sample identity'):
                    ps.build(attributes,car,dict(actual)|{bank:bytes(changed)})
                print('rejected Veyron selector control at 0x18d0: 01 -> 00')
            package=ps.build(attributes,car,actual,upgrades=False)
            if car=='VEYRON':
                directory_package=car_audio_pack.from_directory(attributes,car,source,Path.read_bytes,game='prostreet')
                assert directory_package==package
            path=folder/(car+'.bin');path.write_bytes(package)
            identities=' '.join(hashlib.sha256(p.read_bytes()).hexdigest() for p in paths)
            swtn=hashlib.sha256(actual[bank]).hexdigest()
            shift=hashlib.sha256(actual[gear]).hexdigest() if gear else '-'
            manifest.append(f'{car.lower()} {path} 9 {identities} {swtn} {shift}\n')
            if car=='VEYRON':
                stripped=without_shift(package,version=9)
                stripped_path=folder/'veyron-no-shift.bin';stripped_path.write_bytes(stripped)
                stripped_row=manifest[-1].replace(str(path),str(stripped_path))
                veyron_pin=hashlib.sha256(package).hexdigest()
            if car=='MCLARENF1':  # every F1 package released so far holds the former pair
                paths,package=former_paths,former
                layer_paths=[f'SOUND/ENGINE/{p.name.upper()}' for p in paths]
                identities=' '.join(hashlib.sha256(p.read_bytes()).hexdigest() for p in paths)
                swtn=hashlib.sha256(files['swtn_car_032.abk'].read_bytes()).hexdigest()
                path=folder/'former.bin';path.write_bytes(former)
                former_row=f'{car.lower()} {path} 9 {identities} {swtn} {shift}\n'
            path=folder/(car+'-v8.bin')
            path.write_bytes(without_shift(package,version=8))
            v8.append(f'{car.lower()} {path} 8 {identities} {swtn} -\n')
            path=folder/(car+'-v5.bin')
            path.write_bytes(primary_package(car,{p:primary[p] for p in layer_paths},layer_paths))
            legacy.append(f'{car.lower()} {path} 5 {identities} - -\n')
            broken=legacy_description(attrib,car)
            legacy_paths=[e['paths'][0] for e in broken['layers']]
            old={p:files[p.split('/')[-1].casefold()].read_bytes() for p in legacy_paths}
            package=primary_package(car,old,legacy_paths)
            path=folder/(car+'-legacy.bin');path.write_bytes(package)
            pins[car.lower()]=hashlib.sha256(package).hexdigest()
            control.append(f'{car.lower()} {path} 5 {identities} - -\n')
        (folder/'stock.txt').write_text(''.join(manifest));(folder/'control.txt').write_text(''.join(control))
        (folder/'former.txt').write_text(''.join(former_row if row.startswith('mclarenf1 ') else row for row in manifest))
        (folder/'v5.txt').write_text(''.join(legacy))
        (folder/'v8.txt').write_text(''.join(v8))
        (folder/'control_pins.json').write_text(json.dumps(pins))
        for name,count in (('stock.txt',31),('former.txt',31),('v8.txt',31),('v5.txt',0)):
            output=live(folder,folder/name,stock=True)
            assert f'stock SWTN selections: {count}/31' in output
            if name in ('stock.txt','former.txt'):
                assert 'stock shift selections: 29/29; donor fallbacks: 2/2' in output
                assert 'Veyron stock upshift: slot 2, 32000 Hz' in output
            else:
                assert 'stock shift selections: 0/0; donor fallbacks: 31/31' in output
        stripped_manifest=folder/'stripped.txt'
        stripped_manifest.write_text(''.join(stripped_row if row.startswith('veyron ') else row for row in manifest))
        implementation=(ROOT/'runtime/car_audio.c').read_text()
        assert implementation.count(veyron_pin)==1
        implementation=implementation.replace(veyron_pin,hashlib.sha256(stripped).hexdigest())

        def rejected(result):
            assert result.returncode==1, result.stderr[-3000:]
            assert 'stock shift selections: 28/29; donor fallbacks: 2/2' in result.stdout
            assert 'Veyron stock upshift:' not in result.stdout
            print('stripped Veyron shift resource: 28/29 selections (exit 1)')

        live(folder,stripped_manifest,stock=True,implementation=implementation,check=rejected)
        print('Veyron SWTN release: slot 0 at 44100 Hz; engage: slot 1; null row: 0 voices')
        live(folder,folder/'control.txt',stock=True,control=True)
        # Every released v4 byte and its original lifecycle/mix regressions stay checked.
        old={f'SOUND/ENGINE/{n}':files[n.lower()].read_bytes() for n in
             ('CAR_068-ENGINE.TMX','CAR_062-EXHAUST.TMX','SWTN_CAR_068.ABK','SWTN_CAR_062.ABK')}
        path=folder/'v4.bin'
        data=primary_package('veyron',old,['SOUND/ENGINE/CAR_068-ENGINE.TMX','SOUND/ENGINE/CAR_062-EXHAUST.TMX'],version=4)
        assert hashlib.sha256(data).hexdigest()=='471356c3aa5a0ba5c561c887ed61db3ca031388d22ff86d51faf6bd98c1925a7'
        path.write_bytes(data)
        gain_oracle(folder,(source/'nfs.exe').read_bytes(),old)
        for options in (dict(original=True),dict(broken_mix=True),dict(double_mix=True),dict(broken_rpm=True),{}):
            live(folder,path,**options)
        catalog_proof(folder,source.resolve())
    return True


if __name__ == '__main__':
    if sys.argv[1:] == ['--f1-comparison']:
        f1_comparison(ROOT.parent/'.runs/mw_audit/final/morning/f1_sound')
        sys.exit(0)
    result=unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(Boundaries))
    if not result.wasSuccessful(): sys.exit(1)
    sys.exit(0 if private(upgrade_only=sys.argv[1:] == ['--upgrade-only']) else 3)
