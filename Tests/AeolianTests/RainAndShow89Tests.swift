import AppKit
import AVFAudio
import CWeatherCore
import MetalKit
import XCTest
@testable import Aeolian

final class RainAndShow89Tests:XCTestCase {
  private var assets:URL {URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Sounds")}
  func testImpactPitchVolumePositionSizeVelocityAndThreeBoomFamilies() {
    for r in [0.0,0.25,0.75,1] {
      for size:Float in [0.2,1,3] {
        let c=EffectSoundDesign.cues(for:.init(kind:.rainImpact,pan:-1,dropSize:size,impactSpeed:900),random:{r})[0]
        XCTAssertEqual(c.asset,"WetConcreteDrop");XCTAssertTrue((0.03...0.08).contains(c.gain))
        XCTAssertTrue((0.92...1.08).contains(c.rate));XCTAssertEqual(c.pan,-1)
      }
    }
    let small=EffectSoundDesign.cues(for:.init(kind:.rainImpact,dropSize:0.2,impactSpeed:250),random:{0.5})[0]
    let large=EffectSoundDesign.cues(for:.init(kind:.rainImpact,dropSize:2,impactSpeed:900),random:{0.5})[0]
    XCTAssertGreaterThan(large.gain,small.gain)
    for (style,asset) in [(FireworkStyle.willow,"LowFireworkBoom"),(.peony,"HighFireworkBoom"),(.crossette,"SingleFireworkBoom")] {
      XCTAssertEqual(EffectSoundDesign.cues(for:.init(kind:.burst,shell:style),random:{0.5})[0].asset,asset)
    }
    XCTAssertEqual(EffectSoundDesign.cues(for:.init(kind:.thunder),random:{0})[1].delay,0.4,accuracy:0.0001)
    XCTAssertEqual(EffectSoundDesign.cues(for:.init(kind:.thunder),random:{1})[1].delay,6,accuracy:0.0001)
    XCTAssertEqual(WeatherSimulation.impactSound(depth:0,size:6,speed:900),.rainImpact)
    XCTAssertEqual(WeatherSimulation.impactSound(depth:2,size:2,speed:900),.waterImpact)
    XCTAssertEqual(WeatherSimulation.impactSound(depth:2,size:6,speed:900),.waterSplash)
  }
  func testCollisionRateSmoothsDrizzleToHeavyAndSettlesAfterRainStops() {
    var light=RainCollisionRate(),heavy=RainCollisionRate()
    XCTAssertEqual(light.step(now:0,enabled:true),0)
    var a:Float=0,b:Float=0
    for i in 1...100 {
      light.observe(1);heavy.observe(8)
      a=light.step(now:Double(i)*0.05,enabled:true);b=heavy.step(now:Double(i)*0.05,enabled:true)
    }
    XCTAssertGreaterThan(b,a*3);XCTAssertLessThan(b,0.33)
    let initial=heavy.perSecond
    _=heavy.step(now:5.05,enabled:false);XCTAssertLessThan(heavy.perSecond,initial);XCTAssertGreaterThan(heavy.perSecond,initial*0.8)
    for i in 102...300 {_=heavy.step(now:Double(i)*0.05,enabled:false)}
    XCTAssertEqual(heavy.perSecond,0)
  }
  func testMixerCaps64VoicesPansAndFadesWithoutUnboundedQueue() throws {
    let m=try XCTUnwrap(sh_rain_create());defer{sh_rain_destroy(m)}
    let samples=[Float](repeating:0.2,count:12000)
    var l=[Float](repeating:0,count:1024),r=l
    samples.withUnsafeBufferPointer {s in
      sh_rain_control(m,0,1)
      for i in 0..<300 {XCTAssertEqual(sh_rain_enqueue(m,s.baseAddress,s.baseAddress,12000,1,0.08,-1),i<256 ? 1:0)}
      sh_rain_render(m,&l,&r,1024)
      XCTAssertEqual(sh_rain_voice_count(m),64);XCTAssertGreaterThan(l.max()!,0);XCTAssertEqual(r.max(),0)
      for _ in 0..<20 {sh_rain_render(m,&l,&r,1024)}
      XCTAssertEqual(sh_rain_voice_count(m),0)
      sh_rain_texture(m,s.baseAddress,s.baseAddress,12000);sh_rain_control(m,0.25,1)
      for _ in 0..<80 {sh_rain_render(m,&l,&r,1024)}
      let before=l.last!;sh_rain_control(m,0,0);sh_rain_render(m,&l,&r,1024)
      XCTAssertEqual(l[0],before,accuracy:0.0001,"Rain must fade rather than jump")
      for _ in 0..<450 {sh_rain_render(m,&l,&r,1024)}
      XCTAssertLessThan(l.max()!,0.00001);XCTAssertEqual(sh_rain_active(m),0)
    }
  }
  func testRainAssetsArePreloadedLoopSeamIsNaturalAndFullMixIsBounded() throws {
    let d=UserDefaults.standard,oldMute=d.object(forKey:"audioMuted"),oldVolume=d.object(forKey:"audioVolume")
    defer {d.set(oldMute,forKey:"audioMuted");d.set(oldVolume,forKey:"audioVolume")}
    Preferences.audioMuted=false;Preferences.audioVolume=1
    let audio=EffectAudio(directory:assets,offline:true);audio.setActive(true)
    for name in ["WetConcreteRain","WetConcreteDrop","WaterSplash","LowFireworkBoom","HighFireworkBoom"] {
      let b=try audio.buffer(name);XCTAssertEqual(b.format.sampleRate,44100);XCTAssertEqual(b.format.channelCount,2)
      XCTAssertGreaterThan(b.frameLength,0)
      if name == "WetConcreteRain" {
        let p=try XCTUnwrap(b.floatChannelData)
        XCTAssertLessThan(abs(p[0][0]-p[0][Int(b.frameLength)-1]),0.025)
      }
    }
    audio.setScene(WeatherScene(primary:.rain),intensity:.heavy)
    for i in 0..<100 {audio.receive(.init(kind:.rainImpact,pan:Float(i%3)-1,dropSize:3,impactSpeed:1000),now:0)}
    audio.receive(.init(kind:.burst,strength:1.28,shell:.willow),now:0)
    var maximum:Float=0
    for _ in 0..<12 {
      let b=try audio.render(4096),p=try XCTUnwrap(b.floatChannelData)
      for c in 0..<2 {for i in 0..<Int(b.frameLength) {maximum=max(maximum,abs(p[c][i]));XCTAssertTrue(p[c][i].isFinite)}}
      XCTAssertLessThanOrEqual(audio.rainVoices,64)
    }
    XCTAssertGreaterThan(maximum,0.001);XCTAssertLessThan(maximum,1)
    audio.stop()
  }
  func testAll32PatternsVaryKeepRegionsAndCoordinateSimultaneousBreaks() {
    XCTAssertEqual(FireworkShow.Pattern.allCases.count,32)
    var seed:UInt64=47
    func random()->Float {seed=seed &* 6364136223846793005 &+ 1;return Float(seed>>40)/Float(1<<24)}
    var signatures=Set<String>()
    for p in FireworkShow.Pattern.allCases {
      let s=FireworkShow.score(p,height:900,activity:2,reducedMotion:false,random:random)
      XCTAssertGreaterThan(s.shots.count,3);XCTAssertTrue((3...30).contains(s.nextIn))
      signatures.insert(s.shots.map{String(format:"%.2f/%.2f/%.2f",$0.at,$0.target.x,$0.target.y)}.joined())
      for shot in s.shots {
        XCTAssertGreaterThanOrEqual(shot.at,0);XCTAssertTrue((0.12...0.88).contains(shot.target.x));XCTAssertTrue((0.35...0.83).contains(shot.target.y))
        XCTAssertTrue((0..<8).contains(shot.palette));XCTAssertTrue((0.18...0.82).contains(shot.launchX))
      }
    }
    XCTAssertEqual(signatures.count,32)
    let chord=FireworkShow.score(.crown,height:900,activity:1,reducedMotion:false,random:{0.5})
    let breaks=chord.shots.map{$0.at+Double(sqrt(2*(900*$0.target.y+12)/65))}.sorted()
    XCTAssertEqual(breaks[0],breaks[1],accuracy:0.001);XCTAssertEqual(breaks[1],breaks[2],accuracy:0.001)
    var show=FireworkShow(),seen=Set<FireworkShow.Pattern>()
    for _ in 0..<32 {seen.insert(show.next(height:900,activity:1,reducedMotion:false,random:random).pattern)}
    XCTAssertEqual(seen.count,32)
    let previous=show.previous;XCTAssertNotEqual(previous,show.next(height:900,activity:1,reducedMotion:false,random:random).pattern)
  }
  func testPatternsActuallyLaunchTogetherAndRandomCustomAndLiveDefaultsPersist() throws {
    let sim=WeatherSimulation(size:SIMD2(1200,900),seed:7);sim.setEffect(.fireworks)
    sim.scene.fireworkMode = .patterns
    var launches=0,bursts=0
    sim.soundEvent={if $0.kind == .launch {launches += 1};if $0.kind == .burst {bursts += 1}}
    var largestBatch=0
    for _ in 0..<3600 {
      let before=launches;sim.step(dt:1/60,cursor:SIMD2(-1000,-1000));largestBatch=max(largestBatch,launches-before)
      XCTAssertLessThanOrEqual(sim.particleCount,8192)
    }
    XCTAssertGreaterThan(launches,10);XCTAssertGreaterThan(bursts,8);XCTAssertGreaterThan(largestBatch,1)
    XCTAssertEqual(WeatherScene(primary:.fireworks).fireworkMode,.random)
    let snapshot=WeatherSnapshot(time:0,weatherCode:0,temperature:10,windSpeed:0,windDirection:0,precipitation:0,isDay:1)
    XCTAssertEqual(WeatherScene(weather:snapshot).fireworkMode,.patterns)
    var preset=AtmospherePreset(name:"Show",weather:.rain,intensity:2,wind:0);preset.fireworks=true;preset.fireworkMode = .patterns
    XCTAssertEqual(try JSONDecoder().decode(AtmospherePreset.self,from:JSONEncoder().encode(preset)).scene.fireworkMode,.patterns)
    let domain="Aeolian.show89.\(UUID())",defaults=UserDefaults(suiteName:domain)!
    defer{defaults.removePersistentDomain(forName:domain)}
    var record=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(preset)) as? [String:Any]);record.removeValue(forKey:"fireworkMode")
    defaults.set(try JSONSerialization.data(withJSONObject:[record]),forKey:"atmospherePresets1")
    XCTAssertEqual(AtmosphereLibrary(defaults:defaults).presets.first?.scene.fireworkMode,.random)
  }
  @MainActor func testOneWindowCensusPerFrameAndImmediateMinimizeDelayedRestore() {
    var calls=0
    let tracker=WindowTracker(windowList:{_ in calls += 1;return [] as CFArray})
    tracker.screen=CGRect(x:0,y:0,width:1200,height:900)
    _=tracker.poll(now:10,eager:true);_=tracker.geometryShowsFullScreen(now:10);_=tracker.missionControlShows(now:10)
    XCTAssertEqual(calls,1)
    _=tracker.geometryShowsFullScreen(now:10.1);XCTAssertEqual(calls,2)
    var f=WindowDecorationFade();let rect=SIMD4<Float>(0,0,800,600)
    f.update(frames:[rect],ids:[1],now:0);XCTAssertEqual(f.snapshot(now:1.4).opacities,[1])
    f.depart([1],now:2);XCTAssertEqual(f.snapshot(now:2).opacities,[0])
    f.update(frames:[rect],ids:[1],now:3);XCTAssertEqual(f.snapshot(now:3.99).opacities,[0])
    f.update(frames:[SIMD4(0,0,700,500)],ids:[1],now:4)
    XCTAssertEqual(f.snapshot(now:4.3).opacities,[0]);XCTAssertEqual(f.snapshot(now:4.65).opacities[0],1,accuracy:0.001)
  }
  func testFrostEdgeBandsPreserveFullRectangleRendering() throws {
    let device=try XCTUnwrap(MTLCreateSystemDefaultDevice()),queue=try XCTUnwrap(device.makeCommandQueue())
    let frost=try WindowFrost(device:device,format:.bgra8Unorm)
    var original=WindowFrost.source
    let start=try XCTUnwrap(original.range(of:"float band=")),end=try XCTUnwrap(original.range(of:"float2 p=mix(rect.xy"))
    original.removeSubrange(start.lowerBound..<end.lowerBound)
    let library=try device.makeLibrary(source:original,options:nil),description=MTLRenderPipelineDescriptor()
    description.vertexFunction=library.makeFunction(name:"frostVertex");description.fragmentFunction=library.makeFunction(name:"frostFragment")
    let colour=description.colorAttachments[0]!
    colour.pixelFormat = .bgra8Unorm;colour.isBlendingEnabled=true
    colour.sourceRGBBlendFactor = .one;colour.sourceAlphaBlendFactor = .one
    colour.destinationRGBBlendFactor = .oneMinusSourceAlpha;colour.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    let pipeline=try device.makeRenderPipelineState(descriptor:description)
    let frames:[SIMD4<Float>]=[SIMD4(60,50,250,230),SIMD4(20,20,280,250),SIMD4(5,5,35,100)]
    let ids:[UInt32]=[42,74,97],size=SIMD2<Float>(300,260)
    func render(_ reference:Bool) throws->[UInt8] {
      let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:300,height:260,mipmapped:false)
      td.usage = .renderTarget;td.storageMode = .shared
      let texture=try XCTUnwrap(device.makeTexture(descriptor:td)),pass=MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture=texture;pass.colorAttachments[0].loadAction = .clear;pass.colorAttachments[0].storeAction = .store
      let command=try XCTUnwrap(queue.makeCommandBuffer()),encoder=try XCTUnwrap(command.makeRenderCommandEncoder(descriptor:pass))
      if reference {
        encoder.setRenderPipelineState(pipeline)
        frames.withUnsafeBytes{encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:1)}
        for (i,frame) in frames.enumerated() {
          var u=WindowFrost.Uniforms(size:size,amount:1,index:UInt32(i),frame:frame,details:SIMD4(18,Float(ids[i]),1,0))
          encoder.setVertexBytes(&u,length:MemoryLayout<WindowFrost.Uniforms>.stride,index:0)
          encoder.setFragmentBytes(&u,length:MemoryLayout<WindowFrost.Uniforms>.stride,index:0)
          encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4)
        }
      } else {frost.encode(with:encoder,size:size,amount:1,frames:frames,ids:ids)}
      encoder.endEncoding();command.commit();command.waitUntilCompleted()
      var pixels=[UInt8](repeating:0,count:300*260*4)
      texture.getBytes(&pixels,bytesPerRow:300*4,from:MTLRegionMake2D(0,0,300,260),mipmapLevel:0)
      return pixels
    }
    let a=try render(true),b=try render(false)
    let differences=zip(a,b).map{abs(Int($0)-Int($1))}
    XCTAssertGreaterThan(a.max()!,0)
    XCTAssertLessThanOrEqual(differences.max()!,2)
    XCTAssertLessThan(Double(differences.reduce(0,+))/Double(differences.count),0.01)
  }
}
