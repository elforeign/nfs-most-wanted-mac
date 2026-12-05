"""Clock-aligned caster/receiver bearing, finite horizon fits and Off parity.

17:00, tilt .5: enabled bearing error .000002100 degree (limit .1); original
clamped control 22.579618318 degrees. Console sweep: 23,191 finite fits,
max error .000008100 degree, zero failures; restored clamp 16,091 failures,
omitted parallel fallback 78,846. Public tuning: zero failures / 23,191 fits,
max error .000010843 degree; clamp/fallback controls fail 3,980/78,846 checks.
Includes the production orbit and horizon weight, both light/view alignments,
and moon-lit night. Off matches the existing fit byte for byte.
Autodiscovered by offline_tests.sh; no game, GPU or private assets needed.
"""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "runtime"
sys.path.insert(0, str(ROOT / "tools_snapshot"))
import pubtables_gen as pg

ORIGINAL = """    if (!(L.z >= X360E_SHADOW_LIGHT_Z_MIN)) {  // 82456300: low sun -> raise the light to a minimum z and renormalise
        L.z = X360E_SHADOW_LIGHT_Z_MIN;
        L = Normalize(L);
    }
"""
ORIGINAL_SHA = "c2d8a2a9d7391f791ec8d8186494b4999e27e56033351310a4f77cfbe2edb6cf"

# Reviewed fit constants, shared with the caster-selection regression fixture.
FIT_CONSTANTS = '#define X360E_SHADOW_FOCUS_FE 31.0f\n#define X360E_SHADOW_FOCUS_RACE 70.0f\n#define X360E_SHADOW_FOCUS_NEAR 0.01f\n#define X360E_SHADOW_LIGHT_Z_MIN 0.7f\n#define X360E_SHADOW_N_SCALE 20.0f\n#define X360E_SHADOW_N_OFFSET 0.1f\n#define X360E_SHADOW_EYE_BACK 3.0f\n#define X360E_SHADOW_Y_SCALE 20.0f\n#define X360E_SHADOW_DEPTH_SCALE 10.0f\n#define X360E_SHADOW_SIZE 1600\n'
FIT_CONSTANTS_SHA = 'aed9217d509d64415406135f61f596db10c68b283ee375ce3d531b88f94ef8b4'

