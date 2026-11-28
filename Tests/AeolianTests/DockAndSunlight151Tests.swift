import AppKit
import MetalKit
import XCTest
@testable import Aeolian

final class DockAndSunlight151Tests: XCTestCase {
  private let away = SIMD2<Float>(-1000, -1000)

  @MainActor func testBrowserVideoFullScreenBelowCameraHousingHidesEffectsWithoutScreenRecording() {
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let video = CGRect(x: 0, y: 33, width: 1512, height: 949)
    let tracker = WindowTracker(windowList: { _ in
      [[kCGWindowNumber as String: UInt32(51), kCGWindowOwnerPID as String: 99999,
        kCGWindowOwnerName as String: "Brave Browser", kCGWindowLayer as String: 0,
        kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: video.dictionaryRepresentation]] as CFArray
    })
    tracker.screen = display; tracker.safeAreaTop = 32
    XCTAssertTrue(tracker.geometryShowsFullScreen(now: 10), "Observed YouTube window starts one rounded point below the notch safe area")
    XCTAssertFalse(FullScreenDetection.coversDisplay(display, windows: [video]), "Do not treat an ordinary menu bar as a camera housing")
    XCTAssertFalse(FullScreenDetection.coversDisplay(display,
      windows: [CGRect(x: 0, y: 33, width: 1512, height: 862)], safeAreaTop: 32),
      "A maximized desktop window above the Dock remains distinct")
    let external = display.offsetBy(dx: -1800, dy: 200)
    XCTAssertTrue(FullScreenDetection.coversDisplay(external,
      windows: [video.offsetBy(dx: -1800, dy: 200)], safeAreaTop: 32))
  }

