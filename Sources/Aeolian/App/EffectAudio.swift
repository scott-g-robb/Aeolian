import AVFAudio
import AudioToolbox
import QuartzCore

extension Notification.Name { static let aeolianAudioChanged = Notification.Name("Aeolian.audioChanged") }
extension Preferences {
  static var audioMuted: Bool {
    get {UserDefaults.standard.bool(forKey:"audioMuted")}
    set {guard newValue != audioMuted else {return};UserDefaults.standard.set(newValue,forKey:"audioMuted");NotificationCenter.default.post(name:.aeolianAudioChanged,object:nil)}
  }
  static var audioVolume: Double {
    get {let d=UserDefaults.standard;return d.object(forKey:"audioVolume") == nil ? 0.55:max(0,min(1,d.double(forKey:"audioVolume")))}
    set {let value=newValue.isFinite ? max(0,min(1,newValue)):0;guard abs(value-audioVolume)>0.000001 else {return};UserDefaults.standard.set(value,forKey:"audioVolume");NotificationCenter.default.post(name:.aeolianAudioChanged,object:nil)}
  }
}

struct EffectSoundEvent {
  enum Kind:Equatable {case launch,burst,crackle,thunder,environmentAir,rainActivity,rainImpact,waterImpact,waterSplash}
  var kind: Kind
  var strength: Float = 1
  var pan: Float = 0
  var duration: Float = 0
  var distanceMeters: Float = 600
  var hitCount: Int = 1
  var dropSize: Float = 1
  var impactSpeed: Float = 450
  var shell:FireworkStyle?
  var isParticleImpact=false
  var splashDepth: Float = 8
}
struct EffectSoundCue {
  var asset: String
  var gain: Float
  var rate: Float
  var pan: Float
  var delay: Double = 0
}
enum EffectSoundDesign {
  static let dropletAssets = (1...11).map { String(format: "Drop%02d", $0) }
  // Relative 100 ms level matching keeps the quietest variations audible.
  private static let dropletTrim: [Float] = [1.25,1.15,1.02,0.74,0.85,1.13,0.68,1.0,0.91,1.3,1.0]

  static func cues(for event:EffectSoundEvent,random:()->Double)->[EffectSoundCue] {
    let strength=max(0.02,min(1.3,event.strength)),pan=max(-0.65,min(0.65,event.pan*0.65))
    func cue(_ name:String,_ gain:Float,_ delay:Double=0)->EffectSoundCue {
      EffectSoundCue(asset:name,gain:gain*strength,rate:Float(0.965+random()*0.07),pan:pan,delay:delay)
    }
    switch event.kind {
    case .rainActivity, .environmentAir: return []
    case .launch:
      let first=random()<0.5 ? "FireworkFlight":"FireworkFlight2"
      return [cue(first,first == "FireworkFlight" ? 0.055 : 0.065)]
    case .burst:
      let asset:String
      switch event.shell {
      case .willow,.brocade,.horsetail:asset="LowFireworkBoom"
      case .peony,.chrysanthemum,.dahlia:asset="HighFireworkBoom"
      default:asset="SingleFireworkBoom"
      }
      var boom=cue(asset,0.64)
      let matched: Float = asset == "LowFireworkBoom" ? 0.49 : asset == "HighFireworkBoom" ? 0.61 : 0.68
      boom.gain=matched*(0.55+0.45*max(0.2,min(1.5,event.strength)))
      return [boom]
    case .crackle:return [cue("FireworkCluster",0.30)]
    case .thunder:
      let clap = random()<0.4 ? "SmallThunderClap":"ThunderClap"
      return [cue(clap,clap == "SmallThunderClap" ? 0.46 : 0.52),
              cue("Thunder",0.82,0.4+random()*5.6)]
    case .rainImpact:
      let materialScale=max(0.25,min(1.5,sqrt(max(0.01,event.dropSize))*event.impactSpeed/600))
      return [EffectSoundCue(asset:"WetConcreteDrop",gain:max(0.03,min(0.08,Float(0.03+random()*0.05)*materialScale)),rate:Float(0.92+random()*0.16),pan:max(-1,min(1,event.pan)))]
    case .waterImpact:
      let variation = min(dropletAssets.count-1,Int(random()*Double(dropletAssets.count)))
      return [EffectSoundCue(asset:dropletAssets[variation],gain:max(0.03,min(0.08,Float(0.03+random()*0.05)*min(1.5,strength)*dropletTrim[variation])),rate:Float(0.92+random()*0.16),pan:max(-1,min(1,event.pan)))]
    case .waterSplash:
      let depth = min(1, max(0, event.splashDepth / 8))
      let depthGain = 0.1 + 0.9 * depth * depth * (3 - 2 * depth)
      let gain = 0.72 * min(1.3, max(0.55, strength)) * depthGain
      return [EffectSoundCue(asset:"WaterSplash",gain:gain,rate:Float(0.92+random()*0.16),pan:max(-1,min(1,event.pan)))]
    }
  }
}