DRIVER = r'''
#include "runtime.h"
#include "daynight.h"
#include "daynight_clock.h"
#include "daynight_shadows.h"
#include "gen/x360_engine.inc"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <math.h>
uint8_t *G;
static int fit=2, shadow_size=1600, diag_on, x360_vp_set;
static float x360_vp[16];
static uint32_t shadow_source_view=0x1000;
#define TIME_OF_DAY_PTR 0x009B392Cu
#define SHADOW_FOCUS_FAR 0x00901AB0u
#define F32(a) (*(float *)(G+(uint32_t)(a)))
static void put_float(uint32_t a,float f) { F32(a)=f; }
static void test_sun(void) {}
static int render_dump_active(void) { return 0; }
static void diag_event(const char *fmt,...) { (void)fmt; }
void x360_shadow_fit(const float *,float,float,const float *,float,float,float *);
/* CAMERA_HOOK */
static int failures, fits;
#define CHECK(x) do { if (!(x)) { if (failures<5) fprintf(stderr,"line %d: %s\n",__LINE__,#x); ++failures; } } while(0)
static void unit(double v[3]) {
    double n=hypot(hypot(v[0],v[1]),v[2]);
    for(int i=0;i<3;i++)v[i]/=n;
}
static void cross(const double a[3],const double b[3],double c[3]) {
    c[0]=a[1]*b[2]-a[2]*b[1];c[1]=a[2]*b[0]-a[0]*b[2];c[2]=a[0]*b[1]-a[1]*b[0];
}
static double bearing(const float m[16],const float light[3]) {
    // Back-project the map coordinate of a caster. Its texture-space ray
    // intersects the ground at the receiver; the ray must follow the light.
    double caster[4]={15,2,3,1},q[4]={0},u[3],v[3],ray[3],L[3],c[3];
    for(int j=0;j<4;j++)for(int i=0;i<4;i++)q[j]+=caster[i]*m[i*4+j];
    for(int i=0;i<3;i++) {
        u[i]=m[4*i]*q[3]-m[4*i+3]*q[0];
        v[i]=m[4*i+1]*q[3]-m[4*i+3]*q[1];L[i]=light[i];
    }
    cross(u,v,ray);unit(ray);unit(L);cross(ray,L,c);
    return atan2(hypot(hypot(c[0],c[1]),c[2]),fabs(ray[0]*L[0]+ray[1]*L[1]+ray[2]*L[2]))*180/3.141592653589793;
}
static void camera(float yaw,const float *light,int align,float view[16]) {
    double f[3]={cos(yaw),sin(yaw),0},r[3],up[3],axis[3]={0,0,1};
    if(align)for(int i=0;i<3;i++)f[i]=align*light[i];
    unit(f);
    if(fabs(f[2])>.9) { axis[0]=0;axis[1]=1;axis[2]=0; }
    cross(axis,f,r);unit(r);cross(f,r,up);
    memset(view,0,64);
    for(int i=0;i<3;i++){ view[4*i]=r[i];view[4*i+1]=up[i];view[4*i+2]=f[i]; }
    view[12]=-1.5f*r[2];view[13]=-1.5f*up[2];view[14]=-1.5f*f[2];view[15]=1;
}
static void fit_hook(const float v[16],const float L[3],float out[16]) {
    Cpu c={0};c.esp=0x8000;
    M32(TIME_OF_DAY_PTR)=0x3000;M32(shadow_source_view)=0x4000;
    memcpy(G+0x3180,L,12);memcpy(G+0x4000,v,64);
    F32(0x4040)=1.3f;F32(0x4054)=-2.3f;F32(SHADOW_FOCUS_FAR)=X360E_SHADOW_FOCUS_RACE;
    unsigned char sun[0x190],source[0xc0];
    memcpy(sun,G+0x3000,sizeof sun);memcpy(source,G+0x4000,sizeof source);
    M32(c.esp)=0x006E50C8u;
    x360_shadow_camera(&c,0x5000,0x5100);
    CHECK(!memcmp(sun,G+0x3000,sizeof sun));CHECK(!memcmp(source,G+0x4000,sizeof source));
    memcpy(out,G+0x5100,64);++fits;
    for(int i=0;i<16;i++)CHECK(isfinite(out[i]));
    // Exercise the existing receiver hook: its M1 must be the casters' fit,
    // with the same independently constructed half-texel bias afterwards.
    M32(c.esp)=0x006E542Du;M32(0x5230)=M32(0x5234)=0x3F002000u;
    x360_shadow_camera(&c,0x5300,0x5200);
    CHECK(!memcmp(G+0x5300,out,64));CHECK(!x360_vp_set);
    CHECK(F32(0x5230)==.5f+.5f/shadow_size && F32(0x5234)==F32(0x5230));
}
int main(int argc,char **argv) {
    int enabled=argc>1 && atoi(argv[1]);
    G=calloc(1,0x1000000);
    DaynightSample s;float v[16],out[16],retail[16];
    daynight_sample(17,0,.5f,&s);camera(.7f,s.light,0,v);
    fit_hook(v,s.light,out);
    double error=bearing(out,s.light);
    printf("17:00 bearing %.9f deg\n",error);
    CHECK(enabled ? error<=.1 : fabs(error-(argc>2 ? atof(argv[2]) : 22.57962))<.001);
    if(!enabled) {
        x360_shadow_fit(v,1.3f,2.3f,s.light,X360E_SHADOW_FOCUS_NEAR,X360E_SHADOW_FOCUS_RACE,retail);
        CHECK(!memcmp(out,retail,64));
        for(int i=0;i<16;i++)out[i]=123;
        CHECK(!daynight_shadows_fit(v,1.3f,2.3f,s.light,.5f,50,out));
        for(int i=0;i<16;i++)CHECK(out[i]==123);
    } else {
        double max_error=0;
        // Independent hours: every minute dawn..dusk plus both sides of each
        // horizon, and every half hour of moon lighting, at three orbit tilts.
        for(int t=0;t<3;t++)for(int sample=0;sample<773;sample++) {
            double hour=sample<=720 ? 6+sample/60.0 : sample<=768 ? (sample-721)/2.0 :
                        sample==769 ? 6-1e-6 : sample==770 ? 6+1e-6 : sample==771 ? 18-1e-6 : 18+1e-6;
            daynight_sample(hour,.3f,t*.5f,&s);
            CHECK((hour<6 || hour>18)==s.moon);
            CHECK(s.light[2]>=-1e-6f);
            DaynightClock clock={0};DaynightClockInput input={.active=1,.tilt=t*.5f,.azimuth=.3f};DaynightClockOutput weight;
            daynight_clock_step(&clock,&input,DAYNIGHT_FIXED,hour,150,12,&weight);
            CHECK(fabs(weight.weight-fmin(1,fabs(s.sun[2])/.2))<1e-6);
            for(int a=0;a<10;a++) {
                camera(a*.785398163f,s.light,a==8?1:a==9?-1:0,v);
                fit_hook(v,s.light,out);
                double e=bearing(out,s.light);
                CHECK(isfinite(e) && e<=.1);
                if(e>max_error)max_error=e;
            }
        }
        printf("sweep %d fits, max bearing %.9f deg\n",fits,max_error);
    }
    // PC/range fitting bypasses the optional hook entirely.
    fit=0;memset(G+0x5000,0x5a,0x200);Cpu c={.esp=0x8000};M32(c.esp)=0x006E50C8u;
    x360_shadow_camera(&c,0x5000,0x5100);CHECK(G[0x5000]==0x5a && G[0x5100]==0x5a);
    printf("failures %d\n",failures);free(G);return failures?1:0;
}
'''


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw)


