"""Exercise the five-row pause layout and both Video package prompt paths."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent
fe = (root / 'fe_console.c').read_text()
pad = (root / 'padprompts.c').read_text()

def section(src, start, end):
    i = src.index(start)
    return src[i:src.index(end, i)]

source = r'''
#include <stdint.h>
#include <stdio.h>
#include <strings.h>
#include <string.h>
#include <math.h>
typedef struct { uint32_t eax,ecx,edx,esp; } Cpu;
static unsigned char G[0xa00000];
#define M32(x) (*(uint32_t *)(G+(x)))
#define MF32(x) (*(float *)(G+(x)))
#define M8(x) G[x]
#define diag_on 0
#define diag_event(...) ((void)0)
#define arg(c,i) M32((c)->esp+4+4*(i))
#define gptr(p) ((char *)G+(p))
static float y=54; // Pause_PCDisplayOptions.fng calibration group
static struct { uint32_t screen,widget,object,original,value; } tod,bright;
static uint32_t tod_vtable=0x400;
static float brightness_get(void){return 0;}
static void f_005295F0_orig(Cpu *c){M32(c->ecx+0x104)=3;}
static void f_00652AD0(Cpu *c){c->eax=0x500;}
static void f_00589540(Cpu *c){}
static void f_00588860(Cpu *c){M32(c->ecx+0x104)++;}
static void brightness_add(Cpu *c,uint32_t s){M32(s+0x104)++;}
static void mw_lighting_setup(Cpu *c,uint32_t s){M32(s+0x104)++;}
static void f_00524850(Cpu *c){c->eax=arg(c,1)==0xAD6B204F ? 0x600 : 0;}
static void f_00564BC0(Cpu *c){if(arg(c,0)==0x600)y=MF32(c->esp+8);}
''' + section(fe,'static uint32_t tod_call(', 'static void tod_restore') + section(
    fe,'void f_005295F0(Cpu *c) {','void f_0050F9E0_orig') + r'''
#define FN_GET_TEXTURE_INFO 0
static uint32_t call_guest(Cpu *c,int fn,int n,uint32_t *a){return a[0];}
static uint32_t str_hash(const char *s){uint32_t h=-1;while(*s)h=h*33+*s++;return h;}
static void f_00525520_orig(Cpu *c){}
static int mode(void){return 2;}
''' + section(pad,'#define KEEP_N','void f_00516230_orig') + section(
    pad,'static int has_console_set(', '    if (pkg) loading_diagram') + r'''
}
int main(void){
    Cpu c={.esp=0x8000,.ecx=0x1000};
    M8(c.ecx+0x124)=1; M32(0x9B392C)=0x900;
    f_005295F0(&c);
    // 720p audit bounds at y=54, 1.5 pixels per menu unit. Keep the logos above the footer.
    float top=342+(y-54)*1.5f, bottom=560+(y-54)*1.5f;
    int layout=M32(c.ecx+0x104)==6 && top>386 && bottom<628;
    uint32_t pkg=0x2000, group=0x2100, key=0x2200, other=0x2300;
    arg(&c,0)=pkg; M32(pkg+12)=0x3000; M32(pkg+0x4c)=group;
    M32(group+0x18)=5; M32(group+0x1c)=8; M32(group+0x64)=key;
    M32(key+0x18)=1; M32(key+0x1c)=8; M32(key+0x24)=0x4000;
    strcpy(gptr(0x3000),"OptionsPCDisplay.fng"); strcpy(gptr(0x400c),"PC_KEY_ENTER");
    f_00525520(&c);
    int accept=keep_get(group) && cap_get(key)==str_hash("CROSS");
    strcpy(gptr(0x3000),"Pause_PCDisplayOptions.fng"); strcpy(gptr(0x400c),"PC_KEY_2");
    M32(group+16)=0x72958E0E; M32(group+4)=other; M32(other+0x1c)=0x40;
    f_00525520(&c);
    int advanced=keep_get(group) && cap_get(key)==str_hash("SQUARE");
    printf("Video %d/3: help top %.0f vs row bottom 386, Accept %d, Advanced %d\n",
           layout+accept+advanced,top,accept,advanced);
    return !(layout && accept && advanced);
}
'''
with tempfile.TemporaryDirectory() as tmp:
    exe = Path(tmp) / 'video'
    subprocess.run(['clang', '-std=c11', '-x', 'c', '-', '-o', exe], input=source, text=True, check=True)
    raise SystemExit(subprocess.run([exe]).returncode)
