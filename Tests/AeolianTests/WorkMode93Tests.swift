import AppKit
import AVFAudio
import XCTest
@testable import Aeolian

final class WorkMode93Tests: XCTestCase {
  func testBrowserZoomWithMenuAndDockInsetsIsRecognized() {
    let usable = CGRect(x: 0, y: 87, width: 1512, height: 861)
    let browser = CGRect(x: 0, y: 90, width: 1512, height: 849)
    XCTAssertEqual(WindowCoverage.maximizedWindow(in:usable,windows:[browser]),browser)
    XCTAssertNil(WindowCoverage.maximizedWindow(in:usable,windows:[CGRect(x:0,y:320,width:1512,height:610)]))
  }

  func testAppLanguageUsesMacLanguageOrderAndShipsCoreStringsInEveryLanguage() {
    XCTAssertEqual(AppLanguage.resolve(nil,preferredLanguages:["de-DE","pt-BR"]),.pt)
    XCTAssertEqual(AppLanguage.resolve(nil,preferredLanguages:["zh-CN"]),.zh)
    XCTAssertEqual(AppLanguage.resolve(nil,preferredLanguages:["ja-JP"]),.en)
    XCTAssertEqual(AppLanguage.resolve("ur",preferredLanguages:["en-GB"]),.ur)
    XCTAssertEqual(AppLanguage.allCases.count,10)
    for language in AppLanguage.allCases where language != .en {
      for key in ["Language","Welcome to Aeolian","Settings","Skip setup","Cloud Wisps","Sound effects"] {
        XCTAssertNotEqual(language.translation(key),key,"\(language.rawValue): \(key)")
      }
      XCTAssertTrue(language.translation("Last checked at %@").contains("%@"))
    }
  }

  func testDrizzleStaysWiderApartAndFarQuieterEvenWithManyCollisions() {
    let drizzle=RainMixProfile(scene:WeatherScene(primary:.drizzle),intensity:.light)
    let heavy=RainMixProfile(scene:WeatherScene(primary:.rain),intensity:.heavy)
    XCTAssertLessThan(drizzle.ambient,heavy.ambient*0.16)
    XCTAssertLessThan(drizzle.impacts,heavy.impacts*0.33)
    XCTAssertGreaterThan(drizzle.spacing,0.06)
    XCTAssertEqual(heavy.spacing,0)
  }

  func testThunderStartsWithinTheRequestedWindowAndSurvivesBusyFireworks() throws {
    let d=UserDefaults.standard, keys=["audioMuted","audioVolume"], prior=keys.map{d.object(forKey:$0)}
    defer { for (key,value) in zip(keys,prior) { d.set(value,forKey:key) } }
    Preferences.audioMuted=false;Preferences.audioVolume=1
    let assets=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Resources/Sounds")
    let audio=EffectAudio(directory:assets,offline:true)
    audio.setScene(WeatherScene(primary:.rain),intensity:.heavy);audio.setActive(true)
    defer {audio.stop()}
    audio.receive(.init(kind:.thunder),now:0)
    var rolling = false
    for i in 0..<130 {
      let now=Double(i)*0.05
      audio.receive(.init(kind:.burst,strength:0.85,shell:.peony),now:now)
      audio.tick(now:now)
      if audio.isRollingThunder(at:now) { rolling = true; break }
    }
    XCTAssertTrue(rolling,"General effects cannot steal the delayed roll's voice")
    let output=try audio.render(4096)
    let channels=try XCTUnwrap(output.floatChannelData)
    let peak=(0..<Int(output.frameLength)).map{abs(channels[0][$0])}.max() ?? 0
    XCTAssertGreaterThan(peak,0.025)
    XCTAssertLessThan(peak,1)
  }
}
