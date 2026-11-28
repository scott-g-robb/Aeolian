import AppKit
import AVFAudio
import CWeatherCore
import MetalKit
import XCTest
@testable import Aeolian

final class Feedback90Tests:XCTestCase {
  private var assets:URL {URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Sounds")}
  func testLaunchesAreQuietGroupedAndSplashesHaveReservedAudibleVoices() throws {
    let d=UserDefaults.standard,keys=["audioMuted","audioVolume"],old=keys.map{d.object(forKey:$0)}
    defer{for(k,v) in zip(keys,old){d.set(v,forKey:k)}}
    Preferences.audioMuted=false;Preferences.audioVolume=1
    let audio=EffectAudio(directory:assets,offline:true);audio.setActive(true);audio.setScene(WeatherScene(primary:.rain),intensity:.heavy)
    let launch=EffectSoundDesign.cues(for:.init(kind:.launch),random:{0.5})[0]
    XCTAssertLessThanOrEqual(launch.gain,0.065)
    XCTAssertEqual(WeatherSimulation.impactSound(depth:2,size:3.6,speed:700,isLiquid:true),.waterSplash)
    XCTAssertEqual(WeatherSimulation.impactSound(depth:2,size:3,speed:700),.waterImpact)
    for i in 0..<8 {audio.receive(.init(kind:.launch),now:1+Double(i)*0.01)}
    XCTAssertEqual(audio.launchVoices,1,"A chord must not stack eight launch whistles")
    for _ in 0..<300 {audio.receive(.init(kind:.rainImpact,dropSize:3,impactSpeed:1000),now:1)}
    _=try audio.render(4096);XCTAssertEqual(audio.rainVoices,64)
    audio.receive(.init(kind:.waterSplash,strength:1.3,hitCount:0),now:1.1)
    XCTAssertEqual(audio.splashVoices,1,"A full rain voice pool cannot swallow an interaction splash")
    var peak:Float=0
    for _ in 0..<12 {let b=try audio.render(4096);for i in 0..<Int(b.frameLength){peak=max(peak,abs(b.floatChannelData![0][i]))}}
    XCTAssertGreaterThan(peak,0.04);XCTAssertLessThan(peak,0.7)
    audio.stop()
  }
  func testRealCursorStrokesAndLightningProduceSplashEvents() {
    let sim=WeatherSimulation(size:SIMD2(1000,800),seed:42);sim.intensity = .off;sim.evaporates=false
    for x in stride(from:Float(0),through:1000,by:4){sim.water[0].hit(x:x,amount:30,impulse:0)}
    var splashes=0;sim.soundEvent={if $0.kind == .waterSplash && !$0.isParticleImpact {
      XCTAssertGreaterThan($0.splashDepth, 0)
      splashes += 1
    }}
    for _ in 0..<30{sim.step(dt:1/120,cursor:SIMD2(-1000,-1000))}
    for i in 0..<120 {sim.step(dt:1/120,cursor:SIMD2(500+sin(Float(i)*0.15)*250,20))}
    XCTAssertGreaterThan(splashes,1,"Staying in the water must still sound when moving rapidly")
    let before=splashes;sim.lightningSplash(surface:sim.water[0],x:500)
    XCTAssertGreaterThan(splashes,before)
    sim.setCursorEnabled(false);let muted=splashes
    for i in 0..<120 {sim.step(dt:1/120,cursor:SIMD2(500+sin(Float(i)*0.15)*250,20))}
    XCTAssertEqual(splashes,muted)
  }

  func testSplashGainFollowsLocalDepth() throws {
    func gain(at depth: Float) throws -> Float {
      try XCTUnwrap(EffectSoundDesign.cues(
        for: .init(kind: .waterSplash, strength: 1, splashDepth: depth), random: { 0.5 }).first).gain
    }
    let deep = try gain(at: 8)
    XCTAssertEqual(deep, 0.72, accuracy: 0.001)
    XCTAssertEqual(try gain(at: 15), deep, accuracy: 0.001)
    XCTAssertLessThan(try gain(at: 1), deep * 0.15)
    XCTAssertGreaterThan(try gain(at: 4), try gain(at: 1))
  }
  @MainActor func testMaximizedWindowBlocksTheCursorOverTheDockUntilRestored() throws {
    let device=try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let renderer=try Renderer(device:device,pixelFormat:.bgra8Unorm,simulation:SnowSimulation(width:1000,height:800,snowfall:.heavy))
    renderer.setBirthDepth(behind:true,calm:false)
    renderer.setScene(WeatherScene(primary:.rain,stacked:.leaves,wildlife:.birds),calm:false)
    renderer.setCoverFrames([SIMD4(0,40,1000,780)],ids:[42])
    renderer.step(dt:1/120,cursor:SIMD2(500,100),now:1)
    for scene in [renderer.current]+renderer.overlays {
      XCTAssertFalse(scene.weather.simulation.cursorEnabled);XCTAssertFalse(scene.snow.simulation.cursorEnabled)
    }
    renderer.step(dt:1/120,cursor:SIMD2(500,10),now:1.01)
    XCTAssertFalse(renderer.current.weather.simulation.cursorEnabled)
    renderer.setBirthDepth(behind:false,calm:false)
    renderer.step(dt:1/120,cursor:SIMD2(550,10),now:1.02)
    XCTAssertTrue(renderer.current.weather.simulation.cursorEnabled)
    XCTAssertEqual(renderer.current.weather.simulation.interaction.z,0,"No sweep from the previously hidden cursor")
  }
  @MainActor func testMinimizePredictionRecognizesIndependentHorizontalAndVerticalTitlebarInsets() throws {
    for point in [CGPoint(x:134,y:114),CGPoint(x:146,y:138),CGPoint(x:158,y:147)] {
      let tracker=WindowTracker(windowList:{_ in [[kCGWindowNumber as String:UInt32(42),kCGWindowOwnerPID as String:99999,
        kCGWindowOwnerName as String:"Fixture",kCGWindowLayer as String:0,kCGWindowAlpha as String:1,
        kCGWindowIsOnscreen as String:true,kCGWindowBounds as String:CGRect(x:100,y:100,width:700,height:500).dictionaryRepresentation]] as CFArray})
      tracker.screen=CGRect(x:0,y:0,width:1000,height:800);tracker.primaryHeight=800
      _=tracker.poll(now:10,eager:true)
      XCTAssertEqual(tracker.decorationDepartures(at:point),[42])
      XCTAssertTrue(tracker.departingWindowIDs.isEmpty,"Preparing the fade must not remove a physical surface")
      XCTAssertTrue(tracker.noteMouseDown(at:point,now:10.01))
      XCTAssertEqual(tracker.departingWindowIDs,[42])
      let update=try XCTUnwrap(tracker.poll(now:10.02,eager:true))
      XCTAssertTrue(update.surfaces.isEmpty,"Hide before the fixture window changes its bounds")
    }
  }
  @MainActor func testRainbowOpensATransientPickerAndClosesWhenPageChanges() throws {
    _=NSApplication.shared
    let d=UserDefaults.standard,keys=["interfaceAccent","customAccentRGB"],old=keys.map{d.object(forKey:$0)}
    let view=QuickCustomisationView(frame:CGRect(x:0,y:0,width:440,height:500))
    let window=NSWindow(contentRect:view.frame,styleMask:.titled,backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false;window.contentView=view;window.orderFront(nil)
    defer{view.accentPopover?.performClose(nil);window.close();for(k,v) in zip(keys,old){d.set(v,forKey:k)};AeolianAppearance.shared.apply()}
    func descendants(_ root:NSView)->[NSView]{root.subviews.flatMap{[$0]+descendants($0)}}
    let rainbow=try XCTUnwrap(descendants(view).compactMap{$0 as? NSButton}.first{$0.toolTip == "Custom colour"})
    rainbow.performClick(nil)
    let popover=try XCTUnwrap(view.accentPopover);XCTAssertTrue(popover.isShown);XCTAssertEqual(popover.behavior,.transient)
    XCTAssertEqual(Preferences.interfaceAccent,.custom)
    let picker=try XCTUnwrap(popover.contentViewController?.view as? AccentColourPicker)
    picker.setColour(NSColor(srgbRed:0.137,green:0.726,blue:0.492,alpha:1))
    let c=try XCTUnwrap(AeolianAppearance.accent.usingColorSpace(.sRGB))
    XCTAssertEqual(c.redComponent,0.137,accuracy:0.0001);XCTAssertEqual(c.greenComponent,0.726,accuracy:0.0001)
    XCTAssertEqual(c.blueComponent,0.492,accuracy:0.0001)
    view.isHidden=true;XCTAssertFalse(popover.isShown,"Next must not leave a separate picker visible")
    XCTAssertNil(view.accentPopover)
  }
  func testWeatherRefreshUsesEveryTenMinuteWallClockBoundaryAcrossTimeZonesAndDST() throws {
    for zone in ["Europe/London","Asia/Kathmandu","America/New_York"] {
      var c=Calendar(identifier:.gregorian);c.timeZone=try XCTUnwrap(TimeZone(identifier:zone))
      for minute in 0..<60 {
        let date=try XCTUnwrap(c.date(from:DateComponents(year:2026,month:11,day:27,hour:23,minute:minute,second:37)))
        let next=WeatherRefreshClock.next(after:date,calendar:c)
        XCTAssertEqual(c.component(.minute,from:next)%10,0);XCTAssertEqual(c.component(.second,from:next),0)
        XCTAssertTrue((0...600).contains(next.timeIntervalSince(date)))
      }
      let exact=try XCTUnwrap(c.date(from:DateComponents(year:2026,month:11,day:27,hour:23,minute:50)))
      XCTAssertEqual(WeatherRefreshClock.next(after:exact,calendar:c).timeIntervalSince(exact),600)
    }
    var c=Calendar(identifier:.gregorian);c.timeZone=TimeZone(identifier:"Europe/London")!
    let beforeFold=try XCTUnwrap(ISO8601DateFormatter().date(from:"2026-10-25T00:55:42Z"))
    let next=WeatherRefreshClock.next(after:beforeFold,calendar:c)
    XCTAssertEqual(c.component(.minute,from:next),0);XCTAssertEqual(next.timeIntervalSince(beforeFold),258)
    XCTAssertEqual(LiveWeather.Timing().refreshInterval,600)
  }
}
