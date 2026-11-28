import Foundation
import simd

enum EnvironmentMode: String, CaseIterable {
  case realistic, immersive

  var title: String { self == .realistic ? "Realistic" : "Immersive" }
}

struct EnvironmentConditions: Equatable {
  var mode: EnvironmentMode
  var observation: WeatherSnapshot

  var supportsFireflies: Bool {
    let latitude = abs(observation.latitude ?? 40)
    if latitude > 56 { return false }
    if mode == .immersive { return true }
    let scarce = ["GB", "IE", "IS", "NO", "SE", "FI", "DK"]
    return !scarce.contains(observation.countryCode?.uppercased() ?? "")
  }

  var solarCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = observation.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current
    return calendar
  }

  func sky(at date: Date) -> SolarState {
    let calendar = solarCalendar
    let clock = calendar.dateComponents([.hour, .minute, .second], from: date)
    let minute = Double((clock.hour ?? 12) * 60 + (clock.minute ?? 0)) + Double(clock.second ?? 0)/60
    var sunlight = observation.isDay == 1 ? 1.0 : 0
    var course = minute/1440
    var twilight = 0.0
    var noon = 720.0
    if let sunrise = observation.sunrise, let sunset = observation.sunset,
      abs(date.timeIntervalSince(sunrise)) < 90_000
    {
      let dayLength = sunset.timeIntervalSince(sunrise) / 60
      if dayLength > 0 && dayLength < 1440 {
        let sinceDawn = date.timeIntervalSince(sunrise)/60
        let edge = min(sinceDawn, dayLength - sinceDawn)
        sunlight = smooth(-34, 24, edge)
        twilight = exp(-pow(edge / 46, 2))
        course = min(1, max(0, sinceDawn/dayLength))
        noon = minute - sinceDawn + dayLength/2
      }
    }
    // Mean synodic phase anchored to the January 2000 new moon. The local
    // transit estimate keeps most of a waning moon in the predawn sky.
    let cycles = (date.timeIntervalSince1970 - 947_182_440) / (29.530588 * 86_400)
    let phase = cycles - floor(cycles)
    let moonAngle = 2 * Double.pi * ((minute - noon)/1440 - phase)
    let moonAbove = cos(moonAngle)
    return SolarState(day: Float(sunlight), twilight: Float(twilight), sunX: Float(0.08 + course * 0.84),
      phase: Float(phase), moonX: Float(0.50 + sin(moonAngle) * 0.38),
      moonY: Float(0.52 + max(0, moonAbove) * 0.37), moonVisible: Float(smooth(-0.08, 0.28, moonAbove)),
      moonIllumination: Float((1 - cos(2 * Double.pi * phase))/2))
  }

  func sample(at date: Date) -> EnvironmentSample {
    let weather = observation
    let sky = sky(at: date)
    let local = solarCalendar.dateComponents([.month, .day], from: date)
    let month = local.month ?? 1
    let season = (month - 1 + ((weather.latitude ?? 45) < 0 ? 6 : 0)) % 12 + 1
    let temperature = weather.temperature
    let clouds = (weather.cloudCover ?? Double(WeatherDynamics(weather: weather).cloudCover * 100)) / 100
    let rate = weather.precipitationRate
    let wind = weather.windSpeed
    let humidity = (weather.humidity ?? 55) / 100
    let visibility = weather.visibility ?? 16_000
    let day = Double(sky.day), dark = 1 - day
    let thunder = [WeatherEffect.lightning, .storm, .hail, .snow, .sleet].contains(weather.effect)
    let dry = thunder ? 0 : 1-smooth(0.02, 0.30, rate)
    let clearSky = (1-smooth(0.16, 0.65, clouds)) * smooth(5_000, 13_000, visibility) * dry
    let calm = 1-smooth(9, 26, wind)
    let pleasant = dry * smooth(5, 15, temperature) * smooth(2_000, 9_000, visibility)
    let insect = pleasant * calm * smooth(11, 23, temperature)
    let latitude = abs(weather.latitude ?? 45)
    let temperate = smooth(15, 30, latitude) * (1-smooth(62, 73, latitude))
    let humidGround = smooth(0.76, 0.99, humidity) * calm * (1-smooth(1, 6, rate))
    let lowFog = max(Double(weather.visibilityFogDensity) * 0.48, humidGround * (0.22 + 0.44*dark))
    let airHaze = dry * smooth(0.61, 0.94, humidity) * (1-smooth(0.25, 0.65, clouds))
    let nearDew = smooth(0.84, 1, humidity) * smooth(-1, 5, temperature)
    let condensation = max(nearDew * (0.32 + 0.56*dark), smooth(0.35, 8, rate) * smooth(-2, 4, temperature))
    let outdoors = day * insect
    let spring = [3, 4, 5, 6].contains(season) ? 1.0 : 0.28
    let growing = (4...9).contains(season) || latitude < 25 ? 1.0 : 0.2
    let autumn = (9...12).contains(season) ? temperate : 0
    let springMigration = [3, 4, 5, 8, 9, 10].contains(season) ? temperate : 0
    let shower = Self.showerActivity(month: month, day: local.day ?? 1)
    // Keep aurora away from bright twilight and require both polar latitude
    // and a clear view. This is a procedural occurrence based on local conditions.
    let polar = weather.latitude.map { smooth(mode == .immersive ? 57 : 62, 72, abs($0)) } ?? 0
    let gust = max(wind, weather.windGust ?? wind * 1.22)
    let visibilityFactor = smooth(900, 6_000, visibility)
    var result = EnvironmentSample(sky: sky, mode: mode, wind: weather.horizontalWind)
    result.mist = Float(lowFog * (mode == .immersive ? 1 : 0.72))
    result.haze = Float(airHaze)
    result.shafts = Float(day * dry * smooth(2500, 10000, visibility) * (1-smooth(0.27, 0.77, clouds)))
    result.moon = weather.latitude == nil ? 0 : Float(dark * clearSky) * sky.moonVisible
    result.condensation = Float(condensation)
    result.evaporation = WeatherDynamics(weather: weather).evaporation
    result.pollen = Float(outdoors * spring * growing * temperate)
    result.dust = Float(dry * day * smooth(15, 29, temperature) * (1-smooth(0.38, 0.72, humidity)) * smooth(3, 16, wind))
    result.bees = Float(outdoors * growing * (0.3 + spring * 0.7))
    result.ladybirds = Float(outdoors * growing * temperate * 0.72)
    result.dragonflies = Float(outdoors * growing * smooth(0.55, 0.86, humidity) * smooth(15, 24, temperature))
    result.moths = Float(dark * insect * growing)
    result.fireflies = supportsFireflies ? Float(dark * insect * growing * smooth(0.49, 0.75, humidity)) : 0
    result.gust = Float(smooth(12, 47, gust))
    result.vortex = Float(autumn * smooth(8, 23, gust) * dry)
    result.birds = Float(day * pleasant * (0.25 + 0.75 * calm) * (1-smooth(25, 34, wind)))
    result.migration = Float(springMigration)
    result.butterflies = Float(day * insect * growing)
    result.sunBreak = Float(day * dry * visibilityFactor * smooth(0.28, 0.53, clouds) * (1-smooth(0.72, 0.97, clouds)))
    result.meteor = weather.latitude == nil ? 0 : Float(dark * clearSky)
    result.meteorShower = result.meteor * Float(shower)
    result.aurora = Float(dark * dark * clearSky * polar)
    return result
  }

  private static func showerActivity(month: Int, day: Int) -> Double {
    // Broad annual radiant windows for the Quadrantids, Perseids, Orionids,
    // Leonids and Geminids. Darkness and visibility are evaluated separately.
    let peaks = [(1, 3, 2.0), (8, 12, 6.0), (10, 21, 4.0), (11, 17, 3.0), (12, 14, 4.0)]
    return peaks.filter { $0.0 == month }.map { exp(-pow(Double(day - $0.1) / $0.2, 2)) }.max() ?? 0
  }
}

