import Foundation

enum WeatherEffect: String, CaseIterable, Codable {
  case none, snow, leaves, rain, drizzle, storm, lightning, sleet, hail, mist, clouds, sunlight,
    fireflies, fireworks
  case cherryBlossoms, dandelionSeeds, rosePetals, mapleSeeds, cottonwood, butterflies, birds

  var title: String {
    switch self {
    case .none: "Off"
    case .snow: "Snow"
    case .leaves: "Autumn Leaves"
    case .rain: "Rain"
    case .drizzle: "Drizzle"
    case .storm: "Storm"
    case .lightning: "Lightning"
    case .sleet: "Sleet"
    case .hail: "Hail"
    case .mist: "Mist"
    case .clouds: "Cloud Wisps"
    case .sunlight: "Sunbeams"
    case .fireflies: "Fireflies"
    case .fireworks: "Fireworks"
    case .cherryBlossoms: "Cherry Blossoms"
    case .dandelionSeeds: "Dandelions"
    case .rosePetals: "Rose Petals"
    case .mapleSeeds: "Maple Seeds"
    case .cottonwood: "Cottonwood Fluff"
    case .butterflies: "Butterflies"
    case .birds: "Birds"
    }
  }

  var symbol: String {
    switch self {
    case .none: "circle"
    case .snow: "snowflake"
    case .leaves: "leaf"
    case .rain, .drizzle: "cloud.rain"
    case .storm: "cloud.heavyrain"
    case .lightning: "cloud.bolt.rain"
    case .sleet: "cloud.sleet"
    case .hail: "cloud.hail"
    case .mist: "cloud.fog"
    case .clouds: "cloud"
    case .sunlight: "sun.max"
    case .fireflies: "sparkles"
    case .fireworks: "party.popper"
    case .cherryBlossoms, .rosePetals: "camera.macro"
    case .dandelionSeeds, .cottonwood: "wind"
    case .mapleSeeds: "leaf"
    case .butterflies: "butterfly"
    case .birds: "bird"
    }
  }

  static let seasonal: [Self] = [
    .leaves, .cherryBlossoms, .dandelionSeeds, .rosePetals, .mapleSeeds, .cottonwood,
  ]
  static let wildlife: [Self] = [.butterflies, .fireflies, .birds]
  var defaultCloudCoverage: Double {
    switch self {
    case .rain, .drizzle, .storm, .lightning, .sleet, .hail, .snow: return 100
    case .clouds: return 65
    default: return 0
    }
  }
  var isStacked: Bool { Self.seasonal.contains(self) || Self.wildlife.contains(self) }
  var usesSnowSimulation: Bool { self == .snow || Self.seasonal.contains(self) }
  /// Shared leaf renderer style; zero is snow, one preserves the original autumn artwork.
  var botanicalStyle: Float {
    switch self {
    case .leaves: 1
    case .cherryBlossoms: 2
    case .dandelionSeeds: 3
    case .rosePetals: 4
    case .mapleSeeds: 5
    case .cottonwood: 6
    default: 0
    }
  }
  var hasWater: Bool { [.rain, .drizzle, .storm, .lightning, .sleet].contains(self) }
  var hasBanks: Bool { self == .mist || self == .clouds }
  var canAccumulate: Bool { usesSnowSimulation || hasWater || hasBanks }
}

