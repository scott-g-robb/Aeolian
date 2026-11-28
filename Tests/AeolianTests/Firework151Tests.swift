import AppKit
import CoreLocation
import MetalKit
import XCTest
@testable import Aeolian

private final class CelebrationLocation: WeatherLocationClient {
  var authorizationStatus: CLAuthorizationStatus = .authorizedAlways
  weak var delegate: CLLocationManagerDelegate?
  private let sender = CLLocationManager()
  var requests = 0
  func requestWhenInUseAuthorization() { XCTFail("A calendar test must not request a system permission") }
  func requestLocation() {
    requests += 1
    delegate?.locationManager?(sender, didUpdateLocations: [CLLocation(
      coordinate: CLLocationCoordinate2D(latitude: 51.5, longitude: -0.1), altitude: 0,
      horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: Date())])
  }
  func stopUpdatingLocation() {}
}

final class Firework151Tests: XCTestCase {
  private let away = SIMD2<Float>(-1000, -1000)
  private let london = TimeZone(identifier: "Europe/London")!
  private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0,
    zone: TimeZone? = nil) -> Date {
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone ?? london
    return calendar.date(from: DateComponents(year: year, month: month, day: day,
      hour: hour, minute: minute, second: 0))!
  }

  func testNewYearStartsExactlyAtMidnightAndLastsThirtyMinutesWithoutReplays() throws {
    let midnight = date(2027, 1, 1, 0)
    for (offset, active) in [(-1.0, false), (0, true), (1, true), (900, true), (1799.999, true), (1800, false), (3600, false)] {
      XCTAssertEqual(FireworkCalendar.active(at: midnight.addingTimeInterval(offset),
        countryCode: "GB", timeZone: london)?.key == "new-year", active)
    }
    XCTAssertNil(FireworkCalendar.active(at: date(2026, 12, 31, 20), countryCode: "GB", timeZone: london))
    let late = try XCTUnwrap(FireworkCalendar.active(at: midnight.addingTimeInterval(1200), countryCode: "GB", timeZone: london))
    XCTAssertEqual(late.ends.timeIntervalSince(midnight), 1800)
    XCTAssertEqual(FireworkCalendar.nextBoundary(after: midnight.addingTimeInterval(1200),
      countryCode: "GB", timeZone: london), late.ends)
    XCTAssertGreaterThan(try XCTUnwrap(FireworkCalendar.nextBoundary(after: late.ends,
      countryCode: "GB", timeZone: london)).timeIntervalSince(late.ends), 1800)
  }

  func testEveningCelebrationsAreRegionalAndNeverRunAllDay() {
    for (country, name, month, day, hour, minute) in [
      ("GB", "guy-fawkes", 11, 5, 20, 0), ("US", "independence-day", 7, 4, 21, 30),
      ("CA", "canada-day", 7, 1, 22, 0), ("FR", "bastille-day", 7, 14, 23, 0),
    ] {
      let start = date(2027, month, day, hour, minute)
      XCTAssertEqual(FireworkCalendar.active(at: start, countryCode: country, timeZone: london)?.key, name)
      XCTAssertNil(FireworkCalendar.active(at: start.addingTimeInterval(-1), countryCode: country, timeZone: london))
      XCTAssertNil(FireworkCalendar.active(at: start.addingTimeInterval(1800), countryCode: country, timeZone: london))
      XCTAssertNil(FireworkCalendar.active(at: date(2027, month, day, 12), countryCode: country, timeZone: london))
    }
    XCTAssertNil(FireworkCalendar.active(at: date(2027, 11, 5, 20), countryCode: "US", timeZone: london))
  }

  func testDiwaliUsesTheChangingFestivalDateAndSingaporeVariant() throws {
    for (year, month, day) in [(2026, 11, 8), (2027, 10, 29), (2028, 10, 17), (2029, 11, 5), (2030, 10, 26)] {
      XCTAssertEqual(FireworkCalendar.active(at: date(year, month, day, 20), countryCode: "IN", timeZone: london)?.key, "diwali")
    }
    XCTAssertEqual(FireworkCalendar.active(at: date(2027, 10, 28, 20), countryCode: "SG", timeZone: london)?.name, "Deepavali")
    XCTAssertNil(FireworkCalendar.active(at: date(2027, 10, 29, 20), countryCode: "SG", timeZone: london))
    XCTAssertNil(FireworkCalendar.active(at: date(2026, 11, 9, 20), countryCode: "SG", timeZone: london),
      "A substitute bank holiday must not repeat the festival")
  }

  func testLunarNewYearAndTimeZonesWorkAcrossGregorianYears() throws {
    let singapore = try XCTUnwrap(TimeZone(identifier: "Asia/Singapore"))
    for (year, month, day) in [(2026, 2, 17), (2027, 2, 6), (2028, 1, 26)] {
      let start = date(year, month, day, 0, zone: singapore)
      XCTAssertEqual(FireworkCalendar.active(at: start, countryCode: "SG", timeZone: singapore)?.key, "lunar-new-year")
      XCTAssertNil(FireworkCalendar.active(at: start.addingTimeInterval(1800), countryCode: "SG", timeZone: singapore))
    }
    let auckland = try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))
    let instant = date(2027, 1, 1, 0, zone: auckland)
    XCTAssertNotNil(FireworkCalendar.active(at: instant, countryCode: "NZ", timeZone: auckland))
    XCTAssertNil(FireworkCalendar.active(at: instant, countryCode: "GB", timeZone: london))
    XCTAssertNil(FireworkCalendar.active(at: Date(timeIntervalSince1970: .nan), countryCode: "GB", timeZone: london))
  }

  func testEveryReasonLinksToAGoogleSearchOfItsActualEvent() throws {
    for country in ["GB", "IN", "SG", "US", "CA", "FR", "CN", "NZ"] {
      for event in FireworkCalendar.windows(year: 2027, countryCode: country, timeZone: london) {
        let url = try XCTUnwrap(URLComponents(url: event.searchURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(url.scheme, "https"); XCTAssertEqual(url.host, "www.google.com"); XCTAssertEqual(url.path, "/search")
        XCTAssertEqual(url.queryItems?.first { $0.name == "q" }?.value, "\(event.name) 2027")
        XCTAssertEqual(event.ends.timeIntervalSince(event.starts), 1800)
      }
    }
  }

  func testOptionalBirthdayUsesThirtyMinuteEveningWindowAndDoesNotExposeTheDateInSearch() throws {
    let birthday=try XCTUnwrap(FireworkBirthday(month:6,day:15))
    let start=date(2027,6,15,20)
    XCTAssertNil(FireworkCalendar.active(at:start,countryCode:"GB",timeZone:london))
    let event=try XCTUnwrap(FireworkCalendar.active(at:start,countryCode:"GB",timeZone:london,birthday:birthday))
    XCTAssertEqual(event.key,"birthday");XCTAssertEqual(event.ends.timeIntervalSince(start),1800)
    XCTAssertEqual(FireworkCalendar.nextBoundary(after:start.addingTimeInterval(-1),countryCode:"GB",timeZone:london,birthday:birthday),start)
    XCTAssertNil(FireworkCalendar.active(at:start.addingTimeInterval(1800),countryCode:"GB",timeZone:london,birthday:birthday))
    XCTAssertEqual(URLComponents(url:event.searchURL,resolvingAgainstBaseURL:false)?.queryItems?.first?.value,"Birthday celebration 2027")
    XCTAssertNil(FireworkBirthday(month:2,day:30));XCTAssertNil(FireworkBirthday(month:13,day:1))
    let leap=try XCTUnwrap(FireworkBirthday(month:2,day:29))
    XCTAssertEqual(FireworkCalendar.active(at:date(2027,2,28,20),countryCode:nil,timeZone:london,birthday:leap)?.key,"birthday")
    XCTAssertEqual(FireworkCalendar.active(at:date(2028,2,29,20),countryCode:nil,timeZone:london,birthday:leap)?.key,"birthday")
  }

  func testNewYearHasOverlappingVolleysAndMoreActivityWithinTheSameParticleBudget() throws {
    var rocketFrames:[Int]=[]
    for celebration in [false,true] {
      let sim=WeatherSimulation(size:SIMD2(1200,900),seed:11)
      sim.setEffect(.fireworks)
      if celebration {sim.scene.celebration=FireworkCalendar.active(at:date(2027,1,1,0),countryCode:"GB",timeZone:london)}
      var overlap=false,frames=0,maximum=0
      for _ in 0..<3600 {
        sim.step(dt:1/60,cursor:away)
        let rockets=sim.particles.filter{$0.motion.w==16}.count
        frames += rockets;overlap = overlap || rockets>1;maximum=max(maximum,sim.particleCount)
      }
      rocketFrames.append(frames)
      XCTAssertLessThan(maximum,3200)
      if celebration {XCTAssertTrue(overlap)}
      sim.retire();for _ in 0..<600 {sim.step(dt:1/60,cursor:away)};XCTAssertTrue(sim.isEmpty)
    }
    XCTAssertGreaterThan(rocketFrames[1],rocketFrames[0]*2)
  }

  func testFireworksLaunchBurstStayBoundedAndFadeAfterTheirWindow() {
    let sim = WeatherSimulation(size: SIMD2(1000, 800), seed: 7)
    sim.setEffect(.fireworks); sim.intensity = .heavy
    var sawRocket = false, sawBurst = false, maximum = 0
    for _ in 0..<7200 {
      sim.step(dt: 1/60, cursor: away)
      sawRocket = sawRocket || sim.particles.contains { $0.motion.w == 16 }
      sawBurst = sawBurst || sim.particles.contains { $0.motion.w == 17 }
      maximum = max(maximum, sim.particleCount)
      XCTAssertTrue(sim.particles.allSatisfy { $0.rect.x.isFinite && $0.rect.y.isFinite && $0.life.x < $0.life.y })
    }
    XCTAssertTrue(sawRocket); XCTAssertTrue(sawBurst); XCTAssertLessThan(maximum, 3200)
    XCTAssertTrue(sim.water.allSatisfy { $0.volume == 0 }, "Fireworks do not create rain or deposits")
    sim.retire()
    for _ in 0..<600 { sim.step(dt: 1/60, cursor: away) }
    XCTAssertTrue(sim.isEmpty, "Only existing sparks finish; no rockets launch after the event ends")
  }

  func testReducedMotionUsesFewerSlowerBursts() {
    var populations: [Int] = []
    for reduced in [false, true] {
      let sim = WeatherSimulation(size: SIMD2(1000, 800), seed: 7)
      sim.setEffect(.fireworks); sim.reducedMotion = reduced
      var maximum = 0
      for _ in 0..<7200 { sim.step(dt: 1/60, cursor: away); maximum = max(maximum, sim.particleCount) }
      populations.append(maximum)
    }
    XCTAssertGreaterThan(populations[1], 0); XCTAssertLessThan(populations[1], populations[0] / 2)
  }

  func testAerialShellSlowsToItsApexBeforeTheFuseBreaks() throws {
    let sim = WeatherSimulation(size: SIMD2(1200, 900), seed: 5)
    sim.setEffect(.fireworks); sim.launchFirework(style: .willow)
    let launch = try XCTUnwrap(sim.particles.first { $0.motion.w == 16 })
    XCTAssertGreaterThan(launch.life.y, 3)
    var last = launch
    for _ in 0..<600 {
      sim.step(dt: 1/120, cursor: away)
      if let rocket = sim.particles.first(where: { $0.motion.w == 16 }) { last = rocket }
      else { break }
    }
    XCTAssertLessThan(abs(last.motion.y), 3, "The shell must not burst while still racing upwards")
    XCTAssertGreaterThan(last.rect.y, 400)
    XCTAssertTrue(sim.particles.contains { $0.motion.w == 17 })
    XCTAssertTrue(sim.particles.contains { $0.motion.w == 18 }, "The burning lift charge leaves an ember wake")
  }

  func testLongBurningStarsHavePersistentWakesThatRemainBehindWindowsAndExpire() {
    let sim = WeatherSimulation(size: SIMD2(1000, 800), seed: 9)
    sim.setEffect(.fireworks)
    sim.burstFirework(at: SIMD2(500, 500), style: .brocade, palette: 0, scale: 1)
    sim.stopEmission()
    for _ in 0..<120 { sim.step(dt: 1/60, cursor: away) }
    XCTAssertGreaterThan(sim.particles.filter { $0.motion.w == 18 }.count, 500)
    XCTAssertLessThan(sim.particleCount, 3200)
    sim.retire()
    for _ in 0..<600 { sim.step(dt: 1/60, cursor: away) }
    XCTAssertTrue(sim.isEmpty)
  }

  func testRealFireworkRecipesHaveDistinctGeometryTrailsAndSecondaryBreaks() throws {
    let point = SIMD2<Float>(500, 400)
    var signatures = Set<String>()
    for style in FireworkStyle.allCases {
      let sim = WeatherSimulation(size: SIMD2(1000, 800), seed: 83)
      sim.setEffect(.fireworks)
      sim.burstFirework(at: point, style: style, palette: 3, scale: 1)
      let stars = sim.particles.filter { $0.motion.w == 17 }
      XCTAssertFalse(stars.isEmpty, "\(style)")
      let duration = stars.map { $0.life.y }.max() ?? 0
      signatures.insert("\(stars.count)-\(stars.first?.life.z ?? 0)-\(Int(duration*10))")
      switch style {
      case .peony:
        XCTAssertTrue(stars.allSatisfy { $0.life.z == 0 }, "Peonies have clean coloured stars")
      case .willow:
        XCTAssertGreaterThan(duration, 3.5)
        XCTAssertTrue(stars.allSatisfy { $0.life.z == 2 })
        XCTAssertEqual(Set(stars.map { $0.color.x }).count, 1)
      case .palm:
        XCTAssertTrue(stars.allSatisfy { $0.motion.y >= 0 }, "Palm comets fan upwards into drooping fronds")
      case .crossette, .crackle:
        XCTAssertTrue(stars.allSatisfy { $0.life.z < 0 })
        // Allow the already-created stars to split, without a scheduled rocket
        // interfering with this isolated recipe's population/position check.
        sim.launchFirework(style: .firecrackers)
        var children = false
        for _ in 0..<100 {
          sim.step(dt: 1/60, cursor: away)
          children = children || sim.particles.contains { $0.motion.w == 17 && $0.life.z >= 0 && $0.rect.y > 150 }
        }
        XCTAssertTrue(children, "\(style) needs a delayed second break rather than another uniform sphere")
      case .firecrackers:
        XCTAssertLessThan(stars.count, 20); XCTAssertLessThan(duration, 0.8)
      case .brocade:
        XCTAssertTrue(stars.allSatisfy { $0.life.z == 2 }); XCTAssertGreaterThan(duration, 4)
      case .chrysanthemum:
        XCTAssertTrue(stars.allSatisfy { $0.life.z == 1 })
        XCTAssertGreaterThan(Set(stars.map { $0.color.x }).count, 1)
      case .dahlia:
        XCTAssertTrue(stars.allSatisfy {$0.life.z == 0});XCTAssertLessThan(stars.count,100)
        XCTAssertGreaterThan(duration,3.8)
      case .horsetail:
        XCTAssertTrue(stars.allSatisfy {$0.motion.y < 0 && $0.life.z == 2})
        XCTAssertGreaterThan(duration,4.5)
      }
    }
    XCTAssertEqual(signatures.count, FireworkStyle.allCases.count)
  }

  func testFireworkSelectionCoversEveryStyleWithoutAdjacentRepetition() {
    let sim = WeatherSimulation(size: SIMD2(1000, 800), seed: 81)
    sim.setEffect(.fireworks)
    var styles: [FireworkStyle] = []
    for _ in 0..<FireworkStyle.allCases.count*3 {
      sim.launchFirework()
      if let style = sim.lastFireworkStyle { styles.append(style) }
    }
    for offset in stride(from: 0, to: styles.count, by: FireworkStyle.allCases.count) {
      XCTAssertEqual(Set(styles[offset..<(offset+FireworkStyle.allCases.count)]), Set(FireworkStyle.allCases))
    }
    XCTAssertFalse(zip(styles, styles.dropFirst()).contains { $0 == $1 })
  }

  func testEveryFireworkStyleFinishesAndSecondaryBreaksStopOnClearAndRetirement() {
    for style in FireworkStyle.allCases {
      for clearing in [false, true] {
        let sim = WeatherSimulation(size: SIMD2(1000, 800), seed: 81)
        sim.setEffect(.fireworks); sim.launchFirework(style: style)
        if clearing { sim.clear() } else { sim.retire() }
        for _ in 0..<600 { sim.step(dt: 1/60, cursor: away) }
        if clearing { sim.retire(); for _ in 0..<600 { sim.step(dt: 1/60, cursor: away) } }
        XCTAssertTrue(sim.isEmpty, "\(style) must not leave invisible launchers or endless child particles")
        XCTAssertTrue(sim.water.allSatisfy { $0.volume == 0 })
      }
    }
  }

  @MainActor func testCelebrationsLayerOverWeatherAndEndWithoutResettingPuddles() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let renderer = try Renderer(device: device, pixelFormat: .rgba8Unorm,
      simulation: SnowSimulation(width: 1000, height: 800, snowfall: .steady))
    var scene = WeatherScene(primary: .rain, stacked: .leaves, wildlife: .birds)
    scene.celebration = FireworkCalendar.active(at: date(2027, 1, 1, 0), countryCode: "GB", timeZone: london)
    renderer.setScene(scene, calm: false)
    XCTAssertEqual(Set(renderer.overlays.map(\.effect)), [.leaves, .birds, .fireworks])
    for i in 0..<600 { renderer.step(dt: 1/60, cursor: away, now: Double(i)/60) }
    XCTAssertEqual(renderer.effect, .rain)
    let volume = renderer.weather.water.reduce(Float(0)) { $0 + $1.volume }
    XCTAssertGreaterThan(volume, 0)
    XCTAssertEqual(scene.menuLayers.filter { $0.effect == .fireworks }.count, 1)
    scene.celebration = nil
    renderer.setScene(scene, calm: false)
    XCTAssertFalse(renderer.overlays.contains { $0.effect == .fireworks })
    XCTAssertEqual(renderer.weather.water.reduce(Float(0)) { $0 + $1.volume }, volume, accuracy: 0.001)
  }

  @MainActor func testCelebrationBoundaryRefreshesTheSceneWithoutRefetchingWeather() async throws {
    _ = NSApplication.shared
    let previous = UserDefaults.standard.object(forKey: "celebrationFireworks")
    defer { if let previous { UserDefaults.standard.set(previous, forKey: "celebrationFireworks") }
      else { UserDefaults.standard.removeObject(forKey: "celebrationFireworks") } }
    Preferences.celebrationFireworks = true
    let location = CelebrationLocation(); var requests = 0, callbacks = 0, boundaries = 0
    var timing = LiveWeather.Timing()
    timing.celebrationBoundary = { now, _ in
      boundaries += 1
      return boundaries == 1 ? now.addingTimeInterval(0.15) : nil
    }
    let weather = LiveWeather(makeLocation: { location }, appleAvailable: { true }, requestWeather: { _, _, _ in
      requests += 1
      return .apple(AppleWeather.Reading(snapshot: WeatherSnapshot(time: Date().timeIntervalSince1970,
        weatherCode: 0, temperature: 12, windSpeed: 4, windDirection: 0, precipitation: 0, isDay: 0),
        attribution: .init(combinedMarkDarkURL: URL(string: "https://example.test/logo")!,
          legalPageURL: URL(string: "https://example.test/legal")!)))
    }, observesNetwork: false, resolvesNames: false, timing: timing)
    defer { weather.stop() }
    weather.changed = { callbacks += 1 }
    weather.setEnabled(true)
    for _ in 0..<100 where weather.snapshot == nil { try await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertNotNil(weather.snapshot)
    let before = callbacks
    try await Task.sleep(nanoseconds: 250_000_000)
    XCTAssertGreaterThan(callbacks, before)
    XCTAssertEqual(requests, 1); XCTAssertEqual(location.requests, 1)
    XCTAssertEqual(boundaries, 2, "The start/end timer owns calendar transitions, independently of weather polling")
  }
}
