#include "WeatherCore.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

typedef struct {const float *l,*r;uint32_t count;float rate,gain,pan;} SHRainCommand;
typedef struct {SHRainCommand sound;double at;float l,r;uint32_t active;} SHRainVoice;
struct SHRainMixer {
    _Atomic uint32_t write,read,ambientBits,windBits,softBits,duckBits,enabled,active,voiceCount;
    SHRainCommand queue[256];SHRainVoice voices[64];
    const float *textureL,*textureR;uint32_t textureCount,textureAt;
    const float *softL,*softR;uint32_t softCount;
    float ambient,flow,softness,duck;
    float windGain, windLow, windSlow, windSide;
    uint32_t windRandom;

};
SHRainMixer *sh_rain_create(void) {return calloc(1,sizeof(SHRainMixer));}
void sh_rain_destroy(SHRainMixer *m) {free(m);}
void sh_rain_texture(SHRainMixer *m,const float *l,const float *r,uint32_t n) {m->textureL=l;m->textureR=r;m->textureCount=n;}
void sh_rain_soft_texture(SHRainMixer *m,const float *l,const float *r,uint32_t n) {m->softL=l;m->softR=r;m->softCount=n;}
void sh_rain_mix(SHRainMixer *m,float softness,float duckDepth) {
    uint32_t soft,duck; memcpy(&soft,&softness,4);memcpy(&duck,&duckDepth,4);
    atomic_store_explicit(&m->softBits,soft,memory_order_release);
    atomic_store_explicit(&m->duckBits,duck,memory_order_release);
}
void sh_rain_control(SHRainMixer *m,float ambient,uint32_t enabled) {
    uint32_t bits;ambient=fminf(.45f,fmaxf(0,ambient));memcpy(&bits,&ambient,4);
    atomic_store_explicit(&m->ambientBits,bits,memory_order_release);
    atomic_store_explicit(&m->enabled,enabled,memory_order_release);
}
void sh_rain_wind(SHRainMixer *m, float intensity) {
    float target = fminf(1, fmaxf(0, intensity)) * 0.14f;
    uint32_t bits; memcpy(&bits, &target, sizeof(bits));
    atomic_store_explicit(&m->windBits, bits, memory_order_release);
}
uint32_t sh_rain_enqueue(SHRainMixer *m,const float *l,const float *r,uint32_t n,float rate,float gain,float pan) {
    uint32_t w=atomic_load_explicit(&m->write,memory_order_relaxed),read=atomic_load_explicit(&m->read,memory_order_acquire);
    if(w-read>=256 || !l || !r || n<2)return 0;
    m->queue[w%256]=(SHRainCommand){l,r,n,fminf(1.08f,fmaxf(.92f,rate)),fminf(.5f,fmaxf(0,gain)),fminf(1,fmaxf(-1,pan))};
    atomic_store_explicit(&m->write,w+1,memory_order_release);return 1;
}
void sh_rain_render(SHRainMixer *m,float *l,float *r,uint32_t n) {
    uint32_t read=atomic_load_explicit(&m->read,memory_order_relaxed),w=atomic_load_explicit(&m->write,memory_order_acquire);
    while(read!=w) {
        SHRainCommand c=m->queue[read%256];read++;
        for(int v=0;v<64;v++)if(!m->voices[v].active) {
            m->voices[v]=(SHRainVoice){c,0,sqrtf((1-c.pan)*.5f),sqrtf((1+c.pan)*.5f),1};break;
        }
    }
    atomic_store_explicit(&m->read,read,memory_order_release);
    uint32_t bits=atomic_load_explicit(&m->ambientBits,memory_order_acquire);float target;memcpy(&target,&bits,4);
    float flowTarget=atomic_load_explicit(&m->enabled,memory_order_acquire)?1:0;
    if(!flowTarget)target=0;
    float a=1-expf(-1/(44100.f*(target>m->ambient?.65f:1.1f))),f=1-expf(-1/(44100.f*.35f));
    bits=atomic_load_explicit(&m->softBits,memory_order_acquire);float softTarget;memcpy(&softTarget,&bits,4);
    const float softStep=1-expf(-1/(44100.f*.5f));
    for(uint32_t i=0;i<n;i++) {
        m->ambient+=(target-m->ambient)*a;m->flow+=(flowTarget-m->flow)*f;
        if(m->textureCount) {
            uint32_t at=m->textureAt++;if(m->textureAt>=m->textureCount)m->textureAt=0;
            float left=m->textureL[at],right=m->textureR[at];
            if(at<m->softCount) {
                m->softness+=(softTarget-m->softness)*softStep;
                left+=(m->softL[at]-left)*m->softness;
                right+=(m->softR[at]-right)*m->softness;
            }
            l[i]=left*m->ambient;r[i]=right*m->ambient;
        }else {l[i]=r[i]=0;}
    }
    uint32_t active=0;
    for(int v=0;v<64;v++) {
        SHRainVoice *voice=&m->voices[v];if(!voice->active)continue;
        SHRainCommand c=voice->sound;
        for(uint32_t i=0;i<n;i++) {
            uint32_t at=(uint32_t)voice->at;if(at+1>=c.count){voice->active=0;break;}
            float mix=(float)(voice->at-at),tail=fminf(1,(c.count-voice->at)/220.f),attack=fminf(1,(float)voice->at/44.f);
            float gain=c.gain*tail*attack*m->flow;
            l[i]+=(c.l[at]+(c.l[at+1]-c.l[at])*mix)*gain*voice->l;
            r[i]+=(c.r[at]+(c.r[at+1]-c.r[at])*mix)*gain*voice->r;
            voice->at+=c.rate;
        }
        active+=voice->active;
    }
    bits=atomic_load_explicit(&m->duckBits,memory_order_acquire);float duckTarget;memcpy(&duckTarget,&bits,4);
    if(duckTarget>0 || m->duck>0.0001f) {
        const float speed=1-expf(-1/(44100.f*(duckTarget>m->duck?.012f:.42f)));
        for(uint32_t i=0;i<n;i++) {
            m->duck+=(duckTarget-m->duck)*speed;
            l[i]*=1-m->duck;r[i]*=1-m->duck;
        }
    }
    bits = atomic_load_explicit(&m->windBits, memory_order_acquire);
    float wind; memcpy(&wind, &bits, sizeof(wind));
    if (wind > 0 || m->windGain > .0001f) {
        const float gainStep = 1 - expf(-1 / (44100.f * (wind > m->windGain ? .48f : 1.20f)));
        for (uint32_t i = 0; i < n; i++) {
            m->windRandom = m->windRandom * 1664525u + 1013904223u;
            float noise = (float)(m->windRandom >> 8) / 8388608.f - 1;
            m->windLow += (noise - m->windLow) * .053f;
            m->windSlow += (m->windLow - m->windSlow) * .010f;
            m->windSide += (noise - m->windSide) * .031f;
            m->windGain += (wind - m->windGain) * gainStep;
            float air = (m->windLow - m->windSlow) * m->windGain;
            float stereo = (m->windLow - m->windSide) * m->windGain * .38f;
            l[i] += air + stereo;
            r[i] += air - stereo;
        }
    }
    atomic_store_explicit(&m->voiceCount,active,memory_order_release);
    atomic_store_explicit(&m->active,(active && m->flow>.0001f)||m->ambient>.0001f||m->windGain>.0001f,memory_order_release);
}
void sh_rain_reset(SHRainMixer *m) {
    memset(m->voices,0,sizeof(m->voices));m->ambient=0;m->flow=0;m->textureAt=0;m->softness=0;m->duck=0;
    m->windGain=0;m->windLow=0;m->windSlow=0;m->windSide=0;atomic_store(&m->windBits,0);
    atomic_store(&m->read,atomic_load(&m->write));atomic_store(&m->active,0);atomic_store(&m->voiceCount,0);
}
uint32_t sh_rain_active(SHRainMixer *m) {return atomic_load_explicit(&m->active,memory_order_acquire);}
uint32_t sh_rain_voice_count(SHRainMixer *m) {return atomic_load_explicit(&m->voiceCount,memory_order_acquire);}
_Static_assert(sizeof(SHParticle) == 64, "Particle ABI must match Swift and Metal");
_Static_assert(sizeof(SHStep) == 60, "Step ABI must match Rust");
_Static_assert(sizeof(SHSurface) == 24, "Surface ABI must match Rust");
_Static_assert(sizeof(SHImpact) == 36, "Impact ABI must match Rust");

