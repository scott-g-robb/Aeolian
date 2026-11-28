import AppKit
import SwiftUI

enum InterfaceAppearance: String, CaseIterable {
  case system, light, dark
  var title: String { self == .system ? "Match System" : rawValue.capitalized }
  var native: NSAppearance? { self == .system ? nil : NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
  var scheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
}
enum InterfaceAccent: String, CaseIterable {
  case blue, green, orange, pink, purple, system, custom
  var title: String {
    switch self {
    case .system: "Match macOS accent"
    case .custom: "Custom colour"
    default: rawValue.capitalized
    }
  }
  var color: NSColor {
    switch self {
    case .blue: return .systemBlue
    case .green: return .systemGreen
    case .orange: return .systemOrange
    case .pink: return .systemPink
    case .purple: return .systemPurple
    case .system: return .controlAccentColor
    case .custom: return Preferences.customAccentColor
    }
  }
}
extension Preferences {
  static var customAccentColor:NSColor {
    get {
      guard let values=UserDefaults.standard.array(forKey:"customAccentRGB") as? [Double],values.count==3,values.allSatisfy({$0.isFinite && (0...1).contains($0)}) else {return .systemBlue}
      return NSColor(srgbRed:values[0],green:values[1],blue:values[2],alpha:1)
    }
    set {
      guard let c=newValue.usingColorSpace(.sRGB) else {return}
      UserDefaults.standard.set([c.redComponent,c.greenComponent,c.blueComponent].map{Double(max(0,min(1,$0)))},forKey:"customAccentRGB")
    }
  }
  static var interfaceAppearance: InterfaceAppearance {
    get {UserDefaults.standard.string(forKey:"interfaceAppearance").flatMap(InterfaceAppearance.init(rawValue:)) ?? .system}
    set {UserDefaults.standard.set(newValue.rawValue,forKey:"interfaceAppearance")}
  }
  static var interfaceAccent: InterfaceAccent {
    get {
      let saved = UserDefaults.standard.string(forKey: "interfaceAccent")
      return saved == "teal" ? .system : saved.flatMap(InterfaceAccent.init(rawValue:)) ?? .blue
    }
    set {UserDefaults.standard.set(newValue.rawValue,forKey:"interfaceAccent")}
  }
}
extension Notification.Name { static let atmosPersonalisationChanged = Notification.Name("Aeolian.personalisationChanged") }
extension Notification.Name { static let aeolianBirthdayChanged = Notification.Name("Aeolian.birthdayChanged") }

final class AeolianAppearance: ObservableObject {
  static let shared = AeolianAppearance()
  @Published private(set) var revision = 0
  static var accent: NSColor {Preferences.interfaceAccent.color}
  static var onAccent: NSColor {
    guard let c=accent.usingColorSpace(.sRGB) else {return .white}
    func linear(_ v:CGFloat)->CGFloat {v <= 0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4)}
    let luminance=linear(c.redComponent)*0.2126+linear(c.greenComponent)*0.7152+linear(c.blueComponent)*0.0722
    return luminance>0.32 ? .black:.white
  }
  func apply() {
    revision += 1
    for window in NSApp?.windows ?? [] where window.identifier == AeolianPanelPresentation.identifier {
      window.appearance = Preferences.interfaceAppearance.native
      func redraw(_ view: NSView) {view.needsDisplay=true;view.subviews.forEach(redraw)}
      if let view=window.contentView {redraw(view)}
    }
    NotificationCenter.default.post(name:.atmosPersonalisationChanged,object:nil)
  }
}