struct WeatherSnapshot: Decodable, Equatable {
  let time: TimeInterval
  let weatherCode: Int
  let temperature: Double
  let windSpeed: Double
  let windDirection: Double
  let precipitation: Double
  let isDay: Int
  /// Provider visibility in metres, independent of the user’s display units.
  var visibility: Double? = nil
  var humidity: Double? = nil
  var cloudCover: Double? = nil
  var apparentTemperature: Double? = nil
  var highTemperature: Double? = nil
  var lowTemperature: Double? = nil
  mutating func setDailyTemperatures(high: Double?, low: Double?) {
    highTemperature = high.flatMap { $0.isFinite && (-120...80).contains($0) ? $0 : nil }
    lowTemperature = low.flatMap { $0.isFinite && (-120...80).contains($0) ? $0 : nil }
    if let highTemperature, let lowTemperature, highTemperature < lowTemperature {
      self.highTemperature = nil; self.lowTemperature = nil
    }
  }
  var reportedCondition: String? = nil
  var preferredEffect: WeatherEffect? = nil
  var precipitationUnit = "mm"
  var interval: Double? = nil
  var windGust: Double? = nil
  var sunrise: Date? = nil
  var sunset: Date? = nil
  /// Rounded, in-memory coordinate for seasonal timing; never persisted.
  var latitude: Double? = nil
  /// Existing reverse-geocoding context, held in memory for local celebrations.
  var countryCode: String? = nil
  var timeZoneIdentifier: String? = nil
  var alerts: [LocalWeatherAlert] = []
  var alertsAvailable = false
  var precipitationRate: Double {
    let rate = precipitationUnit == "mm/h" ? precipitation : precipitation * 3600 / (interval ?? 900)
    // Discard traces that would round to zero on the metric weather card.
    return rate.isFinite && rate >= 0.05 ? rate : 0
  }

  enum CodingKeys: String, CodingKey {
    case time, interval, visibility
    case windGust = "wind_gusts_10m"
    case weatherCode = "weather_code"
    case temperature = "temperature_2m"
    case windSpeed = "wind_speed_10m"
    case windDirection = "wind_direction_10m"
    case precipitation
    case isDay = "is_day"
    case humidity = "relative_humidity_2m"
    case cloudCover = "cloud_cover"
    case apparentTemperature = "apparent_temperature"
  }

  /// A gentle logarithmic display mapping, not a meteorological fog classification.
  /// Five miles (about 8 km) gives light haze; dense fog needs much lower visibility.
  var visibilityFogDensity: Float {
    guard let visibility, visibility.isFinite, visibility >= 0 else { return 0 }
    return Float(min(0.9, max(0, log(16_000 / max(50, visibility)) / log(320) * 0.9)))
  }
  var hasLocalVisibility: Bool { visibility.map { $0.isFinite && $0 >= 0 } ?? false }
  var visibilityDescription: String? {
    guard let visibility, visibility.isFinite, visibility >= 0 else { return nil }
    return visibility < 1_000 ? "\(Int(visibility.rounded())) m" : String(format: "%.1f km", visibility / 1_000)
  }

  var effect: WeatherEffect {
    if let preferredEffect, !preferredEffect.isStacked {
      switch preferredEffect {
      case .clouds, .sunlight, .none: return measuredRain ?? preferredEffect
      case .rain, .drizzle, .storm, .sleet: return precipitationRate > 0 ? preferredEffect : .clouds
      default: break
      }
      return preferredEffect
    }
    // Precipitation takes precedence over wind: a windy snowstorm should still snow.
    switch weatherCode {
    case 71, 73, 75, 77, 85, 86: return .snow
    case 56, 57, 66, 67: return precipitationRate > 0 ? .sleet : .clouds
    case 51, 53, 55: return precipitationRate > 0 ? .drizzle : .clouds
    case 61, 63, 65, 80, 81, 82: return precipitationRate > 0 ? .rain : .clouds
    case 95: return .lightning
    case 96, 99: return .hail
    case 45, 48: return .mist
    default: break
    }
    if let measuredRain { return measuredRain }
    if weatherCode == 3 { return .clouds }
    return isDay == 1 ? .sunlight : .none
  }

  private var measuredRain: WeatherEffect? {
    let rate = precipitationRate
    guard rate > 0 else { return nil }
    return rate < 0.7 ? .drizzle : .rain
  }

  var intensity: Snowfall {
    switch weatherCode {
    case 55, 57, 65, 67, 75, 82, 86, 95, 96, 99: return .heavy
    case 51, 56, 61, 71, 77, 80, 85: return .light
    case 53, 63, 66, 73, 81, 45, 48, 3: return .steady
    default: return windSpeed >= 45 ? .heavy : windSpeed >= 20 ? .steady : .light
    }
  }

