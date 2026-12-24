// Scene lighting for Physical particles. Constants/references: docs/particles.md.
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "host.h"
#include "particles_physical.h"
#include "daynight_sky.h"

static int physical = -1;
extern uint64_t frame_serial;
static uint64_t lamp_frame;
static ParticleLamps lamps;
static uint32_t lamp_keys[8];
int postfx_look_variant(const char *variant);
int particles_physical_enabled(void) {
    if (diag_on && (postfx_look_variant("softoff") || postfx_look_variant("particlespc") || postfx_look_variant("pcnodrops") || postfx_look_variant("pcmask"))) return 0;
    if (diag_on && (postfx_look_variant("softon") || postfx_look_variant("softbroken") ||
                   postfx_look_variant("softlitoff") || postfx_look_variant("softhdoff"))) return 1;
    if (physical < 0) {
        const char *e = getenv("NFS_PARTICLES");
        physical = !(e && *e) || !strcmp(e, "physical");   // unset: Physical
    }
    return physical;
}
void particles_physical_set(int enabled) { physical = enabled != 0; }

// Capture before flare facing/occlusion changes its brightness. Main-view car
// flares precede the emitter pass. Only the two decoded front marker hashes;
// exclude reflection/environment replays and never retain guest pointers.
void particles_physical_lamp(Cpu *cpu) {
    if(!particles_physical_enabled())return;
    uint32_t view=M32(cpu->esp+4), flare=M32(cpu->esp+8), matrix=M32(cpu->esp+12);
    if(!view || (M32(view+4)!=1 && M32(view+4)!=2) || !flare || !matrix || M32(cpu->esp+20) || M32(cpu->esp+24))return;
    uint32_t key=M32(flare+8);
    if(key!=0x9DB90133u && key!=0xD09091C6u)return;
    float intensity=MF32(cpu->esp+16);
    if(!isfinite(intensity) || intensity<=0)return;
    if(lamp_frame!=frame_serial){memset(&lamps,0,sizeof lamps);lamp_frame=frame_serial;}
    unsigned count=(unsigned)lamps.k[0][0], index=0;
    for(;index<count;++index)if(lamp_keys[index]==flare)break;
    if(index>=8)return;
    float *p=lamps.k[1+2*index], *d=lamps.k[2+2*index];
    float length=0;
    for(int c=0;c<3;++c){
        p[c]=MF32(matrix+48+4*c);d[c]=0;
        for(int r=0;r<3;++r){
            float m=MF32(matrix+16*r+4*c);
            p[c]+=MF32(flare+0x10+4*r)*m;
            d[c]+=MF32(flare+0x20+4*r)*m;
        }
        if(!isfinite(p[c]) || !isfinite(d[c]))return;
        length+=d[c]*d[c];
    }
    if(length<1e-8f)return;
    for(int c=0;c<3;++c)d[c]/=sqrtf(length);
    p[3]=fminf(1,intensity);d[3]=60.0f;
    lamp_keys[index]=flare;
    if(index==count)lamps.k[0][0]=count+1;
}
void particles_physical_lamps(ParticleLamps *out) {
    if(lamp_frame==frame_serial && particles_physical_enabled())*out=lamps;
    else memset(out,0,sizeof *out);
    if(diag_on && postfx_look_variant("softhdoff"))memset(out,0,sizeof *out);
}

