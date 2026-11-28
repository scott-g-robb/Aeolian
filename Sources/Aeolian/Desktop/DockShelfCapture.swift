import AppKit
import ScreenCaptureKit

struct DockShelfStability {
  private(set) var frame: CGRect?
  mutating func update(_ candidate: CGRect?, pointer: CGPoint) -> CGRect? {
    // Hover labels and magnified icons change the capture without moving the
    // supporting glass. Re-measure when the pointer has left the Dock.
    if let frame, frame.insetBy(dx:-40,dy:-100).contains(pointer) { return frame }
    if let old=frame, let candidate,
      abs(old.minX-candidate.minX)<2,abs(old.minY-candidate.minY)<2,
      abs(old.width-candidate.width)<3,abs(old.height-candidate.height)<3 {return old}
    frame=candidate;return frame
  }
  mutating func clear() {frame=nil}
}

/// Public, sandbox-compatible Dock geometry. Only the Dock application is
/// included, at one pixel per point. Pixels are discarded after measuring its
/// shelf; nothing is saved or transmitted. Never requests permission itself.
final class DockShelfCapture {
  private(set) var frame: CGRect?
  private(set) var isCapturing = false
  var failed: (Error) -> Void = { _ in }
  private var task: Task<Void, Never>?
  private var lastAttempt: CFTimeInterval = -100
  private var generation = 0
  private var reportedEmpty = false
  private var stability = DockShelfStability()
  private let hasScreenshotAccess: () -> Bool

  init(hasScreenshotAccess: @escaping () -> Bool = { ScreenshotAccess.shared.isGranted }) {
    self.hasScreenshotAccess = hasScreenshotAccess
  }

  deinit { task?.cancel() }

  func refresh(displayID: CGDirectDisplayID, now: CFTimeInterval, enabled: Bool) {
    guard enabled else { stop(); return }
    guard task == nil, now - lastAttempt >= 1 else { return }
    lastAttempt = now
    // Preflight is synchronous system IPC. Keep it off the display cadence,
    // including when permission is denied and no capture can begin.
    guard hasScreenshotAccess() else {
      stop()
      lastAttempt = now
      return
    }
    let token = generation
    isCapturing = true
    task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { if generation == token { task = nil; isCapturing = false } }
      do {
        let candidate = try await WeatherAttempt.run(timeout: 4) {
          try await Self.measure(displayID: displayID)
        }
        guard generation == token, !Task.isCancelled else { return }
        let mouse=NSEvent.mouseLocation
        let measured=stability.update(candidate,pointer:CGPoint(x:mouse.x,y:(NSScreen.screens.first?.frame.height ?? 0)-mouse.y))
        if measured == nil && !reportedEmpty {
          NSLog("Aeolian: public Dock capture found no visible bottom shelf")
          reportedEmpty = true
        } else if measured != nil { reportedEmpty = false }
        if frame != measured {
          if let measured {
            NSLog("Aeolian: public Dock shelf measured (%.0f by %.0f points)", measured.width, measured.height)
          }
          frame = measured
        }
      } catch {
        guard generation == token, !Task.isCancelled else { return }
        frame = nil
        lastAttempt = now + 9 // Back off; never repeatedly prompt or spin on an unavailable capture.
        failed(error)
      }
    }
  }

  func pause() {
    if task != nil {
      generation += 1
      task?.cancel()
      task = nil
      isCapturing = false
    }
    lastAttempt = -100
  }

  func stop() {
    guard task != nil || frame != nil else { return }
    pause()
    frame = nil
    stability.clear()
  }

  static func measure(displayID: CGDirectDisplayID) async throws -> CGRect? {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = content.displays.first(where: { $0.displayID == displayID }),
      let dock = content.applications.first(where: { $0.bundleIdentifier == "com.apple.dock" })
    else { return nil }
    let config = SCStreamConfiguration()
    let bandHeight = min(320, Int(display.frame.height))
    let bandTop = display.frame.height - CGFloat(bandHeight)
    config.width = max(1, Int(display.frame.width)); config.height = max(1, bandHeight)
    config.sourceRect = CGRect(x: 0, y: bandTop, width: display.frame.width, height: CGFloat(bandHeight))
    config.capturesAudio = false; config.showsCursor = false; config.ignoreShadowsDisplay = true
    // ScreenCaptureKit defaults to clear. Its backgroundColor property is an
    // unretained CGColorRef, so assigning a temporary color would dangle.
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(display: display, including: [dock], exceptingWindows: []),
      configuration: config)
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let converted = pixels.withUnsafeMutableBytes { data -> Bool in
      guard let context = CGContext(data: data.baseAddress, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    guard converted else { return nil }
    return bottomShelf(rgba: pixels, width: image.width, height: image.height).map {
      $0.offsetBy(dx: display.frame.minX, dy: display.frame.minY + bandTop)
    }
  }

  /// Find the continuous glass shelf, rather than the disjoint icons or their
  /// hover labels. Transparent/hidden Docks and side Docks have no bottom shelf.
  static func bottomShelf(rgba: [UInt8], width: Int, height: Int) -> CGRect? {
    guard width >= 40, height >= 20, rgba.count == width * height * 4 else { return nil }
    func longestRun(_ y: Int) -> Range<Int> {
      var best = 0..<0, start = 0
      for x in 0...width {
        if x == width || rgba[(y * width + x) * 4 + 3] <= 32 {
          if x - start > best.count { best = start..<x }
          start = x + 1
        }
      }
      return best
    }
    let sampleRows = max(0, height - 32)..<max(0, height - 7)
    guard let span = sampleRows.map(longestRun).max(by: { $0.count < $1.count }),
      span.count >= 40, span.lowerBound > 0, span.upperBound < width else { return nil }
    let center = (span.lowerBound + span.upperBound) / 2
    let minimum = Int(Double(span.count) * 0.78)
    var top: Int?, bottom: Int?
    for y in stride(from: height - 1, through: max(0, height - 320), by: -1) {
      let run = longestRun(y)
      if run.count >= minimum && run.contains(center) {
        if bottom == nil { bottom = y + 1 }
        top = y
      } else if top != nil { break }
    }
    guard let top, let bottom, bottom >= height - 16, bottom - top >= 10, bottom - top <= 280 else { return nil }
    return CGRect(x: span.lowerBound, y: top + 1, width: span.count, height: bottom - top - 1)
  }
}
