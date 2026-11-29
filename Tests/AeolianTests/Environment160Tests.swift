import AppKit
import CWeatherCore
import CoreVideo
import MetalKit
import XCTest
@testable import Aeolian

final class Environment160Tests: XCTestCase {
  private let size = SIMD2<Float>(840, 540)
  private let distantCursor = SIMD2<Float>(-10_000, -10_000)

  private func reading(date: Date, code: Int = 0, rain: Double = 0, cloud: Double = 10,
    humidity: Double = 72, latitude: Double = 53, wind: Double = 8) -> WeatherSnapshot {
    let midnight = (date.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400
    var result = WeatherSnapshot(time: date.timeIntervalSince1970, weatherCode: code, temperature: 24,
      windSpeed: wind, windDirection: 180, precipitation: rain, isDay: 1)
    result.precipitationUnit = "mm/h"
    result.humidity = humidity
    result.cloudCover = cloud
    result.visibility = 20_000
    result.latitude = latitude
    result.sunrise = Date(timeIntervalSince1970: midnight + 6 * 3600)
    result.sunset = Date(timeIntervalSince1970: midnight + 18 * 3600)
    result.timeZoneIdentifier = "UTC"
    return result
  }

  func testSolarConditionsIndependentLayersAndGeographicRestrictions() throws {
    let noon = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-08-12T12:00:00Z"))
    let dawn = noon.addingTimeInterval(-6 * 3600)
    let night = noon.addingTimeInterval(11 * 3600)
    let weather = reading(date: noon)
    let climate = EnvironmentConditions(mode: .realistic, observation: weather)
    let day = climate.sample(at: noon), nightSample = climate.sample(at: night)
    XCTAssertGreaterThan(day.shafts, 0.65)
    XCTAssertGreaterThan(day.bees, 0.3)
    XCTAssertGreaterThan(day.dragonflies, 0.1)
    XCTAssertGreaterThan(day.pollen, 0.1)
    XCTAssertEqual(day.meteor, 0)
    XCTAssertGreaterThan(climate.sky(at: dawn).twilight, 0.8)
    XCTAssertGreaterThan(nightSample.meteorShower, 0.6)
    XCTAssertGreaterThan(nightSample.moths, 0.3)
    XCTAssertGreaterThan(nightSample.fireflies, 0.3)
    XCTAssertEqual(nightSample.bees, 0)
    XCTAssertEqual(nightSample.aurora, 0)
    let polar = EnvironmentConditions(mode: .realistic, observation: reading(date: noon, latitude: 72))
    XCTAssertGreaterThan(polar.sample(at: night).aurora, 0.6)
    let storm = EnvironmentConditions(mode: .immersive, observation: reading(date: noon, code: 95, rain: 12, cloud: 95, wind: 62))
    XCTAssertEqual(storm.sample(at: noon).bees, 0)
    XCTAssertEqual(storm.sample(at: night).meteor, 0)
    XCTAssertGreaterThan(storm.sample(at: noon).gust, 0.85)
  }

  func testSchedulerVariesCadenceAndPreventsIncompatibleOverlaps() {
    func run(_ mode: EnvironmentMode) -> [EnvironmentEvent] {
      var scheduler = EnvironmentScheduler(seed: 94, initialDelay: 0)
      var sample = EnvironmentSample(mode: mode)
      sample.meteor = 1; sample.meteorShower = 0.7
      var seen: [EnvironmentEvent] = []
      var lastEnd: [EnvironmentalEvent: Int] = [:]
      for second in 0..<3600 {
        let idle = scheduler.active == nil
        if let event = scheduler.step(dt: 1, sample: sample, ledges: false, calm: false) {
          XCTAssertTrue(idle)
          XCTAssertTrue(event.kind == .meteor || event.kind == .meteorShower)
          XCTAssertGreaterThanOrEqual(second - (lastEnd[event.kind] ?? -1000), mode == .immersive ? 55 : 105)
          lastEnd[event.kind] = second + Int(event.duration)
          seen.append(event)
        }
      }
      return seen
    }
    let realistic = run(.realistic), immersive = run(.immersive)
    XCTAssertGreaterThan(realistic.count, 8)
    XCTAssertGreaterThan(immersive.count, realistic.count)
    XCTAssertGreaterThan(Set(immersive.map(\.duration)).count, 15)
    var scheduler = EnvironmentScheduler(seed: 94, initialDelay: 0)
    var sample = EnvironmentSample()
    sample.butterflies = 1
    for _ in 0..<1000 { XCTAssertNil(scheduler.step(dt: 1, sample: sample, ledges: false, calm: false)) }
  }

  func testCondensationAccumulatesAndEvaporatesOverTime() {
    let date = Date(timeIntervalSince1970: 1_819_700_000)
    let wet = EnvironmentConditions(mode: .realistic, observation: reading(date: date, code: 65, rain: 9, humidity: 98))
    let dry = EnvironmentConditions(mode: .realistic, observation: reading(date: date, humidity: 25))
    var state = EnvironmentState()
    for t in 0...20 {
      _ = state.advance(now: Double(t), date: date, conditions: wet, ledges: true, calm: false, accumulates: true, protected: false)
    }
    let formed = state.condensation
    XCTAssertGreaterThan(formed, 0.55)
    _ = state.advance(now: 21, date: date, conditions: dry, ledges: true, calm: false, accumulates: true, protected: false)
    XCTAssertGreaterThan(state.condensation, formed * 0.9)
    for t in 22...155 {
      _ = state.advance(now: Double(t), date: date, conditions: dry, ledges: true, calm: false, accumulates: true, protected: false)
    }
    XCTAssertLessThan(state.condensation, 0.02)
  }

  func testVortexTurnsInOppositeDirectionsAcrossItsCenter() {
    let wind = WindField()
    wind.update(size: size, windows: [], wind: 0, turbulence: 0, time: 0,
      vortex: SIMD4(400, 240, 200, 170))
    XCTAssertGreaterThan(wind.sample(SIMD2(472, 240)).y, 30)
    XCTAssertLessThan(wind.sample(SIMD2(328, 240)).y, -30)
    XCTAssertEqual(wind.sample(SIMD2(80, 240)).y, 0, accuracy: 0.01)
  }

  func testDepthPlacementAndForegroundFusion() throws {
    let image = CGSize(width: 200, height: 100)
    let display = CGSize(width: 200, height: 200)
    XCTAssertEqual(WallpaperPlacement(pixels: display, scaling: .scaleProportionallyUpOrDown, clips: true)
      .coordinates(image: image), SIMD4(0.5, 1, 0.25, 0))
    XCTAssertEqual(WallpaperPlacement(pixels: display, scaling: .scaleProportionallyUpOrDown, clips: false)
      .coordinates(image: image), SIMD4(1, 2, 0, -0.5))
    XCTAssertEqual(WallpaperPlacement(pixels: display, scaling: .scaleAxesIndependently, clips: false)
      .coordinates(image: image), SIMD4(1, 1, 0, 0))
    let raw = (0..<1024).map { Float($0)/1024 }
    let plain = try XCTUnwrap(WallpaperDepth.fuse(raw, mask: nil))
    let subject = try XCTUnwrap(WallpaperDepth.fuse(raw, mask: Array(repeating: 1, count: raw.count)))
    XCTAssertEqual(plain[10], subject[10])
    XCTAssertGreaterThan(subject[710], plain[710])
    XCTAssertGreaterThan(subject[710], subject[10])
    XCTAssertNil(WallpaperDepth.fuse(Array(repeating: 0.5, count: 100), mask: nil))
  }

  func testWallpaperSignatureDetectsALocalSilhouetteShift() throws {
    let original = try XCTUnwrap(WallpaperSignature(wallpaperFrame(towerX: 96)))
    let differentlyLit = try XCTUnwrap(WallpaperSignature(wallpaperFrame(towerX: 96, brightness: 2)))
    let shifted = try XCTUnwrap(WallpaperSignature(wallpaperFrame(towerX: 104)))
    XCTAssertTrue(original.resembles(differentlyLit))
    XCTAssertFalse(original.resembles(shifted))
    XCTAssertTrue(shifted.resembles(try XCTUnwrap(WallpaperSignature(wallpaperFrame(towerX: 104)))))
  }

  @MainActor func testWallpaperDepthRevalidatesTheSameWallpaperAfterDesktopReturns() async throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main), device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let original = try wallpaperFrame(towerX: 96), moved = try wallpaperFrame(towerX: 112)
    var displayed = original
    var nextSnapshot: CVPixelBuffer?
    var fullscreen = false
    var captures = 0, estimates = 0
    let frames = WallpaperFrameSource(hasAccess: { true }, capture: { _, _ in
      captures += 1
      defer { nextSnapshot = nil }
      return nextSnapshot ?? displayed
    }, estimateDepth: { _ in
      estimates += 1
      if estimates > 1 { try? await Task.sleep(for: .milliseconds(150)) }
      return WallpaperDepth(width: 2, height: 2, imageSize: CGSize(width: 256, height: 192), pixels: [0, 40, 120, 220])
    })
    let overlay = try XCTUnwrap(ScreenSnow(screen: screen, device: device,
      tracker: WindowTracker(windowList: { _ in [] as CFArray }), fullScreenSpaceShowing: { _ in fullscreen },
      wallpaperFrames: frames, snowOnWindows: { true }))
    defer { overlay.close() }
    overlay.overFullScreen = false
    overlay.setScene(WeatherScene(primary: .leaves))
    overlay.setIntensity(.steady)
    overlay.setWallpaperDepthEnabled(true)