  var condition: String {
    if let reportedCondition { return reportedCondition }
    switch weatherCode {
    case 0: return isDay == 1 ? "Clear sky" : "Clear night"
    case 1: return "Mainly clear"
    case 2: return "Partly cloudy"
    case 3: return "Overcast"
    case 45: return "Fog"
    case 48: return "Freezing fog"
    case 51: return "Light drizzle"
    case 53: return "Drizzle"
    case 55: return "Dense drizzle"
    case 56, 57: return "Freezing drizzle"
    case 61: return "Light rain"
    case 63: return "Rain"
    case 65: return "Heavy rain"
    case 66, 67: return "Freezing rain"
    case 71: return "Light snow"
    case 73: return "Snow"
    case 75: return "Heavy snow"
    case 77: return "Snow grains"
    case 80: return "Light rain showers"
    case 81: return "Rain showers"
    case 82: return "Heavy rain showers"
    case 85, 86: return "Snow showers"
    case 95: return "Thunderstorm"
    case 96, 99: return "Thunderstorm with hail"
    default: return "Unknown conditions"
    }
  }

  /// Screen convention: northerly/westerly wind travels left, southerly/easterly right.
  /// Divide on the NE/SW diagonals so neighbouring compass headings stay together.
  var screenWindDirection: Float {
    let degrees = windDirection.truncatingRemainder(dividingBy: 360)
    return degrees >= 45 && degrees < 225 ? 1 : -1
  }

  /// Bounded display motion in points/second; units do not change the physics.
  var horizontalWind: Float {
    screenWindDirection * Float(min(windSpeed, 100) * 2.4)
  }

  func isUsable(at date: Date = Date()) -> Bool {
    let age = date.timeIntervalSince1970 - time
    let humidityValid = humidity.map { $0.isFinite && (0...100).contains($0) } ?? true
    let cloudsValid = cloudCover.map { $0.isFinite && (0...100).contains($0) } ?? true
    let feelsValid = apparentTemperature.map { $0.isFinite && (-120...80).contains($0) } ?? true
    let intervalValid = interval.map { $0.isFinite && (60...3600).contains($0) } ?? true
    let gustValid = windGust.map { $0.isFinite && (0...500).contains($0) } ?? true
    return humidityValid && cloudsValid && feelsValid && intervalValid && gustValid && age >= -900
      && age <= 7200
      && temperature.isFinite && (-120...80).contains(temperature) && windSpeed.isFinite
      && windSpeed >= 0 && windSpeed <= 500 && windDirection.isFinite
      && (0...360).contains(windDirection)
      && precipitation.isFinite && (0...1000).contains(precipitation) && (isDay == 0 || isDay == 1)
      && Self.knownCodes.contains(weatherCode)
  }

  static let knownCodes: Set<Int> = [
    0, 1, 2, 3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 71, 73, 75, 77, 80, 81, 82, 85, 86,
    95, 96, 99,
  ]
}

enum WeatherAPI {
  struct Response: Decodable { let current: WeatherSnapshot; let timezone: String? }
  private struct DailyResponse: Decodable {
    struct Daily: Decodable {
      let temperature_2m_max: [Double?]
      let temperature_2m_min: [Double?]
      let sunrise: [TimeInterval?]?
      let sunset: [TimeInterval?]?
    }
    let daily: Daily
  }

