#include "car_audio_tmx.h"
#include <math.h>
#include <string.h>

static uint32_t u32(const uint8_t *p) {
    return (uint32_t)p[0]|(uint32_t)p[1]<<8|(uint32_t)p[2]<<16|(uint32_t)p[3]<<24;
}
static uint32_t be32(const uint8_t *p) {
    return (uint32_t)p[3]|(uint32_t)p[2]<<8|(uint32_t)p[1]<<16|(uint32_t)p[0]<<24;
}
static float f32(const uint8_t *p) { uint32_t u=u32(p); float f; memcpy(&f,&u,4); return f; }
static float bef32(const uint8_t *p) { uint32_t u=be32(p); float f; memcpy(&f,&u,4); return f; }
static int inside(size_t n,size_t at,size_t size) { return at<=n && size<=n-at; }
static int zero(const uint8_t *p,size_t n) { for(size_t i=0;i<n;i++) if(p[i]) return 0; return 1; }
static int valid_curve(unsigned id) { return id==0 || id==1 || id==4 || id==8 || id==9; }
int car_audio_tmx_parse(CarAudioTmx *out,const uint8_t *p,size_t n) {
    if(!out || !p || n<96 || n>16*1024*1024) return -1;
    int be=!memcmp(p+12,"0001",4);
    uint32_t (*word)(const uint8_t *)=be?be32:u32;
    float (*number)(const uint8_t *)=be?bef32:f32;
    int uc=word(p+48)==3;
    if((!be && memcmp(p+12,"1000",4)) || word(p+16)!=4 || word(p+24) ||
       (word(p+20)!=4 && !(uc && word(p+20)==3)) ||
       word(p+40)<3 || word(p+40)>6 || (word(p+48)!=2 && !uc) || (be && !uc)) return -1;
    if(uc && (!word(p+28) || word(p+28)>32 || word(p+32)!=word(p+40) ||
              word(p+36)!=1 || word(p+44)!=word(p+40) || word(p+52)!=16)) return -1;
    uint32_t offsets[10];
    for(unsigned i=0;i<10;i++) {
        offsets[i]=word(p+56+i*4);
        if(offsets[i]>n || (i && offsets[i]<offsets[i-1])) return -1;
    }
    unsigned blocks=uc?3:2;
    if(offsets[0]!=96 || offsets[1]!=96+32*blocks || !inside(n,96,32*blocks) ||
       offsets[8]+36*word(p+40)!=offsets[9]) return -1;
    for(unsigned i=0;i<blocks;i++) {
        const uint8_t *input=p+96+32*i;
        unsigned controls=uc?(i==0?7:i==1?5:4):(i==0?5:4);
        if(memcmp(p,input,12) || word(input+12)!=i || word(input+16)!=controls ||
           (uc && !zero(input+20,12))) return -1;
    }
    CarAudioTmx t={0}; t.track_count=word(p+40); t.bin_count=word(p+20);
    size_t at=offsets[1];
    for(unsigned i=0;i<4;i++) {
        if(!inside(n,at,44)) return -1;
        CarAudioTmxControl *c=t.controls+i;
        c->curve=word(p+at+4); c->input=word(p+at+12);
        c->low=number(p+at+24); c->range=number(p+at+28);
        c->minimum=number(p+at+32); c->maximum=number(p+at+36);
        if(word(p+at)!=i || !valid_curve(c->curve) || c->input>=5 || (uc && (c->input&1)) || word(p+at+8) ||
           word(p+at+16) || word(p+at+20) || word(p+at+40) ||
           !isfinite(c->low) || !isfinite(c->range) || !isfinite(c->minimum) || !isfinite(c->maximum) ||
           c->range<=0 || c->minimum<0 || c->maximum>1 || c->minimum>c->maximum) return -1;
        at+=44;
        if(i&1) { if(!inside(n,at,16) || !zero(p+at,16)) return -1; at+=16; }
    }
    if(at!=offsets[2]) return -1;
    for(unsigned i=0;i<t.bin_count;i++) {
        if(!inside(n,at,28)) return -1;
        CarAudioTmxBin *b=t.bins+i;
        b->count=word(p+at+12); b->input=word(p+at+16); b->pairs=word(p+at+4);
        if(word(p+at)!=i || b->pairs>3 || b->count>4 ||
           word(p+at+8)!=28+b->count*4 || b->input>=5 || (uc && (b->input&1)) || word(p+at+20) || word(p+at+24) ||
           !inside(n,at,28+b->count*4+64*b->pairs)) return -1;
        for(unsigned j=0;j<b->count;j++) {
            b->dependencies[j]=word(p+at+28+j*4); if(b->dependencies[j]>=4) return -1;
            for(unsigned k=0;k<j;k++) if(b->dependencies[k]==b->dependencies[j]) return -1;
        }
        at+=28+b->count*4;
        for(unsigned j=0;j<2*b->pairs;j++,at+=32) {
            CarAudioTmxEnd *e=b->ends+j;
            e->track=word(p+at+4); e->curve=word(p+at+12);
            e->start=number(p+at+16); e->width=number(p+at+20); e->gain=number(p+at+24);
            if(word(p+at)!=j || e->track>=t.track_count || !valid_curve(e->curve) || word(p+at+8) || word(p+at+28) ||
               !isfinite(e->start) || !isfinite(e->width) || !isfinite(e->gain) ||
               e->start<0 || e->width<0 || e->gain<0 || e->gain>1) return -1;
        }
        for(unsigned j=0;j<b->pairs;j++)
            if(b->ends[2*j].start>=b->ends[2*j+1].start ||
               b->ends[2*j].track!=b->ends[2*j+1].track) return -1;
    }
    if(at!=offsets[3] || at!=offsets[4] || at!=offsets[5]) return -1;
    if(!inside(n,offsets[5],8)) return -1;
    t.minimum_rpm=number(p+offsets[5]); t.maximum_rpm=number(p+offsets[5]+4);
    if(!isfinite(t.minimum_rpm) || !isfinite(t.maximum_rpm) ||
       t.minimum_rpm<=0 || t.minimum_rpm>=t.maximum_rpm) return -1;
    if(uc && (offsets[6]!=offsets[5]+128 || offsets[7]!=offsets[6]+64 ||
              offsets[8]!=offsets[7]+4*t.track_count ||
              !zero(p+offsets[5]+8,offsets[8]-offsets[5]-8))) return -1;
    uint32_t previous=0;
    for(unsigned i=0;i<t.track_count;i++) {
        at=offsets[8]+i*36;
        if(!inside(n,at,36)) return -1;
        uint32_t kind=word(p+at),offset=word(p+at+8);
        uint32_t stop=i+1<t.track_count?word(p+at+44):(uint32_t)(n-offsets[9]);
        CarAudioTmxTrack *s=t.tracks+i;
        if((kind!=0x47494e20u && kind!=0x534e5220u) || word(p+at+4)!=i ||
           word(p+at+12) || word(p+at+16) || word(p+at+20)!=1 || word(p+at+24) ||
           !isfinite(number(p+at+28)) || number(p+at+28)<=0 || number(p+at+28)>20000 ||
           word(p+at+32) || (i && offset<=previous) ||
           offset>=stop || !inside(n,offsets[9]+offset,stop-offset)) return -1;
        previous=offset; s->offset=offsets[9]+offset; s->size=stop-offset;
        s->gin=kind==0x47494e20u; s->frequency=number(p+at+28);
        const uint8_t *raw=p+s->offset;
        if(s->gin) {
            t.gin_count++;
            if(s->size<40 || memcmp(raw,"Gnsu20",6)) return -1;
            uint32_t f=u32(raw+16),c=u32(raw+20); s->frames=u32(raw+24); s->rate=u32(raw+28);
            uint64_t tables=40+4ull*(f+c);
            if(uc) {
                if(!f || f>65536 || !c || c>1048576 || tables>s->size) return -1;
                uint32_t terminal=u32(raw+tables-4);
                if(terminal==UINT32_MAX || !s->frames || terminal>=s->frames) return -1;
                s->frames=terminal+1;
            }
            uint64_t bytes=tables+((s->frames+31ull)/32)*19;
            if(!f || f>65536 || !c || c>1048576 || !s->frames ||
               (s->rate!=24000 && s->rate!=32000 && !(uc && s->rate==34000) && s->rate!=36000 &&
                s->rate!=44000 && s->rate!=44100 && s->rate!=48000 && !(!uc && s->rate==64000)) ||
               !isfinite(f32(raw+8)) || !isfinite(f32(raw+12)) || f32(raw+8)<=0 || f32(raw+8)>=f32(raw+12) ||
               bytes>s->size || s->size-bytes>3 || !zero(raw+bytes,s->size-(size_t)bytes)) return -1;
            s->size=(uint32_t)bytes;
        } else {
            t.snr_count++;
            if(s->size<20 || (be32(raw)>>18)!=0x100 || be32(raw+4)>>30 || !(be32(raw+4)&0x20000000)) return -1;
            s->frames=be32(raw+4)&0x1fffffff; s->loop=be32(raw+8)+1; s->rate=be32(raw)&0x3ffff;
            if((s->rate!=32000 && s->rate!=44000 && s->rate!=48000 && !(uc && (s->rate==22050 || s->rate==24000 || s->rate==36000 || s->rate==44100))) || !s->frames || !s->loop || s->loop>s->frames) return -1;
        }
    }
    *out=t; return 0;
}
/* 00508210: a 512-point cosine table, reversed for the rising curve.
 * Quantize the argument as the original player does; table values round to
 * six decimals. The analytic reconstruction avoids embedding a source table. */