struct RainMixProfile {
  let weight: Float
  init(scene: WeatherScene, intensity: Snowfall) {
    if let mm = scene.dynamics?.precipitationRate {
      weight = 1-exp(-max(0,mm)/3.3)
    } else {
      let level: Float = switch intensity {
      case .off: 0
      case .light: 0.18
      case .steady: 0.58
      case .heavy: 1
      case .variable: 0.65
      }
      weight = scene.primary == .drizzle ? level*0.22 : level
    }
  }
  var ambient: Float { 0.08+0.92*weight }
  var impacts: Float { 0.26+0.74*weight }
  var spacing: Double { Double(1-weight) * 0.075 }
}

/// One app-wide output, never one mix per display. Playback only: no input node,
/// microphone, system-audio capture, networking or permission request.
final class EffectAudio {
  private final class Voice {
    let player=AVAudioPlayerNode(),pitch=AVAudioUnitVarispeed()
    var until:Double = 0
  }
  private let engine=AVAudioEngine(),bus=AVAudioMixerNode()
  private let limiter=AVAudioUnitEffect(audioComponentDescription:AudioComponentDescription(
    componentType:kAudioUnitType_Effect,componentSubType:kAudioUnitSubType_PeakLimiter,
    componentManufacturer:kAudioUnitManufacturer_Apple,componentFlags:0,componentFlagsMask:0))
  private let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
  private var voices:[Voice]=[]
  private var buffers:[String:AVAudioPCMBuffer]=[:]
  private let directory:URL?
  private let offline:Bool
  private let controlQueue=DispatchQueue(label:"dev.grobb.Aeolian.audio",qos:.userInitiated)
  private var configured=false,failed=false,observer:NSObjectProtocol?,timer:DispatchSourceTimer?
  private var randomState=UInt64.random(in:1...UInt64.max)
  private func randomUnit()->Double {randomState = randomState &* 6364136223846793005 &+ 1442695040888963407;return Double(randomState>>11)/9007199254740992}
  private var lastLaunch:Double = -.infinity
  private var lastSplash:Double = -.infinity
  private var lastLoudSplash:Double = -.infinity
  private var lastDrop = -Double.infinity
  private var quietRainUntil = -Double.infinity
  private var pending:[(at:Double,cue:EffectSoundCue)]=[]
  private var rainfall:RainAudioSource?
  private var rainRate=RainCollisionRate()
  private var rainEnabled=false
  private var rainMix=RainMixProfile(scene:WeatherScene(primary:.none),intensity:.off)
  private var lastRainAt:Double = -100
  private var airEnabled = false
  private var airStrength: Float = 0
  private var airAt: Double = -.infinity
  var rainVoices:Int {rainfall?.voiceCount ?? 0}
  var splashVoices:Int {voices.suffix(4).filter{$0.until>0}.count}
  var launchVoices:Int {voices.count==12 ? voices[6..<8].filter{$0.until>0}.count:0}
  func isRollingThunder(at time: Double) -> Bool { voices.count == 12 && voices[5].until > time }
  private var receivedEvents=0
  var profilingEvents:Int {offline ? receivedEvents:controlQueue.sync{receivedEvents}}
  private var audible=false
  private var routeObserver:NSObjectProtocol?
  private(set) var active=false
  init(directory:URL?=Bundle.main.resourceURL?.appendingPathComponent("Sounds"),offline:Bool=false) {
    self.directory=directory;self.offline=offline
    observer=NotificationCenter.default.addObserver(forName:.aeolianAudioChanged,object:nil,queue:.main) { [weak self] _ in self?.preferencesChanged() }
    if !offline {
      routeObserver=NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,object:engine,queue:.main) { [weak self] _ in
        guard let self else {return};control {self.stopNow();self.failed=false;self.preferencesNow()}
      }
    }
  }
  deinit {timer?.cancel();if let observer {NotificationCenter.default.removeObserver(observer)};if let routeObserver {NotificationCenter.default.removeObserver(routeObserver)};engine.stop()}
  private func control(_ work:@escaping()->Void) {if offline {work()} else {controlQueue.async(execute:DispatchWorkItem(block:work))}}
  func setScene(_ scene:WeatherScene,intensity:Snowfall) {control {self.setSceneNow(scene,intensity:intensity)}}
  private func setSceneNow(_ scene:WeatherScene,intensity:Snowfall) {
    rainEnabled=scene.primary.hasWater && intensity != .off && scene.dynamics?.precipitationRate != 0
    rainMix=RainMixProfile(scene:scene,intensity:intensity)
    airEnabled = scene.environment != nil && intensity != .off
    if !airEnabled { airStrength = 0; rainfall?.wind(0) }
    if !rainEnabled {rainfall?.control(ambient:0,enabled:false)}
    preferencesNow()
  }
  func setActive(_ value:Bool) {control {guard value != self.active else {return};self.active=value;self.preferencesNow()}}
  private var outputGain:Float = 0
  private var permitted:Bool {active && outputGain>0}
  func preferencesChanged() {control {self.preferencesNow()}}
  private func preferencesNow() {
    outputGain = Preferences.audioMuted ? 0 : Float(Preferences.audioVolume) * 0.65
    guard permitted else {if audible || engine.isRunning || !pending.isEmpty {stopNow()};return}
    if !configured && !failed {
      do {
        try configure()
        for name in ["Thunder","ThunderClap","SmallThunderClap","SingleFireworkBoom","LowFireworkBoom","HighFireworkBoom","FireworkCluster","FireworkFlight","FireworkFlight2"] {_=try buffer(name)}
        engine.prepare()
      } catch {failed=true;stopNow()}
    }
    if configured {engine.mainMixerNode.outputVolume=outputGain}
  }
  func stop() {control {self.stopNow()}}
  private func stopNow() {
    engine.mainMixerNode.outputVolume=0
    pending.removeAll();voices.forEach{$0.player.stop();$0.until=0}
    audible=false;timer?.cancel();timer=nil
    if engine.isRunning {engine.stop()}
    engine.reset();engine.mainMixerNode.outputVolume=0
    rainfall?.reset();rainRate.reset();lastLaunch = -.infinity;lastSplash = -.infinity
    lastDrop = -.infinity;lastLoudSplash = -.infinity;quietRainUntil = -.infinity
    airStrength = 0; airAt = -.infinity
  }
  func receive(_ event:EffectSoundEvent,now:Double=CACurrentMediaTime()) {control {self.receiveNow(event,now:now)}}
  private func receiveNow(_ event:EffectSoundEvent,now:Double) {
    receivedEvents += 1
    guard permitted else {return}
    if event.kind == .environmentAir {
      guard airEnabled else { return }
      airStrength = event.strength
      airAt = now
      guard airStrength > 0.007 || engine.isRunning else { return }
      ensureTimer()
      if !engine.isRunning { tickNow(now: now) }
      return
    }
    if event.kind == .rainActivity {
      guard rainEnabled else {return};rainRate.observe(event.hitCount);lastRainAt=now
      ensureTimer();if !engine.isRunning {tickNow(now:now)};return
    }
    if event.kind == .rainImpact || event.kind == .waterImpact {
      guard rainEnabled,let rainfall else {return}
      rainRate.observe(event.hitCount)
      lastRainAt=now
      if now-lastDrop >= rainMix.spacing, now-lastLoudSplash > 0.14,
        let cue=EffectSoundDesign.cues(for:event,random:{self.randomUnit()}).first,
        let sample=buffers[cue.asset] {
        lastDrop=now
        rainfall.play(sample,rate:cue.rate,gain:cue.gain*rainMix.impacts,pan:cue.pan)
      }
      ensureTimer()
      if !engine.isRunning {tickNow(now:now)}
      return
    }
    if event.kind == .launch {
      guard now-lastLaunch>=0.16 else {return};lastLaunch=now
    }
    if event.kind == .waterSplash {
      if rainEnabled && event.hitCount>0 {rainRate.observe(event.hitCount);lastRainAt=now}
      guard now-lastSplash>=0.15 else {return};lastSplash=now
    }
    for cue in EffectSoundDesign.cues(for:event,random:{self.randomUnit()}) {
      if pending.count == 48 && (event.kind == .thunder || event.kind == .waterSplash),
        let expendable = pending.lastIndex(where: { $0.cue.asset.hasPrefix("Firework") }) {
        pending.remove(at: expendable)
      }
      if pending.count<48 {pending.append((now+cue.delay,cue))}
    }
    ensureTimer();tickNow(now:now)
  }
  private func ensureTimer() {
    guard !offline,timer == nil else {return}
    let t=DispatchSource.makeTimerSource(queue:controlQueue)
    t.schedule(deadline:.now()+0.05,repeating:.milliseconds(50),leeway:.milliseconds(5))
    t.setEventHandler { [weak self] in self?.tickNow(now:CACurrentMediaTime()) }
    timer=t;t.resume()
  }
  func buffer(_ name:String) throws -> AVAudioPCMBuffer {
    if let cached=buffers[name] {return cached}
    guard let url=directory?.appendingPathComponent(name+".wav") else {throw CocoaError(.fileNoSuchFile)}
    let file=try AVAudioFile(forReading:url)
    guard file.length>0,file.length<44100*40,
      let buffer=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length)) else {throw CocoaError(.fileReadCorruptFile)}
    try file.read(into:buffer);buffers[name]=buffer;return buffer
  }
  private func configure() throws {
    guard !configured else {return}
    engine.attach(bus);engine.attach(limiter)
    engine.connect(bus,to:limiter,format:format);engine.connect(limiter,to:engine.mainMixerNode,format:format)
    func voice()->Voice {
      let v=Voice();engine.attach(v.player);engine.attach(v.pitch)
      engine.connect(v.player,to:v.pitch,format:format);engine.connect(v.pitch,to:bus,format:format);return v
    }
    voices=(0..<12).map{_ in voice()}
    let rain=RainAudioSource(texture:try buffer("WetConcreteRain"),softTexture:try buffer("WetConcreteDrizzle"),format:format)
    for name in ["WetConcreteDrop","WaterSplash"]+EffectSoundDesign.dropletAssets {rain.retain(try buffer(name))}
    rainfall=rain;engine.attach(rain.node);engine.connect(rain.node,to:bus,format:format)
    engine.mainMixerNode.outputVolume=outputGain
    if offline {try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:4096)}
    configured=true
  }
  func tick(now:Double) {control {self.tickNow(now:now)}}
  private func tickNow(now:Double) {
    guard permitted,!failed else {return}
    do {
      try configure()
      engine.mainMixerNode.outputVolume=outputGain
      let wind = airEnabled && now - airAt < 1.8 ? airStrength : 0
      rainfall?.wind(wind)
      rainfall?.control(ambient:rainRate.step(now:now,enabled:rainEnabled)*rainMix.ambient,enabled:rainEnabled)
      if !engine.isRunning {try engine.start()}
      let due=pending.filter{$0.at<=now};pending.removeAll{$0.at<=now}
      for item in due {
        let pool: ArraySlice<Voice>
        switch item.cue.asset {
        case "WaterSplash":
          pool=voices[8..<12]
          if item.cue.gain >= 0.23 {
            lastLoudSplash=now;quietRainUntil=max(quietRainUntil,now+0.37)
          }
        case "Thunder": pool=voices[5..<6];quietRainUntil=max(quietRainUntil,now+1.45)
        case "ThunderClap", "SmallThunderClap": pool=voices[4..<5];quietRainUntil=max(quietRainUntil,now+0.45)
        case "FireworkFlight", "FireworkFlight2": pool=voices[6..<8]
        default: pool=voices[0..<4]
        }
        guard let voice=pool.first(where:{$0.until<=now}) ?? (item.cue.asset.hasPrefix("Drop") ? nil:pool.min(by:{$0.until<$1.until})) else {continue}
        let buffer=try buffer(item.cue.asset)
        voice.player.stop();voice.pitch.rate=item.cue.rate;voice.player.pan=item.cue.pan;voice.player.volume=item.cue.gain
        voice.player.scheduleBuffer(buffer);voice.player.play()
        voice.until=now+Double(buffer.frameLength)/buffer.format.sampleRate/Double(item.cue.rate)+0.05
      }
      rainfall?.mix(softness:1-rainMix.weight,duck:now<quietRainUntil ? 0.57:0)
      audible=wind>0.007 || voices.contains{$0.until>now} || !pending.isEmpty || rainfall?.active == true || (rainEnabled && (now-lastRainAt<1.5 || rainRate.perSecond>0.01))
      if !audible {engine.pause();timer?.cancel();timer=nil}
    } catch {failed=true;stopNow();NSLog("Aeolian: effect audio unavailable: %@",error.localizedDescription)}
  }
  /// Offline verification exercises the same mixer/limiter without speakers.
  func render(_ count:AVAudioFrameCount) throws -> AVAudioPCMBuffer {
    try configure()
    if !engine.isRunning {try engine.start()}
    let out=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:count)!
    _=try engine.renderOffline(count,to:out);return out
  }
}
