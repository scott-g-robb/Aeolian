import MetalKit

struct WindowFrostHover {
  private struct Fade {
    let start: Float
    let target: Float
    let began: Double
    let duration: Double

    func opacity(at now: Double) -> Float {
      let t = Float(min(1, max(0, (now - began) / duration)))
      return start + (target - start) * t * t * (3 - 2 * t)
    }
  }

  private var hovered: UInt32?
  private var fades: [UInt32: Fade] = [:]

  @discardableResult mutating func update(_ id: UInt32?, at now: Double) -> Bool {
    guard id != hovered else { return false }
    fades = fades.filter { $0.key == hovered || $0.value.target == 0 || now < $0.value.began + $0.value.duration }
    if let hovered { fades[hovered] = Fade(start: opacity(for: hovered, at: now), target: 1, began: now, duration: 0.48) }
    if let id { fades[id] = Fade(start: opacity(for: id, at: now), target: 0, began: now, duration: 0.34) }
    hovered = id
    return true
  }

  func opacity(for id: UInt32, at now: Double) -> Float { fades[id]?.opacity(at: now) ?? 1 }
  func isAnimating(at now: Double) -> Bool { fades.values.contains { now < $0.began + $0.duration } }
}

/// Soft frost grows inward over the glass, leaving controls and the working
/// area clear. Its texture is static once formed and needs no desktop capture.
struct FrostState {
  private(set) var amount: Float = 0
  private var clearing: Float = 0
  var isRecovering: Bool { clearing > 0 }
  mutating func clear() { clearing = 4 }
  func isSettled(temperature: Float?, moisture: Float = 1) -> Bool {
    clearing == 0 && abs(amount-Self.target(temperature: temperature) * moisture) < 0.0003
  }
  static func target(temperature: Float?) -> Float {
    guard let temperature, temperature.isFinite, temperature <= 0 else { return 0 }
    return min(1, 0.22 + max(0, -temperature) * 0.065)
  }
  mutating func step(temperature: Float?, dt: Float, moisture: Float = 1) {
    let dissolving = clearing > 0
    clearing = max(0, clearing-dt)
    let target = dissolving ? 0 : Self.target(temperature: temperature) * moisture
    amount += (target-amount) * (1-exp(-dt/(dissolving ? 0.45 : target > amount ? 1.6 : 7)))
    if target == 0 && amount < 0.001 { amount = 0 }
  }
}

final class WindowFrost {
  private let pipeline: MTLRenderPipelineState
  private let glowPipeline: MTLRenderPipelineState
  struct Uniforms {
    var size: SIMD2<Float>
    var amount: Float
    var index: UInt32
    var frame: SIMD4<Float>
    var details: SIMD4<Float> // radius, stable seed, protect title-bar controls, reserved
  }
  init(device: MTLDevice, format: MTLPixelFormat) throws {
    let library = try device.makeLibrary(source: Self.source, options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "frostVertex")
    descriptor.fragmentFunction = library.makeFunction(name: "frostFragment")
    let colour = descriptor.colorAttachments[0]!
    colour.pixelFormat = format; colour.isBlendingEnabled = true
    colour.sourceRGBBlendFactor = .one; colour.sourceAlphaBlendFactor = .one
    colour.destinationRGBBlendFactor = .oneMinusSourceAlpha
    colour.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    descriptor.fragmentFunction = library.makeFunction(name: "fireworkEdgeFragment")
    glowPipeline = try device.makeRenderPipelineState(descriptor: descriptor)
  }

