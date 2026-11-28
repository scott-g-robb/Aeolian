import AppKit
import AVFAudio
import XCTest
@testable import Aeolian

final class AudioAndMinimize151Tests:XCTestCase {
  private var assets:URL {URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Sounds")}
  private func preferences(_ body:() throws->Void) rethrows {
    let d=UserDefaults.standard,keys=["audioMuted","audioVolume"],old=keys.map{d.object(forKey:$0)}
    defer {for (k,v) in zip(keys,old){if let v {d.set(v,forKey:k)}else{d.removeObject(forKey:k)}};NotificationCenter.default.post(name:.aeolianAudioChanged,object:nil)}
    Preferences.audioMuted=false;Preferences.audioVolume=1;try body()
  }
  func testEveryPreparedAssetDecodesAndDropletsAreSeparateDistinctHits() throws {
    let audio=EffectAudio(directory:assets,offline:true)
    var signatures=Set<Data>()
    for i in 1...11 {
      let b=try audio.buffer(String(format:"Drop%02d",i))
      let duration=Double(b.frameLength)/b.format.sampleRate
      XCTAssertGreaterThan(duration,0.3);XCTAssertLessThan(duration,0.7)
      XCTAssertEqual(b.format.channelCount,2)
      signatures.insert(Data(bytes:try XCTUnwrap(b.floatChannelData)[0],count:Int(b.frameLength)*4))
    }
    XCTAssertEqual(signatures.count,11)
    for name in ["Thunder","ThunderClap","SmallThunderClap","FireworkFlight","FireworkFlight2","SingleFireworkBoom","FireworkCluster"] {
      XCTAssertGreaterThan(try audio.buffer(name).frameLength,0)
    }
  }
  func testPitchVariationIsSubtleAndThunderAndBurstsAreLayeredWithPropagationDelay() {
    for kind in [EffectSoundEvent.Kind.launch,.burst,.crackle,.thunder] {
      var pitches=Set<Float>()
      for step in 0..<40 {
        let cues=EffectSoundDesign.cues(for:EffectSoundEvent(kind:kind,strength:1,pan:0.7,duration:3.8),random:{Double(step)/40})
        XCTAssertFalse(cues.isEmpty)
        for c in cues {
          XCTAssertTrue((0.96...1.04).contains(c.rate));XCTAssertLessThanOrEqual(abs(c.pan),0.65)
          XCTAssertTrue(c.gain>0 && c.gain<1);pitches.insert(c.rate)
        }
        if kind == .thunder {XCTAssertEqual(cues.count,2);XCTAssertEqual(cues[0].delay,0);XCTAssertGreaterThan(cues[1].delay,0)} else {XCTAssertEqual(cues.count,1);XCTAssertEqual(cues[0].delay,0)}
      }
      XCTAssertGreaterThan(pitches.count,30)
    }
  }
  @MainActor func testOfflineMixedPlaybackIsAudibleBoundedAndMuteStopsQueuedAudioImmediately() throws {
    try preferences {
      let audio=EffectAudio(directory:assets,offline:true);audio.setActive(true)
      var scene=WeatherScene(primary:.storm);scene.fireworks=true
      audio.setScene(scene,intensity:.heavy)
      let now=CACurrentMediaTime()
      for i in 0..<6 {audio.receive(EffectSoundEvent(kind:i%2 == 0 ? .burst:.thunder),now:now+Double(i)*0.04)}
      audio.tick(now:now+1.5)
      var peak:Float=0,energy:Double=0
      for _ in 0..<32 {
        let b=try audio.render(4096),channel=try XCTUnwrap(b.floatChannelData)[0]
        for i in 0..<Int(b.frameLength) {XCTAssertTrue(channel[i].isFinite);peak=max(peak,abs(channel[i]));energy += Double(channel[i]*channel[i])}
      }
      XCTAssertGreaterThan(energy,0.1);XCTAssertLessThanOrEqual(peak,0.68,"The master limiter and headroom must bound overlapping thunder/fireworks")
      Preferences.audioMuted=true
      let silent=try audio.render(4096)
      XCTAssertTrue((0..<Int(silent.frameLength)).allSatisfy{abs(silent.floatChannelData![0][$0])<0.00001})
      audio.tick(now:now+10)
      XCTAssertTrue(Preferences.audioMuted)
      audio.stop()
    }
  }
  @MainActor func testVolumeBoundsAndMenuMuteAndOnboardingChoicePersist() throws {
    try preferences {
      Preferences.audioVolume=1.7;XCTAssertEqual(Preferences.audioVolume,1)
      Preferences.audioVolume = .nan;XCTAssertEqual(Preferences.audioVolume,0)
      Preferences.audioVolume=0.37
      _=NSApplication.shared
      let app=AppDelegate(),item=app.makeStatusItem()
      defer{NSStatusBar.system.removeStatusItem(item);app.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification))}
      let mute=try XCTUnwrap(item.menu?.items.first{$0.title=="Mute Audio"})
      XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(mute.action),to:mute.target,from:mute));XCTAssertTrue(Preferences.audioMuted)
      XCTAssertEqual(Preferences.audioVolume,0.37)
      let view=QuickCustomisationView(frame:.zero)
      func views(_ root:NSView)->[NSView] {root.subviews.flatMap{[$0]+views($0)}}
      let picker=try XCTUnwrap(views(view).compactMap{$0 as? NSPopUpButton}.first{$0.tag==9})
      XCTAssertEqual(picker.indexOfSelectedItem,1)
      picker.selectItem(at:0);NSApp.sendAction(try XCTUnwrap(picker.action),to:picker.target,from:picker)
      XCTAssertFalse(Preferences.audioMuted)
    }
  }
  @MainActor func testVolumeSliderAttenuatesTheActualMixedOutput() throws {
    try preferences {
      func energy(_ volume:Double) throws->Double {
        Preferences.audioVolume=volume
        let audio=EffectAudio(directory:assets,offline:true);audio.setActive(true)
        audio.receive(EffectSoundEvent(kind:.burst),now:1);audio.tick(now:3)
        var energy:Double=0
        for _ in 0..<32 {
          let b=try audio.render(4096),channel=try XCTUnwrap(b.floatChannelData)[0]
          for i in 0..<Int(b.frameLength) {energy += Double(channel[i]*channel[i])}
        }
        audio.stop();return sqrt(energy)
      }
      let loud=try energy(1),quiet=try energy(0.2)
      XCTAssertGreaterThan(quiet,0);XCTAssertGreaterThan(loud,0)
      XCTAssertLessThan(quiet,loud*0.25)
    }
  }
  func testDecorationsFadeWithinOneTenthSecondAndExcludeOldCaptureWithoutAVisibleBox() {
    var fade=WindowDecorationFade()
    let frame=SIMD4<Float>(100,200,700,650)
    fade.update(frames:[frame],ids:[42],now:10)
    fade.depart([42],now:11)
    XCTAssertEqual(fade.snapshot(now:11).opacities,[0])
    XCTAssertEqual(fade.snapshot(now:11.05).opacities[0],0)
    fade.update(frames:[],ids:[],now:11.06)
    XCTAssertEqual(fade.snapshot(now:11.11).opacities,[0])
    XCTAssertFalse(fade.isFading(now:11.11))
    XCTAssertEqual(fade.snapshot(now:11.5).frames,[frame],"Zero-opacity frames suppress stale screenshot halos")
    XCTAssertTrue(fade.snapshot(now:12.21).frames.isEmpty)
    fade.update(frames:[frame],ids:[42],now:12.3)
    XCTAssertEqual(fade.snapshot(now:12.3).opacities,[0])
    XCTAssertEqual(fade.snapshot(now:13.6).opacities[0],1,accuracy:0.001)
  }
  @MainActor func testMinimizeRemovesWindowGeometryBeforeWindowServerChangesItsRectangle() throws {
    let tracker=WindowTracker(windowList:{_ in
      [[kCGWindowNumber as String:UInt32(42),kCGWindowOwnerPID as String:99999,
        kCGWindowOwnerName as String:"Fixture",kCGWindowLayer as String:0,kCGWindowAlpha as String:1,
        kCGWindowIsOnscreen as String:true,kCGWindowBounds as String:CGRect(x:100,y:100,width:600,height:500).dictionaryRepresentation]] as CFArray
    })
    tracker.screen=CGRect(x:0,y:0,width:1000,height:800);tracker.primaryHeight=800;tracker.usesSnapshotReflections=true
    _=tracker.poll(now:10,eager:true);XCTAssertEqual(tracker.coverIDs,[42])
    tracker.beginMinimizing(42,now:10.1)
    _=tracker.poll(now:10.12,eager:true)
    XCTAssertTrue(tracker.coverIDs.isEmpty);XCTAssertTrue(tracker.reflectionWindows.isEmpty)
    XCTAssertEqual(tracker.departingWindowIDs,[42])
  }
}