  static func decode(_ data: Data, response: URLResponse, at date: Date = Date()) throws
    -> WeatherSnapshot
  {
    guard let response = response as? HTTPURLResponse, response.statusCode == 200,
      data.count < 65_536
    else {
      throw URLError(.badServerResponse)
    }
    let reading = try JSONDecoder().decode(Response.self, from: data)
    var weather = reading.current
    weather.timeZoneIdentifier = reading.timezone
    if let daily = try? JSONDecoder().decode(DailyResponse.self, from: data).daily {
      weather.setDailyTemperatures(high: daily.temperature_2m_max.first ?? nil,
        low: daily.temperature_2m_min.first ?? nil)
      weather.sunrise = daily.sunrise?.first.flatMap { $0 }.map(Date.init(timeIntervalSince1970:))
      weather.sunset = daily.sunset?.first.flatMap { $0 }.map(Date.init(timeIntervalSince1970:))
    }
    guard weather.isUsable(at: date) else { throw URLError(.cannotParseResponse) }
    return weather
  }

  static func url(latitude: Double, longitude: Double) -> URL? {
    #if APP_STORE
    return nil // The Store configuration has no free Open-Meteo network endpoint.
    #else
    guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude),
      (-180...180).contains(longitude)
    else { return nil }
    var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
    // About a kilometre is enough for weather; avoid sending the precise device coordinate.
    components.queryItems = [
      .init(
        name: "latitude",
        value: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), latitude)),
      .init(
        name: "longitude",
        value: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), longitude)),
      .init(
        name: "current",
        value:
          "weather_code,temperature_2m,apparent_temperature,relative_humidity_2m,cloud_cover,wind_speed_10m,wind_gusts_10m,wind_direction_10m,precipitation,is_day,visibility"
      ),
      .init(name: "wind_speed_unit", value: "kmh"), .init(name: "timeformat", value: "unixtime"),
      .init(name: "forecast_days", value: "1"),
      .init(name: "daily", value: "temperature_2m_max,temperature_2m_min,sunrise,sunset"),
      .init(name: "timezone", value: "auto"),
    ]
    return components.url
    #endif
  }
}

/// Weather remains the base layer; seasonal material and wildlife have independent lifetimes.
struct WeatherScene: Equatable {
  var primary: WeatherEffect
  var manualCloudCover: Float?
  var manualTemperature: Float = 0
  var clouds: Float = 0
  var sunlight: Float = 0
  var fireflies: Float = 0  // Legacy secondary-layer compatibility.
  var strength: Float = 1
  var dynamics: WeatherDynamics?
  var stacked: WeatherEffect?
  var wildlife: WeatherEffect?
  var overlayStrength: Float = 1
  var companionMaterials: [WeatherEffect: Float] = [:]
  var fog: Float = 0
  var fogIsVisibilityDriven = false
  var includesSky = true
  var celebration: FireworkCelebration? = nil
  var fireworks = false
  var fireworkMode:FireworkMode = .random
  var environment: EnvironmentConditions?

