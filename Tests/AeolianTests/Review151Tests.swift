import AppKit
import CoreLocation
import XCTest
@testable import Aeolian

final class Review151Tests: XCTestCase {
  func testCloudyAppleObservationCanRenderMeasuredPrecipitation() {
    func observation(_ rain: Double, preferred: WeatherEffect = .clouds) -> WeatherSnapshot {
      var result = WeatherSnapshot(time: Date().timeIntervalSince1970, weatherCode: 3,
        temperature: 10, windSpeed: 4, windDirection: 100, precipitation: rain, isDay: 1)
      result.precipitationUnit = "mm/h"
      result.preferredEffect = preferred
      result.reportedCondition = "Cloudy"
      result.cloudCover = 90
      return result
    }
    let cloudy = observation(1.1)
    XCTAssertEqual(cloudy.condition, "Cloudy")
    XCTAssertEqual(WeatherScene(weather: cloudy).primary, .rain)
    XCTAssertEqual(WeatherScene(weather: cloudy).dynamics?.cloudCover ?? 0, 0.9, accuracy: 0.0001)
    XCTAssertEqual(WeatherScene(weather: observation(0.2)).primary, .drizzle)
    XCTAssertEqual(WeatherScene(weather: observation(0)).primary, .clouds)
    XCTAssertEqual(WeatherScene(weather: observation(0.01)).primary, .clouds)
    XCTAssertEqual(WeatherScene(weather: observation(0, preferred: .drizzle)).primary, .clouds)
    XCTAssertEqual(WeatherScene(weather: observation(0, preferred: .rain)).primary, .clouds)
    XCTAssertEqual(WeatherScene(weather: observation(2,preferred:.snow)).primary, .snow)
  }

  func testDryThunderstormsDoNotEmitRainButManualLightningStillDoes() {
    var reading = WeatherSnapshot(time: Date().timeIntervalSince1970, weatherCode: 95,
      temperature: 10, windSpeed: 4, windDirection: 100, precipitation: 0, isDay: 1)
    reading.cloudCover = 100
    let simulation = WeatherSimulation(size: SIMD2(1000, 800), seed: 42)
    simulation.setEffect(.lightning)
    simulation.scene = WeatherScene(weather: reading)
    XCTAssertEqual(simulation.scene.primary, .lightning)
    for _ in 0..<240 { simulation.step(dt: 1 / 120, cursor: SIMD2(-1000, -1000)) }
    XCTAssertEqual(simulation.particleCount, 0)

    simulation.scene = WeatherScene(primary: .lightning)
    for _ in 0..<240 { simulation.step(dt: 1 / 120, cursor: SIMD2(-1000, -1000)) }
    XCTAssertGreaterThan(simulation.particleCount, 0)
  }
  private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

  func testAppleOnlyRequestsNeverContactTheFreeFallbackEvenForALegacySource() async {
    for source in WeatherSource.allCases {
      var appleCalls = 0, meteoCalls = 0
      do {
        _ = try await WeatherRequest.fetch(source: source, appleAvailable: true, retryDelay: 0,
          allowOpenMeteo: false,
          apple: { appleCalls += 1; throw URLError(.notConnectedToInternet) },
          openMeteo: { meteoCalls += 1; throw URLError(.badURL) })
        XCTFail("Unavailable Apple Weather must report an error")
      } catch {
        XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
      }
      XCTAssertEqual(appleCalls, 2)
      XCTAssertEqual(meteoCalls, 0)
    }
    #if APP_STORE
    XCTAssertEqual(WeatherSource.availableCases, [.apple])
    XCTAssertFalse(WeatherSource.allowsOpenMeteo)
    #endif
  }

  private func warning(_ id: String = "fog", start: Double = -60, expires: Double = 300,
    onset: Double? = nil, end: Double? = nil) -> LocalWeatherAlert {
    LocalWeatherAlert(id: id, summary: "Fog warning", source: "Test agency",
      detailsURL: URL(string: "https://example.com/warnings/\(id)")!, severity: .moderate,
      effective: now.addingTimeInterval(start), expires: now.addingTimeInterval(expires),
      onset: onset.map { now.addingTimeInterval($0) }, eventEnd: end.map { now.addingTimeInterval($0) })
  }