    func waitUntil(_ condition: () -> Bool, line: UInt = #line) async throws {
      let deadline = CACurrentMediaTime() + 5
      while !condition() && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(20)) }
      XCTAssertTrue(condition(), line: line)
    }

    try await waitUntil { overlay.hasWallpaperDepth }
    XCTAssertEqual(estimates, 1)
    fullscreen = true
    overlay.watchWindows()
    try await waitUntil { overlay.covered }
    let unchangedReturn = captures
    nextSnapshot = moved
    fullscreen = false
    overlay.watchWindows()
    try await waitUntil { captures > unchangedReturn }
    XCTAssertTrue(overlay.hasWallpaperDepth, "A transient sample must not unbind the cached depth")
    try await waitUntil { captures >= unchangedReturn + 3 }
    XCTAssertTrue(overlay.hasWallpaperDepth)
    XCTAssertEqual(estimates, 1, "An unchanged desktop must reuse the installed depth")

    let spaceNotification = captures
    overlay.spaceChanged()
    try await waitUntil { captures > spaceNotification }
    XCTAssertTrue(overlay.hasWallpaperDepth)
    try await waitUntil { captures >= spaceNotification + 2 }
    XCTAssertTrue(overlay.hasWallpaperDepth, "A late Space notification must keep the verified depth bound")
    XCTAssertEqual(estimates, 1)

    fullscreen = true
    overlay.watchWindows()
    try await waitUntil { overlay.covered }
    displayed = moved
    nextSnapshot = original
    let beforeReturn = captures
    fullscreen = false
    overlay.watchWindows()
    try await waitUntil { captures > beforeReturn }
    XCTAssertTrue(overlay.hasWallpaperDepth, "Keep the cached map while verifying the new frame")
    try await waitUntil { !overlay.hasWallpaperDepth }
    try await waitUntil { overlay.hasWallpaperDepth && estimates == 2 }
    XCTAssertEqual(estimates, 2)

    overlay.setActive(false, asleep: true)
    displayed = original
    overlay.setActive(true, asleep: false)
    XCTAssertFalse(overlay.hasWallpaperDepth)
    try await waitUntil { overlay.hasWallpaperDepth }
    XCTAssertEqual(estimates, 2, "A validated earlier view can reuse its cached depth")

    displayed = moved
    let saverReturn = CACurrentMediaTime()
    overlay.wallpaperChanged(after: 0.45)
    XCTAssertFalse(overlay.hasWallpaperDepth)
    try await waitUntil { overlay.hasWallpaperDepth }
    XCTAssertEqual(estimates, 2)
    XCTAssertLessThan(CACurrentMediaTime() - saverReturn, 1.45, "A validated cached view should return within the short sampling window")
  }

  private func wallpaperFrame(towerX: Int, brightness: UInt8 = 0) throws -> CVPixelBuffer {
    let width = 256, height = 192
    var output: CVPixelBuffer?
    XCTAssertEqual(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &output), kCVReturnSuccess)
    let frame = try XCTUnwrap(output)
    do {
      XCTAssertEqual(CVPixelBufferLockBaseAddress(frame, []), kCVReturnSuccess)
      defer { CVPixelBufferUnlockBaseAddress(frame, []) }
      let rowBytes = CVPixelBufferGetBytesPerRow(frame)
      let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(frame)).assumingMemoryBound(to: UInt8.self)
      for y in 0..<height {
        for x in 0..<width {
          let tower = (towerX..<(towerX + 16)).contains(x) && (24..<136).contains(y)
          let pixel = base.advanced(by: y * rowBytes + x * 4)
          pixel[0] = (tower ? 45 : 105) + brightness
          pixel[1] = (tower ? 55 : 115) + brightness
          pixel[2] = (tower ? 65 : 125) + brightness
          pixel[3] = 255
        }
      }
    }
    return frame
  }

  func testBundledModelReadsNativeDefaultWallpaper() throws {
    let url = URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")
    guard FileManager.default.isReadableFile(atPath: url.path) else { throw XCTSkip("No native default HEIC on this Mac") }
    let model = WallpaperDepthService()
    let map = try XCTUnwrap(model.analyze(url))
    XCTAssertEqual(map.width, 518)
    XCTAssertEqual(map.height, 392)
    XCTAssertEqual(map.pixels.count, 518 * 392)
    XCTAssertGreaterThan(Int(map.pixels.max() ?? 0) - Int(map.pixels.min() ?? 0), 125)
  }

  func testFireworkOcclusionKeepsSameParticlesBehindNativeScene() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let weather = try WeatherRenderer(device: device, format: .bgra8Unorm, size: size, seed: 7)
    weather.setEffect(.fireworks)
    weather.simulation.intensity = .off
    for _ in 0..<60 { weather.simulation.step(dt: 1/60, cursor: distantCursor) }
    weather.simulation.burstFirework(at: size * 0.55, style: .dahlia, palette: 0, scale: 0.9)
    for _ in 0..<32 { weather.simulation.step(dt: 1/60, cursor: distantCursor) }
    let uncovered = try render(device: device) { encoder in weather.encode(with: encoder, light: SIMD3(repeating: 1)) }
    let wall = WallpaperDepth(width: 4, height: 4, imageSize: CGSize(width: 4, height: 4),
      pixels: Array(repeating: 230, count: 16))
    weather.wallpaperDepth = WallpaperDepth.Binding(texture: try XCTUnwrap(wall.texture(device: device)),
      coordinates: SIMD4(1, 1, 0, 0))
    weather.wallpaperBlend = 1
    let occluded = try render(device: device) { encoder in weather.encode(with: encoder, light: SIMD3(repeating: 1)) }
    XCTAssertGreaterThan(uncovered, 100)
    XCTAssertEqual(occluded, 0)
    weather.windowOccluders = [SIMD4(0, 0, size.x, size.y)]
    let overWindow = try render(device: device) { encoder in weather.encode(with: encoder, light: SIMD3(repeating: 1)) }
    XCTAssertEqual(overWindow, uncovered, "A real window in front of the wallpaper disables its depth mask")
    weather.cullsNativeOccluded = false
    let behindWindow = try render(device: device) { encoder in
      weather.prepare(light: SIMD3(repeating: 1))
      weather.encodeAtmosphere(with: encoder, includeGround: true, placement: .nativeBackground)
    }
    XCTAssertEqual(behindWindow, 0, "Effects composited behind real windows still use wallpaper depth")
    XCTAssertGreaterThan(weather.simulation.particleCount, 0)
  }

  func testFireworkLightUsesEmittedPalettesForTwoColourAndSingleColourShells() {
    let sim = WeatherSimulation(size: size, seed: 33)
    sim.setEffect(.fireworks)
    for (style, palette, expectedColours) in [(FireworkStyle.peony, 1, 2), (.dahlia, 2, 3), (.willow, 2, 1)] {
      let before = sim.particleCount
      sim.burstFirework(at: size / 2, style: style, palette: palette, scale: 1)
      let lights = sim.takeFireworkLights()
      let emitted = sim.particles.dropFirst(before).filter { $0.motion.w == 17 }
      let sparkColours = Set(emitted.map { SIMD3($0.color.x, $0.color.y, $0.color.z) })
      XCTAssertEqual(lights.count, expectedColours)
      XCTAssertEqual(Set(lights.map(\.color)), sparkColours)
      if style == .peony {
        XCTAssertGreaterThan(lights.map(\.radius).max()! - lights.map(\.radius).min()!, 12)
      }
    }
  }

  func testLightningAndDriftingLeavesSpanTheForegroundDepth() {
    let distant = LightningDepth(proximity: 0.12, touchesWindow: false)
    let nearby = LightningDepth(proximity: 0.95, touchesWindow: false)
    let crossing = LightningDepth(proximity: 0.28, touchesWindow: true)
    XCTAssertLessThan(distant.strike, 0.65)
    XCTAssertGreaterThan(nearby.cloud, 0.65)
    XCTAssertLessThan(crossing.at(0.25), 0.65)
    XCTAssertGreaterThan(crossing.at(0.75), 0.65)
    XCTAssertLessThan(SnowSimulation.driftingLeafDepth(0.6), 0.65)
    XCTAssertGreaterThan(SnowSimulation.driftingLeafDepth(0.93), 0.65)
  }

  func testFireworkRimTakesLocalColourAndCompositesOverFrost() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let edges = try WindowFrost(device: device, format: .bgra8Unorm)
    let frames: [SIMD4<Float>] = [SIMD4(110, 140, 510, 400)]
    let lights = [
      AtmosphereLight(point: SIMD2(170, 406), radius: 125, strength: 0.7, color: SIMD3(1, 0.09, 0.13)),
      AtmosphereLight(point: SIMD2(443, 406), radius: 125, strength: 0.7, color: SIMD3(0.05, 0.20, 1)),
    ]
    let pixels = try renderImage(device: device) { encoder in
      edges.encode(with: encoder, size: size, amount: 1, frames: frames, ids: [1])
      edges.encodeFireworkGlow(with: encoder, size: size, frames: frames, opacities: [1], lights: lights)
    }
    func pixel(_ x: Int, _ y: Int) -> SIMD4<Int> {
      let index = ((Int(size.y) - 1 - y) * Int(size.x) + x) * 4
      return SIMD4(Int(pixels[index + 2]), Int(pixels[index + 1]), Int(pixels[index]), Int(pixels[index + 3]))
    }
    let red = pixel(170, 396), blue = pixel(443, 396)
    XCTAssertGreaterThan(red.x - red.z, 45)
    XCTAssertGreaterThan(blue.z - blue.x, 65)
    XCTAssertEqual(pixel(170, 340).w, 0)
  }

  func testFireworkColourReflectsInsideWaterWithoutChangingCoverage() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let renderer = try WeatherRenderer(device: device, format: .bgra8Unorm, size: size, seed: 42)
    let weather = renderer.simulation
    weather.setEffect(.rain)
    weather.evaporates = false
    let pool = try XCTUnwrap(weather.water.first)
    for x in stride(from: Float(0), through: size.x, by: 4) { pool.hit(x: x, amount: 12, impulse: 0) }
    for _ in 0..<220 { weather.step(dt: 1/120, cursor: distantCursor) }
    renderer.prepare(light: SIMD3(repeating: 1))
    let plain = try renderImage(device: device) { renderer.encodeWater(with: $0, includeGround: true) }
    let lights = [
      AtmosphereLight(point: SIMD2(240, 320), radius: 160, strength: 1, color: SIMD3(1, 0, 0)),
      AtmosphereLight(point: SIMD2(563, 320), radius: 160, strength: 1, color: SIMD3(0, 0, 1)),
    ]
    let lit = try renderImage(device: device) { renderer.encodeWater(with: $0, includeGround: true, fireworkLights: lights[...]) }
    XCTAssertTrue(stride(from: 3, to: lit.count, by: 4).allSatisfy { plain[$0] == lit[$0] })
    var red = 0, blue = 0
    for i in stride(from: 0, to: lit.count, by: 4) {
      if lit[i+3] == 0 { continue }
      let x = i / 4 % Int(size.x)
      if abs(x-240) < 40 { red = max(red, Int(lit[i+2]) - Int(plain[i+2])) }
      if abs(x-563) < 40 { blue = max(blue, Int(lit[i]) - Int(plain[i])) }
    }
    XCTAssertGreaterThan(red, 15)
    XCTAssertGreaterThan(blue, 15)
  }

  func testEveryNewLayerProducesPixelsThroughMetal() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let renderer = try EnvironmentRenderer(device: device, format: .bgra8Unorm)
    for layer in EnvironmentLayer.allCases {
      var result = 0
      for t: Float in [0.5, 1.1, 5.0, 9.2] {
        let u = EnvironmentRenderer.Uniforms(
          viewport: SIMD4(size.x, size.y, 17+t, size.y-2),
          motion: SIMD4(distantCursor.x, distantCursor.y, 50, 1),
          sun: SIMD4(0.26, 0.54, 0.85, 0.5), moon: SIMD4(0.62, 0.74, 1, 1),
          event: SIMD4(t, 11, 0.53, 0.85), region: layer == .flash ? SIMD4(400, 200, 114, 0) : SIMD4(40, 95, 670, 360),
          color: SIMD4(1, 0.65, 0.36, 1))
        result = max(result, try render(device: device) { encoder in
          renderer.encode(layer, gain: 0.85, with: encoder, uniforms: u, saver: false)
        })
      }
      XCTAssertGreaterThan(result, 5, "No rendered pixels for \(layer)")
    }
  }

  func testWindAmbienceIsAudibleWithoutRainAndDecaysWhenStopped() throws {
    let mixer = try XCTUnwrap(sh_rain_create())
    defer { sh_rain_destroy(mixer) }
    var l = [Float](repeating: 0, count: 4096), r = l
    sh_rain_wind(mixer, 0.8)
    for _ in 0..<10 { sh_rain_render(mixer, &l, &r, 4096) }
    XCTAssertGreaterThan(l.reduce(0) { $0 + abs($1) }, 12)
    XCTAssertNotEqual(l, r)
    XCTAssertEqual(sh_rain_voice_count(mixer), 0)
    sh_rain_wind(mixer, 0)
    for _ in 0..<140 { sh_rain_render(mixer, &l, &r, 4096) }
    XCTAssertEqual(sh_rain_active(mixer), 0)
  }

  private func render(device: MTLDevice, draw: (MTLRenderCommandEncoder) -> Void) throws -> Int {
    let pixels = try renderImage(device: device, draw: draw)
    return stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + (pixels[$1] > 3 ? 1 : 0) }
  }

  private func renderImage(device: MTLDevice, draw: (MTLRenderCommandEncoder) -> Void) throws -> [UInt8] {
    let width = Int(size.x), height = Int(size.y)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = .renderTarget
    #if arch(x86_64)
    descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
    #else
    descriptor.storageMode = .shared
    #endif
    let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    let command = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer())
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    pass.colorAttachments[0].storeAction = .store
    let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: pass))
    draw(encoder)
    encoder.endEncoding()
    if texture.storageMode == .managed {
      let synchronize = try XCTUnwrap(command.makeBlitCommandEncoder())
      synchronize.synchronize(resource: texture)
      synchronize.endEncoding()
    }
    command.commit(); command.waitUntilCompleted()
    XCTAssertEqual(command.status, .completed, "\(String(describing: command.error))")
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    texture.getBytes(&pixels, bytesPerRow: width*4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    return pixels
  }
}
