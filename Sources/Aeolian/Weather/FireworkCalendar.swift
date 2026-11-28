import Foundation

struct FireworkBirthday: Equatable {
  let month: Int
  let day: Int
  init?(month: Int, day: Int) {
    let days = [31,29,31,30,31,30,31,31,30,31,30,31]
    guard (1...12).contains(month), (1...days[month - 1]).contains(day) else { return nil }
    self.month = month; self.day = day
  }
}

struct FireworkCelebration: Equatable, Identifiable {
  let key: String
  let name: String
  let year: Int
  let starts: Date
  var id: String { "\(key)-\(year)" }
  var ends: Date { starts.addingTimeInterval(FireworkCalendar.duration) }
  var activity: Float { key == "new-year" ? 3 : key == "lunar-new-year" ? 2.5 : key == "birthday" ? 1.4 : 1.8 }
  func contains(_ date: Date) -> Bool {
    let elapsed = date.timeIntervalSince(starts)
    return elapsed >= 0 && elapsed < FireworkCalendar.duration
  }
  var searchURL: URL {
    var url = URLComponents(string: "https://www.google.com/search")!
    url.queryItems = [URLQueryItem(name: "q", value: "\(name) \(year)")]
    return url.url!
  }
}

/// Built-in celebration windows, rather than a feed of local public displays.
/// All windows last 30 minutes in the weather location's time zone. Missing a
/// window never queues or replays it. No calendar/location data is uploaded.
enum FireworkCalendar {
  static let duration: TimeInterval = 30 * 60

  static func active(at date: Date, countryCode: String?, timeZone: TimeZone, birthday: FireworkBirthday? = nil) -> FireworkCelebration? {
    guard date.timeIntervalSinceReferenceDate.isFinite else { return nil }
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
    return windows(year: calendar.component(.year, from: date), countryCode: countryCode,
      timeZone: timeZone, birthday: birthday).first { $0.contains(date) }
  }

  static func nextBoundary(after date: Date, countryCode: String?, timeZone: TimeZone, birthday: FireworkBirthday? = nil) -> Date? {
    guard date.timeIntervalSinceReferenceDate.isFinite else { return nil }
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
    let year = calendar.component(.year, from: date)
    return [year, year + 1].flatMap { windows(year: $0, countryCode: countryCode, timeZone: timeZone, birthday: birthday) }
      .flatMap { [$0.starts, $0.ends] }
      .filter { $0.timeIntervalSince(date) > 0 }
      .min { $0.timeIntervalSinceReferenceDate < $1.timeIntervalSinceReferenceDate }
  }

  static func windows(year: Int, countryCode: String?, timeZone: TimeZone, birthday: FireworkBirthday? = nil) -> [FireworkCelebration] {
    guard (1900...9998).contains(year) else { return [] }
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
    let country = countryCode?.uppercased() ?? ""
    var result: [FireworkCelebration] = []
    func add(_ key: String, _ name: String, month: Int, day: Int, hour: Int, minute: Int = 0) {
      guard let start = calendar.date(from: DateComponents(year: year, month: month, day: day,
        hour: hour, minute: minute, second: 0)) else { return }
      result.append(FireworkCelebration(key: key, name: name, year: year, starts: start))
    }
    add("new-year", "New Year", month: 1, day: 1, hour: 0)
    if let birthday {
      // Celebrate leap-day birthdays on 28 February in non-leap years.
      let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
      let day = birthday.month == 2 && birthday.day == 29 && !leap ? 28 : birthday.day
      add("birthday", "Birthday celebration", month: birthday.month, day: day, hour: 20)
    }
    if ["GB", "UK", "NZ"].contains(country) {
      add("guy-fawkes", "Guy Fawkes Night", month: 11, day: 5, hour: 20)
    }
    if country == "US" {
      add("independence-day", "Independence Day", month: 7, day: 4, hour: 21, minute: 30)
    }
    if country == "CA" { add("canada-day", "Canada Day", month: 7, day: 1, hour: 22) }
    if country == "FR" { add("bastille-day", "Bastille Day", month: 7, day: 14, hour: 23) }
    if country == "SG" { add("national-day", "Singapore National Day", month: 8, day: 9, hour: 20) }

    // Variable dates are explicitly verified, never guessed from the previous
    // year or substituted bank-holiday dates. Refresh the table before 2031.
    // India 2027: Government calendar notification, 25 November 2026.
    // Singapore 2026/2027: MOM gazetted public-holiday notices, 16 June 2025
    // and 18 June 2026. Singapore's Deepavali differs from India in 2027.
    // 2028–2030: Drik Panchang's published New Delhi festival calendars.
    let diwali: [Int: (Int, Int)] = [2026: (11, 8), 2027: (10, 29),
      2028: (10, 17), 2029: (11, 5), 2030: (10, 26)]
    if ["IN", "GB", "UK", "US", "CA", "AU", "NZ", "SG"].contains(country), let day = diwali[year] {
      let localDay = country == "SG" && year == 2027 ? (10, 28) : day
      add("diwali", country == "SG" ? "Deepavali" : "Diwali", month: localDay.0, day: localDay.1, hour: 20)
    }
    if ["CN", "HK", "MO", "TW", "SG", "MY", "VN"].contains(country) {
      var chinese = Calendar(identifier: .chinese); chinese.timeZone = timeZone
      if let first = calendar.date(from: DateComponents(year: year, month: 1, day: 15)) {
        for offset in 0..<45 {
          guard let date = calendar.date(byAdding: .day, value: offset, to: first) else { continue }
          let lunar = chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
          if lunar.month == 1 && lunar.day == 1 && lunar.isLeapMonth != true {
            let day = calendar.dateComponents([.month, .day], from: date)
            if let month = day.month, let day = day.day {
              add("lunar-new-year", "Lunar New Year", month: month, day: day, hour: 0)
            }
            break
          }
        }
      }
    }
    return result.sorted { $0.starts.timeIntervalSinceReferenceDate < $1.starts.timeIntervalSinceReferenceDate }
  }
}

extension WeatherSnapshot {
  var celebrationTimeZone: TimeZone { timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current }
  var celebrationCountry: String? { countryCode ?? Locale.current.region?.identifier }
}
