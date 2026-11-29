import MetalKit

/// Each overlapping season keeps its own simulation and frame storage; Metal pipelines are shared.
final class SnowSceneRenderer {
  let simulation: SnowSimulation
  private let device: MTLDevice
  private let queue: MTLCommandQueue
  private let depthSpritePipeline: MTLRenderPipelineState?
  var wallpaperDepth: WallpaperDepth.Binding?
  var wallpaperBlend: Float = 0
  private let spritePipeline: MTLRenderPipelineState
  private let pilePipeline: MTLRenderPipelineState
  private let framesInFlight = 2
  private var spriteBuffers: [MTLBuffer] = []
  private var heightBuffers: [MTLBuffer] = []
  private var spriteCapacity = 0
  private var heightCapacity = 0
  private var slot = 0
  private var frameIndex = 0
  private var groundPiles: [PileLayer] = []
  private var preparedPiles: [PileLayer] = []
  private var preparedSpriteCount = 0
  private var frameUniforms = Uniforms(viewSize: .zero, scale: 1, time: 0, columnWidth: 1)
  var groundTop: Float {
    max(simulation.groundSpriteTop, groundPiles.map { $0.origin.y + $0.top + 2 }.max() ?? 0)
  }

  init(
    device: MTLDevice, queue: MTLCommandQueue, format: MTLPixelFormat, simulation: SnowSimulation,
    reusing: SnowSceneRenderer? = nil
  ) throws {
    self.device = device
    self.queue = queue
    self.simulation = simulation
    if let previous = reusing {
      spritePipeline = previous.spritePipeline
      depthSpritePipeline = previous.depthSpritePipeline
      pilePipeline = previous.pilePipeline
    } else {
      let library = try device.makeLibrary(source: shaderSource, options: nil)

      func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = format
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: descriptor)
      }