static const char particles_phase_msl[] =
"struct ParticleLamps { float4 k[17]; };\n"
"inline float particle_hg(float mu, float g) {\n"
"    float d = max(1.0f + g*g - 2.0f*g*clamp(mu,-1.0f,1.0f), 1.0e-6f);\n"
"    return (1.0f-g*g) / (12.566370614359172f * d * sqrt(d));\n"
"}\n"
"static float3 particle_world(float4 p, constant MatConsts &m) {\n"
"    float4 q=p.x*m.k[4]+p.y*m.k[5]+p.z*m.k[6]+p.w*m.k[7];\n"
"    return q.xyz / q.w;\n"
"}\n"
"static float3 particle_light(float4 p, constant MatConsts &m, constant ParticleLamps &lamps, float visibility, float2 depthSize, float alpha, thread float3 &original) {\n"
// The same list can replay at either size. A full viewport spans 2 NDC units,
// a half-size depth target spans 1 on the unsplit axis. Keep the origin intact.
"    if(any(depthSize*abs(m.k[3].xy) < 1.5f)) p.xy*=2.0f;\n"
"    float2 xy=float2(p.x*m.k[3].x+m.k[11].x, p.y*m.k[3].y+m.k[11].y);\n"
"    float3 a=particle_world(float4(xy,0.0f,1.0f),m);\n"
"    float3 b=particle_world(float4(xy,0.5f,1.0f),m);\n"
"    float3 ray=normalize(b-a);\n"
// The existing shadow tap estimates local canopy, separately from the
// batch roof fraction. The second-version comparison uses the road card.
"    bool legacy=m.k[11].w < 0.0f;\n"
"    float mu=dot(ray,m.k[10].xyz);\n"
"    float phase=3.14159265359f*particle_hg(mu,m.k[8].w);\n"
"    float open=visibility*(1.0f-saturate(m.k[11].z));\n"
"    bool second=m.k[2].w < 0.0f;\n"
"    float3 sky=m.k[8].xyz*(second ? mix(0.13f,0.27f,open) : mix(0.34f,1.0f,open));\n"
// Estimate the plume opacity from a representative stack of 32 sprites.
// Keep actual coverage and the contact fade independent of scattering.
// Water uses the dense limit (zero transmission, unit coverage).
"    bool spray=m.k[12].w>0.5f;\n"
"    float tr=spray ? 0.0f : 1.0f-saturate(alpha);\n"
"    tr*=tr; tr*=tr; tr*=tr;\n"
// Source-over in display code gives A^2 instead of A on black. Estimate
// effective coverage with eight contributing layers after texture/depth
// rejection. Limit the correction to 2x energy and taper at thin edges.
"    float coverage=1.0f-tr;\n"
"    tr*=tr; tr*=tr;\n"
"    float gain=mix(1.0f,1.0f/max(0.5f,coverage),1.0f-tr);\n"
// A droplet intercepts the beam across its projected area even near
// sunset. Bound pi*HG by that beam, and limit the diffuse fill on the
// far side. Smoke retains the horizontal sunlit card response.
"    float elevation=saturate(m.k[10].z);\n"
"    float3 beam=m.k[9].xyz*open*step(0.0f,m.k[10].z);\n"
"    float3 card=sky+beam*elevation;\n"
"    float3 white=sky*sky+beam*beam*elevation;\n"
"    if(m.k[2].w>0.5f) return sqrt(white);\n"
"    bool water=m.k[11].w > 0.5f;\n"
"    float bounce=water ? 0.025f : 0.06f;\n"
"    float sun=mix(0.5f+0.12f*mu*mu,min(phase,1.0f),tr);\n"
"    float3 light;\n"
"    if(spray) original=m.k[12].xyz+m.k[13].xyz*visibility*(12.56637061436f*particle_hg(mu,0.682f));\n"
"    if(legacy) light=m.k[8].xyz+m.k[9].xyz*visibility*(4.0f*phase);\n"
"    else if(second) light=min(card*card,gain*(sky*sky*(0.5f+bounce)+(card*card-sky*sky)*(sun+bounce)));\n"
"    else if(water) {\n"
"        float forward=min(phase,1.0f);\n"
"        float3 incident=min(beam*beam,sky*sky*0.5f);\n"
"        light=sky*sky*min(0.94f,gain*mix(0.88f,0.525f,tr))+incident*mix(max(forward,0.12f),forward,tr);\n"
"        if(spray) {\n"
// The bound above is the mean sky. The bright horizon and the lit road
// feed the plume as well, or it reads darker than the wet road behind
// it. Tuned by eye on held frames from 12:00 to 18:00 and at midnight.
"            float3 luma=float3(0.2126f,0.7152f,0.0722f);\n"
"            float lift=max(2.0f,4.3f-10.0f*dot(m.k[8].xyz,luma));\n"
"            light=min(sky*sky,light)*(1.0f+lift);\n"
"        }\n"
"    } else {\n"
"        float beamShare=saturate(max(elevation*(sun+bounce),phase));\n"
"        light=min(white,gain*(sky*sky*mix(0.8f,0.56f,tr)+beam*beam*beamShare));\n"
"    }\n"
"    float3 world=particle_world(float4(xy,p.z,1.0f),m);\n"
"    for(uint i=0;i<min(uint(lamps.k[0].x),8u);++i) {\n"
"        float4 h=lamps.k[1+2*i], f=lamps.k[2+2*i];\n"
"        float3 delta=world-h.xyz; float r=length(delta);\n"
"        if(r<0.05f || r>=f.w)continue;\n"
"        float3 q=delta/r;\n"
"        float cone=smoothstep(0.819152f,0.965926f,dot(q,f.xyz));\n"
"        float attenuation=pow(1.0f-r/f.w,2.0f)/(1.0f+r*r/64.0f);\n"
"        float beam=3.14159265359f*particle_hg(dot(q,-ray),m.k[8].w);\n"
"        float incident=h.w*cone*attenuation;\n"
"        if(spray) original+=incident*(12.56637061436f*particle_hg(dot(q,-ray),0.682f));\n"
"        light+=legacy ? incident*(4.0f*beam) : incident*incident*min(1.0f,gain*mix(0.5f,min(beam,1.0f),tr));\n"
"    }\n"
"    return legacy ? m.k[9].w*light : sqrt(m.k[9].w*light);\n"
"}\n";