  func encode(with encoder: MTLRenderCommandEncoder, size: SIMD2<Float>, amount: Float,
    frames: [SIMD4<Float>], ids: [UInt32], radius: Float = 18, opacities: [Float] = [], protectsControls: Bool = true) {
    guard amount > 0.001, !frames.isEmpty else { return }
    encoder.setRenderPipelineState(pipeline)
    let frames = Array(frames.prefix(128))
    frames.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
    for (i, frame) in frames.enumerated() {
      let seed = i < ids.count ? ids[i] % 65521 : UInt32(i)
      var u = Uniforms(size: size, amount: amount * (i < opacities.count ? opacities[i] : 1), index: UInt32(i), frame: frame,
        details: SIMD4(radius, Float(seed), protectsControls ? 1 : 0, 0))
      encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
      encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
      encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,instanceCount:4)
    }
  }

  func encodeFireworkGlow(with encoder: MTLRenderCommandEncoder, size: SIMD2<Float>,
    frames: [SIMD4<Float>], opacities: [Float], lights: [AtmosphereLight]) {
    guard !frames.isEmpty, !lights.isEmpty else { return }
    encoder.setRenderPipelineState(glowPipeline)
    let frames = frames.prefix(128)
    frames.withUnsafeBufferPointer {
      encoder.setFragmentBytes($0.baseAddress!, length: $0.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
    }
    lights.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
    for (i, frame) in frames.enumerated() {
      let opacity = i < opacities.count ? opacities[i] : 1
      guard opacity > 0.001, lights.contains(where: { light in
        let nearest = SIMD2(min(frame.z, max(frame.x, light.point.x)), min(frame.w, max(frame.y, light.point.y)))
        return simd_distance_squared(nearest, light.point) < light.radius * light.radius
      }) else { continue }
      var u = Uniforms(size: size, amount: opacity, index: UInt32(i), frame: frame,
        details: SIMD4(18, 0, 0, Float(lights.count)))
      encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
      encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
      encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 4)
    }
  }

  static let source = """
  #include <metal_stdlib>
  using namespace metal;
  struct FrostUniforms { float2 size; float amount; uint index; float4 frame; float4 details; };
  struct FrostVertex { float4 position [[position]]; float2 point; };
  vertex FrostVertex frostVertex(uint id [[vertex_id]],uint side [[instance_id]], constant FrostUniforms &u [[buffer(0)]]) {
    float2 corner=float2(id&1,id>>1);
    float4 rect=u.frame;
    float band=min(max(28.0,u.details.x+1.0),min(rect.z-rect.x,rect.w-rect.y)*0.5);
    if(side==0)rect.z=rect.x+band;
    else if(side==1)rect.x=rect.z-band;
    else {rect.x+=band;rect.z-=band;if(side==2)rect.w=rect.y+band;else rect.y=rect.w-band;}
    float2 p=mix(rect.xy,rect.zw,corner);
    return {float4(p/u.size*2-1,0,1),p};
  }
  float frostDistance(float2 p,float4 rect,float radius) {
    float2 extent=(rect.zw-rect.xy)*0.5;
    float r=min(radius,min(extent.x,extent.y));
    float2 q=abs(p-(rect.xy+rect.zw)*0.5)-extent+r;
    return length(max(q,0.0))+min(max(q.x,q.y),0.0)-r;
  }
  struct WindowLight { float2 point; float radius; float strength; float3 color; };
  fragment float4 fireworkEdgeFragment(FrostVertex in [[stage_in]],constant FrostUniforms &u [[buffer(0)]],
    constant float4 *windows [[buffer(1)]],constant WindowLight *lights [[buffer(2)]]) {
    float d = -frostDistance(in.point,u.frame,u.details.x);
    if(d <= 0.0 || d >= 26.0) discard_fragment();
    for(uint i=0;i<u.index;i++) if(frostDistance(in.point,windows[i],18)<0.8) discard_fragment();
    float3 ink = 0;
    float total = 0;
    for(uint i=0;i<uint(u.details.w);i++) {
      WindowLight light = lights[i];
      float2 offset = (in.point-light.point)/max(1.0,light.radius);
      float r = dot(offset,offset);
      float energy = light.strength * exp(-r*2.7) * (1.0-smoothstep(0.42,1.0,r));
      ink += light.color * energy;
      total += energy;
    }
    float rim = exp(-pow((d-2.2)/2.8,2.0))*0.58;
    float feather = exp(-d*0.125)*0.58*(1.0-smoothstep(16.0,26.0,d));
    float alpha = min(0.82,u.amount * smoothstep(0.0,1.1,d)*(rim+feather)*(1.0-exp(-total*1.9)));
    if(alpha < 0.002) discard_fragment();
    return float4(ink/max(total,0.001)*alpha,alpha);
  }

  float frostNoise(float2 p) {
    float2 cell=floor(p),f=fract(p);
    f=f*f*(3-2*f);
    float4 h=float4(dot(cell,float2(127.1,311.7)),dot(cell+float2(1,0),float2(127.1,311.7)),
      dot(cell+float2(0,1),float2(127.1,311.7)),dot(cell+1,float2(127.1,311.7)));
    h=fract(sin(h)*43758.5453);
    return mix(mix(h.x,h.y,f.x),mix(h.z,h.w,f.x),f.y);
  }
  fragment float4 frostFragment(FrostVertex in [[stage_in]],constant FrostUniforms &u [[buffer(0)]],
    constant float4 *windows [[buffer(1)]]) {
    float d=frostDistance(in.point,u.frame,u.details.x);
    if(d>=0 || d < -26) return 0;
    for(uint i=0;i<u.index;i++) if(frostDistance(in.point,windows[i],18)<0.8) return 0;
    // Keep the frost continuous along the rim, with a shallower upper band
    // that leaves room for title-bar controls wherever the window places them.
    float upperBand=1.0-smoothstep(32.0,48.0,u.frame.w-in.point.y);
    float safe=u.details.z>0 ? 1.0-upperBand*smoothstep(7.0,12.0,-d) : 1.0;
    if(safe==0) return 0;
    float2 p=in.point-u.frame.xy+float2(u.details.y*0.37,u.details.y*0.19);
    float cloud=frostNoise(p*0.045)*0.65+frostNoise(p*0.11+13.7)*0.35;
    float grain=frostNoise(p*0.9);
    float depth=-d,reach=(7+17*u.amount)*(0.68+0.32*cloud);
    float feather=1-smoothstep(reach*0.25,reach,depth);
    float edge=smoothstep(0.0,1.2,depth);
    // Diffuse, powdery glass: no veins, cracks or drawn outlines.
    float body=(0.20+0.13*cloud+0.035*grain)*feather;
    float glow=0.075*exp(-pow((depth-2.0)/3.5,2.0));
    float alpha=min(0.38,u.amount*(body+glow)*edge*safe);
    float3 blue=mix(float3(0.40,0.66,0.89),float3(0.80,0.91,0.99),cloud*0.65+grain*0.15);
    return float4(blue*alpha,alpha);
  }
  """
}
