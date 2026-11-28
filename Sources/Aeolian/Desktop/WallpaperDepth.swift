import AppKit
import CoreML
import ImageIO
import Metal
import UniformTypeIdentifiers
import VideoToolbox
import Vision

struct WallpaperFrameSource {
  let hasAccess: () -> Bool
  let capture: (CGDirectDisplayID, CGSize) async throws -> CVPixelBuffer?
  let estimateDepth: (CVPixelBuffer) async -> WallpaperDepth?

  static let desktop = Self(hasAccess: { ScreenshotAccess.shared.isGranted },
    capture: ScreenReflection.captureWallpaper,
    estimateDepth: { await WallpaperDepthService.shared.request($0) })
}

struct WallpaperPlacement: Equatable {
  var pixels: CGSize
  var scaling: NSImageScaling
  var clips: Bool

  func coordinates(image: CGSize) -> SIMD4<Float> {
    let x = pixels.width / max(1, image.width), y = pixels.height / max(1, image.height)
    let factor: CGFloat
    switch scaling {
    case .scaleAxesIndependently: return SIMD4(1, 1, 0, 0)
    case .scaleNone: factor = 1
    case .scaleProportionallyDown: factor = min(1, clips ? max(x, y) : min(x, y))
    default: factor = clips ? max(x, y) : min(x, y)
    }
    let u = Float(x / factor), v = Float(y / factor)
    return SIMD4(u, v, (1-u)/2, (1-v)/2)
  }
}

/// Inverse depth: 0 is distant sky and 1 is reserved for material attached to the desktop.
final class WallpaperDepth: Sendable {
  struct Binding {
    let texture: MTLTexture
    let coordinates: SIMD4<Float>
  }

  let width: Int, height: Int, imageSize: CGSize
  let pixels: [UInt8]

  init(width: Int, height: Int, imageSize: CGSize, pixels: [UInt8]) {
    self.width = width; self.height = height; self.imageSize = imageSize; self.pixels = pixels
  }

  func texture(device: MTLDevice) -> MTLTexture? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = .shaderRead
    // Managed textures make the one-time upload valid on discrete Intel GPUs as well.
    #if arch(x86_64)
    descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
    #endif
    guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
    pixels.withUnsafeBytes {
      texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
        withBytes: $0.baseAddress!, bytesPerRow: width)
    }
    return texture
  }

  static func fuse(_ depths: [Float], mask: [Float]?) -> [UInt8]? {
    let sample = stride(from: 0, to: depths.count, by: 8).map { depths[$0] }.filter(\.isFinite).sorted()
    guard !sample.isEmpty else { return nil }
    let floor = sample[sample.count * 2 / 100], ceiling = sample[sample.count * 98 / 100]
    let range = ceiling - floor
    guard range.isFinite, range > max(0.008, abs(ceiling) * 0.035) else { return nil }
    let foreground = mask.flatMap { $0.count == depths.count ? $0 : nil }
    return depths.enumerated().map { i, raw in
      guard raw.isFinite else { return 0 }
      let relative = min(1, max(0, (raw - floor) / range))
      let continuous = 0.045 + 0.81 * pow(relative, 1.24)
      // Preserve the continuous landscape. A subject mask refines the silhouette
      // only where the depth estimate also places that subject in the scene.
      let subject = (foreground?[i] ?? 0) * min(1, max(0, (relative - 0.28) / 0.34))
      return UInt8(min(244, max(0, (continuous + subject * max(0, 0.91 - continuous)) * 255)))
    }
  }
}

/// Model loading, use and caching are confined to the serial queue.
final class WallpaperDepthService: @unchecked Sendable {
  static let shared = WallpaperDepthService()
  private static let modelName = "DepthAnythingV2SmallF16P6"
  private let queue = DispatchQueue(label: "dev.grobb.Aeolian.wallpaper-depth", qos: .utility)
  private struct Key: Equatable {
    var url: URL
    var changed: Date?
    var bytes: Int?
    var inode: Int?
  }
  private var cache: [(Key, WallpaperDepth?)] = []
  private var model: VNCoreMLModel?
  private var temporaryModel: URL?
  private var modelUse = 0