struct SolarState {
  var day: Float = 0, twilight: Float = 0, sunX: Float = 0.5
  var phase: Float = 0, moonX: Float = 0.5, moonY: Float = 0.7
  var moonVisible: Float = 0, moonIllumination: Float = 0

  var light: SIMD3<Float> {
    let dim = SIMD3<Float>(0.87, 0.91, 0.99)
    let daylight = dim + (SIMD3(repeating: 1) - dim) * day
    return daylight + SIMD3<Float>(0.064, -0.012, -0.104) * twilight
  }
}

struct EnvironmentSample {
  var sky = SolarState()
  var mode = EnvironmentMode.realistic
  var wind: Float = 0
  var mist: Float = 0, haze: Float = 0, shafts: Float = 0, moon: Float = 0
  var condensation: Float = 0, evaporation: Float = 1
  var pollen: Float = 0, dust: Float = 0, bees: Float = 0, ladybirds: Float = 0
  var dragonflies: Float = 0, moths: Float = 0, fireflies: Float = 0
  var gust: Float = 0, vortex: Float = 0, birds: Float = 0, migration: Float = 0
  var butterflies: Float = 0, sunBreak: Float = 0
  var meteor: Float = 0, meteorShower: Float = 0, aurora: Float = 0

  var layers: [Float] { [mist, haze, shafts, moon, pollen, dust, bees, ladybirds, dragonflies, moths, fireflies] }
}

