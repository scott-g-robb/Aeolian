import AVFAudio
import XCTest
@testable import Aeolian

final class AudioSync151Tests:XCTestCase {
  private var assets:URL {URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Sounds")}
  func testMeasuredClapAndExplosionPeaksAreWithinFourMillisecondsOfVisualEvents() throws {
    let audio=EffectAudio(directory:assets,offline:true)
    for name in ["ThunderClap","SmallThunderClap","SingleFireworkBoom","FireworkCluster"]+(1...11).map({String(format:"Drop%02d",$0)}) {
      let b=try audio.buffer(name),samples=try XCTUnwrap(b.floatChannelData)
      let amplitudes=(0..<Int(b.frameLength)).map{max(abs(samples[0][$0]),abs(samples[1][$0]))}
      let maximum=amplitudes.max()!
      let peak=amplitudes.firstIndex(where:{$0>=maximum*0.99999})!
      XCTAssertLessThan(Double(peak)/b.format.sampleRate/0.965,0.004,name)
    }
  }
  func testOneLaunchOneBoomSecondaryClustersAndDistanceDelayedRoll() {
    for r in [0.1,0.8] {
      let launch=EffectSoundDesign.cues(for:EffectSoundEvent(kind:.launch,duration:4),random:{r})
      XCTAssertEqual(launch.count,1);XCTAssertTrue(["FireworkFlight","FireworkFlight2"].contains(launch[0].asset))
      let burst=EffectSoundDesign.cues(for:EffectSoundEvent(kind:.burst),random:{r})
      XCTAssertEqual(burst.count,1);XCTAssertEqual(burst[0].asset,"SingleFireworkBoom");XCTAssertEqual(burst[0].delay,0)
      let secondary=EffectSoundDesign.cues(for:EffectSoundEvent(kind:.crackle),random:{r})
      XCTAssertEqual(secondary[0].asset,"FireworkCluster");XCTAssertEqual(secondary[0].delay,0)
      let near=EffectSoundDesign.cues(for:EffectSoundEvent(kind:.thunder,distanceMeters:343),random:{r})
      let far=EffectSoundDesign.cues(for:EffectSoundEvent(kind:.thunder,distanceMeters:1029),random:{r})
      XCTAssertNotEqual(near[0].asset,"Thunder");XCTAssertEqual(near[0].delay,0)
      XCTAssertEqual(near[1].asset,"Thunder");XCTAssertTrue((0.4...6).contains(near[1].delay))
      XCTAssertTrue((0.4...6).contains(far[1].delay))
    }
    let small=EffectSoundDesign.cues(for:EffectSoundEvent(kind:.burst,strength:0.62),random:{0.5})[0]
    let large=EffectSoundDesign.cues(for:EffectSoundEvent(kind:.burst,strength:1.28),random:{0.5})[0]
    XCTAssertGreaterThan(large.gain,small.gain);XCTAssertLessThan(large.gain/small.gain,1.5)
  }
  func testRainAudioRequiresRealSurfaceImpactsAndDrizzleHasFewerHits() {
    var totals:[Int]=[]
    for (effect,intensity) in [(WeatherEffect.drizzle,Snowfall.light),(.rain,.heavy)] {
      let sim=WeatherSimulation(size:SIMD2(1000,800),seed:41);sim.setEffect(effect);sim.intensity = .off
      var hits=0
      sim.soundEvent={event in if [.rainActivity,.rainImpact,.waterImpact,.waterSplash].contains(event.kind) {hits += event.hitCount;XCTAssertGreaterThan(event.strength,0)}}
      sim.step(dt:1/60,cursor:SIMD2(-1000,-1000));XCTAssertEqual(hits,0)
      sim.intensity=intensity
      for _ in 0..<1800 {sim.step(dt:1/60,cursor:SIMD2(-1000,-1000))}
      XCTAssertGreaterThan(hits,0);totals.append(hits)
    }
    XCTAssertGreaterThan(totals[1],totals[0]*2)
  }
}