// Replace one known anchor; fail closed if the source contract has changed.
static int particle_edit(char **source, const char *from, const char *to) {
    char *at=strstr(*source,from);
    if (!at || strstr(at+strlen(from),from)) return 0;
    char *next=NULL;
    if (asprintf(&next,"%.*s%s%s",(int)(at-*source),*source,to,at+strlen(from))<0) return 0;
    free(*source);*source=next;return 1;
}
char *particles_physical_shader(char *source) {
    char *head=NULL;
    if (asprintf(&head,"%sfragment Out sm_main(",particles_phase_msl)<0) { free(source);return NULL; }
    int ok=particle_edit(&source,"struct MatConsts { float4 k[4]; };","struct MatConsts { float4 k[14]; };") &&
        particle_edit(&source,"fragment Out sm_main(",head) &&
        particle_edit(&source,"constant MatConsts &m [[buffer(4)]],","constant MatConsts &m [[buffer(4)]], constant ParticleLamps &lamps [[buffer(6)]],") &&
        particle_edit(&source,"    Out o;\n","    Out o; float physical_visibility=1.0f;\n") &&
        particle_edit(&source,
            "        float shadow = saturate(n * (1.0f / 9.0f) + saturate(1.0f - 4.0f * uv.y));\n",
            "        float shadow = saturate(n * (1.0f / 9.0f) + saturate(1.0f - 4.0f * uv.y));\n        physical_visibility=shadow;\n") &&
        particle_edit(&source,"        float s = lit1(tex1, smp1, uv, z);\n",
            "        float s = lit1(tex1, smp1, uv, z);\n        physical_visibility=s;\n") &&
        particle_edit(&source,"    return o;\n",
            "    if(m.k[3].w > 0.5f && m.k[0].z < 0.5f && (m.k[2].y > 0.5f || m.k[11].w > 1.5f)) {\n"
            "        float3 original=0.0f;\n"
            "        float3 lit=particle_light(pi.pos,m,lamps,physical_visibility,float2(smoke_depth.get_width(),smoke_depth.get_height()),o.c0.a,original);\n"
            // A bounded source and SrcAlpha/InvSrcAlpha make each overlap
            // a convex combination, including on the premultiplied late layer.
            "        float3 albedo=m.k[11].w < 0.0f ? 2.0f*tex.rgb*v0.rgb : sqrt(0.90f+0.10f*saturate(tex.rgb*m.k[10].w));\n"
            "        o.c0.rgb=albedo*lit;\n"
            "        if(m.k[2].w>0.5f && o.c0.a>0.001f) o.c0=float4(lit,1.0f);\n"
            "        if(m.k[11].w >= 0.0f)o.c0.a=saturate(o.c0.a);\n"
            // Match thin source energy in the display-space blend. Overlap
            // tends to the dense water colour, even for a bright forward sun.
            // The additive drop batch reflects only a fraction of the sky.
            // Normal-incidence water reflectance ((1.33-1)/(1.33+1))^2.
            // Apply after interpolation to retain fractional vertex coverage.
            "        if(m.k[11].w>1.5f) o.c0.a*=0.02f;\n"
            "        else if(m.k[12].w>0.5f) {\n"
            "            float3 luma=float3(0.2126f,0.7152f,0.0722f);\n"
            "            float a=dot(2.0f*tex.rgb*v0.rgb*(0.93f*original),luma);\n"
            "            float x=max(1.0f,a/max(dot(o.c0.rgb,luma),1.0e-6f));\n"
            // The plume is hardly brighter than the road's own sky reflection.
            // More cover would draw a flat solid block at any hour.
            "            x=min(x,1.0f+3.0f*dot(m.k[8].xyz,luma));\n"
            "            o.c0.a=1.0f-pow(1.0f-o.c0.a,x);\n"
            "        }\n"
            "    }\n    return o;\n");
    free(head);
    if (!ok) { free(source);return NULL; }
    return source;
}