_Static_assert(sizeof(SHWaterCursorResult) == 32, "Water cursor result ABI must match Rust");
_Static_assert(sizeof(SHWaterOutflow) == 16, "Water transport ABI must match Rust");
typedef struct { float x, y; } SHFlowValue;
extern SHFlowValue sh_sample_wind_value(const simd_float4 *, size_t, size_t, float, float, float, float);
simd_float2 sh_sample_wind(const simd_float4 *cells, size_t columns, size_t rows, float spacing, float base, float x, float y) {
    SHFlowValue v=sh_sample_wind_value(cells,columns,rows,spacing,base,x,y);
    return (simd_float2){v.x,v.y};
}
_Static_assert(sizeof(SHSnowRelaxResult) == 12, "Snow spill ABI must match Rust");
_Static_assert(sizeof(SHSnowFlake) == 112 && offsetof(SHSnowFlake,tintRGBA)==64, "Snow flake ABI");
_Static_assert(sizeof(SHSnowGrain) == 48 && sizeof(SHSnowMote)==32, "Snow body ABI");
_Static_assert(sizeof(SHSnowStep) == 84, "Snow step ABI");
_Static_assert(sizeof(SHWaterRelease) == 24 && sizeof(SHWaterCursor)==64 && sizeof(SHWaterCursorResult)==32, "Water cursor ABI");
_Static_assert(sizeof(SHBird)==80 && sizeof(SHBirdTarget)==16, "Bird physics ABI");
_Static_assert(sizeof(SHWaterField)==96 && sizeof(SHWaterSample)==20, "Water field ABI");
_Static_assert(sizeof(SHFloating)==64 && sizeof(SHDriftStep)==40, "Buoyancy ABI");
_Static_assert(sizeof(SHSnowSupport)==56 && sizeof(SHSnowCut)==32, "Pile interaction ABI");
_Static_assert(sizeof(SHRestingLeaf)==60 && sizeof(SHRestingStep)==68, "Resting botanical ABI");
