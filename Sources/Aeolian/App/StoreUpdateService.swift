import Foundation

struct StoreRelease: Equatable {
  let version: AppVersion
  let build: Int
  var expiresAt: Date? = nil

  func isNewer(than installed: StoreRelease, channel: StoreUpdateChannel) -> Bool {
    version > installed.version || (channel == .testFlight && version == installed.version && build > installed.build)
  }
}

enum StoreUpdateError: LocalizedError {
  case invalidResponse, unavailable, expiredBeta
  var errorDescription: String? {
    switch self {
    case .invalidResponse: return "The update information couldn't be verified. Please try again."
    case .unavailable: return "Update information is currently unavailable. Check your connection and try again."
    case .expiredBeta: return "The published beta information has expired. Open TestFlight to check the builds available to your account."
    }
  }
}

/// Public metadata only. TestFlight installation remains with Apple's client;
/// no App Store Connect credentials or private tester information leave it.
struct StoreUpdateService {
  static let betaURL = URL(string: "https://raw.githubusercontent.com/scott-g-robb/Aeolian/updates/testflight.json")!
  let session: URLSession
  let now: () -> Date
  init(session: URLSession = URLSession(configuration: .ephemeral), now: @escaping () -> Date = Date.init) {
    self.session = session; self.now = now
  }

  func latest(for channel: StoreUpdateChannel) async throws -> StoreRelease {
    let url: URL
    switch channel {
    case .testFlight:
      var parts = URLComponents(url: Self.betaURL, resolvingAgainstBaseURL: false)!
      parts.queryItems = [URLQueryItem(name: "check", value: String(Int(now().timeIntervalSince1970 / 60)))]
      url = parts.url!
    case .appStore:
      var parts = URLComponents(string: "https://itunes.apple.com/lookup")!
      let region = Locale.current.region?.identifier.lowercased() ?? "us"
      parts.queryItems = [URLQueryItem(name: "id", value: "6832753164"),
        URLQueryItem(name: "entity", value: "macSoftware"),
        URLQueryItem(name: "country", value: region.count == 2 ? region : "us")]
      url = parts.url!
    case .unknown: throw StoreUpdateError.unavailable
    }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 65_536 else {
      throw StoreUpdateError.unavailable
    }
    return try Self.decode(data, channel: channel, at: now())
  }

  static func decode(_ data: Data, channel: StoreUpdateChannel, at now: Date) throws -> StoreRelease {
    switch channel {
    case .testFlight:
      struct Beta: Decodable {
        let schemaVersion: Int
        let bundleIdentifier: String
        let version: String
        let build: Int
        let expiresAt: Date
      }
      let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
      guard let beta = try? decoder.decode(Beta.self, from: data), beta.schemaVersion == 1,
        beta.bundleIdentifier == "dev.grobb.Atmos", let version = AppVersion(beta.version), beta.build > 0
      else { throw StoreUpdateError.invalidResponse }
      guard beta.expiresAt.timeIntervalSince(now) > 0 else { throw StoreUpdateError.expiredBeta }
      return StoreRelease(version: version, build: beta.build, expiresAt: beta.expiresAt)
    case .appStore:
      struct Listing: Decodable {
        struct App: Decodable { let trackId: Int; let bundleId: String; let version: String }
        let results: [App]
      }
      guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else {
        throw StoreUpdateError.invalidResponse
      }
      guard let app = listing.results.first(where: { $0.trackId == 6832753164 && $0.bundleId == "dev.grobb.Atmos" }),
        let version = AppVersion(app.version) else { throw StoreUpdateError.unavailable }
      return StoreRelease(version: version, build: 0)
    case .unknown: throw StoreUpdateError.unavailable
    }
  }
}
