let weatherShaderSource = """
  #include <metal_stdlib>
  using namespace metal;
  \(wallpaperDepthShader)
  struct WeatherUniforms {
      float2 viewSize; float time; float opacity;
      float4 light; float4 surface; float4 details; float4 cursor; float4 screen; float4 atmosphere; float4 pointer; float4 reflectionRect; float4 viewport; float4 climate;
  };
  struct WeatherParticle { float4 rect; float4 motion; float4 color; float4 life; };
  struct WeatherOut {
      float4 position [[position]]; float2 uv; float4 color;
      float seed; float kind [[flat]]; float2 world; float2 life; float style; float background [[flat]];float4 fluid;float4 neighbour;uint sampleIndex [[flat]];float2 flow [[flat]];
      float fireworkShimmer [[flat]];
      float wallpaperDepth;
  };
  struct WaterOut { float4 position [[position]]; float2 world; };
  struct WaterRipple { float2 point; float age; float strength; };
  static float weatherHash(float2 p) {
      p = fract(p * float2(123.34,456.21)); p += dot(p,p+45.32); return fract(p.x*p.y);
  }
  static float weatherNoise(float2 p) {
      float2 i=floor(p),f=fract(p); f=f*f*(3.0-2.0*f);
      return mix(mix(weatherHash(i),weatherHash(i+float2(1,0)),f.x),mix(weatherHash(i+float2(0,1)),weatherHash(i+1),f.x),f.y);
  }
  // Two tones in one premultiplied pass: pale cores read on dark desktops; shaded edges read on light ones.
  static float4 smokeAt(float2 world,constant float4 *cells,constant WeatherUniforms &u) {
      if(u.atmosphere.x<3)return float4(0,0,1,0);
      float2 g=clamp(world/u.atmosphere.z,float2(0),u.atmosphere.xy-1.001);
      int2 a=int2(g);float2 f=fract(g);int w=int(u.atmosphere.x);
      return mix(mix(cells[a.y*w+a.x],cells[a.y*w+a.x+1],f.x),mix(cells[(a.y+1)*w+a.x],cells[(a.y+1)*w+a.x+1],f.x),f.y);
  }
  static float volumeNoise(float3 p) {
      float a=weatherNoise(p.xy+float2(p.z*0.73,p.z*0.41));
      float b=weatherNoise(p.yz*2.13+float2(p.x*0.21,p.x*0.37));
      return a*0.68+b*0.32;
  }
  static float cloudCoverage(float x,constant WeatherUniforms &u) {
      if(u.climate.w<0.5)return 1.0;
      float patch=weatherNoise(float2(x*0.0018-u.details.w,1.7));
      return smoothstep(u.climate.x-0.012,u.climate.x+0.012,patch);
  }
  static float4 weatherInk(float3 color,float light,float shadow) {
      light=saturate(light); shadow=saturate(shadow);
      return float4(color*light+float3(0.09,0.14,0.20)*shadow*(1.0-light),light+shadow*(1.0-light));
  }
  static float2 blobWave(float phase) {
      float2 wave=1.0-4.0*abs(fract(float2(phase,phase+0.25))-0.5);
      return wave*(1.5-0.5*wave*wave);
  }
  static float3 liquidKernel(float2 delta,float h,float4 lobes,float2 axis,float strain) {
      float2 perpendicular=float2(-axis.y,axis.x);
      float2 p=delta/h;
      // A moving packet narrows across its flow; low-frequency lobes make the
      // merged fluid asymmetric without a noisy texture or per-pixel trig.
      p+=perpendicular*dot(p,perpendicular)*strain;
      float x=p.x,y=p.y,r2=dot(p,p);
      if(r2>=1.0)return float3(0);
      float2 h2=float2(x*x-y*y,2*x*y);
      float2 h3=float2(x*(x*x-3*y*y),y*(3*x*x-y*y));
      float2 h4=float2(h2.x*h2.x-h2.y*h2.y,2*h2.x*h2.y);
      float2 l4=float2(lobes.y,-lobes.x);
      float modulation=1+0.32*dot(h2,lobes.xy)+0.60*dot(h3,lobes.zw)+0.26*dot(h4,l4);
      float base=1-r2,q=max(0.0,base*modulation);
      float2 dm=float2(
        0.32*(2*x*lobes.x+2*y*lobes.y)+0.60*(3*(x*x-y*y)*lobes.z+6*x*y*lobes.w),
        0.32*(-2*y*lobes.x+2*x*lobes.y)+0.60*(-6*x*y*lobes.z+3*(x*x-y*y)*lobes.w));
      dm+=1.04*float2(h3.x*l4.x+h3.y*l4.y,-h3.y*l4.x+h3.x*l4.y);
      float2 gradient=(-2*p*modulation+base*dm)*(3*q*q);
      gradient=(gradient+perpendicular*dot(gradient,perpendicular)*strain)/h;
      return float3(q*q*q,gradient);
  }
  static float foamAt(float2 world,float amount,float time) {
      // Aeration follows physical contact; white coverage has no wallpaper/noise texture.
      return smoothstep(0.08,0.55,amount);
  }
  static float birdSegment(float2 p,float2 a,float2 b,float ra,float rb) {
      float2 d=b-a;float t=clamp(dot(p-a,d)/max(dot(d,d),0.00001),0.0,1.0);
      return mix(ra,rb,t)-length(p-a-d*t);
  }
  static float birdWing(float2 p,float2 root,float2 bend,float2 tip,float width) {
      float shape=-2;
      float2 previous=root;
      for(int k=1;k<=5;k++) {
          float t=float(k)/5.0;float2 next=(1-t)*(1-t)*root+2*(1-t)*t*bend+t*t*tip;
          float ra=width*pow(1-(t-0.2),0.65),rb=width*pow(max(0.0,1-t),0.65)+0.005;
          shape=max(shape,birdSegment(p,previous,next,ra,rb));previous=next;
      }
      return shape;
  }
  static float weatherDepth(WeatherParticle p, float along) {
      float seed = fract(abs(p.motion.z));
      switch (int(p.motion.w)) {
      case 2: return p.life.z > 0.5 ? 0.25 + seed * 0.31 : 0.79 + seed * 0.16;
      case 7: return p.life.z > 0.5 ? 0.36 + seed * 0.16 : 0.92;
      case 8: return 0.19;
      case 11: return mix(p.life.z, p.life.w, along);
      case 12: case 15: return 0.20 + seed * 0.16;
      case 13: return mix(0.60 + seed * 0.38, 1.0, p.life.z);
      case 14: return p.life.w > 0.5 ? 1.0 : 0.24 + seed * 0.42;
      case 16: case 17: case 18: return 0.23;
      case 5: case 6: case 9: case 10: return 1.0;
      default: return 0.27 + seed * 0.73;
      }
  }

  vertex WeatherOut weatherVertex(uint id [[vertex_id]],uint instance [[instance_id]],
      constant WeatherParticle *particles [[buffer(0)]],constant WeatherUniforms &u [[buffer(1)]],constant float4 *covered [[buffer(2)]]) {
      WeatherParticle p=particles[instance]; float2 uv=float2(id&1,id>>1); float2 q=(uv-0.5)*p.rect.zw;
      float depth = u.viewport.w > 0.0 ? weatherDepth(p, uv.y) : 1.0;
      if (p.motion.w < 2.0 || p.motion.w == 3.0 || p.motion.w == 4.0 || p.motion.w == 13.0 || p.motion.w == 14.0) {
          q *= mix(1.0, mix(0.77, 1.06, depth), u.viewport.w);
      }
      bool streak=p.motion.w<0.5 || (p.motion.w>4.5 && p.motion.w<6.5) || (p.motion.w>7.5 && p.motion.w<8.5) || (p.motion.w>10.5 && p.motion.w<11.5) || (p.motion.w==18.0 && p.life.z<0.5);
      if(p.motion.w==13.0) {float a=p.life.w; q=float2(cos(a)*q.x-sin(a)*q.y,sin(a)*q.x+cos(a)*q.y);}
      if(streak) {float2 axis=normalize(p.motion.xy+float2(0,-0.001));q=float2(-axis.y,axis.x)*q.x+axis*q.y;}
      float2 world=p.rect.xy+q;
      if(p.motion.w==9.0) {
          float reach=max(1.65,p.rect.z*2.2);
          float2 flow=p.motion.z<0 ? p.motion.xy*0.008 : float2(0);
          flow*=min(1.0,6.0/max(0.001,length(flow)));
          world=p.rect.xy+(uv-0.5)*(reach*2.0+abs(flow));
      }
      WeatherOut out;out.sampleIndex=instance;out.fluid=p.rect;
      out.flow=p.motion.w==9 && p.motion.z<0 ? p.motion.xy*0.008 : float2(0);
      out.flow*=min(1.0,6.0/max(0.001,length(out.flow)));out.neighbour=p.color;
      out.position=float4(world/u.viewSize*2.0-1.0,0,1);out.uv=uv;out.world=world;
      float fade=smoothstep(0.0,0.5,p.life.x)*smoothstep(0.0,0.8,p.life.y-p.life.x);
      if(p.motion.w==2.0 && p.life.w>=0.5)
          fade=smoothstep(0.0,6.0,p.life.x)*smoothstep(0.0,9.0,p.life.y-p.life.x);
      if(p.motion.w<1.5 || p.motion.w==9.0)fade=1.0;
      if(p.motion.w==11.0)fade=pow(saturate(1.0-p.life.x/p.life.y),1.3);
      if(p.motion.w>4.5 && p.motion.w<6.5)fade=pow(saturate(1.0-p.life.x/max(p.life.y,0.01)),1.6);
      if(p.motion.w>=16.0 && p.motion.w<=18.0) {
          float t=saturate(p.life.x/max(p.life.y,0.01));
          fade=p.motion.w==18.0 ? pow(1-t,1.25) : smoothstep(0.0,0.08,p.life.x)*smoothstep(0.0,0.8,p.life.y-p.life.x);
          if(p.life.w>0.5)fade*=smoothstep(0.0,0.35,p.life.x);
      }
      out.color=float4(p.color.rgb*mix(float3(1),u.light.rgb,0.18),p.color.a*fade*u.opacity);
      out.fireworkShimmer=1.0;
      if(p.motion.w>=16.0 && p.motion.w<=18.0) {
          out.color.rgb=p.color.rgb;
          if(p.life.w<=0.5)out.fireworkShimmer=0.92+0.08*sin(p.life.x*13+p.motion.z*73);
      }
      if(p.motion.w==9.0) {
          float speed=length(p.motion.xy);
          out.uv=speed>1 ? p.motion.xy/speed : float2(1,0);
          out.fluid.w=min(0.35,speed/2200.0);
          float phase=abs(p.motion.z)*1.732+u.time*0.38;
          out.neighbour=float4(blobWave(phase)*(0.7+0.5*fract(abs(p.motion.z)*11.13)),
            blobWave(phase*0.73+0.19)*(0.35+0.65*fract(abs(p.motion.z)*3.713)));
      }
      // A whole quad inside a native window cannot contribute to the desktop.
      // Keep a conservative rounded-corner margin; partially exposed glow and
      // streaks keep their original full-resolution artwork.
      float2 extent=float2(length(p.rect.zw)*0.5);
      if(p.motion.w==9.0)extent=float2(max(1.65,p.rect.z*2.2))+abs(out.flow)*0.5;
      for(uint i=0;i<uint(u.viewport.z);i++) {
          if(all(p.rect.xy-extent>covered[i].xy+18.0) && all(p.rect.xy+extent<covered[i].zw-18.0)) {
              out.position=float4(2,2,0,1);break;
          }
      }
      out.wallpaperDepth=depth;
      out.seed=p.motion.z;out.kind=p.motion.w;out.life=p.life.xy;out.style=p.life.w;out.background=p.life.z;return out;
  }
  static float4 shadeWeather(WeatherOut in, constant WeatherUniforms &u, constant float4 *blockers,
                             constant float4 *smoke, constant float4 *windows, texture2d<float> scene,
                             constant float4 *liquid, float kind) {
      if(in.world.y>=u.screen.z)discard_fragment();
      if(kind==13.0 || kind==15.0 || (kind==2.0 && in.background>0.5) || (kind==7.0 && in.style<0.5)) {
          if(coversDesktopPoint(in.world,windows,uint(u.screen.w)))discard_fragment();
      }
      float2 p=in.uv*2.0-1.0;float radius=length(p);float alpha=in.color.a;float3 color=in.color.rgb;
      if(kind>=16.0 && kind<=18.0) {
          if(alpha==0.0)discard_fragment();
          float2 q=p*in.fluid.zw*0.5;
          float segment=kind==18.0 && in.background<0.5 ? max(0.0,(in.fluid.w-in.fluid.z)*0.5) : 0.0;
          float d2=q.x*q.x+pow(max(0.0,abs(q.y)-segment),2.0);
          float width=max(1.0,in.fluid.z);
          if(kind==18.0 && in.background>2.5) {
              float haze=exp(-dot(p,p)*4.8)*(1-smoothstep(0.6,1.0,radius));
              return float4(color*haze*alpha*0.6,haze*alpha*0.14);
          }
          // The outer part of the quad has exactly zero coverage. Skip three
          // exponentials and a blend there without truncating any visible glow.
          if(d2>=width*width*0.25)discard_fragment();
          float core=exp(-d2*1.25),corona=exp(-d2/3.5),halo=exp(-d2/(width*width*0.055));
          float edge=1-smoothstep(width*0.34,width*0.5,sqrt(d2));
          float3 hot=mix(color,float3(1,0.97,0.86),0.86);
          float3 light=(hot*core*1.8+color*(corona*0.55+halo*0.24))*alpha*edge*in.fireworkShimmer;
          float coverage=saturate((core*0.9+corona*0.26+halo*0.14)*alpha*edge);
          return float4(light,coverage);
      }
      if(kind==15.0) {
          // Continuous aerial scattering, kept entirely behind application windows.
          // Broad rolling density lowers contrast without a blur or screen capture.
          float4 flow=smokeAt(in.world,smoke,u);
          float2 q=in.world*float2(0.0035,0.007)-flow.xy*0.014+float2(-u.time*0.018,u.time*0.003);
          float broad=weatherNoise(q),detail=weatherNoise(q*2.07+float2(7.3,-u.time*0.005));
          float column=smoothstep(0.0,0.025,in.uv.y)*(1.0-smoothstep(0.25,1.0,in.uv.y));
          float density=(0.60+0.24*broad+0.16*detail)*column;
          float a=(1.0-exp(-density*(0.30+in.style)))*alpha;
          float3 tint=mix(float3(0.67,0.74,0.79),float3(0.91,0.94,0.96),0.45+broad*0.35+detail*0.20);
          return float4(tint*a,a);
      }
      if(kind<0.5) {
          float end=pow(saturate(1.0-abs(p.y)),0.35);float taper=0.4+0.6*in.uv.y;
          float edge=exp(-p.x*p.x*3.0)*end*taper;
          float core=exp(-p.x*p.x*32.0)*end*taper;
          return weatherInk(color,core*alpha,edge*alpha*0.45);
      }
      if(kind<1.5) {
          float hex=max(abs(p.y),abs(p.x)*0.866+abs(p.y)*0.5);
          float shape=1.0-smoothstep(0.67,1.0,hex);
          color*=0.66+0.34*saturate(0.5-p.x*0.4+p.y*0.4);
          color+=0.3*exp(-length(p-float2(-0.24,0.3))*8.0);
          return weatherInk(color,shape*alpha*0.88,shape*alpha*0.48);
      }
      if(kind==2.0 || kind==7.0 || kind==12.0) {
          bool bank=kind==7.0;bool cloud=kind==12.0;float shade=cloud?saturate(in.style):0.0;
          bool fog=!cloud && in.style<0.5;
          if(bank) for(int i=0;i<int(u.details.z);i++){float4 b=blockers[i];if(in.world.x>=b.x && in.world.x<=b.z && in.world.y>=b.y && in.world.y<=b.w)discard_fragment();}
          float4 flow=smokeAt(in.world,smoke,u);
          float2 advected=in.world*0.011-flow.xy*0.018+float2(-u.time*(0.018+u.climate.z*0.0005),in.seed*19.0);
          // All cloud scales follow the integrated prevailing wind. Multiplying
          // absolute time by the current gust made billows jump and reverse.
          if(cloud)advected=in.world*0.011-flow.xy*0.018+float2(-u.details.w*(0.011/0.0018),in.seed*19.0);
          if(fog)advected=in.world*float2(0.0065,0.010)-flow.xy*0.022+float2(-u.time*0.014,in.seed*19.0);
          float envelope;
          if(cloud) {
              float lower=0.12+weatherNoise(float2(in.world.x*0.009-u.details.w*5.0,7.3))*0.42;
              envelope=smoothstep(lower-0.16,lower+0.2,in.uv.y);
              envelope*=abs(in.background);
              envelope*=cloudCoverage(in.world.x,u);
          } else if(bank) {
              envelope=smoothstep(0.0,0.09,min(in.uv.x,1.0-in.uv.x))*smoothstep(0.0,0.11,in.uv.y)*(1.0-smoothstep(0.30,0.98,in.uv.y));
          } else { envelope=exp(-dot(p*float2(1,1.15),p*float2(1,1.15))*(fog?1.35:2.6)); }
          if(!cloud)envelope*=smoothstep(0.0,0.20,min(min(in.uv.x,1-in.uv.x),min(in.uv.y,1-in.uv.y)));
          if(envelope==0.0 || alpha==0.0)discard_fragment();
          if(fog) {
              // Fog is diffuse scattering through a continuous medium. Integrate
              // its optical depth directly instead of self-shadowing cloud billows.
              float coarse=volumeNoise(float3(advected,in.seed*8.0+u.time*0.006));
              float fine=weatherNoise(advected*1.73+float2(3.1,in.seed*7.0));
              float density=(0.45+coarse*0.35+fine*0.20)*envelope*mix(0.70,1.35,saturate(flow.z*1.6));
              float a=(1.0-exp(-density*2.2))*alpha;
              float3 tint=color*(0.84+coarse*0.12+fine*0.04);
              return float4(tint*a,a);
          }
          float transmittance=1;float3 scattering=0;
          // Integrate density along a short 3D ray, with light extinction within each billow.
          for(int sample=0;sample<6;sample++) {
              float z=(float(sample)+0.5)/6.0;
              float3 pos=float3(advected+float2(z*0.43,z*0.12),z*2.8+in.seed*8);
              float n=volumeNoise(pos);float shape=smoothstep(0.22,0.77,n);
              float density=shape*envelope*mix(0.18,1.0,saturate(flow.z*1.6))*(cloud?1.0:1.0+u.climate.y*0.25);
              float absorb=1.0-exp(-density*mix(0.39,0.83,shade));
              float lit=0.35+0.65*saturate(n*0.85+z*0.22);
              float3 tint=mix(mix(color*0.60,color,lit),mix(float3(0.10,0.12,0.16),float3(0.38,0.41,0.46),lit),shade);
              if(cloud)tint+=float3(0.48,0.55,0.72)*u.atmosphere.w*shade;
              scattering+=transmittance*absorb*tint;transmittance*=1.0-absorb;
          }
          float a=(1-transmittance)*alpha;
          float3 rgb=scattering*alpha;
          // A soft underside keeps pale smoke readable on white without a hard outline.
          return float4(rgb,a);
      }
      if(kind==13.0) {
          float flight=0.25+0.75*abs(sin(u.time*(8.0+in.seed*3)+in.seed*39));
          float flap=mix(flight,0.33+0.12*sin(u.time*1.7+in.seed*16),saturate(in.background));
          float2 q=p;q.x/=flap;
          float upper=1.0-length((abs(q)-float2(0.42,0.22))*float2(2.0,2.5));
          float lower=1.0-length((abs(q)-float2(0.3,-0.38))*float2(2.7,3.5));
          // Two scalloped pairs with dark borders, vein detail and pale margin spots.
          upper=1.0-length((float2(abs(q.x),q.y)-float2(0.43,0.22))*float2(2.0,2.5));
          lower=1.0-length((float2(abs(q.x),q.y)-float2(0.3,-0.38))*float2(2.7,3.5));
          float shape=max(upper,lower);float wings=smoothstep(-0.04,0.05,shape);
          float veins=pow(abs(sin(atan2(q.y,q.x)*6+in.seed*3)),12.0);
          color=mix(float3(0.13,0.11,0.10),color,smoothstep(0.04,0.22,shape));
          color*=1-veins*0.35;float body=exp(-q.x*q.x*350.0)*smoothstep(0.75,0.3,abs(q.y));
          float a=max(wings,body)*alpha;
          return float4(mix(color,float3(0.14,0.12,0.10),body)*a,a);
      }
      if(kind==14.0) {
          float facing=sign(in.background);float species=abs(in.background)-1;
          float2 q=p*float2(facing,1);
          bool perched=in.style>0.5;
          float flap=sin(u.time*(9.0+in.seed*2.5)+in.seed*37);
          bool swallow=species>2.5;
          float body=0.32-length((q-float2(0,-0.04))*float2(swallow?0.90:1.02,1.65));
          float head=(swallow?0.15:0.18)-length(q-float2(0.32,0.14));
          float tail=birdSegment(q,float2(-0.23,-0.02),float2(-0.74,swallow?-0.25:-0.10),0.12,0.012);
          if(swallow)tail=max(tail,birdSegment(q,float2(-0.24,-0.02),float2(-0.79,0.09),0.09,0.008));
          float wing;
          float2 root=float2(-0.04,0.09),bend,tip;
          if(perched) {
              wing=0.24-length((q-float2(-0.10,-0.01))*float2(0.9,1.7));
          } else {
              bend=float2(-0.32,0.18+flap*0.42);
              tip=float2(swallow?-0.86:-0.74,0.14+flap*(swallow?0.70:0.62));
              wing=birdWing(q,root,bend,tip,swallow?0.13:0.16);
              // Three tapered primaries fan from the wrist; no straight rectangular wing ends.
              for(int k=0;k<3;k++) {
                  float f=float(k);
                  float2 wrist=mix(bend,tip,0.55);
                  float2 feather=tip+float2(-0.03*f,-0.045*f*(flap>=0?1:-1));
                  wing=max(wing,birdSegment(q,wrist,feather,0.055-f*0.008,0.006));
              }
          }
          float beak=birdSegment(q,float2(0.44,0.12),float2(0.64,0.09),0.055,0.005);
          float feet=-1;
          if(perched) {
              feet=max(birdSegment(q,float2(0.08,-0.20),float2(0.13,-0.44),0.022,0.014),birdSegment(q,float2(-0.06,-0.20),float2(-0.10,-0.44),0.022,0.014));
              feet=max(feet,birdSegment(q,float2(-0.13,-0.44),float2(0.22,-0.44),0.015,0.012));
          }
          float shape=max(max(body,head),max(max(tail,wing),max(beak,feet)));
          float aa=max(fwidth(shape),0.009);float a=smoothstep(-aa,aa,shape)*alpha;
          float3 back=species<0.5?float3(0.44,0.32,0.22):species<1.5?float3(0.37,0.39,0.27):species<2.5?float3(0.30,0.48,0.57):float3(0.14,0.23,0.34);
          float3 belly=species<0.5?float3(0.78,0.71,0.56):species<1.5?float3(0.89,0.39,0.18):species<2.5?float3(0.84,0.83,0.43):float3(0.90,0.88,0.78);
          color=back;
          float chest=exp(-dot((q-float2(0.12,-0.12))*float2(3.7,6),(q-float2(0.12,-0.12))*float2(3.7,6)));
          color=mix(color,belly,chest);
          float brow=birdSegment(q,float2(0.20,0.21),float2(0.43,0.22),0.032,0.018);
          if(species<0.5)color=mix(color,float3(0.86,0.78,0.61),smoothstep(-0.01,0.015,brow));
          if(species>1.5 && species<2.5)color=mix(color,float3(0.24,0.44,0.63),smoothstep(0.15,0.26,q.y));
          float wingMask=smoothstep(-aa,aa,wing);
          color=mix(color,back*0.78,wingMask*0.65);
          float bars=pow(0.5+0.5*sin((q.x+q.y*0.4)*32),14.0)*wingMask;
          color+=float3(0.16,0.14,0.10)*bars*0.55;
          float eye=1-smoothstep(0.015,0.038,length(q-float2(0.36,0.17)));color=mix(color,float3(0.025),eye);
          color=mix(color,float3(0.20,0.16,0.11),smoothstep(-aa,aa,max(beak,feet)));
          return weatherInk(color,a,a*0.25);
      }
      if(kind==9.0 || kind==5.0) {
          float shape;
          if(kind==9.0) {
              float h=max(1.1,in.fluid.z*1.8)*1.35;
              float2 d=in.world-in.fluid.xy;
              float flow2=dot(in.flow,in.flow);
              if(flow2>0.001)d-=in.flow*clamp(dot(d,in.flow)/flow2,-0.5,0.5);
              float3 sample=liquidKernel(d,h,in.neighbour,in.uv,in.fluid.w);
              float density=sample.x;
              float2 gradient=sample.yz;
              for(uint k=0;k<8;k++) {
                  // Both contour builders emit real neighbours first.
                  float4 n=liquid[in.sampleIndex*8+k];if(n.w<0.5)break;
                  float nh=max(1.1,n.z*3.6)*1.35;float2 delta=in.world-n.xy;
                  if(flow2>0.001)delta-=in.flow*clamp(dot(delta,in.flow)/flow2,-0.5,0.5);
                  float3 neighbour=liquidKernel(delta,nh,in.neighbour,in.uv,in.fluid.w);
                  density+=neighbour.x;gradient+=neighbour.yz;
              }
              float aa=max(length(gradient)*length(dfdx(in.world))*0.7,0.08);
              shape=smoothstep(0.62-aa,0.62+aa,density);
              if(shape<0.005)discard_fragment();
              p=-gradient/max(0.3,length(gradient))*0.7*(1-smoothstep(0.8,2.4,density));
          } else {shape=1-smoothstep(0.70,1.05,radius);}
          float3 normal=float3(p*0.8,sqrt(max(0.0,1.0-dot(p,p)*0.64)));
          float2 uv=float2(in.world.x,u.screen.y-in.world.y)/u.screen.xy;
          uv+=normal.xy*float2(0.018,-0.03);
          uv=u.reflectionRect.xy+uv*u.reflectionRect.zw;
          constexpr sampler waterSample(coord::normalized,address::clamp_to_edge,filter::linear);
          float3 reflected=scene.sample(waterSample,uv).rgb;
          float fresnel=0.12+0.65*pow(1-normal.z,3.0);
          float glint=exp(-dot(p-float2(-0.28,0.3),p-float2(-0.28,0.3))*38.0);
          float3 water=mix(reflected,float3(0.12,0.21,0.28),0.12);
          water+=float3(0.7,0.87,1)*(glint*0.14+fresnel*0.16);
          float froth=foamAt(in.world,in.style,u.time);
          water=mix(water,float3(1.0),froth);
          float a=shape*mix(alpha*(0.72+fresnel*0.24),0.98*alpha,froth);
          return float4(water*a,a);
      }
      if(kind==11.0) {
          float end=1-smoothstep(0.9,1.0,abs(p.y));
          float glow=exp(-p.x*p.x*3.0)*0.42;float core=exp(-p.x*p.x*70.0);
          return float4((color*glow+float3(0.95,0.97,1)*core)*alpha*end,saturate((glow+core)*alpha*end));
      }
      if(kind<3.5) {
          float r2=dot(p,p);float sparkle=0.55+0.45*pow(0.5+0.5*sin(u.time*1.5+in.seed*49),2.0);
          float halo=exp(-r2*5.0);float core=exp(-r2*36.0);
          float cross=exp(-abs(p.x)*55.0-abs(p.y)*8.0)+exp(-abs(p.y)*55.0-abs(p.x)*8.0);
          return weatherInk(mix(color,float3(1,0.98,0.8),core),alpha*(core*0.9+halo*0.2+cross*0.15)*sparkle,halo*alpha*0.35);
      }
      if(kind<4.5) {
          float r2=dot(p,p);float pulse=0.68+0.32*sin(u.time*(1.1+in.seed*0.5)+in.seed*57.0);
          float cycle=u.time*(0.10+in.seed*0.07)+in.seed*37.0;float beat=fract(cycle);
          float dim=smoothstep(0.70,0.75,beat)*(1-smoothstep(0.83,0.90,beat));
          pulse*=1-dim*(0.85+0.15*sin(u.time*13+in.seed*11));
          float halo=exp(-r2*3.8)*0.3;float core=exp(-r2*65.0);
          float wing=exp(-dot((p-float2(0.22,0.05))*float2(5,12),(p-float2(0.22,0.05))*float2(5,12)))
              +exp(-dot((p+float2(0.22,-0.05))*float2(5,12),(p+float2(0.22,-0.05))*float2(5,12)));
          color=mix(color,float3(1,1,0.84),core);
          return weatherInk(color,alpha*(halo+core+wing*0.12)*pulse,alpha*exp(-r2*21.0)*0.6);
      }
      if(kind<6.5) {
          float curl=sin(p.y*3.0+in.seed*31.0+in.life.x*2.0)*0.13;
          float line=exp(-pow(p.x-curl,2.0)*16.0)*pow(saturate(1.0-abs(p.y)),0.3);
          return weatherInk(color,line*alpha*0.58,line*alpha*0.25);
      }
      // Slowly moving shafts of warm daylight, with suspended dust drawn in a separate small-particle pass.
      float shaft=exp(-p.x*p.x*5.5)*smoothstep(0.0,0.13,in.uv.y)*(1.0-smoothstep(0.7,1.0,in.uv.y));
      float striation=0.8+0.2*sin(p.x*17.0+in.seed*41.0+u.time*0.06);
      return weatherInk(color,shaft*alpha*striation,shaft*alpha*0.38);
  }

  fragment float4 weatherFragment(WeatherOut in [[stage_in]],constant WeatherUniforms &u [[buffer(1)]], constant float4 *blockers [[buffer(3)]],constant float4 *smoke [[buffer(4)]],constant float4 *windows [[buffer(5)]],texture2d<float> scene [[texture(0)]],constant float4 *liquid [[buffer(6)]]) {
      return shadeWeather(in,u,blockers,smoke,windows,scene,liquid,in.kind);
  }
  fragment float4 canopyFragment(WeatherOut in [[stage_in]],constant WeatherUniforms &u [[buffer(1)]], constant float4 *blockers [[buffer(3)]],constant float4 *smoke [[buffer(4)]],constant float4 *windows [[buffer(5)]],texture2d<float> scene [[texture(0)]],constant float4 *liquid [[buffer(6)]]) {
      return shadeWeather(in,u,blockers,smoke,windows,scene,liquid,12.0);
  }
  static float4 shadeDepthWeather(WeatherOut in, constant WeatherUniforms &u, constant float4 *blockers,
      constant float4 *smoke, constant float4 *windows, texture2d<float> scene, constant float4 *liquid,
      float4 mapping, texture2d<float> depth, float kind) {
      float feather = kind == 2.0 || kind == 7.0 || kind == 8.0 || kind == 12.0 || kind == 15.0 ? 0.12 : 0.045;
      float d = in.wallpaperDepth;
      if (u.viewport.w <= 0 || coversDesktopPoint(in.world, windows, uint(u.screen.w)))
          return shadeWeather(in,u,blockers,smoke,windows,scene,liquid,kind);
      float visible = wallpaperVisibility(depth, in.world, u.screen.xy, mapping, d, feather);
      float attenuation = mix(1.0, visible * mix(0.74, 1.0, d), u.viewport.w);
      if (attenuation < 0.002) discard_fragment();
      float4 ink = shadeWeather(in,u,blockers,smoke,windows,scene,liquid,kind);
      return float4(depthLight(ink.rgb, mix(1.0, d, u.viewport.w)), ink.a) * attenuation;
  }

  fragment float4 depthWeatherFragment(WeatherOut in [[stage_in]],constant WeatherUniforms &u [[buffer(1)]],
      constant float4 *blockers [[buffer(3)]],constant float4 *smoke [[buffer(4)]],constant float4 *windows [[buffer(5)]],
      texture2d<float> scene [[texture(0)]],constant float4 *liquid [[buffer(6)]],constant float4 &mapping [[buffer(7)]],
      texture2d<float> depth [[texture(1)]]) {
      return shadeDepthWeather(in,u,blockers,smoke,windows,scene,liquid,mapping,depth,in.kind);
  }

  fragment float4 depthCanopyFragment(WeatherOut in [[stage_in]],constant WeatherUniforms &u [[buffer(1)]],
      constant float4 *blockers [[buffer(3)]],constant float4 *smoke [[buffer(4)]],constant float4 *windows [[buffer(5)]],
      texture2d<float> scene [[texture(0)]],constant float4 *liquid [[buffer(6)]],constant float4 &mapping [[buffer(7)]],
      texture2d<float> depth [[texture(1)]]) {
      return shadeDepthWeather(in,u,blockers,smoke,windows,scene,liquid,mapping,depth,12.0);
  }
  vertex WaterOut waterVertex(uint id [[vertex_id]],constant WeatherUniforms &u [[buffer(1)]]) {
      float2 uv=float2(id&1,id>>1);WaterOut out;out.world=u.surface.xy+uv*u.surface.zw;
      out.position=float4((out.world-u.viewport.xy)/u.viewSize*2.0-1.0,0,1);return out;
  }
  static float waterHeight(constant float *h,int count,float column) {
      int i=min(count-2,int(column));float t=fract(column);
      float a=h[max(0,i-1)],b=h[i],c=h[i+1],d=h[min(count-1,i+2)];
      float result=0.5*((2*b)+(-a+c)*t+(2*a-5*b+4*c-d)*t*t+(-a+3*b-3*c+d)*t*t*t);
      return clamp(result,max(0.0,min(b,c)-0.2),max(b,c)+0.2);
  }
  struct WaterLight { float2 point; float radius; float strength; float3 color; };
  fragment float4 waterFragment(WaterOut in [[stage_in]],constant float *heights [[buffer(0)]],
      constant WeatherUniforms &u [[buffer(1)]],constant WaterRipple *ripples [[buffer(2)]],
      constant float4 *blockers [[buffer(3)]],constant WaterLight *lights [[buffer(7)]],
      texture2d<float> scene [[texture(0)]],texture2d<float> pointerImage [[texture(1)]]) {
      float2 world=round(in.world*256.0)/256.0;
      if(world.y>=u.screen.z)discard_fragment();
      for(int i=0;i<int(u.details.z);i++){float4 b=blockers[i];if(world.x>=b.x && world.x<=b.z && world.y>=b.y && world.y<=b.w)discard_fragment();}
      int count=int(u.details.x);float column=clamp((world.x-u.surface.x)/u.surface.z*(count-1),0.0,float(count-1)-0.0001);
      float depth=waterHeight(heights,count,column);
      if(u.surface.y>0.5){float edge=min(world.x-u.surface.x,u.surface.x+u.surface.z-world.x);depth*=smoothstep(0.0,10.0,edge);}
      if(distance(world,u.cursor.xy)<11.0)discard_fragment();
      float y=world.y-u.surface.y;
      float2 pixel=float2(length(dfdx(in.world)),length(dfdy(in.world)));
      float step=pixel.x*(count-1)/u.surface.z*0.5;
      float lo=waterHeight(heights,count,max(0.0,column-step));
      float hi=waterHeight(heights,count,min(float(count-1)-0.0001,column+step));
      if(u.surface.y>0.5) {
          lo*=smoothstep(0.0,10.0,min(world.x-pixel.x*0.5-u.surface.x,u.surface.x+u.surface.z-world.x+pixel.x*0.5));
          hi*=smoothstep(0.0,10.0,min(world.x+pixel.x*0.5-u.surface.x,u.surface.x+u.surface.z-world.x-pixel.x*0.5));
      }
      float aa=max(pixel.y+abs(hi-lo),0.45*pixel.y);
      float coverage=smoothstep(-aa,aa,depth-y)*smoothstep(0.0,0.35,depth);if(coverage<0.001)discard_fragment();
      float slope=(waterHeight(heights,count,min(float(count-1)-0.0001,column+0.6))-waterHeight(heights,count,max(0.0,column-0.6)))/4.8;
      float2 normal=float2(-slope,0.025*sin(world.x*0.032+u.time*1.4));float rings=0;
      for(int r=0;r<int(u.details.y);r++) {
          WaterRipple ripple=ripples[r];if(abs(ripple.point.y-u.surface.y)>4.0)continue;
          float2 d=float2(world.x-ripple.point.x,(y-depth*0.6)*2.8);
          float outer=ripple.age*95.0+128.0;
          if(dot(d,d)>outer*outer)continue;
          float radius=length(d);float travel=radius-ripple.age*95.0;
          if(abs(travel)*0.095+ripple.age*2.0>12.0)continue;
          float envelope=exp(-abs(travel)*0.095-ripple.age*2.4)*ripple.strength*smoothstep(0.015,0.12,ripple.age);float wave=cos(travel*0.29)*envelope;
          normal+=normalize(d+0.001)*wave*0.06;rings+=wave;
      }
      rings=rings/(1+abs(rings));
      // Orthographic desktop projected into a finite reflection band above the waterline.
      float horizon=u.surface.y+depth;
      float reach=min(420.0,max(24.0,u.screen.y-horizon));
      float reflectedY=horizon+(1.0-saturate(y/max(depth,0.1)))*reach;
      float2 reflectionUV=float2(world.x,u.screen.y-reflectedY)/u.screen.xy;
      reflectionUV+=clamp(normal,float2(-1),float2(1))*float2(3.0,2.0)/u.screen.xy;
      reflectionUV = u.reflectionRect.xy + reflectionUV*u.reflectionRect.zw;
      constexpr sampler linearSample(coord::normalized,address::clamp_to_edge,filter::linear);
      float3 reflected=scene.sample(linearSample,reflectionUV).rgb;
      reflected=reflected*0.6+scene.sample(linearSample,reflectionUV+float2(0.0012,0.0015)).rgb*0.2+scene.sample(linearSample,reflectionUV-float2(0.0012,0.0015)).rgb*0.2;
      float2 cursor=u.cursor.xy-float2(4,-8);
      float cursorHeight=u.pointer.y*0.5;
      float cursorTop=depth-saturate((cursor.y-horizon)/reach)*depth+u.pointer.w*0.5;
      float2 pointerUV=float2((world.x-cursor.x+u.pointer.z)/max(1.0,u.pointer.x),1.0-(cursorTop-y)/max(1.0,cursorHeight));
      if(all(pointerUV>=0.0) && all(pointerUV<=1.0) && u.pointer.x>0 && cursor.y>=u.surface.y-12 && cursor.y<=horizon+reach) {
          float4 mouse=pointerImage.sample(linearSample,pointerUV);
          reflected=mix(reflected,mouse.rgb,max(0.0,mouse.a)*0.82);
      }
      if(u.climate.w > 0.0) {
          // Project burst colour into the shallow water band and break it up
          // with the same normal already calculated for the surface ripples.
          float fraction=saturate(y/max(depth,0.1));
          float lightY=horizon+(1.0-fraction)*max(24.0,u.screen.y-horizon);
          float lightX=world.x+clamp(normal.x,-0.8,0.8)*15.0;
          float3 firework=0.0;
          for(uint i=0;i<uint(u.climate.w);i++) {
              WaterLight light=lights[i];
              float2 delta=(float2(lightX,lightY)-light.point)/float2(max(26.0,light.radius*0.55),max(62.0,light.radius*0.78));
              float falloff=saturate(1.0-dot(delta,delta));
              firework+=light.color*(falloff*falloff*light.strength);
          }
          float shimmer=0.7+0.16*sin(world.x*0.21+fraction*16.0+u.time*4.0)+0.14*rings;
          reflected+=firework*shimmer*0.70;
      }
      reflected = mix(reflected, reflected + float3(0.31,0.34,0.39), saturate(u.light.w-1));
      float fresnel=0.08+0.65*pow(saturate(1.0-y/max(depth,0.01)),3.0);
      float meniscus=exp(-abs(depth-y)*2.5);float darkLine=exp(-abs(depth-y-0.9)*3.2);
      float3 color=mix(float3(0.12,0.21,0.28),reflected,0.90+fresnel*0.08);
      color=mix(color,color*0.45,darkLine*0.3);
      color*=1.0-min(0.30,max(0.0,-rings)*0.16);
      color+=float3(0.7,0.87,1.0)*(meniscus*0.4+max(0.0,rings)*0.22);
      float froth=foamAt(world,u.climate.x*exp(-abs(world.x-u.climate.y)/max(1.0,u.climate.z)),u.time);
      color=mix(color,float3(1.0),froth);
      float alpha=coverage*(0.59+fresnel*0.22+meniscus*0.2+froth*0.1)*u.opacity;
      alpha=max(alpha,coverage*froth*0.98*u.opacity);
      return float4(color*alpha,alpha);
  }

  """