      spritePipeline = try pipeline("spriteVertex", "spriteFragment")
      depthSpritePipeline = try? pipeline("spriteVertex", "depthSpriteFragment")
      pilePipeline = try pipeline("pileVertex", "pileFragment")
    }
  }

  func encode(
    with encoder: MTLRenderCommandEncoder,
    ambient: (light: SIMD3<Float>, shadowTint: SIMD4<Float>, rim: SIMD4<Float>),
    scale: Float, time: Float, includeGround: Bool = true, drawContent: Bool = true
  ) {
    reserve(sprites: simulation.spriteCount, columns: simulation.columnCount)
    guard spriteBuffers.count == framesInFlight, heightBuffers.count == framesInFlight else {
      return
    }

    let index = slot % framesInFlight
    slot += 1
    let spriteBuffer = spriteBuffers[index]
    let heightBuffer = heightBuffers[index]
    let sprites = simulation.writeSprites(
      into: spriteBuffer.contents().bindMemory(to: Sprite.self, capacity: spriteCapacity),
      capacity: spriteCapacity
    )
    let piles = simulation.writeLayers(
      into: heightBuffer.contents().bindMemory(to: Float.self, capacity: heightCapacity),
      capacity: heightCapacity
    )

    var uniforms = Uniforms(
      viewSize: SIMD2(simulation.width, simulation.height),
      scale: scale,
      time: time,
      columnWidth: simulation.columnWidth,
      light: SIMD4(ambient.light, 1),
      shadowTint: ambient.shadowTint,
      rim: ambient.rim,
      shake: .zero
    )
    uniforms.autumn = simulation.autumn ? simulation.botanicalStyle : 0
    frameUniforms = uniforms
    groundPiles = piles.filter(\.isDock)
    preparedPiles = piles
    preparedSpriteCount = sprites
    frameIndex = index
    if drawContent { encodePrepared(with: encoder, includeGround: includeGround) }
  }

  /// The same uploaded frame can be placed behind native windows without
  /// stepping physics, repacking sprites or advancing the buffer ring twice.
  func encodePrepared(with encoder: MTLRenderCommandEncoder, includeGround: Bool = false, nativeBackground: Bool = false) {
    guard spriteBuffers.count == framesInFlight, heightBuffers.count == framesInFlight else { return }
    var uniforms = frameUniforms
    let uniformsLength = MemoryLayout<Uniforms>.stride
    drawPiles(preparedPiles.filter { includeGround || !$0.isDock }, with: encoder, uniforms: uniforms, heights: heightBuffers[frameIndex])
    let start = includeGround ? 0 : simulation.groundSpriteCount
    if preparedSpriteCount > start {
      if let wallpaperDepth, let depthSpritePipeline {
        var mapping = wallpaperDepth.coordinates
        uniforms.shake.w = wallpaperBlend
        let windows = nativeBackground ? [] : simulation.windowFrames.prefix(128)
        uniforms.occluderCount = Int32(windows.count)
        encoder.setRenderPipelineState(depthSpritePipeline)
        encoder.setFragmentTexture(wallpaperDepth.texture, index: 1)
        encoder.setFragmentBytes(&mapping, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
        if windows.isEmpty {
          var empty = SIMD4<Float>.zero
          encoder.setFragmentBytes(&empty, length: MemoryLayout<SIMD4<Float>>.stride, index: 4)
        } else {
          windows.withUnsafeBufferPointer {
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count * MemoryLayout<SIMD4<Float>>.stride, index: 4)
          }
        }
      } else {
        encoder.setRenderPipelineState(spritePipeline)
      }
      encoder.setVertexBuffer(spriteBuffers[frameIndex], offset: 0, index: 0)
      encoder.setVertexBytes(&uniforms, length: uniformsLength, index: 1)
      encoder.setFragmentBytes(&uniforms, length: uniformsLength, index: 1)
      encoder.drawPrimitives(type: .point, vertexStart: start, vertexCount: preparedSpriteCount - start)
    }

  }

  func encodeGround(with encoder: MTLRenderCommandEncoder, height: Float, scale: Float) {
    guard heightBuffers.count == 2, spriteBuffers.count == 2 else { return }
    var u = frameUniforms
    u.viewSize.y = height
    u.scale = scale
    drawPiles(groundPiles, with: encoder, uniforms: u, heights: heightBuffers[frameIndex])
    if simulation.groundSpriteCount > 0 {
      encoder.setRenderPipelineState(spritePipeline)
      encoder.setVertexBuffer(spriteBuffers[frameIndex], offset: 0, index: 0)
      encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
      encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
      encoder.drawPrimitives(
        type: .point, vertexStart: 0, vertexCount: simulation.groundSpriteCount)
    }
  }

  func releaseBuffers() {
    spriteBuffers.removeAll()
    heightBuffers.removeAll()
    groundPiles.removeAll()
    preparedPiles.removeAll(); preparedSpriteCount = 0
    spriteCapacity = 0
    heightCapacity = 0
  }

  private func drawPiles(
    _ piles: [PileLayer], with encoder: MTLRenderCommandEncoder, uniforms: Uniforms,
    heights: MTLBuffer
  ) {
    guard !piles.isEmpty else { return }
    var uniforms = uniforms
    let uniformsLength = MemoryLayout<Uniforms>.stride
    encoder.setRenderPipelineState(pilePipeline)
    for pile in piles {
      uniforms.columnCount = Int32(pile.count)
      uniforms.pileTop = pile.top + 2
      uniforms.pileBottom = pile.bottom
      uniforms.origin = pile.origin
      uniforms.shake.z = pile.drift
      uniforms.occluderCount = Int32(pile.occluders.count)
      var occluders = pile.occluders.isEmpty ? [SIMD4<Float>(repeating: 0)] : pile.occluders
      encoder.setVertexBytes(&uniforms, length: uniformsLength, index: 0)
      encoder.setFragmentBuffer(heights, offset: pile.offset * MemoryLayout<Float>.stride, index: 0)
      encoder.setFragmentBytes(&uniforms, length: uniformsLength, index: 1)
      encoder.setFragmentBytes(
        &occluders, length: occluders.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
      encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
  }

  private func reserve(sprites: Int, columns: Int) {
    if sprites > spriteCapacity || spriteBuffers.isEmpty {
      spriteCapacity = max(1024, sprites * 3 / 2)
      spriteBuffers = makeBuffers(length: spriteCapacity * MemoryLayout<Sprite>.stride)
    }
    if columns > heightCapacity || heightBuffers.isEmpty {
      heightCapacity = max(256, columns)
      heightBuffers = makeBuffers(length: heightCapacity * MemoryLayout<Float>.stride)
    }
  }

  private func makeBuffers(length: Int) -> [MTLBuffer] {
    (0..<framesInFlight).compactMap { _ in
      device.makeBuffer(length: length, options: [.storageModeShared, .cpuCacheModeWriteCombined])
    }
  }
}