  @MainActor func testFullScreenHidesEveryNativeEffectWindowTogetherAndRestoresAfterExit() throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main), device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
    var fullScreen = false
    let tracker = WindowTracker(windowList: { _ in
      let y = primaryHeight-screen.frame.maxY
      let inset = fullScreen ? max(0, screen.safeAreaInsets.top)+1 : 90
      let frame = CGRect(x: screen.frame.minX, y: y+inset,
        width: screen.frame.width, height: fullScreen ? screen.frame.height-inset : screen.frame.height-180)
      return [[kCGWindowNumber as String: UInt32(78), kCGWindowOwnerPID as String: 99999,
        kCGWindowOwnerName as String: "Browser", kCGWindowLayer as String: 0,
        kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: frame.dictionaryRepresentation]] as CFArray
    })
    // The test owns geometry, so it must also isolate the independent private
    // Spaces signal from whichever real full-screen app is open on the host.
    let overlay = try XCTUnwrap(ScreenSnow(screen: screen, device: device, tracker: tracker,
      fullScreenSpaceShowing: { _ in false }, snowOnWindows: { true }))
    defer { overlay.close() }
    overlay.setReflections(false); overlay.setFogBloom(false); overlay.overFullScreen = false
    for effect in [WeatherEffect.leaves, .rain, .clouds, .fireworks, .birds, .butterflies, .fireflies] {
      overlay.setScene(WeatherScene(primary: effect, stacked: effect == .rain ? .leaves : nil))
      overlay.setIntensity(.steady)
      fullScreen = true; overlay.watchWindows()
      RunLoop.main.run(until: Date().addingTimeInterval(1.05))
      XCTAssertTrue(overlay.covered, "\(effect)"); XCTAssertTrue(overlay.givesWay)
      XCTAssertEqual(overlay.window.alphaValue, 0)
      XCTAssertEqual(overlay.dock.window.alphaValue, 0, "Settled material must disappear too")
      XCTAssertEqual(overlay.backgroundFog.window.alphaValue, 0)
      fullScreen = false; overlay.watchWindows()
      RunLoop.main.run(until: Date().addingTimeInterval(0.4))
      XCTAssertFalse(overlay.covered, "\(effect)")
      XCTAssertEqual(overlay.window.alphaValue, 1); XCTAssertEqual(overlay.dock.window.alphaValue, 1)
      XCTAssertEqual(overlay.backgroundFog.window.alphaValue, 1)
    }
  }

  @MainActor func testTransparentCursorHelpersNeverCollectOrOccludeLeaves() throws {
    let owners = ["ChatGPT Computer Use", "Codex Computer Use", "CursorUIViewService", "ChatGPT"]
    let tracker = WindowTracker(windowList: { _ in
      owners.enumerated().map { i, owner in
        [kCGWindowNumber as String: UInt32(50+i), kCGWindowOwnerPID as String: 99999+i,
          kCGWindowOwnerName as String: owner, kCGWindowLayer as String: 0,
          kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
          kCGWindowBounds as String: CGRect(x: i*150, y: 100, width: 126, height: 126).dictionaryRepresentation] as [String:Any]
      } as CFArray
    })
    tracker.screen = CGRect(x: 0, y: 0, width: 1000, height: 800); tracker.primaryHeight = 800
    let update = try XCTUnwrap(tracker.poll(now: 10, eager: true))
    XCTAssertEqual(update.surfaces.map(\.id), [53], "The visible main app remains a supporting surface")
    XCTAssertEqual(tracker.coverIDs, [53], "Invisible helpers must not occlude weather either")
    XCTAssertEqual(Set(tracker.applicationWindows.keys), [53])
  }

  func testLivePartlyCloudyWeatherOmitsImperceptibleSunbeams() {
    var weather = WeatherSnapshot(time: Date().timeIntervalSince1970, weatherCode: 2,
      temperature: 18, windSpeed: 4, windDirection: 0, precipitation: 0, isDay: 1)
    for cover in [30.0, 50, 75, 100] {
      weather.cloudCover = cover
      let scene = WeatherScene(weather: weather)
      XCTAssertEqual(scene.sunlight, 0, "Cloud cover \(cover)% must not leave faint rays or dust")
      XCTAssertFalse(scene.menuLayers.contains { $0.effect == .sunlight })
      XCTAssertEqual(scene.menuSymbol(weather: weather), "cloud.sun", "Keep the actual observed weather icon")
      let sim = WeatherSimulation(size: SIMD2(1000, 800))
      sim.setEffect(scene.primary)
      sim.scene = scene
      for _ in 0..<180 { sim.step(dt: 1/30, cursor: away) }
      XCTAssertFalse(sim.decorations.contains { $0.motion.w == 8 })
      XCTAssertFalse(sim.particles.contains { $0.motion.w == 3 })
    }
    weather.cloudCover = 0
    XCTAssertEqual(WeatherScene(weather: weather).sunlight, 1)
    let night = WeatherSnapshot(time: weather.time, weatherCode: 0,
      temperature: 18, windSpeed: 4, windDirection: 0, precipitation: 0, isDay: 0)
    XCTAssertEqual(WeatherScene(weather: night).sunlight, 0)
  }

  func testSunlitDustStaysSparseSmallAndSubtleWithoutChangingFireflies() {
    for effect in [WeatherEffect.sunlight, .fireflies] {
      let sim = WeatherSimulation(size: SIMD2(1000, 1000))
      sim.setEffect(effect)
      sim.scene.includesSky = false
      var maximum = 0
      for _ in 0..<3600 {
        sim.step(dt: 1/60, cursor: away)
        maximum = max(maximum, sim.particleCount)
      }
      XCTAssertGreaterThan(sim.particleCount, 0)
      if effect == .sunlight {
        XCTAssertLessThan(maximum, 24, "Primary sunlight must not also emit a duplicate secondary dust layer")
        XCTAssertTrue(sim.particles.allSatisfy { $0.rect.z <= 4 && $0.color.w <= 0.28 })
      } else {
        let flies = sim.particles.filter { $0.motion.w == 4 }
        XCTAssertFalse(flies.isEmpty)
        XCTAssertTrue(flies.allSatisfy { $0.rect.z >= 13 && $0.color.w == 0.95 })
        XCTAssertTrue(sim.particles.allSatisfy { $0.motion.w == 4 || $0.motion.w == 6 },
          "The existing fireflies and their short trails remain intact")
      }
    }
  }

  func testPublicDockGeometryMeasuresShelfRatherThanIconsAndHoverLabel() throws {
    let w = 1000, h = 800
    var pixels = [UInt8](repeating: 0, count: w*h*4)
    func fill(_ rect: CGRect) {
      for y in Int(rect.minY)..<Int(rect.maxY) {
        for x in Int(rect.minX)..<Int(rect.maxX) { pixels[(y*w+x)*4+3] = 200 }
      }
    }
    fill(CGRect(x: 150, y: 714, width: 700, height: 80))
    for x in stride(from: 170, to: 830, by: 70) {
      fill(CGRect(x: x, y: 695, width: 50, height: 70))
    }
    fill(CGRect(x: 400, y: 650, width: 150, height: 30))
    let shelf = try XCTUnwrap(DockShelfCapture.bottomShelf(rgba: pixels, width: w, height: h))
    XCTAssertEqual(shelf, CGRect(x: 150, y: 715, width: 700, height: 79))
    XCTAssertNil(DockShelfCapture.bottomShelf(rgba: [UInt8](repeating: 0, count: w*h*4), width: w, height: h))
    XCTAssertNil(DockShelfCapture.bottomShelf(rgba: [UInt8](repeating: 255, count: w*h*4), width: w, height: h),
      "An opaque display image must never create an invisible screen-wide ledge")
    XCTAssertNil(DockShelfCapture.bottomShelf(rgba: [], width: w, height: h))
  }

  @MainActor func testSandboxDockSurfaceCollectsLeavesAndReleasesThemWhenHidden() throws {
    let tracker = WindowTracker(windowList: { _ in
      [[kCGWindowNumber as String: UInt32(16), kCGWindowOwnerPID as String: 99999,
        kCGWindowOwnerName as String: "Dock", kCGWindowLayer as String: CGWindowLevelForKey(.dockWindow),
        kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1000, height: 800).dictionaryRepresentation]] as CFArray
    })
    tracker.screen = CGRect(x: 0, y: 0, width: 1000, height: 800); tracker.primaryHeight = 800
    tracker.publicDockShelf = CGRect(x: 80, y: 710, width: 840, height: 84)
    let update = try XCTUnwrap(tracker.poll(now: 10, eager: true))
    let surface = try XCTUnwrap(update.surfaces.first)
    XCTAssertTrue(surface.isDock); XCTAssertEqual(surface.frame.maxY, 90)
    let sim = SnowSimulation(width: 1000, height: 800, snowfall: .heavy)
    sim.autumn = true; sim.updateWindows(update.surfaces, interval: 0.1)
    let sprites = UnsafeMutablePointer<Sprite>.allocate(capacity: 20000)
    defer { sprites.deallocate() }
    var landed = false
    for _ in 0..<3600 {
      _ = sim.step(dt: 1/30, cursor: away)
      _ = sim.writeSprites(into: sprites, capacity: 20000)
      if (0..<sim.groundSpriteCount).contains(where: {
        sprites[$0].leaf > 0 && sprites[$0].velocity == .zero && sprites[$0].position.y > 80
      }) { landed = true; break }
    }
    XCTAssertTrue(landed, "The real tracked shelf must catch and draw resting leaves below the Dock icons")
    tracker.publicDockShelf = nil
    #if APP_STORE
    let hidden = try XCTUnwrap(tracker.poll(now: 11, eager: true))
    XCTAssertTrue(hidden.surfaces.isEmpty)
    sim.updateWindows(hidden.surfaces, interval: 0.1)
    #else
    sim.updateWindows([], interval: 0.1)
    #endif
    for _ in 0..<300 { _ = sim.step(dt: 1/30, cursor: away) }
    _ = sim.writeSprites(into: sprites, capacity: 20000)
    XCTAssertFalse((0..<sim.groundSpriteCount).contains {
      sprites[$0].leaf > 0 && sprites[$0].velocity == .zero && sprites[$0].position.y > 80
    }, "A hidden Dock must not retain a floating shelf of leaves")
  }
}