static int particle_inverse(const float *input, float output[4][4]) {
    double a[4][8]={0};
    for(int r=0;r<4;++r)for(int c=0;c<4;++c){a[r][c]=input[4*r+c];a[r][c+4]=r==c;}
    for(int c=0;c<4;++c){
        int pivot=c;for(int r=c+1;r<4;++r)if(fabs(a[r][c])>fabs(a[pivot][c]))pivot=r;
        if(!isfinite(a[pivot][c]) || fabs(a[pivot][c])<1e-12)return 0;
        for(int j=0;j<8;++j){double t=a[c][j];a[c][j]=a[pivot][j];a[pivot][j]=t;}
        double scale=a[c][c];for(int j=0;j<8;++j)a[c][j]/=scale;
        for(int r=0;r<4;++r)if(r!=c){double f=a[r][c];for(int j=0;j<8;++j)a[r][j]-=f*a[c][j];}
    }
    for(int r=0;r<4;++r)for(int c=0;c<4;++c){if(!isfinite(a[r][c+4]))return 0;output[r][c]=(float)a[r][c+4];}
    return 1;
}
// Integrate the visible upper hemisphere in linear RGB. Mip texels are
// already filtered in display space. Convert their BGRA8 centres before
// the solid-angle average, then return to the scene's display encoding.
static float sky_rgb[3];
static uint64_t sky_frame;
void particles_physical_sky(const uint8_t *data, const float up[6][3]) {
    static float linear[256];
    if (!linear[255]) for (int i=0;i<256;++i) {
        float x=i/255.f;
        linear[i]=x<=.04045f ? x/12.92f : powf((x+.055f)/1.055f,2.4f);
    }
    float sum[3]={0}, weight=0;
    for (int f=0;f<6;++f) for (int y=0;y<16;++y) for (int x=0;x<16;++x) {
        float u=(x-7.5f)/8, v=(7.5f-y)/8;
        if (!(u*up[f][0]+v*up[f][1]+up[f][2]>0)) continue;
        float d=1+u*u+v*v, w=1/(d*sqrtf(d));
        const uint8_t *pixel=data+4096*f+256*y+4*x;
        for (int c=0;c<3;++c) sum[c]+=w*linear[pixel[2-c]];
        weight+=w;
    }
    if (weight<1) return;
    for (int c=0;c<3;++c) {
        float x=sum[c]/weight;
        sky_rgb[c]=x<=.0031308f ? 12.92f*x : 1.055f*powf(x,1/2.4f)-.055f;
    }
    sky_frame=frame_serial;
}