/// Shared native controls for the optional setup page and later personalisation.
final class QuickCustomisationView: NSView, NSPopoverDelegate {
  private let appearancePicker = NSPopUpButton()
  private let preset = NSPopUpButton()
  private let temperature = NSPopUpButton()
  private let wind = NSPopUpButton()
  private let rainfall = NSPopUpButton()
  private let visibility = NSPopUpButton()
  private let menuStyle = NSPopUpButton()
  private let birthdayMonth = NSPopUpButton()
  private let birthdayDay = NSPopUpButton()
  private let audio = NSPopUpButton()
  private let language = NSPopUpButton()
  private let wallpaperDepth = NSSwitch()
  var languageChanged: () -> Void = {}
  private var swatches: [AccentSwatch] = []
  private var colourPopover:NSPopover?
  var accentPopover:NSPopover? {colourPopover}
  override init(frame:NSRect) {
    super.init(frame:frame)
    userInterfaceLayoutDirection = AppLanguage.current.direction
    let stack=NSStackView();stack.orientation = .vertical;stack.spacing=5;stack.alignment = .leading
    stack.translatesAutoresizingMaskIntoConstraints=false;addSubview(stack)
    NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:leadingAnchor),stack.trailingAnchor.constraint(equalTo:trailingAnchor),
      stack.topAnchor.constraint(equalTo:topAnchor),stack.bottomAnchor.constraint(equalTo:bottomAnchor)])
    func picker(_ popup:NSPopUpButton,_ titles:[String],_ tag:Int) {
      popup.addItems(withTitles:titles.map { L($0) });popup.tag=tag;popup.target=self;popup.action=#selector(changed(_:))
      popup.controlSize = .regular;popup.translatesAutoresizingMaskIntoConstraints=false
      popup.widthAnchor.constraint(equalToConstant:210).isActive=true
    }
    func row(_ title:String,_ control:NSView) {
      let text=NSTextField(labelWithString:L(title));text.font = .systemFont(ofSize:12,weight:.medium)
      let spacer=NSView();spacer.setContentHuggingPriority(.defaultLow,for:.horizontal)
      let row=NSStackView(views:[text,spacer,control]);row.alignment = .centerY;row.spacing=12
      stack.addArrangedSubview(row);row.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
      if let popup=control as? NSPopUpButton {popup.setAccessibilityLabel(L(title))}
    }
    picker(language,["Automatic"]+AppLanguage.allCases.map(\.name),10)
    row("Language",language)
    picker(appearancePicker,InterfaceAppearance.allCases.map(\.title),0);row("Appearance",appearancePicker)
    let colors=NSStackView();colors.spacing=7
    for accent in InterfaceAccent.allCases {
      let button=AccentSwatch(accent:accent);button.target=self;button.action=#selector(accentChanged(_:))
      colors.addArrangedSubview(button);swatches.append(button)
    }
    row("Accent colour",colors)
    wallpaperDepth.target = self
    wallpaperDepth.action = #selector(depthChanged)
    wallpaperDepth.setAccessibilityLabel(L("Wallpaper depth"))
    wallpaperDepth.toolTip = L("Let effects pass in front of and behind features in your wallpaper.")
    row("Wallpaper depth", wallpaperDepth)
    NotificationCenter.default.addObserver(self, selector: #selector(refreshWallpaperDepth(_:)),
      name: .aeolianWallpaperDepthChanged, object: nil)
    let divider=NSBox();divider.boxType = .separator;stack.addArrangedSubview(divider)
    divider.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
    picker(preset,["Metric","Imperial","Custom combination"],1);row("Measurements",preset)
    preset.menu?.autoenablesItems=false;preset.item(at:2)?.isEnabled=false
    picker(temperature,["Celsius · °C","Fahrenheit · °F"],2);row("Temperature",temperature)
    picker(wind,["Kilometres per hour · km/h","Miles per hour · mph"],3);row("Wind speed",wind)
    picker(rainfall,["Millimetres · mm","Inches · in"],4);row("Rainfall",rainfall)
    picker(visibility,["Kilometres · km","Miles · mi"],5);row("Visibility",visibility)
    let second=NSBox();second.boxType = .separator;stack.addArrangedSubview(second)
    second.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
    picker(menuStyle,MenuBarStyle.allCases.map(\.title),6);row("Menu bar",menuStyle)
    picker(audio,["On","Muted"],9);row("Sound effects",audio)
    let birthday = NSStackView(views:[birthdayMonth,birthdayDay]);birthday.spacing=6
    birthday.translatesAutoresizingMaskIntoConstraints=false;birthday.widthAnchor.constraint(equalToConstant:210).isActive=true
    var calendar=Calendar(identifier:.gregorian);calendar.locale=AppLanguage.current.locale
    birthdayMonth.addItems(withTitles:[L("Off")]+calendar.monthSymbols)
    birthdayDay.addItems(withTitles:(1...31).map(String.init))
    for (popup,tag,label) in [(birthdayMonth,7,"Birthday month"),(birthdayDay,8,"Birthday day")] {
      popup.tag=tag;popup.target=self;popup.action=#selector(changed(_:));popup.setAccessibilityLabel(L(label))
    }
    birthdayDay.translatesAutoresizingMaskIntoConstraints=false;birthdayDay.widthAnchor.constraint(equalToConstant:58).isActive=true
    row("Birthday fireworks",birthday)
    let hint=NSTextField(wrappingLabelWithString:L("Optional · 20:00–20:30 · Day and month stay on this Mac."))
    hint.font = .systemFont(ofSize:10);hint.textColor = .secondaryLabelColor;stack.addArrangedSubview(hint)
    stack.setCustomSpacing(3,after:birthday.superview ?? birthday)
    refresh()
  }
  required init?(coder:NSCoder){nil}
  @objc private func depthChanged() { Preferences.wallpaperDepthEnabled = wallpaperDepth.state == .on }

  @objc private func refreshWallpaperDepth(_ notification: Notification? = nil) {
    wallpaperDepth.state = Preferences.wallpaperDepthEnabled ? .on : .off
  }

  private func refresh() {
    refreshWallpaperDepth()
    language.selectItem(at: AppLanguage.allCases.firstIndex(where: { $0.rawValue == AppLanguage.selection }).map { $0+1 } ?? 0)
    appearancePicker.selectItem(at:InterfaceAppearance.allCases.firstIndex(of:Preferences.interfaceAppearance) ?? 0)
    let u=Preferences.displayUnits,base=Preferences.weatherUnits
    preset.selectItem(at:u == WeatherDisplayUnits(preset:base) ? (base == .metric ? 0:1):2)
    for (popup,value) in [(temperature,u.temperatureUnits),(wind,u.windUnits),(rainfall,u.rainfallUnits),(visibility,u.visibilityUnits)] {
      popup.selectItem(at:value == .metric ? 0:1)
    }
    menuStyle.selectItem(at:MenuBarStyle.allCases.firstIndex(of:Preferences.menuBarStyle) ?? 0)
    let birth=Preferences.fireworkBirthday
    audio.selectItem(at:Preferences.audioMuted ? 1:0)
    birthdayMonth.selectItem(at:birth?.month ?? 0);birthdayDay.selectItem(at:(birth?.day ?? 1)-1)
    birthdayDay.isEnabled=birth != nil
    let days=[31,29,31,30,31,30,31,31,30,31,30,31]
    birthdayDay.menu?.autoenablesItems=false
    for item in birthdayDay.itemArray {item.isEnabled=item.tag == -1 || Int(item.title)! <= days[max(0,(birth?.month ?? 1)-1)]}
    swatches.forEach {$0.state = $0.accent == Preferences.interfaceAccent ? .on:.off;$0.needsDisplay=true}
  }
  @objc private func changed(_ sender:NSPopUpButton) {
    let index=sender.indexOfSelectedItem
    guard index >= 0 else { return }
    switch sender.tag {
    case 0: Preferences.interfaceAppearance=InterfaceAppearance.allCases[index]
    case 1: if index<2 {Preferences.weatherUnits=index == 0 ? .metric:.imperial}
    case 2...5:
      var units=Preferences.displayUnits
      let value:WeatherUnits=index == 0 ? .metric:.imperial
      switch sender.tag {
      case 2:units.temperatureUnits=value
      case 3:units.windUnits=value
      case 4:units.rainfallUnits=value
      default:units.visibilityUnits=value
      }
      Preferences.displayUnits=units
    case 6:Preferences.menuBarStyle=MenuBarStyle.allCases[index]
    case 9:Preferences.audioMuted=index == 1
    case 10:
      AppLanguage.selection = index == 0 ? "" : AppLanguage.allCases[index-1].rawValue
      DispatchQueue.main.async { [weak self] in self?.languageChanged() }
    case 7,8:
      let month=birthdayMonth.indexOfSelectedItem
      let days=[31,29,31,30,31,30,31,31,30,31,30,31]
      Preferences.fireworkBirthday=month == 0 ? nil : FireworkBirthday(month:month,day:min(birthdayDay.indexOfSelectedItem+1,days[month-1]))
      NotificationCenter.default.post(name:.aeolianBirthdayChanged,object:nil)
    default:break
    }
    refresh();AeolianAppearance.shared.apply()
  }
  @objc private func accentChanged(_ sender:AccentSwatch) {
    Preferences.interfaceAccent=sender.accent;refresh();AeolianAppearance.shared.apply()
    if sender.accent == .custom {
      if colourPopover?.isShown == true {closeColourPanel();return}
      let picker=AccentColourPicker(colour:Preferences.customAccentColor)
      picker.changed={ [weak self] colour in
        guard self != nil else { return }
        Preferences.customAccentColor = colour
        AeolianAppearance.shared.apply()
      }
      let controller=NSViewController();controller.view=picker
      let popover=NSPopover();popover.behavior = .transient;popover.animates=true;popover.delegate=self
      picker.samplingChanged = { [weak popover] sampling in
        popover?.behavior = sampling ? .applicationDefined : .transient
      }
      popover.contentViewController=controller;popover.contentSize=picker.frame.size;colourPopover=popover
      popover.show(relativeTo:sender.bounds,of:sender,preferredEdge:.minY)
    } else {closeColourPanel()}
  }
  private func closeColourPanel() {colourPopover?.animates=false;colourPopover?.close();colourPopover=nil}
  func popoverDidClose(_ notification:Notification) {colourPopover=nil}
  override func viewDidHide() {closeColourPanel();super.viewDidHide()}
  override func viewWillMove(toWindow newWindow:NSWindow?) {
    if newWindow == nil {closeColourPanel()};super.viewWillMove(toWindow:newWindow)
  }
}
private final class AccentSwatch:NSButton {
  let accent:InterfaceAccent
  init(accent:InterfaceAccent) {
    self.accent=accent;super.init(frame:.zero)
    isBordered=false;toolTip=L(accent.title);setAccessibilityLabel(L(accent.title))
    translatesAutoresizingMaskIntoConstraints=false
    widthAnchor.constraint(equalToConstant:25).isActive=true;heightAnchor.constraint(equalToConstant:28).isActive=true
  }
  required init?(coder:NSCoder){nil}
  override func draw(_ dirtyRect:NSRect) {
    let circle=NSBezierPath(ovalIn:bounds.insetBy(dx:4,dy:5))
    if accent == .custom {
      NSGradient(colors:[.systemRed,.systemOrange,.systemYellow,.systemGreen,.systemCyan,.systemBlue,.systemPurple])?.draw(in:circle,angle:0)
    } else {accent.color.setFill();circle.fill()}
    if accent == .system, let symbol = NSImage(systemSymbolName: "apple.logo", accessibilityDescription: nil) {
      let image = symbol.withSymbolConfiguration(.init(pointSize: 9, weight: .medium, scale: .small)) ?? symbol
      image.draw(in: bounds.insetBy(dx: 9, dy: 9), from: .zero, operation: .sourceOver, fraction: 0.78)
    }
    if Preferences.interfaceAccent == accent {
      NSColor.labelColor.withAlphaComponent(0.7).setStroke()
      let ring=NSBezierPath(ovalIn:bounds.insetBy(dx:1.5,dy:2.5));ring.lineWidth=1.5;ring.stroke()
    }
  }
}

