import Foundation

/// The manual control is an artistic cold/neutral/hot balance. Live Weather
/// uses measured Celsius; neither path changes the observation or wind chill.
enum SurfaceTemperature {
  static func range(for effect: WeatherEffect) -> ClosedRange<Double> {
    switch effect {
    case .snow, .sleet, .hail, .rain, .drizzle, .storm, .lightning, .mist: -1...0
    default: -1...1
    }
  }
  static func suggested(for effect: WeatherEffect) -> Double {
    switch effect {
    case .snow: -0.65
    case .sleet: -0.4
    case .hail: -0.3
    case .mist: -0.15
    case .rain, .drizzle, .storm, .lightning: -0.08
    case .sunlight: 0.35
    case .cottonwood, .dandelionSeeds, .butterflies, .fireflies: 0.15
    case .leaves: -0.12
    default: 0
    }
  }
  static func clamp(_ value: Double, for effect: WeatherEffect) -> Double {
    let range = range(for: effect)
    return value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : 0
  }
  static func celsius(manual value: Float) -> Float {
    value < 0 ? value*12 : value > 0 ? 28+value*17 : 17
  }
  static func caption(_ value: Double) -> String {
    abs(value) < 0.005 ? "Neutral" : "\(value < 0 ? "Frosted" : "Heat") \(Int((abs(value)*100).rounded()))%"
  }
}

extension WeatherScene {
  var temperatureRange: ClosedRange<Double> { SurfaceTemperature.range(for: primary) }
  var surfaceTemperature: Float {
    if let dynamics { return dynamics.temperature }
    return SurfaceTemperature.celsius(manual: Float(SurfaceTemperature.clamp(Double(manualTemperature), for: primary)))
  }
  var permitsHeat: Bool { temperatureRange.upperBound > 0 }
}
