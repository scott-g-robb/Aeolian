import MetalKit

struct HeatState {
  static let threshold: Float = 28
  static let maximumTemperature: Float = 45
  private(set) var amount: Float = 0
  private var clearing: Float = 0
  var isRecovering: Bool { clearing > 0 }
  mutating func clear() { clearing = 4 }
  static func target(temperature: Float?) -> Float {
    guard let temperature, temperature.isFinite else { return 0 }
    let t = min(1, max(0, (temperature-threshold)/(maximumTemperature-threshold)))
    return t*t*(3-2*t)
  }
  mutating func step(temperature: Float?, dt: Float, permitted: Bool = true) {
    let dissolving = clearing > 0 || !permitted
    clearing = max(0, clearing-dt)
    let target = dissolving ? 0 : Self.target(temperature: temperature)
    amount += (target-amount)*(1-exp(-dt/(dissolving ? 0.45 : target > amount ? 3 : 5)))
    if target == 0 && amount < 0.001 { amount = 0 }
  }
}

/// Refract cached desktop pixels through a continuously rising displacement
/// field. The cache follows live geometry; the GPU animates between captures.
final class SurfaceHeat {
  struct Uniforms {
    var size: SIMD2<Float>
    var amount: Float
    var time: Float
    var frame: SIMD4<Float>
    var details: SIMD4<Float> // seed, window count, reserved
    var screen: SIMD4<Float> // full display size, source blend, source available
  }
  private let pipeline: MTLRenderPipelineState
  private let fallback: MTLTexture
  init(device: MTLDevice, format: MTLPixelFormat) throws {
    let texture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
    texture.storageMode = .shared; texture.usage = .shaderRead
    guard let fallback = device.makeTexture(descriptor: texture) else { throw RendererError.unavailable }
    var clear: UInt32 = 0
    fallback.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &clear, bytesPerRow: 4)
    self.fallback = fallback
    let library = try device.makeLibrary(source: Self.source, options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "heatVertex")
    descriptor.fragmentFunction = library.makeFunction(name: "heatFragment")
    let a = descriptor.colorAttachments[0]!
    a.pixelFormat = format; a.isBlendingEnabled = true
    a.sourceRGBBlendFactor = .one; a.sourceAlphaBlendFactor = .one
    a.destinationRGBBlendFactor = .oneMinusSourceAlpha; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
  }
  func encode(with encoder: MTLRenderCommandEncoder, size: SIMD2<Float>, amount: Float,
    time: Float, frames: [SIMD4<Float>], ids: [UInt32], occluders: [SIMD4<Float>], opacities: [Float] = [],
    background: MTLTexture? = nil, screenSize: SIMD2<Float>? = nil, sourceBlend: Float = 1) {
    guard amount > 0.001, !frames.isEmpty else { return }
    encoder.setRenderPipelineState(pipeline)
    encoder.setFragmentTexture(background ?? fallback, index: 0)
    let screen = screenSize ?? size
    var windows = Array(occluders.prefix(128))
    if windows.isEmpty { windows = [.zero] }
    windows.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
    for (i, frame) in frames.prefix(128).enumerated() {
      let opacity = i < opacities.count ? opacities[i] : 1
      let seed = Float(i < ids.count ? ids[i] % 65521 : UInt32(i))
      var u = Uniforms(size: size, amount: amount*opacity, time: time, frame: frame,
        details: SIMD4(seed, Float(min(128, occluders.count)), 0, 0),
        screen: SIMD4(screen.x, screen.y, sourceBlend, background != nil ? 1 : 0))
      encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
      encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
      encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
  }
  static let source = """
  #include <metal_stdlib>
  using namespace metal;
  struct HeatUniforms {float2 size;float amount,time;float4 frame,details,screen;};
  struct HeatVertex {float4 position [[position]];float2 point;};
  vertex HeatVertex heatVertex(uint id [[vertex_id]],constant HeatUniforms &u [[buffer(0)]]) {
    float2 q=float2(id&1,id>>1);
    float2 p=float2(mix(u.frame.x,u.frame.z,q.x),u.frame.w+0.8+q.y*(18+30*u.amount));
    return {float4(p/u.size*2-1,0,1),p};
  }
  float heatWindowDistance(float2 p,float4 r) {
    float2 h=(r.zw-r.xy)*0.5;
    float radius=min(18.0,min(h.x,h.y));
    float2 q=abs(p-(r.xy+r.zw)*0.5)-h+radius;
    return length(max(q,0.0))+min(max(q.x,q.y),0.0)-radius;
  }
  fragment float4 heatFragment(HeatVertex in [[stage_in]],constant HeatUniforms &u [[buffer(0)]],
    constant float4 *windows [[buffer(1)]],texture2d<float> desktop [[texture(0)]]) {
    for(uint i=0;i<uint(u.details.y);i++) if(heatWindowDistance(in.point,windows[i])<1) return 0;
    float y=in.point.y-u.frame.w,height=18+30*u.amount;
    float x=in.point.x-u.frame.x,seed=u.details.x*0.173;
    float speed=0.5+u.amount*0.6,t=u.time*speed;
    float bend=sin(x*0.019+seed-t*1.4)*2.2+sin(x*0.047-seed+t*0.7)*0.9;
    float rising=y+sin(x*0.033+seed)*2-t*11;
    float phase=rising*0.47+sin(x*0.027+seed+t)*1.8;
    float ribbon=sin(phase+bend*exp(-y/26));
    float envelope=sin(clamp(y/height,0.0,1.0)*M_PI_F);
    envelope*=exp(-y/height)*smoothstep(0.8,4.0,y);
    float edge=smoothstep(0.0,22.0,x)*smoothstep(0.0,22.0,u.frame.z-in.point.x);
    float patch=0.55+0.45*sin(x*0.011+seed+y*0.07-t*0.5);
    // Broad continuous eddies move real background detail by a few points.
    // Sampling and presentation both stay in display coordinates, including
    // when this is encoded into the short Dock strip.
    float2 displacement=float2(
      sin(x*0.035+y*0.13-t*1.9+seed)+0.42*sin(x*0.071-y*0.09+t*1.1),
      0.55*cos(x*0.024+y*0.12-t*1.6+seed));
    displacement*=(0.45+4.0*u.amount)*envelope;
    float2 samplePoint=in.point+displacement;
    float refraction=u.amount*0.98*envelope*edge*u.screen.z*u.screen.w;
    for(uint i=0;i<uint(u.details.y);i++) if(heatWindowDistance(samplePoint,windows[i])<1) refraction=0;
    constexpr sampler sceneSample(coord::normalized,address::clamp_to_edge,filter::linear);
    float2 uv=float2(samplePoint.x/u.screen.x,1-samplePoint.y/u.screen.y);
    float3 refracted=desktop.sample(sceneSample,uv).rgb;
    // Retain only a faint sheen; the displacement supplies the visible motion.
    float caustic=pow(abs(ribbon),9.0);
    float alpha=u.amount*(u.screen.w>0 ? 0.015:0.09)*caustic*envelope*edge*patch;
    float3 colour=ribbon>0 ? float3(1.0,0.91,0.72) : float3(0.12,0.16,0.19);
    return float4(refracted*refraction*(1-alpha)+colour*alpha,refraction*(1-alpha)+alpha);
  }
  """
}