enum EnvironmentalEvent: Int, CaseIterable {
  case gust, flock, vortex, birdsRest, butterflyRest, sunBreak, mistBank, meteor, meteorShower, aurora

  func chance(_ sample: EnvironmentSample, ledges: Bool) -> Float {
    switch self {
    case .gust: return 1.15 * sample.gust
    case .flock: return sample.birds * (0.6 + sample.migration)
    case .vortex: return 0.72 * sample.vortex
    case .birdsRest: return ledges ? 0.64 * sample.birds : 0
    case .butterflyRest: return ledges ? 0.75 * sample.butterflies : 0
    case .sunBreak: return sample.sunBreak
    case .mistBank: return sample.mist * 0.9
    case .meteor: return sample.meteor * 0.72
    case .meteorShower: return sample.meteorShower * 2.4
    case .aurora: return sample.aurora * (sample.mode == .immersive ? 0.7 : 0.15)
    }
  }

  var duration: ClosedRange<Float> {
    switch self {
    case .gust: 3...10
    case .flock, .birdsRest: 12...29
    case .vortex: 7...17
    case .butterflyRest: 9...22
    case .sunBreak: 12...32
    case .mistBank: 33...70
    case .meteor: 1.2...2.2
    case .meteorShower: 15...37
    case .aurora: 55...110
    }
  }
}

struct EnvironmentEvent {
  var kind: EnvironmentalEvent
  var age: Float = 0
  var duration: Float
  var intensity: Float
  var seed: Float

  var envelope: Float {
    let t = min(1, age/max(0.01, duration))
    return min(1, t * 5) * min(1, (1 - t) * 4)
  }
}

struct EnvironmentScheduler {
  private var randomState: UInt64
  private var next: Float
  private var last: EnvironmentalEvent?
  private var cooldowns = [Float](repeating: 0, count: EnvironmentalEvent.allCases.count)
  private(set) var active: EnvironmentEvent?

  init(seed: UInt64 = .random(in: 1...UInt64.max), initialDelay: Float? = nil) {
    randomState = seed
    next = initialDelay ?? (6 + Float(seed % 97) / 8)
  }

  private mutating func random() -> Float {
    randomState = randomState &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Float(randomState >> 40) / 16_777_216
  }

