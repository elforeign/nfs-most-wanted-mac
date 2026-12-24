"""Run MW lamp and spoiler helpers on synthetic guest data.
Old switches: 0 rear flares, stock panel offset 185 cm. Fixed: 2, 0 cm.
Headlight fallback disabled: 0 of 2 cover lamps. Enabled: 2 of 2.
GT3 left setback in mm, old 70, corrected 0, disabled 70.
A mounted wing keeps its 185 cm offset in both runs.
"""
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def function(file, signature):
    text = (HERE / file).read_text()
    start = text.index(signature + ' {')
    return text[start:text.index('\n}', start) + 2]


fixture = r'''
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <strings.h>
typedef struct { uint32_t ecx, esp; } Cpu;
typedef struct { const char *name; } Addition;
static Addition traffic_addition, test_car={"TEST"}, *model_namespace;
static Addition *solid_context(uint32_t id) { return id ? &test_car : NULL; }
static void f_0075F5D0_orig(Cpu *c) { (void)c; }
static unsigned char G[0x20000];
#define M8(a) G[a]
#define M32(a) (*(uint32_t*)(G+(a)))
#define MF32(a) (*(float*)(G+(a)))
#define diag_event(...) ((void)0)
static int diag_on;
static int guest_range(uint32_t p, unsigned n) { return p>=65536 && p+n<=sizeof G; }
int postfx_look_variant(const char *s) { return 0; }
static unsigned count;
static uint32_t call_guest(Cpu *c,uint32_t fn,int n,const uint32_t *args) {
    if(c->ecx!=0x925b30 || fn!=0x5d29d0 || n!=2 || args[0]!=48 || args[1]) abort();
    return 0x18000+48*count++;
}
'''
main = r'''
int main(int argc, char **argv) {
    Cpu c = {0};
    uint32_t info=0x10000, list=info+0x104, ride=0x13000, mount=0x15000;
    M32(info+0x88)=1;
    M32(list)=M32(list+4)=list;
    for (unsigned i=0;i<2;i++) {
        uint32_t model=0x16000+i*256, solid=model+32;
        M32(info+0xb84+20*i)=model;
        M32(model+12)=solid;
        M32(solid+16)=parts_hash(i?"NFSAD_TEST_KIT00_RIGHT_BRAKELIGHT_A":"NFSAD_TEST_KIT00_LEFT_BRAKELIGHT_A");
        MF32(solid+32)=-2.05f;
        MF32(solid+36)=i?-.76f:.4f;
        MF32(solid+52)=i?-.4f:.76f;
        MF32(solid+40)=.59f; MF32(solid+56)=.71f;
    }
    // Loaded GT3 left position. Give the other side a good 2 cm setback and
    // the same hash to exercise physical side selection on the Eclipse.
    uint32_t a=0x17000, b=a+48;
    M32(list)=a; M32(list+4)=b;
    M32(a+4)=list; M32(a)=b; M32(b+4)=a; M32(b)=list;
    M32(a+8)=M32(b+8)=0x31a66786;
    MF32(a+16)=-2.05464f; MF32(b+16)=-2.105f;
    MF32(a+20)=.588f; MF32(b+20)=-.588f;
    MF32(a+24)=.48637f; MF32(b+24)=.48413f;
    MF32(a+32)=MF32(b+32)=-1;
    MF32(0x16020+32)=MF32(0x16120+32)=-2.125f;
    MF32(0x16020+40)=.45048f; MF32(0x16020+56)=.59630f;
    unsigned char nodes[96];
    memcpy(nodes,G+a,sizeof nodes);
    int enabled=strcmp(getenv("NFS_ADDED_TAIL_FLARES"),"off")!=0;
    added_lamp_flares(&c,info,"TEST",0);
    printf("authored setback %.0f mm\n",1000*(MF32(a+16)+2.125f));
    fflush(stdout);
    if (count || memcmp(nodes+48,G+b,48) ||
        (enabled ? MF32(a+16)!=-2.125f : memcmp(nodes,G+a,sizeof nodes))) abort();
    if (enabled && (MF32(a+20)!=.588f || fabsf(MF32(a+24)-.52339f)>.00001f)) abort();
    MF32(b+32)=0; MF32(b+40)=1;
    added_lamp_flares(&c,info,"TEST",0);
    if (enabled && (MF32(b+32)!=-1 || MF32(b+40)!=0 || MF32(b+16)!=-2.125f)) abort();
    M32(list)=M32(list+4)=list;
    MF32(0x16020+40)=.59f; MF32(0x16020+56)=.71f;
    MF32(0x16020+32)=MF32(0x16120+32)=-2.05f;
    added_lamp_flares(&c,info,"TEST",0);
    added_lamp_flares(&c,info,"TEST",0); // authored pair already present
    M32(ride+0xf8)=0x14000;
    MF32(mount+0x40)=-1.85f;
    uint32_t stock=spoiler_mount(ride,mount);
    M8(0x14005)=32;
    if (spoiler_mount(ride,mount)!=mount) abort();
    printf("flares=%u stock=%.0f cm\n",count,stock?-100*MF32(stock+0x40):0);
    if (count!=2 || stock) return 1;
    uint32_t left=M32(list), right=M32(left);
    if (M32(right)!=list || M32(list+4)!=right || M32(left+8)!=0x31a66786 ||
        M32(right+8)!=0xbf700a79 || MF32(left+20)<.57f || MF32(right+20)>-.57f ||
        MF32(left+16)!=-2.05f || MF32(right+32)!=-1 || M8(left+44)!=1 || M8(right+45)!=4) abort();
    // A retractable pair shares one loaded body solid.
    M32(0x16020+16)=parts_hash("NFSAD_CORVETTE67_KIT00_BODY_A");
    added_lamp_flares(&c,info,"CORVETTE67",1);
    printf("cover lamps=%u\n",count-2);
    if (count!=4) return 1;
    left=M32(right); right=M32(left);
    if (M32(left+8)!=0x9db90133 || M32(right+8)!=0xd09091c6 ||
        MF32(left+20)!=.470f || MF32(right+20)!=-.470f || MF32(left+16)!=2.174f ||
        MF32(left+24)!=.410f || M32(right)!=list || M32(list+4)!=right) abort();
    for (unsigned i=0;i<2;i++) {
        uint32_t solid=0x16020+256*i;
        M32(solid+16)=parts_hash(i?"NFSAD_TEST_KIT00_RIGHT_HEADLIGHT_A":"NFSAD_TEST_KIT00_LEFT_HEADLIGHT_A");
        MF32(solid+48)=2.12f;
    }
    // Stock context must never receive a fallback, even with matching lens keys.
    unsigned char before[sizeof G];
    c.ecx=info;
    M32(list)=M32(list+4)=list;
    memcpy(before,G,sizeof G);
    model_0075F5D0(&c);
    if (memcmp(before,G,sizeof G) || count!=4) abort();
    M32(c.esp+4)=1;
    // Preserve either authored side, including its different position.
    for (unsigned i=0;i<2;i++) {
        uint32_t keep=i?left:right;
        M32(list)=M32(list+4)=keep;
        M32(keep)=M32(keep+4)=list;
        model_0075F5D0(&c);
        uint32_t p=M32(keep);
        if (count!=5+i || M32(list)!=keep || MF32(keep+16)!=2.174f ||
            M32(p+8)!=(i?0xd09091c6:0x9db90133) || M32(p)!=list || M32(p+4)!=keep ||
            MF32(p+16)!=2.12f || fabsf(MF32(p+20)-(i?-.58f:.58f))>.001f ||
            MF32(p+32)!=1 || M8(p+44)!=0 || M8(p+45)!=4) abort();
        memcpy(before,G,sizeof G);
        model_0075F5D0(&c);
        if (memcmp(before,G,sizeof G) || count!=5+i) abort();
    }
}
'''

with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / 'lights'
    source = fixture + function('car85.c', 'static uint32_t parts_hash(const char *s)') + '\n' + function(
        'car85.c', 'static void added_lamp_flares(Cpu *c, uint32_t info, const char *name, int head)') + '\n' + function(
        'car85.c', 'static __attribute__((noinline)) void model_0075F5D0(Cpu *c)') + '\n' + function(
        'rt_vehicles.m', 'static uint32_t spoiler_mount(uint32_t ride, uint32_t mount)') + main
    subprocess.run(['clang', '-x', 'c', '-', '-o', binary], input=source, text=True, check=True)
    for lamps, pose, head in [('on','on','on'), ('off','on','on'), ('on','off','on'), ('on','on','off')]:
        result = subprocess.run([binary], env={'NFS_ADDED_HEAD_FLARES': head, 'NFS_ADDED_TAIL_FLARES': lamps, 'NFS_RT_SPOILER_POSE': pose})
        assert result.returncode == int('off' in (lamps, pose, head))