final class PersonalisationController:NSObject {
  private var window:NSWindow?
  func show() {
    if let window {window.makeKeyAndOrderFront(nil);return}
    let window=PersonalisationWindow(contentRect:CGRect(x:0,y:0,width:520,height:680),styleMask:.borderless,backing:.buffered,defer:false)
    window.onCancel = { [weak self] in self?.close() }
    window.isReleasedWhenClosed=false;window.isOpaque=false;window.backgroundColor = .clear;window.hasShadow=true
    window.level=AeolianPanelPresentation.level;window.identifier=AeolianPanelPresentation.identifier
    window.appearance=Preferences.interfaceAppearance.native;window.isMovableByWindowBackground=true
    let root=AeolianPanelSurface(frame:window.frame,welcome:true)
    root.userInterfaceLayoutDirection = AppLanguage.current.direction
    let title=NSTextField(labelWithString:L("Make it yours."));title.font = .systemFont(ofSize:27,weight:.medium)
    let choices=QuickCustomisationView(frame:.zero)
    choices.languageChanged = { [weak self] in self?.close();self?.show() }
    let button=AeolianPrimaryButton(title:"Done");button.target=self;button.action=#selector(close);button.keyEquivalent="\r"
    for view in [title,choices,button] {view.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(view)}
    NSLayoutConstraint.activate([title.centerXAnchor.constraint(equalTo:root.centerXAnchor),title.topAnchor.constraint(equalTo:root.topAnchor,constant:35),
      choices.topAnchor.constraint(equalTo:title.bottomAnchor,constant:28),choices.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:40),
      choices.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-40),
      button.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-34),button.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-28),
      button.widthAnchor.constraint(equalToConstant:96),button.heightAnchor.constraint(equalToConstant:36)])
    window.contentView=root;window.center();self.window=window
    NSApp.activate(ignoringOtherApps:true);window.makeKeyAndOrderFront(nil)
  }
  @objc private func close(){window?.close();window=nil}
}
private final class PersonalisationWindow:NSWindow {
  var onCancel:()->Void = {}
  override var canBecomeKey:Bool {true}
  override func cancelOperation(_ sender:Any?){onCancel()}
}
