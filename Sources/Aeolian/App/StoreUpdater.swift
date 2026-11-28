import AppKit
import Security
import StoreKit

enum StoreUpdateChannel: String, Equatable {
  case appStore, testFlight, unknown
  var name: String { self == .testFlight ? "TestFlight" : "App Store" }
}

/// Checks version metadata; Apple's clients still install Store and beta builds.
final class StoreUpdater {
  static let isStore = true
  var changed: () -> Void = {}
  private(set) var lastCheckedAt: Date?
  private(set) var channel: StoreUpdateChannel = .unknown
  private var latest: StoreRelease?
  private var checking = false
  private var checkFailed = false
  var updateAvailable: Bool {
    guard let latest, latest.expiresAt.map({ $0.timeIntervalSince(now()) > 0 }) != false else { return false }
    return latest.isNewer(than: installed, channel: channel)
  }
  var checkStatus: String {
    if checking { return "Checking…" }
    if checkFailed || latest?.expiresAt.map({ $0.timeIntervalSince(now()) <= 0 }) == true { return "Couldn't check" }
    if updateAvailable { return "Update available" }
    return latest == nil ? "Not checked yet" : "Up-To-Date"
  }
  var menuTitle: String { checking ? "Checking for Updates…" : "Check for Updates…" }
  private let installed: StoreRelease
  private let defaults: UserDefaults
  private let now: () -> Date
  private let resolveChannel: () async throws -> StoreUpdateChannel
  private let fetchLatest: (StoreUpdateChannel) async throws -> StoreRelease
  private let openDestination: (StoreUpdateChannel) -> Bool
  private let chooseDestination: () -> StoreUpdateChannel?
  private let showFailure: (StoreUpdateChannel) -> Void
  private var task: Task<Void, Never>?
  private var generation = 0
  private var panel: UpdatePanel?
  private var timer: Timer?
  private var active = false

