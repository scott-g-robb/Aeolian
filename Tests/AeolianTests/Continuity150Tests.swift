import AppKit
import ImageIO
import MetalKit
import UniformTypeIdentifiers
import XCTest
@testable import Aeolian

final class Continuity150Tests: XCTestCase {
  @MainActor func testQueuedMetalKitCallbacksNeverPullDrawablesFromANativeLinkedLayer() throws {
    _ = NSApplication.shared
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let view = MTKView(frame: CGRect(x: 0, y: 0, width: 240, height: 160), device: device)
    Renderer.fitDrawable(of: view)
    let renderer = try Renderer(device: device, pixelFormat: .bgra8Unorm,
      simulation: SnowSimulation(width: 240, height: 160, snowfall: .steady))
    view.delegate = renderer
    let clock = try XCTUnwrap(NativeFrameClock(view: view, renderer: renderer))
    defer { clock.invalidate(); view.delegate = nil }
    let elapsed = renderer.weather.elapsed
    for _ in 0..<3 { view.draw(); renderer.draw(in: view) }
    XCTAssertEqual(renderer.weather.elapsed, elapsed, "Unsolicited callbacks must not step or acquire a drawable")
    clock.invalidate()
    view.draw(); renderer.draw(in: view)
    XCTAssertEqual(renderer.weather.elapsed, elapsed, "Queued callbacks remain harmless after invalidation")
  }
  private let away = SIMD2<Float>(-1000, -1000)

  func testFreezingUsesActualTemperatureAndThawsGradually() {
    XCTAssertEqual(FrostState.target(temperature: nil), 0)
    XCTAssertEqual(FrostState.target(temperature: .nan), 0)
    XCTAssertEqual(FrostState.target(temperature: 0.01), 0)
    XCTAssertGreaterThan(FrostState.target(temperature: 0), 0)
    XCTAssertEqual(FrostState.target(temperature: -90), 1)
    var frost = FrostState()
    for _ in 0..<600 { frost.step(temperature: -8, dt: 1/60) }
    let frozen = frost.amount
    XCTAssertGreaterThan(frozen, 0.6)
    frost.step(temperature: 4, dt: 1/60)
    XCTAssertLessThan(frost.amount, frozen)
    XCTAssertGreaterThan(frost.amount, frozen*0.99)
    for _ in 0..<3600 { frost.step(temperature: nil, dt: 1/60) }
    XCTAssertEqual(frost.amount, 0)
  }

