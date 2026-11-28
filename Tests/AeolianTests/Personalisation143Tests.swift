import AppKit
import SwiftUI
import XCTest
@testable import Aeolian

final class Personalisation143Tests:XCTestCase {
  private func preserve()->()->Void {
    let keys=["interfaceAppearance","interfaceAccent","customAccentRGB","weatherUnits","temperatureUnits","windUnits","rainfallUnits","visibilityUnits","menuBarStyle","birthdayMonth","birthdayDay","audioMuted","wallpaperDepthEnabled"]
    let store=UserDefaults.standard,values=keys.map{UserDefaults.standard.object(forKey:$0)}
    return {for(key,value) in zip(keys,values){if let value {store.set(value,forKey:key)}else{store.removeObject(forKey:key)}}}
  }
  func testSkyCloudsAndVeilNeverInheritTheFogOpacityAgain() {
    for fog:Float in [0,0.04,0.2,0.8] {
      XCTAssertEqual(WeatherRenderer.decorationOpacity(kind:12,mist:true,fog:fog),1)
      XCTAssertEqual(WeatherRenderer.decorationOpacity(kind:15,mist:true,fog:fog),1)
      XCTAssertEqual(WeatherRenderer.decorationOpacity(kind:7,mist:true,fog:fog),fog)
    }
    var a=WeatherSnapshot(time:Date().timeIntervalSince1970,weatherCode:2,temperature:6,windSpeed:2,windDirection:108,precipitation:0,isDay:0)
    a.cloudCover=50;a.visibility=12_400
    var b=a;b.visibility=200
    let clear=WeatherScene(weather:a),fog=WeatherScene(weather:b)
    XCTAssertEqual(clear.clouds,0.5);XCTAssertEqual(clear.clouds,fog.clouds)
    XCTAssertGreaterThan(fog.fog,clear.fog)
  }
  @MainActor func testCustomUnitsAndAppearanceControlsPersistWithoutChangingPhysics() throws {
    let restore=preserve();defer{restore();AeolianAppearance.shared.apply()}
    _=NSApplication.shared;Preferences.weatherUnits = .metric
    UserDefaults.standard.removeObject(forKey:"interfaceAccent")
    XCTAssertEqual(Preferences.interfaceAccent,.blue)
    XCTAssertEqual(InterfaceAccent.allCases.map(\.rawValue),["blue","green","orange","pink","purple","system","custom"])
    let view=QuickCustomisationView(frame:CGRect(x:0,y:0,width:440,height:380))
    func controls(_ root:NSView)->[NSView] {root.subviews.flatMap{[$0]+controls($0)}}
    func choose(_ tag:Int,_ index:Int) throws {
      let control=try XCTUnwrap(controls(view).compactMap{$0 as? NSPopUpButton}.first{$0.tag==tag})
      control.selectItem(at:index);XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action),to:control.target,from:control))
    }
    try choose(3,1)
    XCTAssertEqual(Preferences.displayUnits.temperature(12),"12°C")
    XCTAssertEqual(Preferences.displayUnits.wind(16.09344),"10 mph")
    XCTAssertEqual(Preferences.displayUnits.rainfall(1),"1.0 mm/h")
    try choose(0,2);XCTAssertEqual(Preferences.interfaceAppearance,.dark)
    let purple=try XCTUnwrap(controls(view).compactMap{$0 as? NSButton}.first{$0.toolTip=="Purple"})
    purple.performClick(nil);XCTAssertEqual(Preferences.interfaceAccent,.purple)
    try choose(1,1)
    XCTAssertEqual(Preferences.displayUnits,WeatherDisplayUnits(preset:.imperial))
    Preferences.fireworkBirthday=nil
    let fresh=QuickCustomisationView(frame:.zero)
    let month=try XCTUnwrap(controls(fresh).compactMap{$0 as? NSPopUpButton}.first{$0.tag==7})
    let day=try XCTUnwrap(controls(fresh).compactMap{$0 as? NSPopUpButton}.first{$0.tag==8})
    XCTAssertFalse(day.isEnabled)
    month.selectItem(at:2);NSApp.sendAction(try XCTUnwrap(month.action),to:month.target,from:month)
    day.selectItem(at:28);NSApp.sendAction(try XCTUnwrap(day.action),to:day.target,from:day)
    XCTAssertEqual(Preferences.fireworkBirthday,FireworkBirthday(month:2,day:29))
    month.selectItem(at:0);NSApp.sendAction(try XCTUnwrap(month.action),to:month.target,from:month)
    XCTAssertNil(Preferences.fireworkBirthday);XCTAssertFalse(day.isEnabled)
  }
  @MainActor func testPickerKeepsHueDuringDragsAndPreviewsTheCurrentColour() throws {
    _ = NSApplication.shared
    let picker = AccentColourPicker(colour: NSColor(srgbRed: 0.20, green: 0.75, blue: 0.36, alpha: 1))
    func views(_ root: NSView) -> [NSView] { root.subviews.flatMap { [$0] + views($0) } }
    let controls = views(picker)
    let hue = try XCTUnwrap(controls.compactMap { $0 as? NSSlider }.first { $0.accessibilityLabel() == "Hue" })
    let initialHue = hue.doubleValue
    let preview = try XCTUnwrap(controls.first { $0.accessibilityLabel() == "Colour preview" })
    let eyedropper = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.toolTip == "Pick a colour from the screen" })
    XCTAssertNotNil(eyedropper.action)
    for (saturation, brightness) in [(0.78, 0.85), (0.0, 1.0), (0.9, 0.0), (0.85, 0.68)] {
      picker.select(saturation: saturation, brightness: brightness)
      XCTAssertEqual(hue.doubleValue, initialHue, accuracy: 0.00001)
      if saturation > 0 && brightness > 0 {
        XCTAssertEqual(picker.colour.hueComponent, initialHue, accuracy: 0.00001)
      }
    }
    picker.setColour(NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    XCTAssertEqual(preview.accessibilityValue() as? String, "#336699")
    picker.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(preview.frame.width, 70)
    if let path = ProcessInfo.processInfo.environment["ATMOS_RENDER_DIR"] {
      let bitmap = try XCTUnwrap(picker.bitmapImageRepForCachingDisplay(in: picker.bounds))
      picker.cacheDisplay(in: picker.bounds, to: bitmap)
      try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: path).appendingPathComponent("accent-picker.png"))
    }
  }

  @MainActor func testWallpaperDepthSwitchIsSharedWithSettingsAndSystemAccentIsSelectable() throws {
    let restore = preserve()
    defer { restore(); AeolianAppearance.shared.apply() }
    _ = NSApplication.shared
    UserDefaults.standard.removeObject(forKey: "wallpaperDepthEnabled")
    XCTAssertTrue(Preferences.wallpaperDepthEnabled)
    let choices = QuickCustomisationView(frame: NSRect(x: 0, y: 0, width: 440, height: 500))
    func views(_ root: NSView) -> [NSView] { root.subviews.flatMap { [$0] + views($0) } }
    let control = try XCTUnwrap(views(choices).compactMap { $0 as? NSSwitch }.first)
    XCTAssertEqual(control.state, .on)
    control.state = .off
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action), to: control.target, from: control))
    XCTAssertFalse(Preferences.wallpaperDepthEnabled)
    let app = AppDelegate()
    let item = app.makeStatusItem()
    defer { NSStatusBar.system.removeStatusItem(item) }
    let setting = try XCTUnwrap(item.menu?.items.first { $0.title == "Settings" }?.submenu?.items.first { $0.title == "Wallpaper depth" })
    XCTAssertEqual(setting.state, .off)
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(setting.action), to: setting.target, from: setting))
    XCTAssertEqual(control.state, .on)
    XCTAssertTrue(Preferences.wallpaperDepthEnabled)
    UserDefaults.standard.set("teal", forKey: "interfaceAccent")
    XCTAssertEqual(Preferences.interfaceAccent, .system)
    let system = try XCTUnwrap(views(choices).compactMap { $0 as? NSButton }.first { $0.toolTip == "Match macOS accent" })
    system.performClick(nil)
    XCTAssertEqual(Preferences.interfaceAccent, .system)
    XCTAssertEqual(AeolianAppearance.accent, .controlAccentColor)
  }

  @MainActor func testSettingsIconsUseTheCustomAeolianAccent() throws {
    let restore = preserve()
    defer { restore(); AeolianAppearance.shared.apply() }
    _ = NSApplication.shared
    Preferences.interfaceAppearance = .light
    Preferences.customAccentColor = NSColor(srgbRed: 0.84, green: 0.12, blue: 0.39, alpha: 1)
    Preferences.interfaceAccent = .custom
    let item = AppDelegate().makeStatusItem()
    defer { NSStatusBar.system.removeStatusItem(item) }
    let model = AeolianMenuModel(menu: try XCTUnwrap(item.menu), library: AtmosphereLibrary())
    let view = NSHostingView(rootView: AeolianMenuView(model: model, page: "settings").frame(width: 320, height: 520))
    view.frame = NSRect(x: 0, y: 0, width: 320, height: 520)
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFront(nil)
    defer { window.close() }
    RunLoop.main.run(until: Date().addingTimeInterval(0.06))
    view.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
    var tintedPixels = 0
    // The settings glyphs are in the left column. The tinted language picker is farther right.
    for x in Int(24 * scale)..<Int(52 * scale) {
      for y in 0..<bitmap.pixelsHigh {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        if color.redComponent > 0.65 && color.greenComponent < 0.36 && color.blueComponent > 0.2 {
          tintedPixels += 1
        }
      }
    }
    XCTAssertGreaterThan(tintedPixels, 20)
  }

  @MainActor func testSettingsCategoriesAssignEveryControlOnce() throws {
    _=NSApplication.shared
    let app=AppDelegate(),item=app.makeStatusItem();defer{NSStatusBar.system.removeStatusItem(item)}
    let menu=try XCTUnwrap(item.menu?.items.first{$0.title=="Settings"}?.submenu)
    for control in menu.items where !control.isSeparatorItem && !["Units","Menu Bar Style","Personalise Aeolian…"].contains(control.title) {
      XCTAssertEqual(AeolianSettingsSection.allCases.filter{$0.includes(control)}.count,1,control.title)
    }
  }
  @MainActor func testCustomisationPageFitsAndRendersBothAppearances() throws {
    let restore=preserve();defer{restore();AeolianAppearance.shared.apply()}
    _=NSApplication.shared
    for mode in [InterfaceAppearance.light,.dark] {
      Preferences.interfaceAppearance=mode;Preferences.interfaceAccent = .purple
      let page=SetupPageView(frame:CGRect(x:0,y:0,width:520,height:630),page:.customisation,permissions:[])
      let window=NSWindow(contentRect:page.frame,styleMask:.borderless,backing:.buffered,defer:false)
      window.isReleasedWhenClosed=false;window.appearance=mode.native;window.contentView=page
      window.orderFront(nil);page.layoutSubtreeIfNeeded()
      let choices=try XCTUnwrap(page.subviews.flatMap{$0.subviews}.compactMap{$0 as? QuickCustomisationView}.first)
      let frame=page.convert(choices.bounds,from:choices)
      XCTAssertGreaterThan(frame.minY,85,"Choices must stay above the navigation footer")
      XCTAssertLessThan(frame.maxY,600)
      if let path=ProcessInfo.processInfo.environment["ATMOS_RENDER_DIR"] {
        let bitmap=try XCTUnwrap(page.bitmapImageRepForCachingDisplay(in:page.bounds))
        page.cacheDisplay(in:page.bounds,to:bitmap)
        try FileManager.default.createDirectory(atPath:path,withIntermediateDirectories:true)
        try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:URL(fileURLWithPath:path).appendingPathComponent("customisation-\(mode.rawValue).png"))
      }
      window.close()
    }
  }
}
