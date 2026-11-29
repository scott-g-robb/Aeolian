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
      XCTAssertEqual(overlay.desktopFrame, .hidden)
      for window in [overlay.window, overlay.dock.window, overlay.backgroundFog.window] {
        XCTAssertEqual(window.alphaValue, 1)
        XCTAssertLessThan(window.level.rawValue, NSWindow.Level.normal.rawValue)
      }
      fullScreen = false; overlay.watchWindows()
      RunLoop.main.run(until: Date().addingTimeInterval(0.4))
      XCTAssertFalse(overlay.covered, "\(effect)")
      XCTAssertFalse(overlay.window.behindFullScreenWindow)
      XCTAssertEqual(overlay.window.alphaValue, 1); XCTAssertEqual(overlay.dock.window.alphaValue, 1)
      XCTAssertEqual(overlay.backgroundFog.window.alphaValue, 1)
    }
  }

  @MainActor func testSpaceSwipeKeepsTheLastFrameAndRevealsOnceOnReturn() throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main)
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
    var offset: CGFloat? = nil
    var nativeFullScreenSpace = false
    var geometrySamples = 0
    let tracker = WindowTracker(windowList: { _ in
      geometrySamples += 1
      guard let offset else { return [] as CFArray }
      let inset = max(0, screen.safeAreaInsets.top)
      let y = primaryHeight - screen.frame.maxY + inset
      let frame = CGRect(x: screen.frame.minX + offset, y: y, width: screen.frame.width,
        height: screen.frame.height - inset)
      return [[kCGWindowNumber as String: UInt32(79), kCGWindowOwnerPID as String: 99999,
        kCGWindowOwnerName as String: "Browser", kCGWindowLayer as String: 0,
        kCGWindowAlpha as String: 1, kCGWindowIsOnscreen as String: true,
        kCGWindowBounds as String: frame.dictionaryRepresentation]] as CFArray
    })
    let overlay = try XCTUnwrap(ScreenSnow(screen: screen, device: device, tracker: tracker,
      fullScreenSpaceShowing: { _ in nativeFullScreenSpace }, snowOnWindows: { true }))
    defer { overlay.close() }
    let windows = [overlay.window, overlay.dock.window, overlay.backgroundFog.window]
    func assertDesktopAttachment() throws {
      for window in windows {
        XCTAssertTrue(window.collectionBehavior.contains([.managed, .fullScreenNone]))
        XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllSpaces))
        let host = try XCTUnwrap(window.contentView)
        let drawable = try XCTUnwrap(host.subviews.first)
        XCTAssertEqual(drawable.frame, host.bounds)
        XCTAssertNil(host.layer?.mask)
      }
    }
    overlay.overFullScreen = false
    overlay.setScene(WeatherScene(primary: .leaves))
    overlay.setIntensity(.steady)
    var visibilityChanges: [CGFloat] = []
    overlay.activityChanged = { [unowned overlay] in
      overlay.occlusionChanged()
      let plan = DisplayActivity(awake: true, fullScreen: overlay.presentationSuspended,
        visible: overlay.hasVisibleLayer, fading: overlay.fading)
      overlay.setActive(plan.renders, asleep: false)
      if visibilityChanges.last != overlay.window.alphaValue { visibilityChanges.append(overlay.window.alphaValue) }
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    XCTAssertGreaterThan(overlay.frameCounts.presented, 0)

    let beforeSwipe = overlay.frameCounts
    overlay.noteHorizontalSpaceGesture()
    XCTAssertTrue(overlay.presentationSuspended)
    offset = screen.frame.width * 0.35
    overlay.watchWindows()
    RunLoop.main.run(until: Date().addingTimeInterval(0.30))
    guard case .slide(let outgoing) = overlay.desktopFrame else { return XCTFail("Expected clipped desktop") }
    XCTAssertLessThan(outgoing.offset, 0)
    XCTAssertEqual(outgoing.visible.width, screen.frame.width * 0.35, accuracy: 0.01)
    try assertDesktopAttachment()
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      XCTAssertGreaterThan(overlay.frameCounts.presented, beforeSwipe.presented, "Motion should ease into the pause")
    }
    let frozen = overlay.frameCounts
    XCTAssertEqual(overlay.frameCounts.cleared, beforeSwipe.cleared)

    nativeFullScreenSpace = true
    offset = 0
    overlay.watchWindows()
    XCTAssertTrue(overlay.covered)
    XCTAssertEqual(overlay.desktopFrame, .hidden)
    XCTAssertTrue(overlay.retainsPresentationFrame)
    RunLoop.main.run(until: Date().addingTimeInterval(0.17))
    XCTAssertTrue(overlay.hasFrozenFrame, "The static frame must survive independently of the Metal layer")
    let host = try XCTUnwrap(overlay.window.contentView as? OverlaySurfaceView)
    let retained = try XCTUnwrap(host.frozenFrame)
    let imageData = try XCTUnwrap(retained.dataProvider?.data)
    let pixels = try XCTUnwrap(CFDataGetBytePtr(imageData))
    XCTAssertTrue((0..<retained.height).contains { row in
      stride(from: 3, to: retained.width * 4, by: 4).contains { pixels[row * retained.bytesPerRow + $0] > 0 }
    }, "The retained image must contain rendered particles")
    let idleSamples = geometrySamples
    RunLoop.main.run(until: Date().addingTimeInterval(5.0))
    XCTAssertLessThanOrEqual(geometrySamples - idleSamples, 53)
    XCTAssertTrue(host.frozenFrame === retained)
    XCTAssertEqual(overlay.frameCounts.presented, frozen.presented)
    XCTAssertEqual(overlay.frameCounts.cleared, beforeSwipe.cleared)

    // The window census can lose the outgoing app before the Space changes.
    // The cache must remain in the compositor under the opaque native app.
    offset = nil
    overlay.watchWindows()
    XCTAssertEqual(overlay.desktopFrame, .hidden)
    for window in windows {
      XCTAssertNil(window.contentView?.layer?.mask)
      XCTAssertTrue(window.behindFullScreenWindow)
    }
    XCTAssertTrue(host.frozenFrame === retained)
    XCTAssertTrue(host.subviews.contains { !$0.isHidden && ($0.layer?.contents as AnyObject?) === retained })
    overlay.noteHorizontalSpaceGesture()
    offset = -screen.frame.width * 0.35
    overlay.watchWindows()
    guard case .slide(let incoming) = overlay.desktopFrame else { return XCTFail("Expected the retained frame during the return swipe") }
    XCTAssertGreaterThan(incoming.offset, 0)
    XCTAssertEqual(incoming.visible.width, screen.frame.width * 0.35, accuracy: 0.01)
    try assertDesktopAttachment()
    RunLoop.main.run(until: Date().addingTimeInterval(0.55))
    XCTAssertTrue(overlay.hasFrozenFrame)
    XCTAssertTrue(overlay.presentationSuspended, "A swipe held halfway must keep the desktop frozen")
    XCTAssertEqual(overlay.desktopFrame, .slide(incoming))
    XCTAssertEqual(overlay.frameCounts.presented, frozen.presented)
    offset = nil
    nativeFullScreenSpace = false
    overlay.spaceChanged()
    XCTAssertTrue(overlay.presentationSuspended)
    XCTAssertEqual(overlay.desktopFrame, .desktop)
    XCTAssertTrue(overlay.hasFrozenFrame)
    XCTAssertEqual(overlay.frameCounts.presented, frozen.presented)
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    XCTAssertFalse(overlay.covered)
    XCTAssertFalse(overlay.presentationSuspended)
    XCTAssertEqual(overlay.desktopFrame, .desktop)
    XCTAssertGreaterThan(overlay.frameCounts.presented, frozen.presented)
    XCTAssertFalse(overlay.hasFrozenFrame, "Only drop the cache after a live frame is ready")
    XCTAssertEqual(overlay.frameCounts.cleared, beforeSwipe.cleared)
    XCTAssertEqual(visibilityChanges, [1])
    overlay.overFullScreen = true
    for window in windows { XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces)) }
  }

  func testVideoExitRevealsCachedDesktopBeforeRestartingMotion() {
    var presentation = DesktopPresentation()
    presentation.update(now: 1, fullScreen: true, moving: false, showOverFullScreen: false, fullyCovered: true)
    let video = CGRect(x: 0, y: 70, width: 710, height: 590)
    presentation.update(now: 2, fullScreen: false, moving: true, showOverFullScreen: false, exitingWindows: [video])
    XCTAssertEqual(presentation.frame, .uncovering([video]))
    XCTAssertTrue(presentation.suspended)

    presentation.update(now: 2.09, fullScreen: false, moving: false, showOverFullScreen: false)
    XCTAssertEqual(presentation.frame, .desktop)
    XCTAssertFalse(presentation.suspended)
  }

  func testParticleMotionEasesIntoAndOutOfTheRetainedFrame() {
    var motion = DesktopMotionRate()
    motion.ease(to: 0, at: 1, over: 0.70)
    XCTAssertEqual(motion.rate(at: 1), 1)
    XCTAssertGreaterThan(motion.rate(at: 1.04), 0.90)
    XCTAssertLessThan(motion.rate(at: 1.35), 0.08)
    XCTAssertGreaterThan(motion.rate(at: 1.60), 0)
    XCTAssertEqual(motion.rate(at: 1.71), 0, accuracy: 0.001)
    motion.ease(to: 1, at: 2, over: 0.95)
    XCTAssertEqual(motion.rate(at: 2), 0)
    XCTAssertGreaterThan(motion.rate(at: 2.10), 0.20)
    XCTAssertEqual(motion.rate(at: 2.96), 1, accuracy: 0.001)
    motion.ease(to: 0, at: 3, over: 0.70)
    let reversal = 3.12
    let rate = motion.rate(at: reversal)
    let velocity = (rate - motion.rate(at: reversal - 0.0001)) / 0.0001
    motion.ease(to: 1, at: reversal, over: 0.95)
    XCTAssertEqual(motion.rate(at: reversal), rate)
    XCTAssertEqual((motion.rate(at: reversal + 0.0001) - rate) / 0.0001, velocity, accuracy: 0.02)
  }

  func testUnchangedCrossingGeometryCannotKeepTheDesktopPaused() {
    let display = CGRect(x: 0, y: 0, width: 1000, height: 700)
    let app = display.offsetBy(dx: 380, dy: 0)
    let tracker = WindowTracker(windowList: { _ in
      [[kCGWindowNumber as String: UInt32(83), kCGWindowOwnerPID as String: 99999,
        kCGWindowOwnerName as String: "Fixture", kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1,
        kCGWindowBounds as String: app.dictionaryRepresentation]] as CFArray
    })
    tracker.screen = display
    var presentation = DesktopPresentation()
    for now in [1.0, 1.02, 1.05, 1.4] {
      let geometry = tracker.fullScreenGeometry(now: now, observingMotion: presentation.suspended)
      presentation.update(now: now, fullScreen: geometry.fullScreen, moving: geometry.moving, showOverFullScreen: false,
        crossingFullScreen: geometry.crossing, slide: geometry.slide, desktopPartiallyVisible: geometry.desktopPartiallyVisible)
      XCTAssertEqual(presentation.suspended, now < 1.4)
    }
    XCTAssertEqual(presentation.frame, .desktop)
  }

  func testOneMovingWindowDoesNotFreezeTheDesktopDecorations() {
    let left = CGRect(x: 100, y: 40, width: 600, height: 500)
    let right = CGRect(x: 760, y: 70, width: 480, height: 510)
    let settled: [CGWindowID: CGRect] = [11: left, 12: right]
    let moved = left.offsetBy(dx: 38, dy: 0)
    XCTAssertNil(WindowTracker.slideShift(from: settled, to: [11: moved, 12: right]))
    XCTAssertEqual(WindowTracker.slideShift(from: settled, to: [11: moved, 12: right.offsetBy(dx: 38, dy: 0)]), 38)
  }

  func testSwipeGeometryTracksTheDesktopAndRejectsTheGapBetweenFullscreenApps() throws {
    let display = CGRect(x: -1200, y: 160, width: 1200, height: 800)
    let app = display.offsetBy(dx: -680, dy: 0)
    let desktop = display.offsetBy(dx: 584, dy: 0)
    let single = FullScreenDetection.crossingWindows(display, windows: [app], safeAreaTop: 0)
    let slide = try XCTUnwrap(FullScreenDetection.desktopSlide(in: display, crossing: single, desktopFrames: [desktop]))
    XCTAssertEqual(slide.offset, 584)
    XCTAssertEqual(slide.visible, CGRect(x: 584, y: 0, width: 616, height: 800))
    XCTAssertEqual(FullScreenDetection.desktopSlide(in: display, crossing: [], desktopFrames: [desktop]), slide)
    let second = FullScreenDetection.crossingWindows(display, windows: [app, desktop], safeAreaTop: 0)
    XCTAssertNil(FullScreenDetection.desktopSlide(in: display, crossing: second, desktopFrames: []))

    let almostCovered = display.offsetBy(dx: 60, dy: 0)
    XCTAssertNil(FullScreenDetection.desktopSlide(in: display, crossing: [almostCovered], desktopFrames: []))

    var presentation = DesktopPresentation()
    presentation.update(now: 10, fullScreen: true, moving: false, showOverFullScreen: false, fullyCovered: true)
    presentation.update(now: 10.01, fullScreen: false, moving: true, showOverFullScreen: false, crossingFullScreen: true)
    XCTAssertEqual(presentation.frame, .hidden)
    presentation.update(now: 10.02, fullScreen: false, moving: true, showOverFullScreen: false, crossingFullScreen: true, slide: slide)
    XCTAssertEqual(presentation.frame, .slide(slide))
    XCTAssertTrue(presentation.suspended)
    presentation.update(now: 10.03, fullScreen: true, moving: true, showOverFullScreen: false, fullyCovered: true)
    XCTAssertEqual(presentation.frame, .hidden, "A canceled return must immediately clip the frame again")
  }

  func testCanceledSwipePreservesVisibilityAndFullscreenGapsStayHidden() {
    var presentation = DesktopPresentation()
    presentation.hold(at: 10)
    presentation.update(now: 10.02, fullScreen: true, moving: false, showOverFullScreen: false)
    XCTAssertTrue(presentation.suspended, "An early fullscreen report must respect the gesture")
    XCTAssertFalse(presentation.hidden)
    presentation.update(now: 10.10, fullScreen: false, moving: false, showOverFullScreen: false)
    XCTAssertFalse(presentation.suspended)
    XCTAssertFalse(presentation.hidden)

    presentation.update(now: 20, fullScreen: true, moving: false, showOverFullScreen: false)
    XCTAssertTrue(presentation.hidden, "A fullscreen video with settled geometry can hide immediately")
    presentation.update(now: 20.02, fullScreen: false, moving: true, showOverFullScreen: false)
    presentation.update(now: 20.08, fullScreen: false, moving: false, showOverFullScreen: false)
    XCTAssertTrue(presentation.hidden)
    presentation.update(now: 20.11, fullScreen: true, moving: false, showOverFullScreen: false)
    XCTAssertTrue(presentation.hidden)
    presentation.update(now: 20.13, fullScreen: false, moving: true, showOverFullScreen: false)
    presentation.update(now: 20.25, fullScreen: false, moving: false, showOverFullScreen: false)
    XCTAssertFalse(presentation.hidden)
    XCTAssertFalse(presentation.suspended)
  }

  func testHorizontalGestureRequiresThreeFingersAndRestartsAfterRelease() {
    var gesture = HorizontalSpaceGesture()
    XCTAssertFalse(gesture.showsSwipe(centre: CGPoint(x: 0.2, y: 0.2), fingers: 2))
    XCTAssertFalse(gesture.showsSwipe(centre: CGPoint(x: 0.2, y: 0.2), fingers: 3))
    XCTAssertFalse(gesture.showsSwipe(centre: CGPoint(x: 0.21, y: 0.31), fingers: 3))
    XCTAssertTrue(gesture.showsSwipe(centre: CGPoint(x: 0.45, y: 0.24), fingers: 3))
    XCTAssertFalse(gesture.showsSwipe(centre: nil, fingers: 0))
    XCTAssertFalse(gesture.showsSwipe(centre: CGPoint(x: 0.9, y: 0.2), fingers: 3))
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
