import AppKit

/// The selected app language follows macOS's language order in Automatic mode.
/// An explicit selection is local to Aeolian and applies without a relaunch.
enum AppLanguage: String, CaseIterable, Identifiable {
  case en, zh = "zh-Hans", hi, es, ar, fr, bn, pt, id, ur

  var id: String { rawValue }
  var name: String {
    switch self {
    case .en: "English"
    case .zh: "简体中文"
    case .hi: "हिन्दी"
    case .es: "Español"
    case .ar: "العربية"
    case .fr: "Français"
    case .bn: "বাংলা"
    case .pt: "Português"
    case .id: "Bahasa Indonesia"
    case .ur: "اردو"
    }
  }
  var rightToLeft: Bool { self == .ar || self == .ur }
  var direction: NSUserInterfaceLayoutDirection { rightToLeft ? .rightToLeft : .leftToRight }
  var locale: Locale { Locale(identifier: rawValue) }

  static func resolve(_ override: String?, preferredLanguages: [String]) -> Self {
    if let override, let selected = Self(rawValue: override) { return selected }
    for identifier in preferredLanguages {
      let code = Locale(identifier: identifier).language.languageCode?.identifier
      if code == "zh" { return .zh }
      if let code, let supported = Self(rawValue: code) { return supported }
    }
    return .en
  }

  static var selection: String {
    get { UserDefaults.standard.string(forKey: "appLanguage") ?? "" }
    set {
      guard newValue != selection else { return }
      UserDefaults.standard.set(newValue, forKey: "appLanguage")
      NotificationCenter.default.post(name: .aeolianLanguageChanged, object: nil)
    }
  }

  static var current: Self { resolve(selection, preferredLanguages: Locale.preferredLanguages) }

  private static let catalogs: [Self: [String: String]] = {
    let packaged = Bundle.main.resourceURL?.appendingPathComponent("Strings")
    let directory: URL?
    #if SWIFT_PACKAGE
    if let packaged, FileManager.default.fileExists(atPath: packaged.path) { directory = packaged }
    else { directory = Bundle.module.resourceURL?.appendingPathComponent("Strings") }
    #else
    directory = packaged
    #endif
    return Dictionary(uniqueKeysWithValues: allCases.compactMap { language in
      guard let url = directory?.appendingPathComponent(language.rawValue + ".json"),
        let data = try? Data(contentsOf: url),
        let table = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
      return (language, table)
    })
  }()

  func translation(_ source: String) -> String { Self.catalogs[self]?[source] ?? source }
}

extension Notification.Name {
  static let aeolianLanguageChanged = Notification.Name("Aeolian.languageChanged")
}

func L(_ source: String, _ arguments: CVarArg...) -> String {
  let language = AppLanguage.current
  let translated = language.translation(source)
  return arguments.isEmpty ? translated : String(format: translated, locale: language.locale, arguments: arguments)
}