  /// Returns the start edge for effects that spawn into an existing simulation.
  mutating func step(dt: Float, sample: EnvironmentSample?, ledges: Bool, calm: Bool) -> EnvironmentEvent? {
    for i in cooldowns.indices { cooldowns[i] = max(0, cooldowns[i] - dt) }
    if var event = active {
      if sample.map({ event.kind.chance($0, ledges: ledges) < 0.01 }) ?? true {
        event.age = max(event.age, event.duration * 0.80)
      }
      event.age += dt
      if event.age < event.duration { active = event; return nil }
      active = nil
    }
    guard let sample else { return nil }
    next -= dt
    guard next <= 0 else { return nil }
    let immersive = sample.mode == .immersive
    let tempo: Float = calm ? 1.45 : 1
    next = ((immersive ? 17 : 37) + random() * (immersive ? 31 : 86)) * tempo
    let weights = EnvironmentalEvent.allCases.map { event -> Float in
      guard cooldowns[event.rawValue] == 0, !calm || [.flock, .birdsRest, .butterflyRest, .mistBank, .sunBreak, .aurora].contains(event) else { return 0 }
      return event.chance(sample, ledges: ledges) * (last == event ? 0.12 : 1)
    }
    let total = weights.reduce(0, +)
    var pick = random() * (total + (immersive ? 0.27 : 0.92))
    guard pick < total else { return nil }
    for i in weights.indices {
      let weight = weights[i]
      guard weight > 0 else { continue }
      pick -= weight
      guard pick <= 0, let kind = EnvironmentalEvent(rawValue: i) else { continue }
      let lifetime = kind.duration
      let duration = lifetime.lowerBound + (lifetime.upperBound - lifetime.lowerBound) * random()
      let event = EnvironmentEvent(kind: kind, duration: duration, intensity: 0.56 + 0.44 * random(), seed: random())
      active = event
      last = kind
      cooldowns[i] = duration + (immersive ? 55 : 105) + random() * 85
      return event
    }
    return nil
  }
}

private func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
  let t = min(1, max(0, (x - a)/(b - a)))
  return t*t*(3 - 2*t)
}

/// Measurements and events advance at four ticks per second; the renderer
/// integrates smooth transport independently at display cadence.
struct EnvironmentState {
  private var scheduler = EnvironmentScheduler()
  private var previousTick: Double?
  private(set) var sample = EnvironmentSample()
  private(set) var gains = [Float](repeating: 0, count: 11)
  private(set) var condensation: Float = 0
  private(set) var clock: Float = 0
  private(set) var windTravel: Float = 0
  private var eventGain: Float = 0
  private var sinceTick: Float = 0
  var event: EnvironmentEvent? {
    guard var event = scheduler.active else { return nil }
    event.age = min(event.duration, event.age + sinceTick)
    return event
  }
  var hasBackground: Bool { gains.contains { $0 > 0.004 } || eventGain > 0.003 }
  var hasCondensation: Bool { condensation > 0.012 }
  var windKick: Float {
    guard let event, event.kind == .gust else { return 0 }
    let direction: Float = sample.wind < 0 ? -1 : 1
    return direction * event.envelope * event.intensity * (22 + sample.gust * 58)
  }

  mutating func clear() {
    condensation = 0
  }

  mutating func transport(dt: Float, wind: Float, calm: Bool) {
    guard dt.isFinite, dt > 0 else { return }
    clock += dt * (calm ? 0.43 : 1)
    sinceTick += dt
    windTravel += wind * dt * (calm ? 0.32 : 1)
  }

  mutating func advance(now: Double, date: Date, conditions: EnvironmentConditions?,
    ledges: Bool, calm: Bool, accumulates: Bool, protected: Bool) -> (Bool, EnvironmentEvent?) {
    let delta = now - (previousTick ?? now - 0.25)
    guard delta >= 0.25 || delta < 0 else { return (false, nil) }
    previousTick = now
    sinceTick = 0
    let dt = Float(min(1.15, max(0.25, delta)))
    if let conditions { sample = conditions.sample(at: date) }
    let target = conditions == nil ? EnvironmentSample() : sample
    let layerTargets = target.layers
    let boost: Float = target.mode == .immersive ? 1.45 : 1
    for i in gains.indices {
      let value = min(1, layerTargets[i] * boost)
      gains[i] += (value - gains[i]) * (1 - exp(-dt / (value > gains[i] ? 4 : 7)))
    }
    let moisture = protected || !accumulates ? 0 : target.condensation
    let evaporation = target.evaporation * 0.70 + 0.3
    condensation += (moisture - condensation) * (1 - exp(-dt / (moisture > condensation ? 15 : 35 / evaporation)))
    let started = scheduler.step(dt: dt, sample: conditions == nil ? nil : sample, ledges: ledges, calm: calm)
    eventGain = event.map { [.sunBreak, .mistBank, .meteor, .meteorShower, .aurora].contains($0.kind) ? $0.intensity : 0 } ?? 0
    return (true, started)
  }
}
