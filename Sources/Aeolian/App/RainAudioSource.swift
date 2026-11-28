import AVFAudio
import AudioToolbox
import Foundation
import CWeatherCore

struct RainCollisionRate {
  private var hits=0
  private var last:Double?
  private(set) var perSecond:Double=0
  mutating func observe(_ count:Int=1) {hits += max(0,count)}
  mutating func step(now:Double,enabled:Bool)->Float {
    let dt=max(0.001,min(0.5,last.map{now-$0} ?? 0.05));last=now
    let measured=enabled ? Double(hits)/dt:0;hits=0
    perSecond += (measured-perSecond)*(1-exp(-dt/0.7))
    if perSecond<0.01 {perSecond=0}
    return enabled ? Float(0.32*(1-exp(-perSecond/110))):0
  }
  mutating func reset() {hits=0;last=nil;perSecond=0}
}

/// The render callback owns its 64 voices. Main-thread events use a bounded
/// single-producer queue; rendering allocates nothing and never takes a lock.
final class RainAudioSource {
  private final class Storage {
    let mixer=sh_rain_create()!
    var retained:[AVAudioPCMBuffer]=[]
    deinit {sh_rain_destroy(mixer)}
  }
  private let storage=Storage()
  let node:AVAudioSourceNode
  init(texture:AVAudioPCMBuffer,softTexture:AVAudioPCMBuffer,format:AVAudioFormat) {
    let s=storage;s.retained += [texture,softTexture]
    sh_rain_texture(s.mixer,texture.floatChannelData![0],texture.floatChannelData![1],texture.frameLength)
    sh_rain_soft_texture(s.mixer,softTexture.floatChannelData![0],softTexture.floatChannelData![1],softTexture.frameLength)
    node=AVAudioSourceNode(format:format) { [s] _,_,frames,list in
      let buffers=UnsafeMutableAudioBufferListPointer(list)
      guard buffers.count==2,let l=buffers[0].mData,let r=buffers[1].mData else {return noErr}
      sh_rain_render(s.mixer,l.assumingMemoryBound(to:Float.self),r.assumingMemoryBound(to:Float.self),frames)
      return noErr
    }
  }
  func retain(_ buffer:AVAudioPCMBuffer) {storage.retained.append(buffer)}
  @discardableResult func play(_ buffer:AVAudioPCMBuffer,rate:Float,gain:Float,pan:Float)->Bool {
    sh_rain_enqueue(storage.mixer,buffer.floatChannelData![0],buffer.floatChannelData![1],buffer.frameLength,rate,gain,pan) != 0
  }
  func control(ambient:Float,enabled:Bool) {sh_rain_control(storage.mixer,ambient,enabled ? 1:0)}
  func wind(_ strength: Float) { sh_rain_wind(storage.mixer, strength) }
  func mix(softness:Float,duck:Float) {sh_rain_mix(storage.mixer,softness,duck)}
  func reset() {sh_rain_reset(storage.mixer)}
  var active:Bool {sh_rain_active(storage.mixer) != 0}
  var voiceCount:Int {Int(sh_rain_voice_count(storage.mixer))}
}
