import AppKit
import MetalKit

/// Rasterize the app's existing autumn sprites once. Onboarding uses the exact
/// leafAt artwork, colours, stems and veins from the desktop Metal renderer.
enum OnboardingLeafArtwork {
  static let seeds: [Float] = [0.17, 0.29, 0.42, 0.61, 0.77, 0.91]
  static let images: [CGImage] = makeImages()
  private static func makeImages() -> [CGImage] {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return [] }
    do {
      let library = try device.makeLibrary(source: shaderSource, options: nil)
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = library.makeFunction(name: "spriteVertex")
      descriptor.fragmentFunction = library.makeFunction(name: "spriteFragment")
      let attachment = descriptor.colorAttachments[0]!
      attachment.pixelFormat = .rgba8Unorm
      let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
      let side = 128, width = side*seeds.count
      let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
        width: width, height: side, mipmapped: false)
      textureDescriptor.usage = [.renderTarget]; textureDescriptor.storageMode = .shared
      guard let texture = device.makeTexture(descriptor: textureDescriptor), let command = queue.makeCommandBuffer() else { return [] }
      let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = texture
      pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
      pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
      guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return [] }
      encoder.setRenderPipelineState(pipeline)
      let sprites = seeds.enumerated().map { index, seed in
        Sprite(position: SIMD2(Float(index*side+side/2), Float(side/2)), size: 112,
          alpha: 1, soft: 0, leaf: seed, flip: 1)
      }
      var uniforms = Uniforms(viewSize: SIMD2(Float(width), Float(side)), scale: 1, time: 0, columnWidth: 1)
      uniforms.autumn = 1
      sprites.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
      encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
      encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
      encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: sprites.count)
      encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
      guard command.error == nil else { return [] }
      var pixels = [UInt8](repeating: 0, count: width*side*4)
      pixels.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: width*4,
        from: MTLRegionMake2D(0, 0, width, side), mipmapLevel: 0) }
      guard let provider = CGDataProvider(data: Data(pixels) as CFData),
        let atlas = CGImage(width: width, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
          bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
          decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return [] }
      return seeds.indices.compactMap { atlas.cropping(to: CGRect(x: $0*side, y: 0, width: side, height: side)) }
    } catch {
      NSLog("Aeolian: onboarding leaf artwork unavailable: \(error)")
      return []
    }
  }
}