static void particle_daylight(MatConsts *out) {
    uint32_t tod=M32(0x009B392Cu);
    if (!tod) return;
    static uint64_t frame=UINT64_MAX;
    static float night;
    if (frame!=frame_serial) {
        frame=frame_serial;
        night=daynight_sky_factor(MF32(tod+8),MF32(tod+0x188),MF32(tod+0x10));
    }
    for (int i=0;i<3;++i) {
        // Without a live cube, approximate the dome by its clock sky
        // and horizon colours. The night key is the moon, not the sun.
        float sky=sky_frame && frame_serial-sky_frame<24 ? sky_rgb[i] :
            .5f*(MF32(tod+0x70+4*i)+MF32(tod+0x80+4*i));
        out->k[8][i]=fminf(1-.87f*night,fmaxf(0,sky));
        out->k[9][i]*=1-night;
    }
}

void particles_physical_constants(MatConsts *out, unsigned view_id, const uint32_t viewport[4]) {
    if (diag_on && postfx_look_variant("smokeref")) out->k[3][2] = 1;
    if(!particles_physical_enabled() || (view_id!=1 && view_id!=2) || !viewport[2] || !viewport[3])return;
    uint32_t view=M32(0x009195E0u+view_id*0x70u);
    if(!view || !particle_inverse((const float *)(G+view+0x80),&out->k[4]))return;
    out->k[3][0]=2.0f/viewport[2];out->k[3][1]=-2.0f/viewport[3];out->k[3][3]=1;
    out->k[11][0]=-1.0f-viewport[0]*out->k[3][0];
    out->k[11][1]=1.0f-viewport[1]*out->k[3][1];
    if(diag_on && postfx_look_variant("softlitoff"))out->k[3][3]=0;
    lighting_particle_scene(out->k[8],out->k[9],out->k[10]);
    out->k[12][3]=0;
    out->k[2][3]=diag_on && postfx_look_variant("spraysecond") ? -1 : 0;
    if (out->k[11][3]>=0 && out->k[2][3]==0) {
        if (out->k[11][3]>.5f && !(diag_on && (postfx_look_variant("spraynew") || postfx_look_variant("spraycard")))) {
            memcpy(out->k[12],out->k[8],3*sizeof(float));
            memcpy(out->k[13],out->k[9],3*sizeof(float));
            out->k[12][3]=1;
        }
        particle_daylight(out);
        if (diag_on && postfx_look_variant("spraycard")) out->k[2][3]=1;
    }
    // Water droplets and the existing mineral proxy for smoke and dust.
    int water = out->k[11][3] > .5f;
    out->k[8][3]=water ? .85f : .682f;
    out->k[9][3]=water ? 1.f : .93f;
    static int cost_diag=-1;
    if(diag_on && cost_diag<0)cost_diag=getenv("BOOT_DIAG_SOFT_SMOKE_COST")!=NULL;
    if(diag_on && cost_diag){
        static uint64_t noted;
        if(noted!=frame_serial){noted=frame_serial;
            diag_event("particle scene: frame %llu ambient %.4f %.4f %.4f sun %.4f %.4f %.4f direction %.4f %.4f %.4f lamps %u sky %.4f %.4f %.4f",
                (unsigned long long)frame_serial,out->k[8][0],out->k[8][1],out->k[8][2],out->k[9][0],out->k[9][1],out->k[9][2],
                out->k[10][0],out->k[10][1],out->k[10][2],lamp_frame==frame_serial?(unsigned)lamps.k[0][0]:0,sky_rgb[0],sky_rgb[1],sky_rgb[2]);
        }
    }
}