  init(primary: WeatherEffect, stacked: WeatherEffect? = nil, wildlife: WeatherEffect? = nil) {
    self.primary = primary
    self.stacked = stacked
    self.wildlife = wildlife
  }
  init(weather: WeatherSnapshot, date: Date = Date(), celebration: FireworkCelebration? = nil,
    mode: EnvironmentMode = .realistic) {
    environment = EnvironmentConditions(mode: mode, observation: weather)
    self.celebration = celebration
    fireworkMode = .patterns
    primary = weather.effect
    let warnings = weather.activeAlerts(at: date)
    let warningEffects = warnings.compactMap(\.visualEffect)
    if let effect = warningEffects.first(where: {
      $0 != .mist && ($0 == .lightning || !$0.hasWater || weather.precipitationRate > 0)
    }) {
      if effect == .lightning || [.clouds, .sunlight, .none].contains(primary) {
        primary = effect
      }
    }
    if warningEffects.contains(.mist) {
      let regional = warnings.filter { $0.visualEffect == .mist }.map { $0.severity.fogDensity }.max() ?? 0
      // A regional advisory is always shown, but local visibility determines
      // optical density when measured. Clear local visibility means no fog;
      // agreement permits the alert's modest boost without imposing its density.
      fog = weather.hasLocalVisibility
        ? min(0.95, weather.visibilityFogDensity * (1 + regional * 0.15))
        : regional
      fogIsVisibilityDriven = weather.hasLocalVisibility
      if fog > 0, !primary.hasWater && primary != .snow && primary != .hail { primary = .mist }
    }
    if weather.visibilityFogDensity > fog {
      fog = weather.visibilityFogDensity
      fogIsVisibilityDriven = true
    }
    let dynamics = WeatherDynamics(weather: weather)
    self.dynamics = dynamics
    clouds = dynamics.cloudCover
    if weather.hasLocalVisibility, fog == 0, primary == .mist {
      primary = clouds > 0.05 ? .clouds : weather.isDay == 1 ? .sunlight : .none
    }
    sunlight =
      weather.isDay == 1 && fog < 0.45 && ![WeatherEffect.storm, .lightning, .mist].contains(primary)
      ? pow(1 - clouds, 2) * (1 - fog) : 0
    // Weak shafts look like a barely visible stain rather than sunlight. Keep
    // live rays for genuinely bright conditions; manual Sunbeams stays full strength.
    if sunlight < 0.55 { sunlight = 0 }
    strength = dynamics.precipitationStrength
    // Provider observations own the nature selection. UI, alert and activity
    // notifications must not silently re-roll it between weather checks.
    let overlays = SeasonalWeather.overlays(weather: weather, date: Date(timeIntervalSince1970: weather.time))
    stacked = overlays.material
    wildlife = overlays.wildlife
    overlayStrength = overlays.strength
    if wildlife == .fireflies, environment?.supportsFireflies == false { wildlife = nil }
    if mode == .realistic, let latitude = weather.latitude, let stacked,
      !(22...70).contains(abs(latitude)), [.leaves, .cherryBlossoms, .mapleSeeds].contains(stacked) {
      self.stacked = nil
    }
    // Dense haze limits the distance at which small wildlife and drift are visible.
    if fogIsVisibilityDriven {
      if fog > 0.25 || (fog > 0.06 && stacked != nil) { wildlife = nil }
      if fog > 0.5 { stacked = nil }
    }
    if warningEffects.contains(.mist) { wildlife = nil }
    if [.storm, .lightning, .snow, .sleet, .hail].contains(primary) { stacked = nil; wildlife = nil }
    companionMaterials = SeasonalWeather.companionMaterials(weather: weather, date: date, selected: stacked)
  }
  var summary: String {
    var names = primary == .sunlight && !hasVisibleSunbeams ? []
      : primary == .none ? (dynamics != nil ? ["Clear night"] : []) : [primary.title]
    if let dynamics, dynamics.cloudCover > 0, primary != .clouds {
      names.append(L("Clouds") + " " + Float(dynamics.cloudCover).formatted(.percent.precision(.fractionLength(0)).locale(AppLanguage.current.locale)))
    } else if clouds > 0.05 && primary != .clouds {
      names.append("Clouds")
    }
    if sunlight > 0.05 && primary != .sunlight { names.append("Sunbeams") }
    if fog > 0 && primary != .mist { names.append(fogIsVisibilityDriven && fog < 0.3 ? "Haze" : "Fog") }
    if let stacked { names.append(stacked.title) }
    if let wildlife { names.append(wildlife.title) }
    if (celebration != nil || fireworks) && primary != .fireworks { names.append("Fireworks") }
    return names.isEmpty ? L("All layers off") : names.map { L($0) }.joined(separator: " + ")
  }
  var hasVisibleSunbeams: Bool { (primary == .sunlight && dynamics == nil) || sunlight > 0.05 }
}

extension WeatherScene {
  mutating func toggleManual(_ effect: WeatherEffect) {
    if WeatherEffect.seasonal.contains(effect) {
      stacked = stacked == effect ? nil : effect
    } else if WeatherEffect.wildlife.contains(effect) {
      wildlife = wildlife == effect ? nil : effect
    } else {
      primary = primary == effect ? .none : effect
    }
  }
}