  func testWarningActivityIncludesStartAndExcludesEnd() {
    let alert = warning(start: 0, expires: 60)
    for (offset, expected) in [(-0.001, false), (0, true), (0.001, true), (59.999, true), (60, false), (61, false)] {
      XCTAssertEqual(alert.isActive(at: now.addingTimeInterval(offset)), expected)
    }
    let delayed = warning(onset: 30, end: 90)
    XCTAssertFalse(delayed.isActive(at: now))
    XCTAssertTrue(delayed.isActive(at: now.addingTimeInterval(30)))
    XCTAssertFalse(delayed.isActive(at: now.addingTimeInterval(90)))
    XCTAssertFalse(warning(start: 0, expires: 0).isActive(at: now))
    XCTAssertFalse(warning(start: 60, expires: 30).isActive(at: now))
  }

  @MainActor func testReviewWeatherWarningRefreshesBothMenusAndTheScene() {
    _ = NSApplication.shared
    var reading = WeatherSnapshot(time: now.timeIntervalSince1970, weatherCode: 3,
      temperature: 8, windSpeed: 4, windDirection: 270, precipitation: 0, isDay: 0)
    reading.alerts = [warning("future", onset: 30), warning("active"), warning("ended", end: -1), warning("expired", expires: -1)]
    XCTAssertEqual(reading.activeAlerts(at: now).map(\.id), ["active"])
    XCTAssertEqual(Set(reading.visibleAlerts(at: now).map(\.id)), ["future", "active", "ended"])
    XCTAssertEqual(reading.nextAlertBoundary(after: now), now.addingTimeInterval(30))
    XCTAssertEqual(WeatherScene(weather: reading, date: now).primary, .mist)
    // Use a current fixture here: the card supplies its own Date(), just as it
    // does when onboarding's weather request calls applyWeather().
    let shift = Date().timeIntervalSince(now)
    reading.alerts = reading.alerts.map { alert in
      var alert = alert
      alert.effective += shift; alert.expires += shift
      alert.onset = alert.onset?.addingTimeInterval(shift)
      alert.eventEnd = alert.eventEnd?.addingTimeInterval(shift)
      return alert
    }
    let card = WeatherMenuCard()
    card.update(reading: reading, place: "Review fixture", detail: "", status: "Weather ready", live: true)
    let app = AppDelegate(weather: LiveWeather(observesNetwork: false))
    let item = app.makeStatusItem()
    defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)); NSStatusBar.system.removeStatusItem(item) }
    let model = AeolianMenuModel(menu: item.menu!)
    model.reading = reading
    XCTAssertEqual(model.overviewAlerts.count, 3)
    XCTAssertEqual(model.presentationEffect, .mist)
    XCTAssertFalse(model.activeLayers.isEmpty)
  }

  private var domains: [String] = []
  private func isolatedDefaults() -> UserDefaults {
    let name = "Aeolian.review151.\(UUID())"; domains.append(name)
    return UserDefaults(suiteName: name)!
  }
  override func tearDown() {
    for name in domains { UserDefaults.standard.removePersistentDomain(forName: name) }
    super.tearDown()
  }
  private let installed = StoreRelease(version: AppVersion("0.15.1")!, build: 83)
  @MainActor private func wait(_ updater: StoreUpdater) async throws {
    for _ in 0..<200 {
      if updater.menuTitle != "Checking for Updates…" { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("Store update check did not finish")
  }

  @MainActor func testStoreChecksCompareTheCorrectChannelAndOnlyOpenAfterChoosingToUpdate() async throws {
    _ = NSApplication.shared
    for channel in [StoreUpdateChannel.testFlight, .appStore] {
      var opened: [StoreUpdateChannel] = []
      let newer = StoreRelease(version: AppVersion(channel == .testFlight ? "0.15.1" : "0.15.2")!, build: 84)
      let updater = StoreUpdater(defaults: isolatedDefaults(), installed: installed,
        resolveChannel: { channel }, fetchLatest: { source in XCTAssertEqual(source, channel); return newer },
        openDestination: { opened.append($0); return true })
      defer { updater.stop() }
      updater.check(); try await wait(updater)
      XCTAssertTrue(opened.isEmpty)
      XCTAssertTrue(updater.updateAvailable)
      XCTAssertEqual(updater.checkStatus, "Update available")
      XCTAssertEqual(updater.menuTitle, "Check for Updates…")
      XCTAssertNotNil(updater.lastCheckedAt)
      updater.openUpdate()
      XCTAssertEqual(opened, [channel])
    }
  }

  @MainActor func testBetaBuildNumbersAndLastCheckSurviveRelaunchAndClearAfterInstalling() async throws {
    _ = NSApplication.shared
    let defaults = isolatedDefaults()
    let latest = StoreRelease(version: installed.version, build: 84)
    let updater = StoreUpdater(defaults: defaults, installed: installed, now: { self.now },
      resolveChannel: { .testFlight }, fetchLatest: { _ in latest })
    defer { updater.stop() }
    updater.check(); try await wait(updater)
    XCTAssertTrue(updater.updateAvailable)
    XCTAssertEqual(updater.lastCheckedAt, now)
    let reopened = StoreUpdater(defaults: defaults, installed: installed)
    XCTAssertTrue(reopened.updateAvailable); XCTAssertEqual(reopened.lastCheckedAt, now)
    let upgraded = StoreUpdater(defaults: defaults, installed: latest)
    XCTAssertFalse(upgraded.updateAvailable); XCTAssertEqual(upgraded.checkStatus, "Up-To-Date")
    XCTAssertFalse(latest.isNewer(than: installed, channel: .appStore), "The public Store compares versions, not private build numbers")
  }

  @MainActor func testUnavailableReceiptAllowsChoiceAndFailedNetworkNeverReportsUpToDate() async throws {
    _ = NSApplication.shared
    let chosen = StoreUpdater(defaults: isolatedDefaults(), installed: installed,
      resolveChannel: { throw URLError(.notConnectedToInternet) }, fetchLatest: { source in
        XCTAssertEqual(source, .testFlight); return self.installed
      }, chooseDestination: { .testFlight })
    defer { chosen.stop() }
    chosen.check(); try await wait(chosen)
    XCTAssertEqual(chosen.channel, .testFlight)
    XCTAssertEqual(chosen.checkStatus, "Up-To-Date")
    let failed = StoreUpdater(defaults: isolatedDefaults(), installed: installed,
      resolveChannel: { .testFlight }, fetchLatest: { _ in throw URLError(.notConnectedToInternet) })
    defer { failed.stop() }
    failed.check(); try await wait(failed)
    XCTAssertFalse(failed.updateAvailable); XCTAssertEqual(failed.checkStatus, "Couldn't check")
    XCTAssertNotNil(failed.lastCheckedAt)
  }

  @MainActor func testCancellationAndFailedHandoffDoNotFalsifyAvailability() async throws {
    _ = NSApplication.shared
    var failures: [StoreUpdateChannel] = []
    let failed = StoreUpdater(defaults: isolatedDefaults(), installed: installed,
      resolveChannel: { .testFlight }, fetchLatest: { _ in StoreRelease(version: self.installed.version, build: 84) },
      openDestination: { _ in false }, showFailure: { failures.append($0) })
    defer { failed.stop() }
    failed.check(); try await wait(failed); failed.openUpdate()
    XCTAssertEqual(failures, [.testFlight]); XCTAssertTrue(failed.updateAvailable)
    var opens = 0
    let cancelled = StoreUpdater(defaults: isolatedDefaults(), installed: installed,
      resolveChannel: { .unknown }, openDestination: { _ in opens += 1; return true }, chooseDestination: { nil })
    defer { cancelled.stop() }
    cancelled.check(); try await wait(cancelled)
    XCTAssertEqual(opens, 0); XCTAssertNil(cancelled.lastCheckedAt)
    let stopped = StoreUpdater(defaults: isolatedDefaults(), installed: installed,
      resolveChannel: { try await Task.sleep(nanoseconds: 50_000_000); return .testFlight },
      fetchLatest: { _ in XCTFail("Cancelled resolution must not fetch"); return self.installed })
    stopped.check(); stopped.stop()
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertNil(stopped.lastCheckedAt)
  }

  func testBetaMetadataRejectsExpiredOrUnrelatedBuildsAndStoreRequiresTheCorrectApp() throws {
    func beta(_ id: String = "dev.grobb.Atmos", expiry: String = "2030-01-01T00:00:00Z") -> Data {
      Data("{\"schemaVersion\":1,\"bundleIdentifier\":\"\(id)\",\"version\":\"0.15.1\",\"build\":84,\"expiresAt\":\"\(expiry)\"}".utf8)
    }
    let release = try StoreUpdateService.decode(beta(), channel: .testFlight, at: now)
    XCTAssertTrue(release.isNewer(than: installed, channel: .testFlight))
    XCTAssertThrowsError(try StoreUpdateService.decode(beta("other.app"), channel: .testFlight, at: now))
    XCTAssertThrowsError(try StoreUpdateService.decode(beta(expiry: "2000-01-01T00:00:00Z"), channel: .testFlight, at: now))
    XCTAssertThrowsError(try StoreUpdateService.decode(Data("{\"results\":[]}".utf8), channel: .appStore, at: now))
    let listing = Data("{\"results\":[{\"trackId\":6832753164,\"bundleId\":\"dev.grobb.Atmos\",\"version\":\"0.15.2\"}]}".utf8)
    XCTAssertEqual(try StoreUpdateService.decode(listing, channel: .appStore, at: now).version, AppVersion("0.15.2"))
  }

  func testStoreServicesFetchSeparateFeedsAndRejectHTTPFailures() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Store151Protocol.self]
    let service = StoreUpdateService(session: URLSession(configuration: config), now: { self.now })
    Store151Protocol.reply = { request in
      XCTAssertEqual(request.url?.host, "raw.githubusercontent.com")
      XCTAssertEqual(request.url?.path, "/scott-g-robb/Aeolian/updates/testflight.json")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
      return (200, Data("{\"schemaVersion\":1,\"bundleIdentifier\":\"dev.grobb.Atmos\",\"version\":\"0.15.1\",\"build\":84,\"expiresAt\":\"2030-01-01T00:00:00Z\"}".utf8))
    }
    let beta = try await service.latest(for: .testFlight)
    XCTAssertTrue(beta.isNewer(than: installed, channel: .testFlight))
    Store151Protocol.reply = { request in
      XCTAssertEqual(request.url?.host, "itunes.apple.com")
      let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
      XCTAssertEqual(query?.first { $0.name == "id" }?.value, "6832753164")
      XCTAssertEqual(query?.first { $0.name == "entity" }?.value, "macSoftware")
      return (200, Data("{\"results\":[{\"trackId\":6832753164,\"bundleId\":\"dev.grobb.Atmos\",\"version\":\"0.15.2\"}]}".utf8))
    }
    let publicRelease = try await service.latest(for: .appStore)
    XCTAssertTrue(publicRelease.isNewer(than: installed, channel: .appStore))
    for status in [404, 429, 500] {
      Store151Protocol.reply = { _ in (status, Data()) }
      do { _ = try await service.latest(for: .testFlight); XCTFail("HTTP failures cannot establish update availability") }
      catch { XCTAssertTrue(error is StoreUpdateError) }
    }
  }

  @MainActor func testStoreBackgroundDiscoveryUpdatesTheBadgeWithoutOpeningAnInstaller() async throws {
    var requests = 0, opens = 0
    let updater = StoreUpdater(defaults: isolatedDefaults(), installed: installed,
      resolveChannel: { .testFlight }, fetchLatest: { _ in requests += 1; return StoreRelease(version: self.installed.version, build: 84) },
      openDestination: { _ in opens += 1; return true })
    defer { updater.stop() }
    updater.setAutomaticActivity(enabled: false, active: false); updater.checkAutomatically()
    XCTAssertEqual(requests, 0)
    updater.setAutomaticActivity(enabled: false, active: true); updater.checkAutomatically()
    try await wait(updater)
    XCTAssertEqual(requests, 1); XCTAssertEqual(opens, 0)
    XCTAssertTrue(updater.updateAvailable); XCTAssertNotNil(updater.lastCheckedAt)
  }

  #if !APP_STORE
  func testPublishedGitHubUpdateDownloadWhenRequested() async throws {
    guard ProcessInfo.processInfo.environment["AEOLIAN_LIVE_UPDATE_CHECK"] == "1" else {
      throw XCTSkip("Enable AEOLIAN_LIVE_UPDATE_CHECK to verify the published installer")
    }
    let service = GitHubUpdates()
    let release = try await service.latest()
    let version = try XCTUnwrap(release.version)
    let asset = try release.installer()
    let expected = try await service.expectedHash(for: asset, in: release)
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("Aeolian-update151-\(UUID())")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let image = workspace.appendingPathComponent("Aeolian.dmg")
    let download = UpdateDownload(destination: image, progress: { _, _, _ in })
    try await download.download(asset)
    XCTAssertEqual(try UpdateFiles.hash(image), expected)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let prepared = try await UpdateFiles.prepare(image: image, in: workspace,
      installed: root.appendingPathComponent("build/Aeolian.app"), version: version)
    XCTAssertEqual(Bundle(url: prepared.app)?.infoDictionary?["CFBundleShortVersionString"] as? String, version.description)
  }
  #endif
}

private final class Store151Protocol: URLProtocol {
  static var reply: (URLRequest) -> (Int, Data) = { _ in (500, Data()) }
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let (status, data) = Self.reply(request)
    client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
      httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