static float curve(float x,unsigned id) {
    if(id==8) return 1-fminf(1,fmaxf(0,x));
    if(id==9) return fminf(1,fmaxf(0,x));
    if(id==4) x=1-x;
    unsigned i=x<=0?0:x>=1?511:(unsigned)(x*511);
    if(id==1) i=511-i;
    if(i==511) return id==4?1:0;
    float value=roundf(cosf((float)i*(1.5707963267948966f/512))*1000000)*0.000001f;
    return id==4?1-value:value;
}
int car_audio_tmx_gains(const CarAudioTmx *t,const float input[5],float out[6]) {
    if(!t || !input || !out) return -1;
    for(unsigned i=0;i<5;i++) if(!isfinite(input[i])) return -1;
    float xf[4],gains[6]={0};
    for(unsigned i=0;i<4;i++) {
        const CarAudioTmxControl *c=t->controls+i;
        float v=(input[c->input]-c->low)/c->range;
        xf[i]=curve(fminf((c->maximum-c->low)/c->range,fmaxf((c->minimum-c->low)/c->range,v)),c->curve);
    }
    /* 00510620: multiply dependency crossfades, then the selected RPM ramp
     * and authored track gain. Outside an interval the cleared track is silent. */
    for(unsigned i=0;i<t->bin_count;i++) {
        const CarAudioTmxBin *b=t->bins+i;
        for(unsigned pair=0;pair<b->pairs;pair++) {
            const CarAudioTmxEnd *lo=b->ends+2*pair,*hi=lo+1,*e;
            float rpm=input[b->input],v;
            if(rpm<=lo->start || rpm>=hi->start+hi->width) continue;
            if(rpm<lo->start+lo->width) { e=lo; v=(rpm-lo->start)/lo->width; }
            else { e=hi; v=hi->width?(rpm-hi->start)/hi->width:0; }
            float gain=curve(v,e->curve)*e->gain;
            for(unsigned j=0;j<b->count;j++) gain*=xf[b->dependencies[j]];
            gains[e->track]=gain;
        }
    }
    memcpy(out,gains,sizeof gains); return 0;
}
