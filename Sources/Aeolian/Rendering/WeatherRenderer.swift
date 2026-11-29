import MetalKit
import CWeatherCore

struct WeatherUniforms {
  var viewSize: SIMD2<Float>
  var time: Float
  var opacity: Float
  var light: SIMD4<Float>
  var surface = SIMD4<Float>.zero
  var details = SIMD4<Float>.zero
  var cursor = SIMD4<Float>(-10_000, -10_000, 0, 0)
  var screen = SIMD4<Float>.zero
  var atmosphere = SIMD4<Float>.zero
  var pointer = SIMD4<Float>.zero
  var reflectionRect = SIMD4<Float>(0, 0, 1, 1)
  var viewport = SIMD4<Float>.zero
  var climate = SIMD4<Float>.zero
}

final class WeatherRenderer {
  let simulation: WeatherSimulation
  private let device: MTLDevice
  private let depthParticles: MTLRenderPipelineState?
  private let depthCanopy: MTLRenderPipelineState?
  var wallpaperDepth: WallpaperDepth.Binding?
  var wallpaperBlend: Float = 0
  var environmentGlow: Float = 0
  private let particles: MTLRenderPipelineState
  private let canopy: MTLRenderPipelineState?
  private let water: MTLRenderPipelineState
  private let fallback: MTLTexture
  private var smokeFrames: [MTLBuffer] = []
  private var gpuSmoke: GPUSmoke?
  private var smokePipelines: GPUSmoke.Pipelines?
  private var gpuSmokeUnavailable = false
  private var pointerTexture: MTLTexture?
  private var pointerInfo = SIMD4<Float>.zero
  private var pointerPixels: Data?
  private var pointerAt: Double = -1
  private var frames: [MTLBuffer] = []
  private var heightFrames: [MTLBuffer] = []
  private var liquidFrames: [MTLBuffer] = []
  private var liquidNeighbourCache:MTLBuffer?
  private let liquidPipelines: GPULiquidField.Pipelines?
  private var gpuLiquidField: GPULiquidField?
  var usesGPULiquidField = true
  var cullsNativeOccluded=true
  var usesCanopySpecialization = true
  private var capacity = 0
  private var heightCapacity = 0
  private var slot = 0
  private var frameIndex = 0
  private var atmosphereIndex = 0
  private var pools: [(surface: WaterSurface, offset: Int)] = []
  private var uniforms = WeatherUniforms(
    viewSize: .zero, time: 0, opacity: 1, light: SIMD4(repeating: 1))
  var contentTop: Float = .greatestFiniteMagnitude {
    didSet { simulation.skyCeiling = contentTop }
  }
  var reflectionRect = SIMD4<Float>(0, 0, 1, 1)
  var reflection: MTLTexture?
  var windowOccluders: [SIMD4<Float>] = []
  private var startedAt: Double = 0
  private var skyAgeOffset: Double?