  deinit {
    if let temporaryModel { try? FileManager.default.removeItem(at: temporaryModel) }
  }

  func request(_ path: URL, completion: @escaping (WallpaperDepth?) -> Void) {
    queue.async {
      let url = path.resolvingSymlinksInPath()
      let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
      let key = Key(url: url, changed: attributes?[.modificationDate] as? Date,
        bytes: attributes?[.size] as? Int, inode: attributes?[.systemFileNumber] as? Int)
      let result: WallpaperDepth?
      if let index = self.cache.firstIndex(where: { $0.0 == key }) {
        let entry = self.cache.remove(at: index)
        self.cache.append(entry)
        result = entry.1
      } else {
        result = autoreleasepool { try? self.analyzeFile(url) }
        self.releaseIdleModel()
        self.cache.removeAll { $0.0.url == url }
        self.cache.append((key, result))
        if self.cache.count > 12 { self.cache.removeFirst() }
      }
      DispatchQueue.main.async { completion(result) }
    }
  }

  func analyze(_ url: URL) throws -> WallpaperDepth? {
    try queue.sync { try analyzeFile(url) }
  }

  private func analyzeFile(_ url: URL) throws -> WallpaperDepth? {
    guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
      type.conforms(to: .image), !type.conforms(to: .gif),
      CGImageSourceGetCount(source) == 1,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = properties[kCGImagePropertyPixelWidth] as? Int,
      let h = properties[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0,
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 1300,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary)
    else { return nil }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    let imageSize = (5...8).contains(orientation) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    return try analyze(image, size: imageSize)
  }

  func request(_ frame: CVPixelBuffer) async -> WallpaperDepth? {
    var converted: CGImage?
    guard VTCreateCGImageFromCVPixelBuffer(frame, options: nil, imageOut: &converted) == noErr,
      let image = converted else { return nil }
    return await withCheckedContinuation { continuation in
      queue.async {
        let result: WallpaperDepth? = autoreleasepool {
          return try? self.analyze(image, size: CGSize(width: image.width, height: image.height))
        }
        self.releaseIdleModel()
        continuation.resume(returning: result)
      }
    }
  }

  private func analyze(_ image: CGImage, size: CGSize) throws -> WallpaperDepth? {
    guard let model = loadModel() else { return nil }
    let prediction = VNCoreMLRequest(model: model)
    prediction.imageCropAndScaleOption = .scaleFill
    let handler = VNImageRequestHandler(cgImage: image)
    try handler.perform([prediction])
    guard let depth = (prediction.results?.first as? VNPixelBufferObservation)?.pixelBuffer,
      CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_OneComponent16Half
    else { return nil }
    let width = CVPixelBufferGetWidth(depth), height = CVPixelBufferGetHeight(depth)
    let values = Self.samples(depth, width: width, height: height, UInt16.self, convert: Self.halfDepth)

    let foreground = VNGenerateForegroundInstanceMaskRequest()
    let mask: [Float]?
    if (try? handler.perform([foreground])) != nil,
      let observation = foreground.results?.first, !observation.allInstances.isEmpty,
      let buffer = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler),
      CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float
    {
      mask = Self.samples(buffer, width: width, height: height, Float.self) { min(1, max(0, $0)) }
    } else { mask = nil }

