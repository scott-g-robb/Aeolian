import MetalKit

enum EnvironmentLayer: UInt32, CaseIterable {
  case mist, haze, shafts, moon, pollen, dust, bees, ladybirds, dragonflies, moths, fireflies
  case meteor, meteorShower, aurora, condensation, flash

  func count(saver: Bool) -> Int {
    let normal: Int = switch self {
    case .mist, .shafts: 3
    case .haze, .moon, .meteor, .flash: 1
    case .pollen: 26
    case .dust: 33
    case .bees, .ladybirds, .dragonflies, .moths: 5
    case .fireflies: 14
    case .meteorShower, .condensation: 12
    case .aurora: 2
    }
    return saver ? max(1, normal * 2 / 3) : normal
  }
}

struct AtmosphereLight {
  var point: SIMD2<Float>
  var radius: Float
  var strength: Float
  var color: SIMD3<Float>
}

final class EnvironmentRenderer {
  struct Uniforms {
    var viewport: SIMD4<Float>  // Width, height, elapsed time, menu-bar boundary.
    var motion: SIMD4<Float>    // Cursor and integrated wind travel.
    var sun: SIMD4<Float>       // Horizontal source, daylight, twilight, lunar phase.
    var moon: SIMD4<Float>      // Position, illuminated fraction, hemisphere.
    var event: SIMD4<Float>     // Age, duration, seed, intensity.
    var region = SIMD4<Float>.zero
    var color = SIMD4<Float>.zero
    var mapping = SIMD4<Float>(1, 1, 0, 0)
    var layer: UInt32 = 0
    var gain: Float = 0
    var depthBlend: Float = 0
    var seed: Float = 0
  }

  private let pipeline: MTLRenderPipelineState
  private let emptyDepth: MTLTexture
  var wallpaper: WallpaperDepth.Binding?
  var depthBlend: Float = 0