  @MainActor func testLiveFrostSurvivesAnOtherwiseEmptySkyAndHonoursClearScene() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let renderer = try Renderer(device: device, pixelFormat: .rgba8Unorm,
      simulation: SnowSimulation(width: 800, height: 600, snowfall: .steady))
    func scene(_ temperature: Double, feelsLike: Double) -> WeatherScene {
      var reading = WeatherSnapshot(time: 1_793_707_200, weatherCode: 0, temperature: temperature,
        windSpeed: 0, windDirection: 0, precipitation: 0, isDay: 0)
      reading.apparentTemperature = feelsLike
      return WeatherScene(weather: reading)
    }
    renderer.setScene(scene(3, feelsLike: -8), calm: false)
    for i in 0..<600 { renderer.step(dt: 1/60, cursor: away, now: Double(i)/60) }
    XCTAssertEqual(renderer.frostAmount, 0, "Wind chill alone does not freeze surfaces")
    renderer.setScene(scene(-3, feelsLike: 1), calm: false)
    for i in 0..<600 { renderer.step(dt: 1/60, cursor: away, now: 10+Double(i)/60) }
    XCTAssertGreaterThan(renderer.frostAmount, 0.3)
    XCTAssertTrue(renderer.hasContent, "A clear freezing night must not put frost rendering to sleep")
    for i in 0..<2400 { renderer.step(dt: 1/60, cursor: away, now: 20+Double(i)/60) }
    XCTAssertTrue(renderer.hasStaticFrost, "Settled frost can keep its last frame without a running display link")
    renderer.clear(direction: 1, calm: true)
    for i in 0..<210 { renderer.step(dt: 1/60, cursor: away, now: 20+Double(i)/60) }
    XCTAssertEqual(renderer.frostAmount, 0)
    for i in 0..<600 { renderer.step(dt: 1/60, cursor: away, now: 23.5+Double(i)/60) }
    XCTAssertGreaterThan(renderer.frostAmount, 0.3, "Frost can form again after Clear Scene")
  }

  @MainActor func testHoldingAStaticFrameNeverClearsItButExplicitPauseStillDoes() throws {
    guard ProcessInfo.processInfo.environment["ATMOS_TEST_NATIVE_LIFECYCLE"] == "1" else {
      throw XCTSkip("Enable native lifecycle checks for static-frame retention")
    }
    _ = NSApplication.shared
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let view = MTKView(frame: CGRect(x: 0, y: 0, width: 240, height: 160), device: device)
    Renderer.fitDrawable(of: view)
    let renderer = try Renderer(device: device, pixelFormat: .bgra8Unorm,
      simulation: SnowSimulation(width: 240, height: 160, snowfall: .steady))
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = view; window.orderFrontRegardless()
    let clock = try XCTUnwrap(NativeFrameClock(view: view, renderer: renderer))
    defer { clock.invalidate(); window.close() }
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertGreaterThan(clock.presentedFrames, 0)
    clock.holdFrame()
    let frames = clock.presentedFrames, clears = clock.clearedFrames
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    XCTAssertEqual(clock.presentedFrames, frames)
    XCTAssertEqual(clock.clearedFrames, clears)
    clock.isPaused = true
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    XCTAssertEqual(clock.clearedFrames, clears+1)
    Renderer.fitDrawable(of: view); clock.isPaused = false
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    XCTAssertGreaterThan(clock.presentedFrames, frames)
  }

  @MainActor func testZoomAndTopEdgeResizeKeepTheSameSupportingSurface() throws {
    var bounds = CGRect(x: 80, y: 100, width: 500, height: 350)
    let tracker = WindowTracker(windowList: { _ in
      [[kCGWindowNumber as String: UInt32(150), kCGWindowOwnerPID as String: 99999,
        kCGWindowOwnerName as String: "Fixture", kCGWindowLayer as String: 0,
        kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: bounds.dictionaryRepresentation]] as CFArray
    })
    tracker.screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    tracker.primaryHeight = 800; tracker.menuBarHeight = 24
    XCTAssertEqual(tracker.poll(now: 10, eager: true)?.surfaces.map(\.id), [150])
    for (i, next) in [CGRect(x: 0, y: 24, width: 1000, height: 730),
      CGRect(x: 0, y: 24, width: 1000, height: 776),
      CGRect(x: 80, y: 27, width: 500, height: 450),
      CGRect(x: 80, y: 100, width: 500, height: 350)].enumerated() {
      bounds = next
      let update = try XCTUnwrap(tracker.poll(now: 11+Double(i), eager: true))
      XCTAssertEqual(update.surfaces.map(\.id), [150], "The edge must not disappear at a coverage/top threshold")
      XCTAssertTrue(update.elsewhere.isEmpty)
    }
  }

  @MainActor func testWindowPresentationNeverReordersForegroundOrDockForAnyEffect() throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
    let workingArea = screen.visibleFrame
    let maximizedBounds = CGRect(x: workingArea.minX, y: primaryHeight-workingArea.maxY,
      width: workingArea.width, height: min(workingArea.height, workingArea.maxY-screen.frame.minY-12))
    var bounds = CGRect(x: screen.frame.minX+80, y: 100, width: 500, height: 350)
    var shown = true
    let tracker = WindowTracker(windowList: { _ in
      guard shown else { return [] as CFArray }
      return [[kCGWindowNumber as String: UInt32(151), kCGWindowOwnerPID as String: 99999,
        kCGWindowOwnerName as String: "Fixture", kCGWindowLayer as String: 0,
        kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: bounds.dictionaryRepresentation]] as CFArray
    })
    let overlay = try XCTUnwrap(ScreenSnow(screen: screen, device: device, tracker: tracker,
      fullScreenSpaceShowing: { _ in false }, snowOnWindows: { true }))
    defer { overlay.close() }
    overlay.setReflections(false); overlay.setFogBloom(false); overlay.setBehindWindows(false)
    let mainLevel = overlay.window.level, dockLevel = overlay.dock.window.level
    for effect in WeatherEffect.allCases where effect != .none {
      overlay.setScene(WeatherScene(primary: effect)); overlay.setIntensity(.steady)
      for stage in 0..<4 {
        shown = stage != 1
        bounds = stage == 2 ? maximizedBounds
          : CGRect(x: screen.frame.minX+80, y: 100, width: 500, height: 350)
        tracker.watchClosely(now: CACurrentMediaTime())
        RunLoop.main.run(until: Date().addingTimeInterval(0.035))
        XCTAssertEqual(overlay.window.level, mainLevel, "\(effect): minimize/restore/zoom changes no depth")
        let localFrame = CGRect(x: bounds.minX-screen.frame.minX,
          y: primaryHeight-bounds.maxY-screen.frame.minY,
          width: bounds.width, height: bounds.height)
        let maximized = shown && WindowCoverage.hasMaximizedWindow(screen: CGRect(origin: .zero, size: screen.frame.size),
          top: screen.visibleFrame.maxY-screen.frame.minY, windows: [localFrame])
        XCTAssertEqual(overlay.dock.window.level, maximized ? OverlayWindow.desktopLevel : dockLevel,
          "\(effect): native windows occlude Dock deposits without deleting them")
      }
    }
    XCTAssertGreaterThan(tracker.queryCount, 8)
    overlay.setBehindWindows(true)
    XCTAssertEqual(overlay.window.level, OverlayWindow.desktopLevel)
    XCTAssertEqual(overlay.dock.window.level, OverlayWindow.desktopLevel)
  }

  @MainActor func testExposeReleasesDepositsInsteadOfHidingAndResurrectingThem() throws {
    var exposing = false
    let tracker = WindowTracker(windowList: { _ in
      var entries: [[String: Any]] = [[kCGWindowNumber as String: UInt32(150), kCGWindowOwnerPID as String: 99999,
        kCGWindowOwnerName as String: "Fixture", kCGWindowLayer as String: 0,
        kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: CGRect(x: 80, y: 100, width: 500, height: 350).dictionaryRepresentation]]
      if exposing { entries.insert([kCGWindowNumber as String: UInt32(153), kCGWindowOwnerPID as String: 99998,
        kCGWindowOwnerName as String: "WindowManager", kCGWindowLayer as String: 20,
        kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1000, height: 800).dictionaryRepresentation], at: 0) }
      return entries as CFArray
    })
    tracker.screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    tracker.primaryHeight = 800; tracker.menuBarHeight = 24
    XCTAssertEqual(tracker.poll(now: 10, eager: true)?.surfaces.map(\.id), [150])
    exposing = true
    let update = try XCTUnwrap(tracker.poll(now: 11, eager: true))
    XCTAssertTrue(update.surfaces.isEmpty)
    XCTAssertTrue(update.parked.isEmpty)
    XCTAssertTrue(update.elsewhere.isEmpty, "Visible material must fall, rather than vanish until Exposé closes")
  }

  func testEveryBotanicalMaterialRendersDockLeavesWithItsBed() {
    let storage = UnsafeMutablePointer<Sprite>.allocate(capacity: 20000)
    defer { storage.deallocate() }
    for effect in WeatherEffect.seasonal {
      let sim = SnowSimulation(width: 600, height: 400, snowfall: .heavy)
      sim.botanicalStyle = effect.botanicalStyle; sim.autumn = true; sim.thaws = false
      let dock = WindowSurface(id: 152, frame: CGRect(x: 30, y: 0, width: 540, height: 65),
        blockers: [], cornerRadius: 16, cornerExponent: 2.5, isDock: true)
      sim.updateWindows([dock], interval: 0.1)
      for _ in 0..<3600 { _ = sim.step(dt: 1/60, cursor: away) }
      _ = sim.writeSprites(into: storage, capacity: 20000)
      XCTAssertGreaterThan(sim.groundSpriteCount, 0, "\(effect) must include resting, dry Dock material")
      XCTAssertGreaterThan(sim.groundSpriteTop, 65)
      for i in 0..<sim.groundSpriteCount { XCTAssertLessThan(storage[i].position.y, 100) }
      // No simulation step: resizing a drawable must not change membership/order.
      let count = sim.groundSpriteCount
      let positions = (0..<count).map { storage[$0].position }
      _ = sim.writeSprites(into: storage, capacity: 20000)
      XCTAssertEqual(sim.groundSpriteCount, count)
      XCTAssertEqual((0..<count).map { storage[$0].position }, positions)
    }
  }

  @MainActor func testFrostStaysOnTheInnerEdgesAndRespectsForegroundOccluders() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let frost = try WindowFrost(device: device, format: .rgba8Unorm)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 800, height: 600, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = .shared
    let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    let front = SIMD4<Float>(340, 130, 730, 460), back = SIMD4<Float>(90, 170, 560, 510)
    let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    let command = try XCTUnwrap(queue.makeCommandBuffer())
    let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: pass))
    frost.encode(with: encoder, size: SIMD2(800, 600), amount: 1, frames: [front, back], ids: [151, 152])
    encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
    XCTAssertNil(command.error)
    var bytes = [UInt8](repeating: 0, count: 800*600*4)
    bytes.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: 800*4, from: MTLRegionMake2D(0, 0, 800, 600), mipmapLevel: 0) }
    func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[((599-y)*800+x)*4+3] }
    var visible = 0, interiorPixels = 0, maximum: UInt8 = 0
    for y in 0..<600 { for x in 0..<800 {
      let a = alpha(x,y); maximum = max(maximum,a)
      if a > 0 { visible += 1 }
      if (x > 370 && x < 700 && y > 160 && y < 430)
        || (x > 120 && x < 530 && y > 200 && y < 480 && !(x > 310 && y < 490)) {
        if a != 0 { interiorPixels += 1 }
      }
    } }
    XCTAssertGreaterThan(visible, 3000)
    XCTAssertEqual(interiorPixels, 0, "The working area stays clear beyond the feathered inner rim")
    XCTAssertLessThanOrEqual(maximum, 97, "Occluded frost cannot stack over the front window's rim")
    for (x,y) in [(80,300),(300,515),(735,300),(600,125)] {
      XCTAssertEqual(alpha(x,y),0,"Frost never extends outside a window")
    }
    // The top-left title-bar controls and centre of the front window stay clear.
    XCTAssertEqual(alpha(112, 489), 0); XCTAssertEqual(alpha(135, 489), 0)
    XCTAssertEqual(alpha(158, 489), 0); XCTAssertEqual(alpha(500, 300), 0)
    if let directory = ProcessInfo.processInfo.environment["ATMOS_RENDER_DIR"] {
      try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
      let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
      let image = try XCTUnwrap(CGImage(width: 800, height: 600, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 3200, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
      let url = URL(fileURLWithPath: directory).appendingPathComponent("frost.png")
      let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
      CGImageDestinationAddImage(destination, image, nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
      let preview = NSImage(size: CGSize(width: 800, height: 600))
      preview.lockFocus()
      NSColor(srgbRed: 0.07, green: 0.10, blue: 0.14, alpha: 1).setFill()
      NSBezierPath(rect: CGRect(x: 0, y: 0, width: 800, height: 600)).fill()
      for frame in [back, front] {
        let rect = CGRect(x: CGFloat(frame.x), y: CGFloat(frame.y), width: CGFloat(frame.z-frame.x), height: CGFloat(frame.w-frame.y))
        NSColor(srgbRed: 0.15, green: 0.17, blue: 0.20, alpha: 1).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18).fill()
        for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
          color.setFill(); NSBezierPath(ovalIn: CGRect(x: rect.minX+16+CGFloat(i)*22, y: rect.maxY-28, width: 12, height: 12)).fill()
        }
        for i in 0..<8 {
          NSColor.white.withAlphaComponent(0.12).setFill()
          NSBezierPath(roundedRect: CGRect(x: rect.minX+26, y: rect.maxY-70-CGFloat(i)*25, width: rect.width*(i.isMultiple(of: 3) ? 0.5 : 0.72), height: 5), xRadius: 2, yRadius: 2).fill()
        }
      }
      NSImage(cgImage: image, size: CGSize(width: 800, height: 600)).draw(in: CGRect(x: 0, y: 0, width: 800, height: 600))
      preview.unlockFocus()
      let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(preview.tiffRepresentation)))
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("frost-desktop.png"))
    }
  }

  @MainActor func testDepartureReachesGuideTipBeforeTheSceneIsReleased() throws {
    let anchor = CGRect(x: 1200, y: 880, width: 28, height: 24)
    let guide = WelcomeController.guideFrame(anchor: anchor)
    let target = CGPoint(x: anchor.midX, y: guide.minY+91)
    let path = SetupDepartureView.route(from: CGPoint(x: 300, y: 180), to: target)
    XCTAssertEqual(path.currentPoint, target)
    XCTAssertLessThan(SetupDepartureView.closingDuration, SetupDepartureView.arrivalTime)
    XCTAssertLessThan(SetupDepartureView.arrivalTime, SetupDepartureView.duration)
    let scene = SetupDepartureView(frame: CGRect(x: 0, y: 0, width: 1400, height: 900),
      source: CGRect(x: 250, y: 160, width: 96, height: 36), target: target)
    scene.play(startTime: CACurrentMediaTime())
    XCTAssertGreaterThanOrEqual(scene.layer?.sublayers?.count ?? 0, SetupDepartureView.leafCount+1)
    XCTAssertTrue(scene.layer?.sublayers?.allSatisfy { !($0.animationKeys() ?? []).isEmpty } ?? false)
  }

  @MainActor func testWelcomeHandoffKeepsSetupPausedUntilTheRealMenuOpens() throws {
    _ = NSApplication.shared
    let controller = WelcomeController()
    let screen = try XCTUnwrap(NSScreen.main)
    controller.menuAnchor = { CGRect(x: screen.frame.maxX-180, y: screen.frame.maxY-24, width: 26, height: 24) }
    var completions = 0
    controller.finished = { _ in completions += 1 }
    controller.show()
    defer { controller.menuOpened() }
    func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func page() throws -> SetupPageView {
      let deadline = ProcessInfo.processInfo.systemUptime + 2
      while ProcessInfo.processInfo.systemUptime < deadline {
        if let page = NSApp.windows.compactMap({ $0.isVisible ? $0.contentView as? SetupPageView : nil }).first { return page }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      }
      return try XCTUnwrap(NSApp.windows.compactMap { $0.isVisible ? $0.contentView as? SetupPageView : nil }.first)
    }
    try page().next.performClick(nil); wait(0.3)
    try page().next.performClick(nil); wait(0.3)
    try page().next.performClick(nil); wait(0.12)
    XCTAssertTrue(controller.progress.isPaused)
    XCTAssertEqual(completions, 0)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      XCTAssertTrue(NSApp.windows.contains { $0.isVisible && $0.contentView is SetupDepartureView })
      XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0.contentView is MenuBarGuideView })
    }
    if let directory = ProcessInfo.processInfo.environment["ATMOS_RENDER_DIR"],
      let flight = NSApp.windows.first(where: { $0.isVisible && $0.contentView is SetupDepartureView }) {
      for (i, delay) in [0.0, 0.65, 0.8, 0.9, 0.85, 0.75].enumerated() {
        wait(delay)
        let frame = flight.frame
        let preview = NSImage(size: frame.size); preview.lockFocus()
        let context = try XCTUnwrap(NSGraphicsContext.current?.cgContext)
        NSColor.windowBackgroundColor.withAlphaComponent(0.8).setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: frame.size)).fill()
        if let panel = NSApp.windows.first(where: { $0.isVisible && $0.contentView is SetupPageView }),
          let layer = panel.contentView?.layer?.presentation() {
          context.saveGState(); context.translateBy(x: panel.frame.minX-frame.minX, y: panel.frame.minY-frame.minY)
          layer.render(in: context); context.restoreGState()
        }
        flight.contentView?.layer?.presentation()?.render(in: context)
        if let guide = NSApp.windows.first(where: { $0.isVisible && $0.contentView is MenuBarGuideView }) {
          context.saveGState(); context.translateBy(x:guide.frame.minX-frame.minX,y:guide.frame.minY-frame.minY)
          guide.contentView?.layer?.presentation()?.render(in:context); context.restoreGState()
        }
        preview.unlockFocus()
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(preview.tiffRepresentation)))
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("departure-\(i).png"))
      }
      wait(0.9)
    } else { wait(SetupDepartureView.duration+0.15) }
    XCTAssertTrue(NSApp.windows.contains { $0.isVisible && $0.contentView is MenuBarGuideView })
    XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0.contentView is SetupDepartureView })
    XCTAssertTrue(controller.progress.isPaused)
    controller.menuOpened(); wait(0.3)
    XCTAssertFalse(controller.progress.isPaused)
    XCTAssertEqual(completions, 1)
    XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0.contentView is MenuBarGuideView })
  }
}