  init(defaults: UserDefaults = .standard,
    installed: StoreRelease = StoreRelease(
      version: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) ?? .zero,
      build: Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0),
    now: @escaping () -> Date = Date.init,
    resolveChannel: @escaping () async throws -> StoreUpdateChannel = StoreUpdater.resolveChannel,
    fetchLatest: @escaping (StoreUpdateChannel) async throws -> StoreRelease = { try await StoreUpdateService().latest(for: $0) },
    openDestination: @escaping (StoreUpdateChannel) -> Bool = StoreUpdater.openDestination,
    chooseDestination: @escaping () -> StoreUpdateChannel? = StoreUpdater.chooseDestination,
    showFailure: @escaping (StoreUpdateChannel) -> Void = StoreUpdater.showFailure) {
    self.defaults = defaults; self.installed = installed; self.now = now
    self.resolveChannel = resolveChannel; self.fetchLatest = fetchLatest
    self.openDestination = openDestination; self.chooseDestination = chooseDestination; self.showFailure = showFailure
    if let saved = defaults.string(forKey: "storeUpdates.channel").flatMap(StoreUpdateChannel.init(rawValue:)), saved != .unknown {
      load(saved)
    }
  }
  deinit { timer?.invalidate(); task?.cancel() }

  func setAutomaticActivity(enabled: Bool, active: Bool) {
    self.active = active
    guard active else { timer?.invalidate(); timer = nil; return }
    guard timer == nil else { return }
    let due = max(now().timeIntervalSince1970 + 1, (lastCheckedAt?.timeIntervalSince1970 ?? 0) + 7200)
    let timer = Timer(fire: Date(timeIntervalSince1970: due), interval: 7200, repeats: true) { [weak self] _ in
      self?.checkAutomatically()
    }
    timer.tolerance = 30
    RunLoop.main.add(timer, forMode: .common); self.timer = timer
  }
  func checkAutomatically() { if active { performCheck(manual: false) } }
  func check() {
    if checking { cancelCheck() }
    performCheck(manual: true)
  }

  private func performCheck(manual: Bool) {
    guard task == nil else { return }
    generation += 1; let token = generation
    checking = true; checkFailed = false
    if manual {
      let panel = self.panel ?? UpdatePanel(); self.panel = panel
      panel.show(title: "Checking for updates…", detail: "Looking for the latest Aeolian.", primary: "", secondary: "Cancel", working: true)
      panel.secondaryAction = { [weak self] in self?.cancelCheck() }
    }
    let resolve = resolveChannel, fetch = fetchLatest
    task = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        var source = (try? await WeatherAttempt.run(timeout: 5, operation: resolve)) ?? .unknown
        guard generation == token, !Task.isCancelled else { return }
        if source == .unknown {
          source = channel
          if source == .unknown, manual {
            panel?.close(); panel = nil
            guard let chosen = chooseDestination() else { cancelCheck(); return }
            source = chosen
          }
        }
        guard source != .unknown else { throw StoreUpdateError.unavailable }
        if source != channel { load(source) }
        let selected = source
        let release = try await WeatherAttempt.run(timeout: 15) { try await fetch(selected) }
        guard generation == token, !Task.isCancelled else { return }
        latest = release; checking = false; checkFailed = false; task = nil
        lastCheckedAt = now(); save(); reschedule(); changed()
        if manual { showResult() }
      } catch {
        guard generation == token, !Task.isCancelled else { return }
        checking = false; checkFailed = true; task = nil
        lastCheckedAt = now(); save(); reschedule(); changed()
        if manual {
          let panel = self.panel ?? UpdatePanel(); self.panel = panel
          panel.show(title: "Couldn't check for updates", detail: error.localizedDescription,
            primary: "Try Again", secondary: "Close")
          panel.primaryAction = { [weak self] in self?.check() }
          panel.secondaryAction = { [weak self] in self?.closePanel() }
        }
      }
    }
    changed()
  }

  private func showResult() {
    let panel = self.panel ?? UpdatePanel(); self.panel = panel
    if updateAvailable, let latest {
      let build = channel == .testFlight ? " (\(latest.build))" : ""
      panel.show(title: "Aeolian \(latest.version)\(build) is available",
        detail: "You're using Aeolian \(installed.version) (\(installed.build)). Install the update through \(channel.name).",
        primary: "Open \(channel.name)", secondary: "Not Now")
      panel.primaryAction = { [weak self] in self?.openUpdate() }
    } else {
      panel.show(title: "Aeolian is up to date.", detail: "You're using Aeolian \(installed.version) (\(installed.build)).", primary: "Done")
      panel.primaryAction = { [weak self] in self?.closePanel() }
    }
    panel.secondaryAction = { [weak self] in self?.closePanel() }
  }
  func openUpdate() {
    guard channel != .unknown else { return }
    if openDestination(channel) { closePanel() } else { showFailure(channel) }
  }
  private func closePanel() { panel?.close(); panel = nil }
  private func cancelCheck() {
    generation += 1; task?.cancel(); task = nil; checking = false; closePanel(); changed()
  }
  func stop() { active = false; timer?.invalidate(); timer = nil; cancelCheck() }
  /// Verifies the installed distribution's real metadata access without opening
  /// windows or printing receipts, account identifiers or signing material.
  static func verifyUpdateAccess() async throws {
    let channel = try await WeatherAttempt.run(timeout: 5) { try await resolveChannel() }
    guard channel != .unknown,
      let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init),
      let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init)
    else { throw StoreUpdateError.unavailable }
    let latest = try await WeatherAttempt.run(timeout: 15) { try await StoreUpdateService().latest(for: channel) }
    let available = latest.isNewer(than: StoreRelease(version: version, build: build), channel: channel)
    if CommandLine.arguments.contains("--expect-update") && !available { throw StoreUpdateError.invalidResponse }
    if CommandLine.arguments.contains("--expect-current") && available { throw StoreUpdateError.invalidResponse }
    print("\(channel.name) update feed verified: installed \(version) (\(build)), latest \(latest.version) (\(latest.build)), update available: \(available)")
  }
  private func reschedule() { timer?.invalidate(); timer = nil; setAutomaticActivity(enabled: false, active: active) }
  private var key: String { "storeUpdates.\(channel.rawValue)." }
  private func load(_ source: StoreUpdateChannel) {
    channel = source
    lastCheckedAt = defaults.object(forKey: key + "checkedAt") as? Date
    checkFailed = defaults.bool(forKey: key + "failed")
    latest = defaults.string(forKey: key + "version").flatMap(AppVersion.init).map {
      StoreRelease(version: $0, build: defaults.integer(forKey: key + "build"),
        expiresAt: defaults.object(forKey: key + "expiresAt") as? Date)
    }
  }
  private func save() {
    guard channel != .unknown else { return }
    defaults.set(channel.rawValue, forKey: "storeUpdates.channel")
    defaults.set(lastCheckedAt, forKey: key + "checkedAt")
    defaults.set(checkFailed, forKey: key + "failed")
    if let latest {
      defaults.set(latest.version.description, forKey: key + "version")
      defaults.set(latest.build, forKey: key + "build")
      defaults.set(latest.expiresAt, forKey: key + "expiresAt")
    }
  }

  private static func resolveChannel() async throws -> StoreUpdateChannel {
    // macOS TestFlight receipts are named "receipt", too. Its Apple-issued
    // signing certificate identifies the beta offline; this is only routing.
    var code: SecCode?
    if SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code {
      var info: CFDictionary?
      var staticCode: SecStaticCode?
      if SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode,
        SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
        let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
        let certificate = certificates.first {
        var name: CFString?
        if SecCertificateCopyCommonName(certificate, &name) == errSecSuccess, name as String? == "TestFlight Beta Distribution" {
          return .testFlight
        }
      }
    }
    if Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" { return .testFlight }
    guard Bundle.main.bundleIdentifier == "dev.grobb.Atmos",
      let receipt = Bundle.main.appStoreReceiptURL, FileManager.default.fileExists(atPath: receipt.path)
    else { return .unknown }
    let result = try await AppTransaction.shared
    guard case .verified(let transaction) = result else { return .unknown }
    switch transaction.environment {
    case .production: return .appStore
    case .sandbox: return .testFlight
    default: return .unknown
    }
  }
  private static func openDestination(_ channel: StoreUpdateChannel) -> Bool {
    switch channel {
    case .testFlight:
      if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TestFlight") { return NSWorkspace.shared.open(app) }
      return NSWorkspace.shared.open(URL(string: "macappstore://itunes.apple.com/app/id899247664")!)
    case .appStore: return NSWorkspace.shared.open(URL(string: "macappstore://itunes.apple.com/app/id6832753164")!)
    case .unknown: return false
    }
  }
  private static func chooseDestination() -> StoreUpdateChannel? {
    let alert = NSAlert()
    alert.messageText = "Where did you install Aeolian?"
    alert.informativeText = "Choose TestFlight for beta builds or the App Store for public releases."
    alert.addButton(withTitle: "TestFlight"); alert.addButton(withTitle: "App Store"); alert.addButton(withTitle: "Cancel")
    NSApp.activate(ignoringOtherApps: true)
    switch alert.runModal() {
    case .alertFirstButtonReturn: return .testFlight
    case .alertSecondButtonReturn: return .appStore
    default: return nil
    }
  }
  private static func showFailure(_ channel: StoreUpdateChannel) {
    let alert = NSAlert(); alert.messageText = "Couldn't open \(channel.name)"
    alert.informativeText = "Open \(channel.name) from Applications to install the update, then try again."
    alert.addButton(withTitle: "OK"); NSApp.activate(ignoringOtherApps: true); alert.runModal()
  }
}