  init(device: MTLDevice, format: MTLPixelFormat) throws {
    let library = try device.makeLibrary(source: Self.source, options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "environmentVertex")
    descriptor.fragmentFunction = library.makeFunction(name: "environmentFragment")
    let color = descriptor.colorAttachments[0]!
    color.pixelFormat = format
    color.isBlendingEnabled = true
    color.sourceRGBBlendFactor = .one
    color.sourceAlphaBlendFactor = .one
    color.destinationRGBBlendFactor = .oneMinusSourceAlpha
    color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    let texture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
    #if arch(x86_64)
    texture.storageMode = device.hasUnifiedMemory ? .shared : .managed
    #endif
    guard let blank = device.makeTexture(descriptor: texture) else { throw RendererError.unavailable }
    var zero: UInt8 = 0
    blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 1)
    emptyDepth = blank
  }

  func encode(_ layer: EnvironmentLayer, gain: Float, with encoder: MTLRenderCommandEncoder,
    uniforms: Uniforms, saver: Bool) {
    guard gain > 0.003 else { return }
    var u = uniforms
    u.layer = layer.rawValue
    u.gain = gain
    if let wallpaper, layer != .condensation {
      u.mapping = wallpaper.coordinates
      u.depthBlend = depthBlend
    }
    encoder.setRenderPipelineState(pipeline)
    encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
    encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
    encoder.setFragmentTexture(wallpaper?.texture ?? emptyDepth, index: 1)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: layer.count(saver: saver))
  }

  static let source = """
  #include <metal_stdlib>
  using namespace metal;
  \(wallpaperDepthShader)
  struct Air {
      float4 viewport, motion, sun, moon, event, region, color, mapping;
      uint layer; float gain, depthBlend, seed;
  };
  struct AirOut {
      float4 position [[position]];
      float2 p, world;
      float4 traits [[flat]];
  };
  static float randomAir(float n) { return fract(sin(n*263.17+13.3)*43758.545); }
  static float noiseAir(float2 p) {
      float2 a = floor(p), f = fract(p);
      f *= f * (3.0-2.0*f);
      float n = dot(a, float2(1, 19));
      return mix(mix(randomAir(n),randomAir(n+1),f.x),mix(randomAir(n+19),randomAir(n+20),f.x),f.y);
  }
  static float2 rotateAir(float2 p,float a) {
      float s = sin(a), c = cos(a);
      return float2(c*p.x-s*p.y, s*p.x+c*p.y);
  }

  vertex AirOut environmentVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                   constant Air &u [[buffer(0)]]) {
      float2 p = float2(id&1,id>>1)*2.0-1.0;
      float n = float(instance) + float(u.layer)*29.0 + u.seed;
      float a = randomAir(n), b = randomAir(n+5.7), c = randomAir(n+8.2);
      float2 size = u.viewport.xy;
      float t = u.viewport.z;
      float travel = u.motion.z;
      float2 center = size*0.5, extent = size*0.5, quad = p;
      float depth = 0.27, opacity = 1.0, phase = t;
      switch (u.layer) {
      case 0: {
          float x = fract(a + (travel*0.045+t*(2.1+b))/size.x);
          center = float2((x*1.8-0.4)*size.x, (0.10+b*0.19)*size.y+sin(t*0.082+a*9)*10);
          extent = size*float2(0.40+0.19*c,0.08+0.08*b);
          depth = 0.38+0.29*a;
          break;
      }
      case 1:
          center = size*float2(0.50,0.47);
          extent = size*float2(0.57,0.33);
          depth = 0.43;
          break;
      case 2: {
          float x = u.sun.x + (a-0.5)*0.36;
          center = float2((x+0.5)*0.5*size.x, u.viewport.w*0.67);
          extent = float2(size.x*(0.04+0.055*b), size.y*0.44);
          quad = rotateAir(p * extent,(x-0.5)*0.90+(c-0.5)*0.2);
          depth = 0.35+0.16*c;
          break;
      }
      case 3:
          center = float2(u.moon.x, u.moon.y)*size;
          extent = float2(clamp(size.y*0.105,37.0,122.0));
          depth = 0.13;
          break;
      case 4: case 5: case 6: case 7: case 8: case 9: case 10: {
          bool airborne = u.layer <= 5;
          float2 wave = float2(sin(t*(0.41+b*1.22)+a*55.0),cos(t*(0.64+a)+b*42.0));
          float d = airborne ? 0.4+0.57*c : 0.68+0.31*c;
          float rate = airborne ? 6+b*11 : u.layer == 8 ? 37+a*30 : 11+b*16;
          float turn = u.layer == 8 ? 44 : 18;
          float x = fract(a + ((airborne ? 1.0 : 0.20)*travel + rate*t*(c > 0.5 ? 1 : -1))*d/size.x);
          center = float2(x*size.x, (0.12+0.65*b)*u.viewport.w) + wave*float2(turn,turn*0.65);
          float2 fromCursor = center-u.motion.xy;
          float radius = length(fromCursor);
          center += fromCursor/max(1.0,radius)*(1.0-smoothstep(4.0,85.0,radius))*(airborne ? 8.0 : 22.0);
          float scale = airborne ? 1.8+2.8*d : u.layer == 10 ? 6+6*d : 6+8*d;
          extent = float2(scale)*float2(1.0, airborne ? 0.92 : 0.86);
          if (!airborne && u.layer != 10) quad = rotateAir(p*extent,wave.x*0.75+(c>0.5 ? 1.0 : -1.0)*1.18);
          opacity = smoothstep(0.0,0.035,x)*(1.0-smoothstep(0.965,1.0,x));
          opacity *= 0.42+0.58*smoothstep(-0.55,0.8,sin(t*(0.11+b*0.28)+a*37));
          depth = d;
          break;
      }
      case 11: case 12: {
          float gate = u.layer == 11 ? 0.0 : a*max(0.0,u.event.y-2.1);
          float progress = (u.event.x-gate)/mix(0.65,1.65,b);
          opacity = smoothstep(0.0,0.15,progress)*(1.0-smoothstep(0.50,1.0,progress));
          float2 direction = normalize(float2(u.event.z<0.5 ? 1.0 : -1.0,-0.34-c*0.17));
          float reach = min(420.0,size.x*(0.19+b*0.10));
          center = size*float2(0.19+a*0.62,0.68+c*0.22)
                 + direction*(clamp(progress,0.0,1.0)-0.5)*reach;
          extent = float2(reach*(0.18+b*0.06),3.7);
          quad = float2(direction.x*p.x*extent.x-direction.y*p.y*extent.y,
                         direction.y*p.x*extent.x+direction.x*p.y*extent.y);
          depth = 0.12;
          break;
      }
      case 13:
          center = size*float2(0.5,0.72+a*0.14);
          extent = size*float2(0.52,0.26);
          depth = 0.15;
          break;
      case 14: {
          float w = max(0.0,u.region.z-u.region.x-135.0);
          float cycle = fract(t*(0.055+b*0.044)+c);
          float glide = smoothstep(0.25,0.96,cycle);
          center = float2(u.region.x+110.0+a*w+sin(glide*12+b*8)*2.0, u.region.w-6-b*9-glide*22);
          extent = float2(2.1+b*1.5,3.1+c*3+glide*3);
          opacity = smoothstep(0.0,0.15,cycle)*(1.0-smoothstep(0.80,1.0,cycle));
          depth = 1.0;
          break;
      }
      case 15:
          center = u.region.xy;
          extent = float2(u.region.z);
          depth = 1.0;
          break;
      }
      float2 world = center + ((u.layer==2 || u.layer==11 || u.layer==12
                  || (u.layer>=6 && u.layer<=9)) ? quad : p*extent);
      AirOut out;
      out.position = float4(world/size*2.0-1.0,0,1);
      out.p = p; out.world = world;
      out.traits = float4(depth,opacity,a,phase);
      return out;
  }
  static float ellipse(float2 p,float2 center,float2 radii) {
      return 1.0-smoothstep(0.78,1.03,length((p-center)/radii));
  }
  fragment float4 environmentFragment(AirOut in [[stage_in]],constant Air &u [[buffer(0)]],
                                        texture2d<float> depth [[texture(1)]]) {
      float2 p = in.p;
      if (in.world.y >= u.viewport.w || in.traits.y*u.gain < 0.001) discard_fragment();
      float visibility = u.depthBlend > 0 ? mix(1.0, wallpaperVisibility(depth, in.world, u.viewport.xy,
          u.mapping, in.traits.x, u.layer <= 2 || u.layer == 13 ? 0.12 : 0.04),u.depthBlend) : 1.0;
      if (visibility < 0.002) discard_fragment();
      float a = in.traits.z, t = in.traits.w;
      float alpha = 0;
      float3 ink = float3(1);
      switch (u.layer) {
      case 0: case 1: {
          float stretch = u.layer == 0 ? 3.1 : 1.1;
          float2 q = p*float2(stretch,1.6) + float2(t*0.030,a*29.0);
          float cloud = noiseAir(q)*0.72+noiseAir(q*2.04+11.0)*0.28;
          float curl = p.y+sin(p.x*3.2+t*0.09)*0.12+(cloud-0.5)*0.34;
          float envelope = pow(saturate(1-p.x*p.x),1.65)*exp(-curl*curl*3.9);
          alpha = envelope*cloud*(u.layer==0 ? 0.24 : 0.107);
          ink = mix(float3(0.57,0.67,0.77),float3(0.89,0.92,0.95),cloud*0.8+u.sun.y*0.2);
          break;
      }
      case 2: {
          float width = mix(0.12,0.69,(1-smoothstep(-0.88,0.94,p.y)));
          float fringe = exp(-pow(p.x/max(0.10,width),2.0)*2.2);
          float fingers = 0.53+0.47*noiseAir(float2(p.x*8.0+a*21,t*0.07));
          alpha = fringe*fingers*smoothstep(-1.0,0.35,p.y)*(1-smoothstep(0.83,1.0,p.y))*0.104;
          ink = mix(float3(0.92,0.95,1.0),float3(1.0,0.79,0.49),u.sun.z*0.84);
          break;
      }
      case 3: {
          float r = length(p), radius = 0.14;
          float2 sphere = p/radius;
          float phase = u.sun.w*6.2831853;
          float lit = -cos(phase)*sqrt(max(0.0,1.0-dot(sphere,sphere)))+sin(phase)*sphere.x*u.moon.w;
          float albedo = 0.75+0.25*noiseAir(p*44+7.6);
          float surface = (1-smoothstep(radius*0.92,radius*1.06,r))*smoothstep(-0.06,0.07,lit);
          alpha = surface*albedo*0.46 + exp(-r*r*8.5)*u.moon.z*0.105;
          ink = float3(0.72,0.83,1.0);
          break;
      }
      case 4: case 5: {
          float r = length(p*float2(u.layer==4 ? 1.1 : 0.82,1.2));
          float profile = exp(-r*r*(3.4+a*2.8))*(1-smoothstep(0.62,1.0,r));
          alpha = profile*(u.layer==4 ? 0.54 : 0.39);
          ink = mix(float3(0.70,0.57,0.31),float3(1.0,0.93,0.69),a);
          break;
      }
      case 6: case 7: case 8: case 9: {
          float beating = 0.30+0.67*abs(sin(t*(u.layer==8 ? 38.0 : 26.0)+a*50));
          float x = abs(p.x), y = p.y;
          float body = ellipse(p,float2(0,-0.03),float2(u.layer==8 ? 0.09 : 0.19,u.layer==8 ? 0.72 : 0.52));
          float head = ellipse(p,float2(0,0.47),float2(0.12,0.16));
          float wing = ellipse(float2(x,y+x*0.40),float2(0.43*beating,0.12),float2(0.45*beating,0.26));
          if (u.layer == 8) wing = max(wing,ellipse(float2(x,y+x*0.18),float2(0.39*beating,-0.11),float2(0.44*beating,0.13)));
          float shell = ellipse(p,float2(0,-0.03),float2(0.32,0.43));
          float spot = ellipse(float2(x,y),float2(0.17,0.02),float2(0.081,0.09));
          spot = max(spot, ellipse(float2(x,y),float2(0.13,-0.23),float2(0.079,0.081)));
          if (u.layer == 6) {
              float band = smoothstep(0.05,0.36,sin(p.y*26-0.4));
              ink = mix(float3(0.13,0.10,0.071),float3(0.96,0.68,0.19),band*body);
          } else if (u.layer == 7) {
              body = max(body,shell);
              ink = mix(float3(0.78,0.19,0.092),float3(0.17,0.12,0.11),max(head,spot+exp(-abs(p.x)*45)));
          } else {
              ink = u.layer == 8 ? float3(0.30,0.68,0.69) : float3(0.68,0.58,0.54);
          }
          ink = mix(float3(0.79,0.86,0.86),ink,saturate(body+head));
          alpha = max(wing*(u.layer==9 ? 0.67 : 0.46),max(body,head)*0.94);
          break;
      }
      case 10: {
          float pulse = pow(0.5+0.5*sin(t*(0.64+a*0.34)+a*71),4.0);
          float radius = dot(p,p);
          alpha = (exp(-radius*4.6)*0.40 + exp(-radius*46.0)*0.54)*pulse;
          ink = float3(0.91,1.0,0.48);
          break;
      }
      case 11: case 12: {
          float tip = 0.74, width = 0.11+0.20*smoothstep(-1.0,tip,p.x);
          float streak = exp(-pow(p.y/width,2.0))*smoothstep(-0.97,tip,p.x)*(1-smoothstep(tip,1.0,p.x));
          float core = exp(-dot(float2((p.x-tip)*8.0,p.y),float2((p.x-tip)*8.0,p.y))*17.0);
          alpha = streak*0.48+core*0.47;
          ink = mix(float3(0.54,0.77,0.98),float3(1.0,0.96,0.85),core);
          break;
      }
      case 13: {
          float flow = p.x*2.4 + t*0.085 + u.event.z*9.8+a;
          float fold = sin(flow*1.74+sin(flow*0.4))*0.20+sin(flow*3.15)*0.071;
          float h = p.y-fold;
          float folds = pow(noiseAir(float2(flow*3.8,t*0.046+a*4)),1.4);
          float curtain = exp(-h*h*(15.0+8*folds))*smoothstep(-1.0,0.22,h);
          float crown = exp(-pow((h-0.19)*4.0,2.0))*0.32;
          alpha = (curtain+crown)*folds*pow(saturate(1-p.x*p.x),0.65)*0.41;
          ink = mix(float3(0.28,0.88,0.65),float3(0.53,0.49,0.94),smoothstep(-0.06,0.27,h)*0.76);
          break;
      }
      case 14: {
          float2 q = p*float2(1.0,0.92)+float2(0.08,p.y*p.y*0.26);
          float r = length(q);
          float rim = exp(-pow((r-0.74)*10.0,2.0));
          float gleam = ellipse(p,float2(-0.26,0.36),float2(0.29,0.18));
          alpha = (rim*0.28+gleam*0.69+(1-smoothstep(0.0,0.80,r))*0.13)*(1-smoothstep(0.94,1.02,r));
          ink = mix(float3(0.44,0.58,0.68),float3(0.88,0.96,1.0),gleam+rim*0.32);
          break;
      }
      case 15: {
          float response = 0.76;
          if (u.depthBlend > 0) {
              float2 n = in.world/u.viewport.xy;
              float2 uv = float2(n.x,1.0-n.y)*u.mapping.xy+u.mapping.zw;
              constexpr sampler wall(coord::normalized,address::clamp_to_edge,filter::linear);
              float wallDepth = depth.sample(wall,uv).r;
              float contrast = abs(depth.sample(wall,uv+float2(0.005,0.002)).r-wallDepth);
              response = mix(response,0.45+wallDepth*0.44+contrast*1.8,u.depthBlend);
          }
          alpha = exp(-dot(p,p)*4.8)*(1-smoothstep(0.68,1.0,length(p)))*0.20*response;
          ink = u.color.rgb;
          break;
      }
      }
      alpha = min(0.99,alpha*u.gain*in.traits.y*visibility);
      if (alpha < 0.002) discard_fragment();
      return float4(ink*alpha,alpha);
  }
  """
}