    guard let pixels = WallpaperDepth.fuse(values, mask: mask) else { return nil }
    return WallpaperDepth(width: width, height: height, imageSize: size, pixels: pixels)
  }

  private func loadModel() -> VNCoreMLModel? {
    if let model { return model }
    let compiled = Bundle.main.url(forResource: Self.modelName, withExtension: "mlmodelc")
    #if SWIFT_PACKAGE
    let package = Bundle.module.url(forResource: Self.modelName, withExtension: "mlpackage", subdirectory: "Models")
    #else
    let package: URL? = nil
    #endif
    if compiled == nil && temporaryModel == nil {
      temporaryModel = package.flatMap { try? MLModel.compileModel(at: $0) }
    }
    guard let url = compiled ?? temporaryModel else { return nil }
    let configuration = MLModelConfiguration()
    #if arch(arm64)
    configuration.computeUnits = .cpuAndNeuralEngine
    #else
    configuration.computeUnits = .cpuOnly
    #endif
    if let loaded = try? MLModel(contentsOf: url, configuration: configuration) {
      model = try? VNCoreMLModel(for: loaded)
    }
    return model
  }

  private func releaseIdleModel() {
    modelUse += 1
    let use = modelUse
    queue.asyncAfter(deadline: .now() + 20) { [weak self] in
      guard let self, modelUse == use else { return }
      model = nil
    }
  }

  // The model's image uses IEEE binary16 on both architectures. Swift's
  // Float16 type is unavailable in x86_64 macOS targets.
  private static func halfDepth(_ bits: UInt16) -> Float {
    let sign = UInt32(bits & 0x8000) << 16
    let exponent = UInt32(bits >> 10 & 31)
    let fraction = UInt32(bits & 1023)
    if exponent == 0 {
      return (sign == 0 ? 1 : -1) * Float(fraction) * 0x1p-24
    }
    return Float(bitPattern: sign | ((exponent == 31 ? 255 : exponent + 112) << 23) | (fraction << 13))
  }

  private static func samples<T>(
    _ buffer: CVPixelBuffer, width: Int, height: Int, _: T.Type, convert: (T) -> Float
  ) -> [Float] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
    let columns = CVPixelBufferGetWidth(buffer), rows = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    return (0..<height).flatMap { y in
      let row = base.advanced(by: min(rows - 1, (y * rows + rows / 2) / height) * stride)
        .assumingMemoryBound(to: T.self)
      return (0..<width).map { x in convert(row[min(columns - 1, (x * columns + columns / 2) / width)]) }
    }
  }
}

/// A small colour fingerprint detects a changed or moving native wallpaper
/// before a frame is eligible for inference. No pixels are saved to disk.
struct WallpaperSignature {
  private let aspect: Double
  private let cells: [SIMD3<Float>]
  init?(_ frame: CVPixelBuffer) {
    guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return nil }
    let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
    let row = CVPixelBufferGetBytesPerRow(frame)
    guard width >= 32, height >= 24 else { return nil }
    aspect = Double(width) / Double(height)
    cells = (0..<24).flatMap { y in (0..<32).map { x in
      var sum = SIMD3<Float>.zero
      for j in 0..<4 {
        for i in 0..<4 {
          let p = ((y * 4 + j) * height / 96) * row + ((x * 4 + i) * width / 128) * 4
          sum += SIMD3(Float(base[p]), Float(base[p+1]), Float(base[p+2]))
        }
      }
      return sum / (255 * 16)
    } }
  }

  func resembles(_ other: Self) -> Bool { matches(other, average: 0.012, local: 0.04) }
  func isStationary(comparedTo other: Self) -> Bool { matches(other, average: 0.006, local: 0.024) }

  private func matches(_ other: Self, average: Float, local: Float) -> Bool {
    guard abs(aspect - other.aspect) < 0.004 else { return false }
    var difference: Float = 0
    var changedCells = 0
    for (a, b) in zip(cells, other.cells) {
      let d = a - b
      let amount = (abs(d.x) + abs(d.y) + abs(d.z)) / 3
      difference += amount
      if amount > local { changedCells += 1 }
    }
    // A moving silhouette can misalign the mask while changing little of the display.
    return difference / Float(cells.count) < average && changedCells < 8
  }
}