  init(
    device: MTLDevice, format: MTLPixelFormat, size: SIMD2<Float>, reusing: WeatherRenderer? = nil,
    shaderSource: String = weatherShaderSource, seed: UInt64 = UInt64.random(in: 1...UInt64.max)
  ) throws {
    self.device = device
    simulation = WeatherSimulation(size: size, seed: seed)
    if let reusing {
      windowOccluders = reusing.windowOccluders
      particles = reusing.particles
      depthParticles = reusing.depthParticles
      depthCanopy = reusing.depthCanopy
      canopy = reusing.canopy
      water = reusing.water
      fallback = reusing.fallback
      smokePipelines = reusing.smokePipelines
      liquidPipelines = reusing.liquidPipelines
      return
    }
    let library = try device.makeLibrary(source: shaderSource + "\n" + liquidFieldShaderSource, options: nil)
    liquidPipelines = try? GPULiquidField.Pipelines(device: device, library: library)
    func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = library.makeFunction(name: vertex)
      guard let function = library.makeFunction(name: fragment) else { throw RendererError.unavailable }
      descriptor.fragmentFunction = function
      let attachment = descriptor.colorAttachments[0]!
      attachment.pixelFormat = format
      attachment.isBlendingEnabled = true
      attachment.sourceRGBBlendFactor = .one
      attachment.sourceAlphaBlendFactor = .one
      attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
      attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      return try device.makeRenderPipelineState(descriptor: descriptor)
    }
    particles = try pipeline("weatherVertex", "weatherFragment")
    depthParticles = try? pipeline("weatherVertex", "depthWeatherFragment")
    depthCanopy = try? pipeline("weatherVertex", "depthCanopyFragment")
    canopy = try? pipeline("weatherVertex", "canopyFragment")
    water = try pipeline("waterVertex", "waterFragment")
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .rgba8Unorm, width: 2, height: 64, mipmapped: false)
    descriptor.usage = .shaderRead
    guard let texture = device.makeTexture(descriptor: descriptor) else {
      throw RendererError.unavailable
    }
    var pixels: [UInt8] = []
    for y in 0..<64 {
      let t = Float(y) / 63
      for _ in 0..<2 {
        pixels += [UInt8(55 + 80 * t), UInt8(77 + 83 * t), UInt8(105 + 85 * t), 255]
      }
    }
    texture.replace(
      region: MTLRegionMake2D(0, 0, 2, 64), mipmapLevel: 0, withBytes: &pixels, bytesPerRow: 8)
    fallback = texture

  }

  static func entranceOpacity(age: Double, atmospheric: Bool) -> Float {
    let t = Float(min(1,max(0,age/(atmospheric ? 1.4:0.7))))
    return t*t*(3-2*t)
  }

  func setEffect(_ effect: WeatherEffect) {
    guard simulation.effect != effect else { return }
    simulation.setEffect(effect)
    startedAt = simulation.elapsed
    skyAgeOffset = nil
  }

  func inheritSky(from previous: WeatherRenderer) {
    if previous.simulation.sky.formation > 0 {
      let previousAge = previous.simulation.elapsed - previous.startedAt
      let age = previous.skyAgeOffset.map { previousAge + $0 }
        ?? min(1, max(0, previousAge / (previous.simulation.effect.hasBanks ? 1.4 : 0.7))) * 1.4
      skyAgeOffset = age - (simulation.elapsed - startedAt)
    }
    simulation.inheritSky(from: previous.simulation)
  }

  /// One upload for both overlays. All buffers are reused and protected by the parent renderer's semaphore.
  func encode(
    with encoder: MTLRenderCommandEncoder, light: SIMD3<Float>, includeGround: Bool = true
  ) {
    prepare(light: light)
    encodeWater(with: encoder, includeGround: includeGround)
    encodeAtmosphere(with: encoder, includeGround: includeGround)
  }

  func prepare(light: SIMD3<Float>, atmosphere: Bool = true, command: MTLCommandBuffer? = nil) {
    if simulation.smoke == nil && simulation.particleCount == 0 && simulation.decorations.isEmpty
      && (!simulation.effect.hasWater || !simulation.water.contains(where: { $0.top > 0.025 })) {
      pools.removeAll(keepingCapacity: true)
      gpuSmoke = nil
      return
    }
    if let smoke = simulation.smoke, let command, !gpuSmokeUnavailable {
      if gpuSmoke?.source !== smoke {
        do {
          let next = try GPUSmoke(device: device, source: smoke, reusing: smokePipelines)
          gpuSmoke = next
          smokePipelines = next.pipelines
        } catch {
          gpuSmokeUnavailable = true
          NSLog("Aeolian: GPU smoke unavailable: \(error)")
        }
      }
      gpuSmoke?.encode(into: command)
    } else if simulation.smoke == nil {
      gpuSmoke = nil
    }
    var bytes = 0
    pools.removeAll(keepingCapacity: true)
    if simulation.effect.hasWater && simulation.ownsWater {
      for pool in simulation.water where pool.top > 0.025 && !pool.isOccluded {
        pools.append((pool, bytes))
        bytes = (bytes + pool.heights.count * 4 + 255) & ~255
      }
    }
    let count = simulation.particleCount + simulation.decorations.count
    guard reserve(sprites: count, heightBytes: bytes) else { return }
    frameIndex = slot % 2
    slot += 1
    let buffer = frames[frameIndex]
    let uploadAtmosphere =
      atmosphere || simulation.decorations.contains { $0.motion.w == 7 && $0.life.z == 0 }
    if uploadAtmosphere {
      atmosphereIndex = frameIndex
      if simulation.particleCount > 0 {
        simulation.particles.withUnsafeBufferPointer { source in
          buffer.contents().copyMemory(
            from: source.baseAddress!,
            byteCount: source.count * MemoryLayout<WeatherParticle>.stride)
        }
      }
      if !simulation.decorations.isEmpty {
        simulation.decorations.withUnsafeBufferPointer { source in
          buffer.contents().advanced(
            by: simulation.particleCount * MemoryLayout<WeatherParticle>.stride
          )
          .copyMemory(
            from: source.baseAddress!,
            byteCount: source.count * MemoryLayout<WeatherParticle>.stride)
        }
      }
    }
    if simulation.effect.hasWater && simulation.particles.contains(where: { $0.motion.w == 9 }) {
      let gpuEncoded = usesGPULiquidField && uploadAtmosphere && command.map {
        gpuLiquidField?.encode(particles: buffer, count: simulation.particleCount,
          output: liquidFrames[frameIndex], command: $0, occluders:particlesBehindWindows && cullsNativeOccluded ? windowOccluders:[]) ?? false
      } == true
      if !gpuEncoded {
        if liquidNeighbourCache == nil {
          liquidNeighbourCache = device.makeBuffer(length: 4096*9*16, options: .storageModeShared)
        }
        simulation.particles.withUnsafeBufferPointer { source in
          sh_liquid_field(source.baseAddress,source.count,
            liquidFrames[frameIndex].contents().bindMemory(to:SIMD4<Float>.self,capacity:capacity*8),
            liquidNeighbourCache?.contents().bindMemory(to:SIMD4<Float>.self,capacity:4096*9))
        }
      }
    }
    for (pool, offset) in pools {
      pool.heights.withUnsafeBufferPointer { source in
        heightFrames[frameIndex].contents().advanced(by: offset).copyMemory(
          from: source.baseAddress!, byteCount: source.count * 4)
      }
    }
    uniforms = WeatherUniforms(
      viewSize: simulation.size, time: simulation.time,
      opacity: Self.entranceOpacity(age: simulation.elapsed-startedAt, atmospheric: simulation.effect.hasBanks), light: SIMD4(light, 1 + environmentGlow)
    )
    uniforms.cursor = simulation.interaction
    uniforms.screen = SIMD4(
      simulation.size.x, simulation.size.y, min(contentTop, simulation.size.y), 0)
    if let smoke = simulation.smoke {
      let length = smoke.cells.count * MemoryLayout<SIMD4<Float>>.stride
      if gpuSmoke?.source !== smoke, smokeFrames.first?.length != length {
        smokeFrames = (0..<2).compactMap { _ in
          device.makeBuffer(length: length, options: .storageModeShared)
        }
      }
      if gpuSmoke?.source === smoke {
        uniforms.atmosphere = SIMD4(
          Float(smoke.columns), Float(smoke.rows), smoke.spacing, simulation.flash)
      } else if smokeFrames.count == 2 && uploadAtmosphere {
        smoke.cells.withUnsafeBytes {
          smokeFrames[frameIndex].contents().copyMemory(from: $0.baseAddress!, byteCount: length)
        }
        uniforms.atmosphere = SIMD4(
          Float(smoke.columns), Float(smoke.rows), smoke.spacing, simulation.flash)
      }
    }
    uniforms.reflectionRect = reflectionRect
    if simulation.effect.hasWater && !pools.isEmpty {
      updatePointer()
      uniforms.pointer = pointerInfo
    }

  }

  func encodeWater(
    with encoder: MTLRenderCommandEncoder, includeGround: Bool, viewport: CGRect? = nil,
    fireworkLights: ArraySlice<AtmosphereLight> = []
  ) {
    guard frames.count == 2 else { return }
    var u = uniforms
    if let viewport {
      u.viewSize = SIMD2(Float(viewport.width), Float(viewport.height))
      u.viewport = SIMD4(Float(viewport.minX), Float(viewport.minY), 0, 0)
    }
    for (pool, offset) in pools where includeGround || !pool.belowDock {
      drawPool(pool, offset: offset, encoder: encoder, uniforms: u, fireworkLights: fireworkLights)
    }
  }

  var particlesBehindWindows = false
  var quietForeground = false
  func inheritEntrance(from previous: WeatherRenderer) {
    startedAt = simulation.elapsed - (previous.simulation.elapsed-previous.startedAt)
  }
  enum AtmospherePlacement { case all, foreground, nativeBackground }
  private func isNativeAtmosphere(_ p: WeatherParticle) -> Bool {
    // All mist belongs behind native desktop objects, including its wisps.
    // A depth-specific cloud scene keeps new wisps behind maximized windows;
    // the outgoing scene preserves the depth of already visible wisps.
    (particlesBehindWindows && (p.motion.w == 0 || p.motion.w == 1 || p.motion.w == 2 || p.motion.w == 5 || p.motion.w == 9))
      || (quietForeground && (p.motion.w == 2 || p.motion.w == 4 || p.motion.w == 6 || p.motion.w == 13 || p.motion.w == 14))
      || simulation.effect == .mist || p.motion.w == 15 || p.motion.w == 12 || p.motion.w == 7
      || p.motion.w == 3 // Sunlit dust always belongs to the desktop, behind native windows.
      || p.motion.w == 16 || p.motion.w == 17 || p.motion.w == 18 // Fireworks and their ember wakes stay behind native objects.
      || (p.motion.w == 2 && p.life.z > 0.5)
  }
  var hasBackgroundAtmosphere: Bool {
    simulation.decorations.contains(where: isNativeAtmosphere)
      || simulation.particles.contains(where: isNativeAtmosphere)
  }
  var hasForegroundContent: Bool {
    if simulation.effect.hasWater { return true }
    if simulation.effect == .mist { return false }
    return simulation.particles.contains { !isNativeAtmosphere($0) }
      || simulation.decorations.contains { !isNativeAtmosphere($0) }
  }
  func encodeAtmosphere(with encoder: MTLRenderCommandEncoder, includeGround: Bool,
    placement: AtmospherePlacement = .all) {
    guard frames.count == 2 else { return }
    bindSmoke(encoder)
    drawDecorations(encoder: encoder, uniforms: uniforms, ground: includeGround ? nil : false, placement: placement)
    var particleUniforms = uniforms
    if simulation.effect == .mist { particleUniforms.opacity *= simulation.fogAmount }
    if simulation.effect == .fireworks {
      if placement != .foreground {drawSprites(encoder:encoder,uniforms:particleUniforms,start:0,count:simulation.particleCount,nativeOcclusion:placement == .nativeBackground)}
      return
    }
    let volumes = simulation.effect == .mist || simulation.effect == .clouds || particlesBehindWindows || quietForeground
      || simulation.particles.contains { $0.motion.w == 3 || $0.motion.w == 16 || $0.motion.w == 17 || $0.motion.w == 18 }
    if placement == .nativeBackground && !volumes { return }
    if placement == .all || !volumes {
      drawSprites(encoder: encoder, uniforms: particleUniforms, start: 0, count: simulation.particleCount)
      return
    }
    // Batch cloud ranges without copying particle storage or uploading a
    // second simulation buffer; mist goes entirely to the native background.
    var start: Int?
    for i in 0...simulation.particleCount {
      let include = i < simulation.particleCount
        && (isNativeAtmosphere(simulation.particles[i]) == (placement == .nativeBackground))
      if include && start == nil { start = i }
      if !include, let first = start {
        drawSprites(encoder: encoder, uniforms: particleUniforms, start: first, count: i-first,
          nativeOcclusion: placement == .nativeBackground)
        start = nil
      }
    }
  }

  private func bindSmoke(_ encoder: MTLRenderCommandEncoder) {
    if windowOccluders.isEmpty {
      var empty = SIMD4<Float>.zero
      encoder.setFragmentBytes(&empty, length: 16, index: 5)
      encoder.setVertexBytes(&empty,length:16,index:2)
    } else {
      windowOccluders.withUnsafeBytes {
        encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 5)
        encoder.setVertexBytes($0.baseAddress!,length:$0.count,index:2)
      }
    }
    if let gpuSmoke {
      encoder.setFragmentBuffer(gpuSmoke.cells, offset: 0, index: 4)
    } else if smokeFrames.count == 2 {
      encoder.setFragmentBuffer(smokeFrames[atmosphereIndex], offset: 0, index: 4)
    } else {
      var dummy = SIMD4<Float>(0, 0, 1, 0)
      encoder.setFragmentBytes(&dummy, length: 16, index: 4)
    }
  }

  func encodeGround(with encoder: MTLRenderCommandEncoder, height: Float, nativeFogBackground: Bool = false,
    fireworkLights: ArraySlice<AtmosphereLight> = []) {
    guard frames.count == 2 else { return }
    var u = uniforms
    u.viewSize.y = height
    bindSmoke(encoder)
    for (pool, offset) in pools where pool.belowDock {
      drawPool(pool, offset: offset, encoder: encoder, uniforms: u, fireworkLights: fireworkLights)
    }
    drawDecorations(encoder: encoder, uniforms: u, ground: true, placement: nativeFogBackground ? .foreground : .all)
  }

  private func drawPool(
    _ pool: WaterSurface, offset: Int, encoder: MTLRenderCommandEncoder, uniforms: WeatherUniforms,
    fireworkLights: ArraySlice<AtmosphereLight>
  ) {
    var u = uniforms
    u.surface = SIMD4(pool.origin.x, pool.origin.y, pool.width, pool.top + 2)
    let reflectedLights = fireworkLights.filter { light in
      let extent = max(26, light.radius * 0.55) + 12
      return light.point.y > pool.origin.y + pool.top && light.point.x + extent >= pool.origin.x
        && light.point.x - extent <= pool.origin.x + pool.width
    }
    u.climate = SIMD4(pool.foam, pool.foamCenter, pool.foamRadius, Float(reflectedLights.count))
    let relevant = simulation.ripples.filter { abs($0.point.y - pool.origin.y) < 4 }
    u.details = SIMD4(
      Float(pool.heights.count), Float(relevant.count), Float(min(128, pool.blockers.count)),
      reflection == nil ? 0 : 1)
    var rippleData = relevant.isEmpty ? [WaterRipple(point: .zero, age: 10, strength: 0)] : relevant
    var blockers = pool.blockers.isEmpty ? [SIMD4<Float>.zero] : Array(pool.blockers.prefix(128))
    encoder.setRenderPipelineState(water)
    encoder.setVertexBytes(&u, length: MemoryLayout<WeatherUniforms>.stride, index: 1)
    encoder.setFragmentBytes(&u, length: MemoryLayout<WeatherUniforms>.stride, index: 1)
    encoder.setFragmentBuffer(heightFrames[frameIndex], offset: offset, index: 0)
    encoder.setFragmentBytes(
      &rippleData, length: rippleData.count * MemoryLayout<WaterRipple>.stride, index: 2)
    encoder.setFragmentBytes(
      &blockers, length: blockers.count * MemoryLayout<SIMD4<Float>>.stride, index: 3)
    if reflectedLights.isEmpty {
      var empty = AtmosphereLight(point: .zero, radius: 0, strength: 0, color: .zero)
      encoder.setFragmentBytes(&empty, length: MemoryLayout<AtmosphereLight>.stride, index: 7)
    } else {
      reflectedLights.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 7) }
    }
    encoder.setFragmentTexture(reflection ?? fallback, index: 0)
    encoder.setFragmentTexture(pointerTexture ?? fallback, index: 1)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
  }

  private func drawDecorations(
    encoder: MTLRenderCommandEncoder, uniforms: WeatherUniforms, ground: Bool?,
    placement: AtmospherePlacement = .all
  ) {
    for (i, sprite) in simulation.decorations.enumerated() {
      if placement != .all && isNativeAtmosphere(sprite) != (placement == .nativeBackground) { continue }
      let isGround = sprite.motion.w == 7 && sprite.life.z == 0
      if let ground, ground != isGround { continue }
      var u = uniforms
      if sprite.motion.w == 12, let skyAgeOffset {
        u.opacity = Self.entranceOpacity(age: simulation.elapsed-startedAt+skyAgeOffset, atmospheric: true)
      }
      u.opacity *= Self.decorationOpacity(kind: sprite.motion.w, mist: simulation.effect == .mist,
        fog: simulation.fogAmount)
      var blockers = [SIMD4<Float>.zero]
      if placement != .nativeBackground, sprite.motion.w == 7,
        let bank = simulation.banks.first(where: { Float($0.id) == sprite.life.z })
      {
        u.details.z = Float(min(128, bank.blockers.count))
        if !bank.blockers.isEmpty { blockers = Array(bank.blockers.prefix(128)) }
      } else {
        u.details.z = 0
      }
      encoder.setFragmentBytes(
        &blockers, length: blockers.count * MemoryLayout<SIMD4<Float>>.stride, index: 3)
      drawSprites(
        encoder: encoder, uniforms: u, start: simulation.particleCount + i, count: 1,
        clearBlockers: false, nativeOcclusion: placement == .nativeBackground,
        onlyCanopy: sprite.motion.w == 12)
    }
  }

  static func decorationOpacity(kind: Float, mist: Bool, fog: Float) -> Float {
    // Sky clouds are independent of visibility. The broad veil already carries
    // its optical depth in vertex alpha; only billows/banks need the fog factor.
    mist && kind != 12 && kind != 15 ? fog : 1
  }

  private func drawSprites(
    encoder: MTLRenderCommandEncoder, uniforms: WeatherUniforms, start: Int, count: Int,
    clearBlockers: Bool = true, nativeOcclusion: Bool = false, onlyCanopy: Bool = false
  ) {
    guard count > 0 else { return }
    var u = uniforms
    u.details.w = simulation.sky.maskPhase
    u.screen.w = nativeOcclusion ? 0 : Float(windowOccluders.count)
    u.viewport.z = nativeOcclusion && cullsNativeOccluded ? Float(windowOccluders.count):0
    if simulation.dynamics != nil || simulation.scene.manualCloudCover != nil {
      u.climate = SIMD4(simulation.sky.threshold, simulation.dynamics?.haze ?? 0, simulation.wind, 1)
      u.details.w = simulation.sky.maskPhase
    }
    encoder.setFragmentTexture(reflection ?? fallback, index: 0)
    if let wallpaperDepth, let depthParticles {
      var mapping = wallpaperDepth.coordinates
      u.viewport.w = wallpaperBlend
      encoder.setRenderPipelineState(onlyCanopy && usesCanopySpecialization ? depthCanopy ?? depthParticles : depthParticles)
      encoder.setFragmentTexture(wallpaperDepth.texture, index: 1)
      encoder.setFragmentBytes(&mapping, length: MemoryLayout<SIMD4<Float>>.stride, index: 7)
    } else {
      encoder.setRenderPipelineState(onlyCanopy && usesCanopySpecialization ? canopy ?? particles : particles)
    }
    encoder.setVertexBuffer(frames[atmosphereIndex], offset: 0, index: 0)
    encoder.setFragmentBuffer(liquidFrames[atmosphereIndex],offset:0,index:6)
    encoder.setVertexBytes(&u, length: MemoryLayout<WeatherUniforms>.stride, index: 1)
    encoder.setFragmentBytes(&u, length: MemoryLayout<WeatherUniforms>.stride, index: 1)
    if clearBlockers {
      var dummy = SIMD4<Float>.zero
      encoder.setFragmentBytes(&dummy, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
    }
    encoder.drawPrimitives(
      type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count,
      baseInstance: start)
  }

  func releaseBuffers() {
    smokeFrames.removeAll()
    pointerTexture = nil
    pointerPixels = nil
    frames.removeAll()
    heightFrames.removeAll()
    liquidFrames.removeAll()
    liquidNeighbourCache=nil
    gpuLiquidField=nil
    pools.removeAll()
    capacity = 0
    heightCapacity = 0
  }

  private func updatePointer() {
    guard simulation.cursorEnabled else {return}
    // System cursor/image queries can block the render thread. Reuse the cached
    // reflection while interacting; refresh its appearance when movement settles.
    guard pointerTexture == nil || simulation.interaction.z<0.15 else {return}
    guard simulation.elapsed - pointerAt > 0.2 else { return }
    pointerAt = simulation.elapsed
    let cursor = NSCursor.currentSystem ?? .arrow
    var rect = CGRect(origin: .zero, size: cursor.image.size)
    guard let image = cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
      return
    }
    let info = SIMD4(
      Float(cursor.image.size.width), Float(cursor.image.size.height), Float(cursor.hotSpot.x),
      Float(cursor.hotSpot.y))
    guard let pixels = image.dataProvider?.data as Data?,
      pointerTexture == nil || pixels != pointerPixels || info != pointerInfo
    else { return }
    pointerPixels = pixels
    #if DEBUG
      if DebugMetrics.enabled { DebugMetrics.pointerUploads += 1 }
    #endif
    pointerTexture = try? MTKTextureLoader(device: device).newTexture(
      cgImage: image, options: [.SRGB: false, .origin: MTKTextureLoader.Origin.topLeft])
    pointerInfo = SIMD4(
      Float(cursor.image.size.width), Float(cursor.image.size.height), Float(cursor.hotSpot.x),
      Float(cursor.hotSpot.y))
  }

  private func reserve(sprites: Int, heightBytes: Int) -> Bool {
    if simulation.effect.hasWater && gpuLiquidField == nil, let liquidPipelines {
      gpuLiquidField = try? GPULiquidField(device: device, pipelines: liquidPipelines)
    }
    if frames.isEmpty || sprites > capacity {
      capacity = max(simulation.effect.hasWater ? 8320 : 256, sprites * 3 / 2)
      liquidFrames = (0..<2).compactMap { _ in
        guard let buffer=device.makeBuffer(length:capacity*8*16,options:.storageModeShared) else {return nil}
        buffer.contents().initializeMemory(as:UInt8.self,repeating:0,count:buffer.length)
        return buffer
      }
      frames = (0..<2).compactMap { _ in
        device.makeBuffer(
          length: capacity * MemoryLayout<WeatherParticle>.stride, options: .storageModeShared)
      }
    }
    if heightFrames.isEmpty || heightBytes > heightCapacity {
      heightCapacity = max(1024, heightBytes * 3 / 2)
      heightFrames = (0..<2).compactMap { _ in
        device.makeBuffer(length: heightCapacity, options: .storageModeShared)
      }
    }
    return frames.count == 2 && heightFrames.count == 2 && liquidFrames.count == 2
  }
}