def main():
    assert hashlib.sha256(ORIGINAL.encode()).hexdigest() == ORIGINAL_SHA
    fitter = (RUNTIME / "x360_shadow_fit.cpp").read_text()
    current = ORIGINAL.replace("if (!(L.z", "if (!in.unclamped && !(L.z")
    assert fitter.count(current) == 1
    hook = re.search(r"void x360_shadow_camera\([^\n]*\).*?\n\}", (RUNTIME / "x360.m").read_text(), re.S)[0]
    with tempfile.TemporaryDirectory(prefix="daynight-shadows-") as tmp:
        d = Path(tmp)
        (d / "gen").mkdir()
        assert hashlib.sha256(FIT_CONSTANTS.encode()).hexdigest() == FIT_CONSTANTS_SHA
        (d / "driver.c").write_text(DRIVER.replace("/* CAMERA_HOOK */", hook))
        flags = ["-fsanitize=address,undefined", "-g", "-I", str(d), "-I", str(RUNTIME), "-I", str(ROOT / "recomp")]
        objects = []
        for source in ("daynight.c", "daynight_clock.c", "daynight_shadows.c"):
            obj = d / (source + ".o")
            run(["clang", "-std=c11", "-DNFS_GAME=2", *flags, "-c", str(RUNTIME / source), "-o", str(obj)])
            objects.append(str(obj))
        for tuning, constants, baseline in (("console", FIT_CONSTANTS, 22.57962), ("port", pg.ENGINE_STUB, 0)):
            (d / "gen/x360_engine.inc").write_text(constants)
            for label, source in (("current", fitter), ("original clamp", fitter.replace(current, ORIGINAL)),
                                  ("missing parallel fallback", fitter.replace("const bool parallel = in.unclamped && sinGamma < 0.001f;", "const bool parallel = false;"))):
                (d / "fit.cpp").write_text(source)
                run(["clang++", "-std=c++17", *flags, "-c", str(d / "fit.cpp"), "-o", str(d / "fit.o")])
                binary = str(d / "check")
                run(["clang", "-std=c11", *flags, str(d / "driver.c"), *objects, str(d / "fit.o"), "-lc++", "-o", binary])
                for value in ([None, "off", "0", "invalid", "on", "1"] if label == "current" else ["on"]):
                    env = dict(os.environ)
                    env.pop("NFS_DAYNIGHT_SHADOWS", None)
                    if value is not None:
                        env["NFS_DAYNIGHT_SHADOWS"] = value
                    enabled = value not in ("off", "0")
                    result = subprocess.run([binary, str(int(enabled)), str(baseline)], env=env, capture_output=True, text=True)
                    print(f"{tuning}, {label}, {value}: {result.stdout.strip()}")
                    assert result.returncode == (0 if label == "current" else 1), result.stderr[-2000:]
    print("DAYNIGHT SHADOWS PASS")


if __name__ == "__main__":
    main()
