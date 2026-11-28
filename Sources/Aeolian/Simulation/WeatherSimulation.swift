import CWeatherCore
import CoreGraphics
import Foundation
import simd

// The C ABI is also the Metal vertex layout; Rust steps this storage in place.
typealias WeatherParticle = SHParticle

/// Visual recipes model real shell effects. Firecrackers are a low, sequential
/// string of small pops rather than another giant aerial sphere.
enum FireworkStyle: Int, CaseIterable {
  case peony, chrysanthemum, willow, palm, brocade, crossette, crackle, firecrackers
  case dahlia, horsetail
}

struct FireworkImpulse {
  let point: SIMD2<Float>
  let radius: Float
  let speed: Float
  func velocity(at position: SIMD2<Float>) -> SIMD2<Float> {
    let delta=position-point, distance=simd_length(delta)
    guard radius > 0, distance.isFinite, distance > 0.001, distance < radius else { return .zero }
    return delta/distance * speed * pow(1-distance/radius,2)
  }
}

/// Light follows the emitted stars, including the smaller inner rings and secondary breaks.
private struct FireworkLighting {
  private struct Tint {
    let color: SIMD3<Float>
    var energy: Float = 0
    var motion = SIMD2<Float>.zero
    var spread: Float = 0
  }
  private var tints: [Tint] = []

  mutating func record(_ rgba: SIMD4<Float>, moving velocity: SIMD2<Float>, width: Float) {
    let color = SIMD3(rgba.x, rgba.y, rgba.z)
    let energy = rgba.w * sqrt(width)
    let index: Int
    if let existing = tints.firstIndex(where: { $0.color == color }) {
      index = existing
    } else {
      index = tints.count
      tints.append(Tint(color: color))
    }
    tints[index].energy += energy
    tints[index].motion += velocity * energy
    tints[index].spread += simd_length(velocity) * energy
  }

  var core: SIMD3<Float>? {
    let total = tints.reduce(Float.zero) { $0 + $1.energy }
    guard total > 0 else { return nil }
    return tints.reduce(SIMD3<Float>.zero) { $0 + $1.color * ($1.energy / total) }
  }

  func lights(at point: SIMD2<Float>, radius: Float, strength: Float) -> [AtmosphereLight] {
    let total = tints.reduce(Float.zero) { $0 + $1.energy }
    guard total > 0 else { return [] }
    return tints.map { tint in
      let direction = tint.motion / tint.energy
      let spread = min(radius, tint.spread / tint.energy)
      return AtmosphereLight(point: point + direction * 0.46,
        radius: radius * 0.68 + spread * 0.72,
        strength: strength * pow(tint.energy / total, 0.72), color: tint.color)
    }
  }
}

struct LightningDepth {
  let cloud: Float
  let strike: Float

  init(proximity: Float, touchesWindow: Bool) {
    cloud = 0.16 + proximity * 0.61
    strike = touchesWindow ? 1 : min(0.995, cloud + 0.08 + proximity * 0.21)
  }

  func at(_ progress: Float) -> Float {
    cloud + (strike - cloud) * progress
  }
}

typealias WaterRipple = SHWaterRipple

final class WaterSurface {
  let id: CGWindowID
  let isDock: Bool
  var belowDock: Bool { id == 0 || isDock }
  var origin: SIMD2<Float>
  var width: Float
  let limit: Float
  var blockers: [SIMD4<Float>]
  private(set) var depths: [Float]
  private var waves: [Float]
  private var speeds: [Float]
  private var scratch: [Float]
  private let bed: [Float]
  private var horizontal: [Float]
  private var fluxScratch: [Float]
  private var liquidImpulse: [SIMD2<Float>]
  private var sustainedPressure=false
  private(set) var foam: Float = 0
  private(set) var foamCenter: Float = 0
  private(set) var foamRadius: Float = 40
  private(set) var supportVelocity = SIMD2<Float>.zero
  private var lastMotionAt: Double = -1
  private(set) var outflow = SHWaterOutflow()
  struct Release {
    var amount: Float
    var point: SIMD2<Float>
    var velocity: SIMD2<Float>
    var continuous=false
  }
  private var releaseStorage: [Release] = []
  private var cursorReleases: [SHWaterRelease] = []
  private(set) var cursorContactDepth: Float = 0
  private var releaseHead = 0
  var releases: ArraySlice<Release> { releaseStorage[releaseHead...] }
  var detached: Float { releases.reduce(0) { $0 + $1.amount } }
  var meanWorldVelocity: SIMD2<Float> {
    let relative = zip(horizontal, depths).reduce(Float(0)) { $0 + $1.0 * $1.1 } / max(0.001, volume)
    return supportVelocity + SIMD2(relative, 0)
  }
  private(set) var heights: [Float]
  private(set) var top: Float = 0
  var isOccluded: Bool {
    blockers.contains {
      $0.x <= origin.x && $0.z >= origin.x + width && $0.y <= origin.y && $0.w >= origin.y + top + 2
    }
  }
  static let spacing: Float = 4

  init(
    id: CGWindowID, origin: SIMD2<Float>, width: Float, blockers: [SIMD4<Float>] = [],
    isDock: Bool = false
  ) {
    self.id = id
    self.isDock = isDock
    self.origin = origin
    self.width = max(width, 1)
    self.blockers = blockers
    limit = id == 0 ? 24 : 5.85
    let count = max(3, Int(ceil(max(width, 1) / Self.spacing)) + 1)
    depths = Array(repeating: 0, count: count)
    waves = depths
    speeds = depths
    scratch = depths
    heights = depths
    horizontal = depths
    fluxScratch = depths
    liquidImpulse = Array(repeating: .zero, count: count)
    bed = (0..<count).map { i in
      let x = Float(i) * Self.spacing
      return max(0.08, 0.32 + 0.28 * sin(x * 0.021 + Float(id % 17)) + 0.22 * sin(x * 0.057 + 1.7))
    }
  }

  /// Changes of support velocity accelerate the water in the opposite direction.
  func move(to point: SIMD2<Float>, interval: Float, now: Double, physical: Bool) {
    let shift = point - origin
    guard physical, simd_length(shift) < 700 else {
      origin = point
      supportVelocity = .zero
      for i in horizontal.indices { horizontal[i] = 0 }
      return
    }
    let velocity = simd_clamp(shift / max(interval, 1 / 120), SIMD2(-1200, -900), SIMD2(1200, 900))
    impart(velocity, interval: interval)
    origin = point
    lastMotionAt = now
  }

  func settleMotion(now: Double) {
    if now - lastMotionAt > 0.04 && supportVelocity != .zero { impart(.zero, interval: Float(now - lastMotionAt)) }
  }

  private func impart(_ velocity: SIMD2<Float>, interval: Float) {
    var input = physicsContext()
    let count = withMutablePhysics { b in
      sh_water_impart(b.depths,b.horizontal,b.speeds,b.bed,b.waves,b.impulses,b.count,
        &input,velocity.x,velocity.y,interval,b.releases,b.capacity)
    }
    cachedVolume=nil;foam=input.foam;foamCenter=input.foamCenter;foamRadius=input.foamRadius
    supportVelocity=velocity
    enqueuePhysicsReleases(count)
  }

  private struct PhysicsBuffers {
    var depths:UnsafeMutablePointer<Float>?, horizontal:UnsafeMutablePointer<Float>?
    var speeds:UnsafePointer<Float>?, bed:UnsafePointer<Float>?, waves:UnsafePointer<Float>?
    var impulses:UnsafeMutablePointer<SIMD2<Float>>?, releases:UnsafeMutablePointer<SHWaterRelease>?
    var count:Int, capacity:Int
  }
  private func physicsContext() -> SHWaterCursor {
    SHWaterCursor(originX:origin.x,originY:origin.y,width:width,spacing:Self.spacing,
      supportVX:supportVelocity.x,supportVY:supportVelocity.y,cursorX:0,cursorY:0,
      previousX:0,previousY:0,velocityX:0,velocityY:0,splashScale:1,
      foam:foam,foamCenter:foamCenter,foamRadius:foamRadius)
  }
  private func withMutablePhysics<T>(_ body:(PhysicsBuffers)->T) -> T {
    let capacity=min(2048,max(256,depths.count*4+16))
    if cursorReleases.count != capacity {cursorReleases=Array(repeating:SHWaterRelease(),count:capacity)}
    return depths.withUnsafeMutableBufferPointer { d in
      horizontal.withUnsafeMutableBufferPointer { h in
        speeds.withUnsafeBufferPointer { v in
          bed.withUnsafeBufferPointer { b in
            waves.withUnsafeBufferPointer { w in
              liquidImpulse.withUnsafeMutableBufferPointer { k in
                cursorReleases.withUnsafeMutableBufferPointer { out in
                  body(PhysicsBuffers(depths:d.baseAddress,horizontal:h.baseAddress,speeds:v.baseAddress,
                    bed:b.baseAddress,waves:w.baseAddress,impulses:k.baseAddress,releases:out.baseAddress,
                    count:d.count,capacity:out.count))
                }
              }
            }
          }
        }
      }
    }
  }
  private func enqueuePhysicsReleases(_ count:Int) {
    for release in cursorReleases.prefix(count) {
      appendRelease(Release(amount:release.amount,point:release.point,velocity:release.velocity,
        continuous:release.continuous != 0))
    }
  }
  /// The view is borrowed for this call only; Rust never stores Swift buffer pointers.
  func withPhysicsField<T>(_ body:(inout SHWaterField)->T) -> T {
    let origin=origin,support=supportVelocity,width=width,id=id
    return heights.withUnsafeBufferPointer { h in
      depths.withUnsafeBufferPointer { d in
        horizontal.withUnsafeBufferPointer { u in
          speeds.withUnsafeBufferPointer { v in
            liquidImpulse.withUnsafeBufferPointer { k in
              blockers.withUnsafeBufferPointer { b in
                var view=SHWaterField(heights:h.baseAddress,depths:d.baseAddress,horizontal:u.baseAddress,
                  speeds:v.baseAddress,impulses:k.baseAddress,blockers:b.baseAddress,count:h.count,
                  blockerCount:b.count,origin:origin,supportVelocity:support,width:width,spacing:Self.spacing,id:id)
                return body(&view)
              }
            }
          }
        }
      }
    }
  }

  private func appendRelease(_ release: Release) {
    // Compact only after a full queue's worth has been consumed, so a busy
    // producer cannot turn alternating single pops/appends into quadratic work.
    if releaseHead >= 2048 {
      releaseStorage.removeFirst(releaseHead)
      releaseHead = 0
    }
    if releases.count < 2048 { releaseStorage.append(release) }
    else {
      let i = releaseStorage.count - 1, total = releaseStorage[i].amount + release.amount
      releaseStorage[i].point = (releaseStorage[i].point * releaseStorage[i].amount + release.point * release.amount) / total
      releaseStorage[i].velocity = (releaseStorage[i].velocity * releaseStorage[i].amount + release.velocity * release.amount) / total
      releaseStorage[i].amount = total
    }
  }
  func consumeRelease() {
    guard releaseHead < releaseStorage.count else { return }
    releaseHead += 1
    if releaseHead == releaseStorage.count {
      releaseStorage.removeAll(keepingCapacity: true)
      releaseHead = 0
    }
  }

  func consumeOutflow(left: Bool) {
    if left {
      outflow.left = 0
      outflow.left_momentum = 0
    } else {
      outflow.right = 0
      outflow.right_momentum = 0
    }
  }

  private var cachedVolume: Float? = 0
  var volume: Float {
    if let cachedVolume { return cachedVolume }
    let result = depths.reduce(0, +)
    cachedVolume = result
    return result
  }

  func accepts(x: Float) -> Bool {
    guard x >= origin.x, x <= origin.x + width else { return false }
    return !blockers.contains {
      x >= $0.x && x <= $0.z && origin.y >= $0.y - 1 && origin.y <= $0.w + 1
    }
  }

  func hit(x: Float, amount: Float, impulse: Float = 1) {
    cachedVolume = nil
    let ox=origin.x,width=width,limit=limit,bounded:UInt32=id == 0 ? 1:0
    depths.withUnsafeMutableBufferPointer { d in
      speeds.withUnsafeMutableBufferPointer { v in
        sh_water_hit(d.baseAddress,v.baseAddress,d.count,ox,width,x,amount,impulse,limit,bounded)
      }
    }
  }

  /// Match the rendered cubic waterline so floating material never snaps between columns.
  func depth(at x: Float) -> Float { withPhysicsField {sh_water_depth(&$0,x)} }

  func current(at x: Float) -> Float { withPhysicsField {sh_sample_water(&$0,x).current} }

  /// Extract real volume for ballistic droplets. Never invent splash water.
  func extract(x: Float, radius: Float, fraction: Float) -> Float {
    cachedVolume=nil
    let ox=origin.x,width=width
    return depths.withUnsafeMutableBufferPointer {
      sh_water_extract($0.baseAddress,$0.count,ox,width,x,radius,fraction)
    }
  }

  /// A solid circular collider excludes real fluid volume. The displaced volume
  /// goes around its boundary; only collision momentum can lift it into free liquid.
  @discardableResult
  func collide(cursor: SIMD2<Float>, previous: SIMD2<Float>, velocity: SIMD2<Float>, dt: Float) -> Bool {
    let radius: Float = 11
    guard max(cursor.x, previous.x) + radius > origin.x,
      min(cursor.x, previous.x) - radius < origin.x + width,
      max(cursor.y, previous.y) + radius > origin.y
    else { return false }
    guard volume > 0.0001 else { return false }
    let capacity=min(2048,max(256,depths.count*4+16))
    if cursorReleases.count != capacity {cursorReleases=Array(repeating:SHWaterRelease(),count:capacity)}
    var input=SHWaterCursor(originX:origin.x,originY:origin.y,width:width,spacing:Self.spacing,
      supportVX:supportVelocity.x,supportVY:supportVelocity.y,cursorX:cursor.x,cursorY:cursor.y,
      previousX:previous.x,previousY:previous.y,velocityX:velocity.x,velocityY:velocity.y,
      splashScale:id != 0 && !isDock ? 0.5:1,foam:foam,foamCenter:foamCenter,foamRadius:foamRadius)
    let result=depths.withUnsafeMutableBufferPointer { d in
      horizontal.withUnsafeMutableBufferPointer { h in
        speeds.withUnsafeMutableBufferPointer { v in
          liquidImpulse.withUnsafeMutableBufferPointer { kicks in
            blockers.withUnsafeBufferPointer { b in
              cursorReleases.withUnsafeMutableBufferPointer { out in
                sh_collide_water(d.baseAddress,h.baseAddress,v.baseAddress,kicks.baseAddress,d.count,
                  b.baseAddress,b.count,&input,out.baseAddress,out.count)
              }
            }
          }
        }
      }
    }
    cursorContactDepth = result.contactDepth
    if result.touched != 0 {cachedVolume=nil}
    foam=result.foam;foamCenter=result.foamCenter;foamRadius=result.foamRadius
    for release in cursorReleases.prefix(result.count) {
      appendRelease(Release(amount:release.amount,point:release.point,velocity:release.velocity,continuous:release.continuous != 0))
    }
    return result.touched != 0
  }

  func kick(x:Float,radius:Float,velocity:SIMD2<Float>,sustained:Bool=false) {
    if sustained {sustainedPressure=true}
    if simd_length(velocity)>350 {foam=max(foam,min(1,simd_length(velocity)/700));foamCenter=x;foamRadius=radius}
    let ox=origin.x,width=width
    liquidImpulse.withUnsafeMutableBufferPointer {
      sh_water_kick($0.baseAddress,$0.count,ox,width,x,radius,velocity.x,velocity.y)
    }
  }

  func velocity(at x: Float) -> SIMD2<Float> {
    let result=withPhysicsField {sh_sample_water(&$0,x)}
    return SIMD2(result.vx,result.vy)
  }

  func sweep(x: Float, velocity: Float, dt: Float) {
    _ = collide(cursor: SIMD2(x,origin.y+1), previous: SIMD2(x-velocity*dt,origin.y+1),
      velocity: SIMD2(velocity,0), dt: dt)
  }

  func releaseAll() {
    cachedVolume = nil
    var input=physicsContext()
    let count=withMutablePhysics {b in
      sh_water_release_all(b.depths,b.horizontal,b.speeds,b.bed,b.impulses,b.count,
        &input,b.releases,b.capacity)
    }
    enqueuePhysicsReleases(count)
  }

  func step(
    dt: Float, evaporates: Bool, clearing: Bool, decay: Float = 1, driesWithin: Float? = nil
  ) {
    guard volume > 0.0001 || top > 0.001 else { return }
    cachedVolume = nil
    let count = depths.count
    foam *= exp(-dt * 6)
    var input=physicsContext(),sustained:UInt32=sustainedPressure ? 1:0
    let released=withMutablePhysics {b in
      sh_water_pressure(b.depths,b.horizontal,b.speeds,b.bed,b.impulses,b.count,
        &input,dt,&sustained,b.releases,b.capacity)
    }
    sustainedPressure=sustained != 0
    enqueuePhysicsReleases(released)
    if id != 0 {
      let spill = depths.withUnsafeMutableBufferPointer { d in
        horizontal.withUnsafeMutableBufferPointer { v in
          scratch.withUnsafeMutableBufferPointer { mass in
            fluxScratch.withUnsafeMutableBufferPointer { momentum in
              sh_transport_water(
                d.baseAddress, v.baseAddress, mass.baseAddress, momentum.baseAddress, count,
                Self.spacing, dt, limit)
            }
          }
        }
      }
      outflow.left += spill.left
      outflow.right += spill.right
      outflow.left_momentum += spill.left_momentum + spill.left * supportVelocity.x
      outflow.right_momentum += spill.right_momentum + spill.right * supportVelocity.x
    }
    var evaporation: Float = (clearing ? 7 : evaporates ? 0.022 : 0) * decay
    if let remaining = driesWithin {
      // Retiring rain needs a visible end, even with evaporation disabled in
      // preferences. Remove depth, rather than fading the whole water layer:
      // waves, surface tension and any late splashes keep their normal physics.
      evaporation = max(evaporation, (depths.max() ?? 0) / max(0.25, remaining))
    }
    top = depths.withUnsafeMutableBufferPointer { d in
      waves.withUnsafeMutableBufferPointer { w in
        speeds.withUnsafeMutableBufferPointer { v in
          scratch.withUnsafeMutableBufferPointer { spare in
            heights.withUnsafeMutableBufferPointer { h in
              bed.withUnsafeBufferPointer { b in
                sh_step_water(
                  d.baseAddress, w.baseAddress, v.baseAddress, spare.baseAddress,
                  h.baseAddress, b.baseAddress, count, dt, evaporation)
              }
            }
          }
        }
      }
    }
  }

}

final class MistBank {
  let id: CGWindowID
  var origin: SIMD2<Float>
  var width: Float
  var amount: Float = 0
  var blockers: [SIMD4<Float>]
  init(surface: WaterSurface) {
    id = surface.id
    origin = surface.origin
    width = surface.width
    blockers = surface.blockers
  }
}

/// Rust handles the per-particle integration, collisions and water solver without frame allocations.
final class WeatherSimulation {
  private static let capacity = 8192
  private var storage: [WeatherParticle] = []
  private(set) var particleCount = 0
  var particles: ArraySlice<WeatherParticle> { storage.prefix(particleCount) }
  private var impactStorage = [SHImpact](repeating: SHImpact(), count: 8192)
  private var coreSurfaces: [SHSurface] = []
  private var coreBlockers: [SIMD4<Float>] = []
  private(set) var water: [WaterSurface] = []
  private(set) var ownsWater = true
  private var parkedWater: [CGWindowID: WaterSurface] = [:]
  private weak var waterOwner: WeatherSimulation?
  private(set) var banks: [MistBank] = []
  private(set) var decorations: [WeatherParticle] = []
  private(set) var ripples: [WaterRipple] = []
  private(set) var elapsed: Double = 0
  private(set) var interaction = SIMD4<Float>(-10_000, -10_000, 0, 0)
  private(set) var interactive = false
  var time: Float { Float(elapsed.truncatingRemainder(dividingBy: 1000)) }
  private(set) var effect: WeatherEffect = .rain
  private(set) var smoke: SmokeSimulation?
  private(set) var fogAmount: Float = 0
  var scene = WeatherScene(primary: .rain)
  private(set) var dynamics: WeatherDynamics?
  private(set) var layerStrength: Float = 1
  private(set) var sky = CloudSky()
  var skyCeiling: Float = .greatestFiniteMagnitude
  var airflow: WindField?
  private let birds = BirdFlock()

  /// The sky is continuous even when the precipitation/primary layer changes.
  /// Transfer its formed volume and interpolated climate; only the new owner
  /// renders it, avoiding an outgoing sky fading over a newly forming copy.
  func inheritSky(from previous: WeatherSimulation) {
    sky = previous.sky
    if scene.dynamics != nil { dynamics = previous.dynamics }
    previous.scene.includesSky = false
    previous.sky = CloudSky()
    previous.decorations.removeAll { $0.motion.w == 12 }
  }
  func updateDynamics(dt: Float) {
    if let target = scene.dynamics {
      dynamics = dynamics?.approach(target, dt: dt) ?? target
      wind = dynamics!.wind(at: elapsed) + environmentalWind
    } else {
      dynamics = nil
    }
  }
  private var secondaryEmitted: Float = 0
  var soundEvent: (EffectSoundEvent)->Void = {_ in}
  private var impactSounds:[(priority:Float,event:EffectSoundEvent)]=[]
  private var impactSoundRandom:UInt64=0x9E3779B97F4A7C15
  private var cursorWetSurfaces=Set<CGWindowID>()
  private var cursorSplashAt:[CGWindowID:Double]=[:]
  static func impactSound(depth:Float,size:Float,speed:Float,isLiquid:Bool=false)->EffectSoundEvent.Kind {
    guard depth>0.3 else {return .rainImpact}
    return size >= (isLiquid ? 3.2:4.5) && speed>=350 ? .waterSplash:.waterImpact
  }
  private var impactSplashBudget = 24
  private var puddleSplashSamples: [CGWindowID:Int] = [:]
  private var nextStrike: Double = 4
  private var nextWisp: Double = 0
  private var lastWispEnd: Double = 0
  private var nextFirework: Double = 0
  private var show=FireworkShow()
  private var showShots:[FireworkShow.Shot]=[]
  private var activeFireworkMode:FireworkMode = .random
  private var fireworkBag: [FireworkStyle] = []
  private(set) var lastFireworkStyle: FireworkStyle?
  private var firecrackerPops: [(at: Double, point: SIMD2<Float>, scale: Float)] = []
  private var fireworkImpulses: [FireworkImpulse] = []
  private var burstLights: [AtmosphereLight] = []
  func takeFireworkLights() -> [AtmosphereLight] {
    let lights = burstLights
    burstLights.removeAll(keepingCapacity: true)
    return lights
  }

  private func registerFireworkLighting(_ lighting: FireworkLighting, at point: SIMD2<Float>,
    radius: Float, strength: Float) {
    guard !reducedMotion, burstLights.count < 16 else { return }
    burstLights.append(contentsOf: lighting.lights(at: point, radius: radius, strength: strength))
  }
  func takeFireworkImpulses() -> [FireworkImpulse] {
    let result=fireworkImpulses;fireworkImpulses.removeAll(keepingCapacity:true);return result
  }
  func applyFireworkImpulse(_ blast: FireworkImpulse) {
    for i in 0..<particleCount where storage[i].motion.w < 16 {
      let impulse=blast.velocity(at:SIMD2(storage[i].rect.x,storage[i].rect.y))
      storage[i].motion.x += impulse.x;storage[i].motion.y += impulse.y
    }
    if ownsWater {
      for pool in water where pool.volume > 0.01 {
        let left=max(pool.origin.x,blast.point.x-blast.radius)
        let right=min(pool.origin.x+pool.width,blast.point.x+blast.radius)
        guard left < right else { continue }
        for x in stride(from:left,through:right,by:24) {
          let v=blast.velocity(at:SIMD2(x,pool.origin.y+pool.depth(at:x)))
          if simd_length(v)>1 {pool.hit(x:x,amount:0,impulse:min(2,simd_length(v)/90))}
        }
      }
    }
  }
  private var bolts: [WeatherParticle] = []
  private(set) var lastStrikeTarget: SIMD2<Float>?
  private(set) var flash: Float = 0
  private var windowSeenAt: [CGWindowID: Double] = [:]
  var size: SIMD2<Float>
  var intensity = Snowfall.steady
  var accumulates = true
  var evaporates = true
  var wind: Float = 0
  var manualWind = false
  var density: Float = 1
  var reducedMotion = false
  var usesWallpaperDepth = false
  var environmentalWind: Float = 0
  var localEvaporation: Float?
  private struct ButterflyRest {
    var id: CGWindowID
    var fraction: Float
    var seed: Float
    var until: Double
  }
  private var butterflyRest: ButterflyRest?

  func flockEvent(rest: Bool, migration: Bool, intensity: Float) {
    birds.request(rest: rest, migration: migration, intensity: intensity)
  }

  func restButterfly(event: EnvironmentEvent) {
    guard let ledge = surfaces.first(where: {
      !$0.isDock && $0.frame.width > 135 && $0.frame.maxY < CGFloat(size.y - 40)
    }) else { return }
    let fraction = 0.36 + event.seed * 0.43
    let target = SIMD2(Float(ledge.frame.minX) + Float(ledge.frame.width) * fraction, Float(ledge.frame.maxY) + 4)
    guard !ledge.blockers.contains(where: { $0.contains(CGPoint(x: CGFloat(target.x), y: CGFloat(target.y))) }) else { return }
    let chosen = particles.filter { $0.motion.w == 13 }.min { a, b in
      simd_distance(SIMD2(a.rect.x, a.rect.y), target) < simd_distance(SIMD2(b.rect.x, b.rect.y), target)
    }
    let seed: Float
    if let chosen {
      seed = chosen.motion.z
    } else {
      var butterfly = makeParticle(initial: false, mode: .butterflies)
      butterfly.rect.x = target.x + (event.seed < 0.5 ? -95 : 95)
      butterfly.rect.y = target.y + 78
      seed = butterfly.motion.z
      append(butterfly)
    }
    butterflyRest = ButterflyRest(id: ledge.id, fraction: fraction, seed: seed, until: elapsed + Double(event.duration))
  }

  private func guideButterfly(dt: Float, cursor: SIMD2<Float>) {
    guard let rest = butterflyRest else { return }
    guard let i = (0..<particleCount).first(where: { storage[$0].motion.w == 13 && storage[$0].motion.z == rest.seed })
    else { butterflyRest = nil; return }
    var p = storage[i]
    let position = SIMD2(p.rect.x, p.rect.y)
    if !retiring, elapsed < rest.until, simd_distance(cursor, position) > 46,
      let ledge = surfaces.first(where: { $0.id == rest.id }) {
      let target = SIMD2(Float(ledge.frame.minX) + Float(ledge.frame.width) * rest.fraction, Float(ledge.frame.maxY) + 4)
      if !ledge.blockers.contains(where: { $0.contains(CGPoint(x: CGFloat(target.x), y: CGFloat(target.y))) }) {
        let offset = target - position
        let near = simd_length(offset) < 9
        let speed = near ? (14 * dt) : min(1.7 * dt, 115 * dt / max(1, simd_length(offset)))
        p.rect.x += offset.x * speed
        p.rect.y += offset.y * speed
        p.motion.x *= near ? 0.25 : 0.76
        p.motion.y *= near ? 0.25 : 0.76
        p.life.z += ((near ? 1 : 0) - p.life.z) * min(1, dt * 2.7)
        if near { p.life.w += (0 - p.life.w) * min(1,dt*4) }
        p.life.y = max(p.life.y, p.life.x + 2.2)
        storage[i] = p
        return
      }
    }
    p.life.z = 0
    p.motion.y += 32
    storage[i] = p
    butterflyRest = nil
  }
  private var emitted: Float = 0
  private var previousCursor: SIMD2<Float>?
  private var clearingUntil: Double = -1
  private var primed = false
  private(set) var retiring = false
  private(set) var emitting = true
  func stopEmission() { retirementIntensity = intensity; emitting = false }
  func startAtScreenTop() { primed = true }
  private(set) var retirementRate: Float = 1
  private var retirementAt: Double = 0
  static let waterDryingDuration: Float = 8
  private var retirementIntensity: Snowfall = .steady
  private var smokeSources: [SIMD4<Float>] = []

  func retire() {
    guard !retiring else { return }
    retiring = true
    emitting = false
    retirementRate = 3
    retirementAt = elapsed
    retirementIntensity = intensity
    intensity = .off
  }
  func resume() {
    emitting = true
    retiring = false
    retirementRate = 1
    intensity = retirementIntensity
  }

  private var surfaces: [WindowSurface] = []
  private var onWindows = true
  private var rng: UInt64

  init(size: SIMD2<Float>, seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
    self.size = size
    rng = seed == 0 ? 1 : seed
    decorations.reserveCapacity(32)
    ripples.reserveCapacity(48)
    rebuildSurfaces()
  }

  var isEmpty: Bool {
    decorations.isEmpty && particleCount == 0 && (!ownsWater || !water.contains {
      $0.top > 0.01 || $0.detached > 0.001 || $0.outflow.left + $0.outflow.right > 0.02
    })
      && !banks.contains { $0.amount > 0.01 }
      && (intensity == .off || !emitting || (effect == .birds && scene.environment != nil)
        || (effect == .none && scene.clouds == 0 && scene.sunlight == 0))
  }
  var hasContent: Bool {
    !decorations.isEmpty || particleCount > 0 || (ownsWater && water.contains { $0.volume > 0.01 })
      || banks.contains { $0.amount > 0.01 }
  }
  var groundTop: Float {
    if effect.hasWater {
      return ownsWater
        ? water.lazy.filter { $0.belowDock && $0.top > 0.025 && !$0.isOccluded }.map {
          $0.origin.y + $0.top
        }.max() ?? 0 : 0
    }
    return decorations.filter { $0.motion.w == 7 && $0.life.z == 0 }.map {
      $0.rect.y + $0.rect.w * 0.5
    }.max() ?? 0
  }

  /// One physical water field survives changes between precipitation modes. Outgoing
  /// drops can still land in it, while only its current owner steps and draws the fluid.
  func adoptWater(from outgoing: WeatherSimulation) {
    guard outgoing !== self, outgoing.ownsWater, outgoing.effect.hasWater else { return }
    water = outgoing.water
    ownsWater = true
    waterOwner = nil
    parkedWater = outgoing.parkedWater
    outgoing.parkedWater.removeAll()
    outgoing.ownsWater = false
    outgoing.waterOwner = self
    windowSeenAt = Dictionary(
      uniqueKeysWithValues: water.filter { $0.id != 0 }.map { ($0.id, elapsed - 1) })
    refreshCollisions()
  }

  func followWater(of owner: WeatherSimulation) {
    guard owner !== self else { return }
    water = owner.water
    ownsWater = false
    waterOwner = owner
    refreshCollisions()
  }
  func retainWaterOwnership() {
    ownsWater = true
    waterOwner = nil
  }

  func setEffect(_ effect: WeatherEffect) {
    guard effect != self.effect else { return }
    self.effect = effect
    scene = WeatherScene(primary: effect)
    smoke = nil
    sky = CloudSky()
    fogAmount = 0
    bolts.removeAll()
    birds.reset()
    nextStrike = elapsed + 4
    nextWisp = elapsed
    lastWispEnd = elapsed
    nextFirework = elapsed
    showShots.removeAll();show=FireworkShow()
    fireworkBag.removeAll(); firecrackerPops.removeAll(); lastFireworkStyle = nil
    fireworkImpulses.removeAll()
    burstLights.removeAll()
    secondaryEmitted = 0
    particleCount = 0
    if effect.usesSnowSimulation { storage.removeAll() }
    ripples.removeAll(keepingCapacity: true)
    emitted = 0
    primed = false
    clearingUntil = -1
    resetCursor()
    rebuildSurfaces()
  }

  func resize(_ size: SIMD2<Float>) {
    guard self.size != size else { return }
    self.size = size
    particleCount = 0
    nextFirework = elapsed
    showShots.removeAll();show=FireworkShow()
    firecrackerPops.removeAll()
    primed = false
    smoke = nil
    rebuildSurfaces()
  }

  func updateWindows(
    _ surfaces: [WindowSurface], onWindows: Bool = true, interval: Float = 0.1,
    sliding: Bool = false, elsewhere: Set<CGWindowID> = [], restoresDesktop: Bool = false
  ) {
    self.surfaces = surfaces
    self.onWindows = onWindows
    guard ownsWater else {
      synchroniseWater()
      refreshCollisions()
      return
    }
    var old = Dictionary(uniqueKeysWithValues: water.map { ($0.id, $0) })
    for surface in surfaces where onWindows {
      if let restored = parkedWater.removeValue(forKey: surface.id) {
        old[surface.id] = restored
        windowSeenAt[surface.id] = elapsed
      }
    }
    var next = [old[0] ?? WaterSurface(id: 0, origin: .zero, width: size.x)]
    // Ground water is drawn below the actual Dock, with no rectangular cutout.
    next[0].blockers = []
    for surface in surfaces where onWindows {
      let inset = Float(surface.cornerRadius)
      let width = Float(surface.frame.width) - inset * 2
      guard width > 16 else { continue }
      let origin = SIMD2(Float(surface.frame.minX) + inset, Float(surface.frame.maxY))
      let blockers = surface.blockers.map {
        SIMD4(Float($0.minX), Float($0.minY), Float($0.maxX), Float($0.maxY))
      }
      if let existing = old[surface.id], abs(existing.width - width) < 8 {
        let physical = !restoresDesktop && !sliding && elapsed - (windowSeenAt[surface.id] ?? elapsed) > 0.7
        existing.move(to: origin, interval: interval, now: elapsed, physical: physical)
        existing.width = width
        existing.blockers = blockers
        next.append(existing)
      } else {
        windowSeenAt[surface.id] = elapsed
        let replacement = WaterSurface(
          id: surface.id, origin: origin, width: width, blockers: blockers, isDock: surface.isDock)
        // A live resize preserves the water already held by the supporting edge.
        if let existing = old[surface.id] {
          for (i, amount) in existing.depths.enumerated() where amount > 0 {
            replacement.hit(
              x: origin.x + width * Float(i) / Float(existing.depths.count - 1), amount: amount,
              impulse: 0)
          }
        }
        next.append(replacement)
      }
    }
    if effect.hasWater {
      let kept = Set(next.map(\.id))
      for oldSurface in water
      where oldSurface.id != 0 && !kept.contains(oldSurface.id) {
        if onWindows && (restoresDesktop || elsewhere.contains(oldSurface.id)) {
          if oldSurface.volume > 0.005 {
            parkedWater[oldSurface.id] = oldSurface
            if parkedWater.count > 128, let stale = parkedWater.keys.first { parkedWater[stale] = nil }
          }
        } else if !sliding && oldSurface.volume > 1 {
          oldSurface.releaseAll()
          while let release = oldSurface.releases.first, particleCount < Self.capacity - 32 {
            appendLiquid(release)
            oldSurface.consumeRelease()
          }
        }
        windowSeenAt[oldSurface.id] = nil
      }
    }
    if !onWindows { parkedWater.removeAll(keepingCapacity: true) }
    water = next
    refreshCollisions()
    let oldBanks = Dictionary(uniqueKeysWithValues: banks.map { ($0.id, $0) })
    banks = water.filter { !$0.isDock }.map { surface in
      let bank = oldBanks[surface.id] ?? MistBank(surface: surface)
      bank.origin = surface.origin
      bank.width = surface.width
      bank.blockers = surface.blockers
      return bank
    }
  }

  private func synchroniseWater() {
    var owner = waterOwner
    for _ in WeatherEffect.allCases {
      guard let candidate = owner else { return }
      if candidate.ownsWater {
        water = candidate.water
        return
      }
      owner = candidate.waterOwner
    }
  }

  private func refreshCollisions() {
    coreSurfaces.removeAll(keepingCapacity: true)
    coreBlockers.removeAll(keepingCapacity: true)
    for surface in water {
      coreSurfaces.append(
        SHSurface(
          x: surface.origin.x, y: surface.origin.y, width: surface.width, height: surface.top,
          blocker_start: UInt32(coreBlockers.count), blocker_count: UInt32(surface.blockers.count)))
      coreBlockers.append(contentsOf: surface.blockers)
    }
  }

  func clear() {
    clearingUntil = elapsed + 4
    firecrackerPops.removeAll()
    for i in 0..<particleCount {
      storage[i].life.y = min(storage[i].life.y, storage[i].life.x + 0.65)
    }
  }

  var couplingOccluders:[SIMD4<Float>]=[]
  private(set) var cursorEnabled=true
  func setCursorEnabled(_ enabled:Bool) {
    guard cursorEnabled != enabled else {return};cursorEnabled=enabled;resetCursor()
  }
  func resetCursor() {
    previousCursor = nil
    cursorWetSurfaces.removeAll()
    interaction.z = 0
    interactive = false
  }

  func step(dt rawDT: Float, cursor: SIMD2<Float>) {
    guard rawDT.isFinite, rawDT > 0, size.x > 0, size.y > 0 else { return }
    // Match the original snow/leaf contact point, in local macOS points at every display scale.
    let cursor = cursorEnabled ? cursor + SIMD2<Float>(4,-8):SIMD2<Float>(-10000,-10000)
    let dt = min(rawDT, 0.05)
    impactSplashBudget = reducedMotion ? 8 : max(24,min(144,water.count*12))
    puddleSplashSamples.removeAll(keepingCapacity:true)
    elapsed += Double(dt)
    if retiring { for i in 0..<particleCount { storage[i].life.x += dt * (retirementRate - 1) } }
    let clearing = elapsed < clearingUntil
    updateDynamics(dt: dt)
    let displayIntensity = retiring ? retirementIntensity : intensity
    let presetMultiplier: Float =
      switch displayIntensity {
      case .off: 0
      case .light: 0.5
      case .steady: 1
      case .heavy: 1.65
      case .variable: 0.7 + 0.6 * Float(0.5 + 0.5 * sin(elapsed * 0.035))
      }
    let multiplier: Float =
      scene.dynamics != nil
      ? (displayIntensity == .off
        ? 0
        : (effect.hasWater || effect == .snow || effect == .hail
          ? dynamics?.precipitationStrength ?? 1 : 1))
      : presetMultiplier
    if effect == .mist {
      let moisture = dynamics?.haze ?? 0.7
      let strength = scene.fog > 0 ? scene.fog
        : dynamics == nil ? min(1, multiplier * 0.8) : 0.55 + moisture * 0.35
      let target: Float = !retiring && !clearing && multiplier > 0 ? min(1, strength * density) : 0
      let rate: Float = target > fogAmount ? 0.55 : clearing ? 2.2 : 0.65
      fogAmount += (target - fogAmount) * (1 - exp(-dt * rate * retirementRate))
    }
    let storm = effect == .storm || effect == .lightning
    let cloudCover: Float = scene.includesSky && !effect.isStacked
      ? dynamics?.cloudCover
        ?? scene.manualCloudCover
        ?? (storm ? 1 : effect == .clouds ? 0.65 : effect.hasWater || effect == .hail ? 1 : scene.clouds) : 0
    let rainLoad = dynamics.map { 1 - exp(-$0.precipitationRate / 3.2) }
      ?? (storm ? 1 : effect.hasWater ? 0.32 : 0)
    sky.step(size: SIMD2(size.x, max(1, min(size.y, skyCeiling))), cover: cloudCover, rainLoad: rainLoad, wind: wind, dt: dt,
      active: !retiring && multiplier > 0 && cloudCover > 0, clearing: clearing,
      calibrated: dynamics != nil || scene.manualCloudCover != nil)
    // Measurable precipitation can be reported alongside very little or no
    // local cloud cover. Keep the reported sky while allowing those drops.
    let measuredRainCoverage: Float = (dynamics?.precipitationRate ?? 0) > 0 ? 0.12 : 0
    let dryLiveRain = effect.hasWater && scene.dynamics?.precipitationRate == 0
    let rainArea: Float = dryLiveRain ? 0 : effect.hasWater || effect == .hail
      ? max(measuredRainCoverage, sky.occupiedWidth / max(1, size.x)) : 1
    let targetStrength: Float = scene.dynamics != nil && !effect.isStacked ? 1 : scene.strength
    layerStrength += (targetStrength - layerStrength) * (1 - exp(-dt / 2.5))
    let area = min(8, size.x * size.y / 1_000_000)
    let slow: Float = reducedMotion ? 0.55 : 1
    let rate: Float =
      switch effect {
      case .rain: 100
      case .drizzle: 55
      case .storm, .lightning: 170
      case .sleet: 95
      case .hail: 70
      case .mist: 0.32
      case .clouds: 0.20
      case .sunlight: 0.6 * (dynamics == nil ? 1 : scene.sunlight)
      case .fireflies: 0.65
      case .butterflies: 0.18
      default: 0
      }
    let canEmit = emitting && !retiring && !clearing
    if effect == .clouds {
      let emissionRate = rate * area * multiplier * density * layerStrength * slow
      if canEmit && emissionRate > 0 && elapsed >= nextWisp && particleCount < Self.capacity - 128 {
        var wisp = makeParticle(initial: false)
        // Keep both births and the beginnings of fades distinct, even when
        // different display sizes or the intensity change the spawn rate.
        let end = max(elapsed + Double(wisp.life.y), lastWispEnd + 6)
        wisp.life.y = Float(end - elapsed)
        lastWispEnd = end
        nextWisp = elapsed + max(8, Double(range(1, 1.22) / emissionRate))
        append(wisp)
      }
    } else if canEmit {
      if !primed, multiplier > 0, rate > 0, rainArea > 0.001 {
        primed = true
        let prefill: Float = effect.hasWater || effect == .hail ? 0.65 : effect == .fireflies ? 6 : 8
        let count = min(
          240,
          max(
            effect == .fireflies ? 8 : 4,
            Int(rate * area * multiplier * density * layerStrength * prefill * rainArea)))
        for _ in 0..<count { append(makeParticle(initial: true)) }
      }
      emitted += rate * area * multiplier * density * layerStrength * slow * dt * rainArea
      let count = min(40, Int(emitted))
      emitted -= Float(count)
      for _ in 0..<count where particleCount < Self.capacity - 128 {
        append(makeParticle(initial: false))
      }
    }
    var velocity = SIMD2<Float>.zero
    if let previousCursor, simd_distance(previousCursor, cursor) < max(size.x, size.y) * 0.8 {
      velocity = (cursor - previousCursor) / dt
      let speed = simd_length(velocity)
      if speed > 2400 { velocity *= 2400 / speed }
    }
    let previous = previousCursor ?? cursor
    previousCursor = cursor
    let speed = simd_length(velocity)
    let strength = min(1, speed / 350)
    interaction = SIMD4(
      cursor.x, cursor.y,
      interaction.z + (strength - interaction.z) * min(1, dt * (strength > interaction.z ? 14 : 3)),
      0)
    interactive = false
    for i in coreSurfaces.indices {
      coreSurfaces[i].x = water[i].origin.x
      coreSurfaces[i].y = water[i].origin.y
      coreSurfaces[i].width = water[i].width
      coreSurfaces[i].height = water[i].top
    }
    var params = SHStep(
      dt: dt, time: time, width: size.x, height: size.y, wind: wind,
      cursor_x: cursor.x, cursor_y: cursor.y, cursor_vx: velocity.x, cursor_vy: velocity.y,
      motion_scale: slow, previous_x: previous.x, previous_y: previous.y,
      effect: dynamics != nil || manualWind ? 1 : effect == .storm || effect == .lightning ? 2 : 0,
      surface_count: UInt32(coreSurfaces.count), blocker_count: UInt32(coreBlockers.count))
    if !ownsWater {
      synchroniseWater()
      refreshCollisions()
    }
    let fireworkBursts = effect == .fireworks && emitting && !retiring && !clearing && multiplier > 0
      ? particles.filter { ($0.motion.w == 16 || ($0.motion.w == 17 && $0.life.z < 0))
        && $0.life.x + dt >= $0.life.y } : []
    let count = particleCount
    let result = storage.withUnsafeMutableBufferPointer { particles in
      coreSurfaces.withUnsafeBufferPointer { surfaces in
        coreBlockers.withUnsafeBufferPointer { blockers in
          impactStorage.withUnsafeMutableBufferPointer { impacts in
            sh_step_particles(
              particles.baseAddress, count, particles.count, &params,
              surfaces.baseAddress, blockers.baseAddress, impacts.baseAddress, impacts.count)
          }
        }
      }
    }
    particleCount = result.count
    if effect == .butterflies { guideButterfly(dt: dt, cursor: cursor) }
    if effect == .fireworks && emitting && !retiring && !clearing && multiplier > 0 {
      for rocket in fireworkBursts {
        let point = SIMD2(rocket.rect.x, rocket.rect.y)
        if rocket.motion.w == 16 {
          let payload = Int(rocket.life.z)
          burstFirework(at: point, style: FireworkStyle(rawValue: payload / 8) ?? .peony,
            palette: payload % 8, scale: rocket.motion.z)
        } else {
          splitFirework(rocket, at: point)
        }
      }
      while let pop = firecrackerPops.first, elapsed >= pop.at {
        firecrackerPops.removeFirst()
        firecracker(at: pop.point, scale: pop.scale)
      }
      let mode:FireworkMode=scene.celebration != nil ? .patterns:scene.fireworkMode
      if mode != activeFireworkMode {
        activeFireworkMode=mode;showShots.removeAll();nextFirework=elapsed
      }
      if mode == .patterns {
        if elapsed >= nextFirework {
          let score=show.next(height:size.y,activity:scene.celebration?.activity ?? 1,reducedMotion:reducedMotion,random:{self.unit()})
          showShots += score.shots.map {shot in var shot=shot;shot.at += elapsed;return shot}
          showShots.sort{$0.at<$1.at};nextFirework=elapsed+score.nextIn
        }
        while let shot=showShots.first,elapsed>=shot.at {
          showShots.removeFirst()
          if particleCount<3600 {launchFirework(choreography:shot)}
        }
      } else if elapsed >= nextFirework {
        let activity = scene.celebration?.activity ?? 1
        // Natural waves of overlapping shells, with quieter gaps between peaks.
        let peak = sin(Float(elapsed) * 0.19) > 0.35
        let volley = reducedMotion ? 1 : activity >= 2 && peak ? 3 : activity > 1 && peak ? 2 : 1
        for _ in 0..<volley where particleCount < 1800 { launchFirework() }
        let tempo = reducedMotion ? 1 : activity * (peak ? 1.12 : 0.8)
        nextFirework = elapsed + Double(range(reducedMotion ? 10 : 4.2, reducedMotion ? 14 : 6)
          / max(0.65, sqrt(multiplier) * density * tempo))
      }
    } else if effect == .fireworks {
      firecrackerPops.removeAll();showShots.removeAll();nextFirework=elapsed
    }
    if let airflow, !airflow.cells.isEmpty {
      storage.withUnsafeMutableBufferPointer { particles in
        airflow.cells.withUnsafeBufferPointer { cells in
          sh_apply_airflow(
            particles.baseAddress, particleCount, cells.baseAddress, airflow.columns, airflow.rows,
            airflow.spacing, wind, dt)
        }
      }
    }
    impactSounds.removeAll(keepingCapacity:true)
    var audibleCollisionCount=0
    for i in 0..<result.impact_count {
      let hit = impactStorage[i]
      guard Int(hit.surface_index) < water.count else { continue }
      let surface = water[Int(hit.surface_index)]
      if effect.hasWater && !retiring && !clearing && (hit.kind == 0 || hit.kind == 9 || hit.kind == 5)
        && abs(hit.vy)>=120 && hit.size>=0.6 {
        audibleCollisionCount += 1
        // Thousands of subpixel fluid contacts can occur in one frame. The
        // ambient rate observes real audible collisions; individual transients
        // use a weighted reservoir sized for the 64 reusable audio voices.
        impactSoundRandom = impactSoundRandom &* 6364136223846793005 &+ 1
        let variation=Float(impactSoundRandom>>40)/16777216
        let priority=hit.size*abs(hit.vy)*(0.25+variation)
        var least=0
        for j in impactSounds.indices where impactSounds[j].priority<impactSounds[least].priority {least=j}
        if impactSounds.count<3 || priority>impactSounds[least].priority {
          let depth = hit.kind == 5 ? 0 : surface.depth(at: hit.x)
          let sound:EffectSoundEvent.Kind=hit.kind == 5 ? .waterImpact:Self.impactSound(depth:depth,size:hit.size,speed:abs(hit.vy),isLiquid:hit.kind == 9)
          let event=EffectSoundEvent(kind:sound,strength:min(1.3,max(0.2,hit.size/3))*min(1.2,abs(hit.vy)/600),
            pan:hit.x/max(1,size.x)*2-1,hitCount:0,dropSize:max(0.1,hit.size/2),impactSpeed:abs(hit.vy),
            isParticleImpact:true,splashDepth:depth)
          if impactSounds.count<3 {impactSounds.append((priority,event))} else {impactSounds[least]=(priority,event)}
        }
      }
      if effect.hasWater && accumulates && !clearing {
        surface.hit(x: hit.x, amount: hit.amount, impulse: hit.impulse)
        addRipple(
          at: SIMD2(hit.x, surface.origin.y), strength: min(1.7,0.35+abs(hit.impulse)*0.16))
        if hit.kind == 0 || hit.kind == 9 {
          impactSplash(surface: surface, x: hit.x, velocity: SIMD2(hit.vx, hit.vy), amount: hit.amount)
        }
      }
    }
    if audibleCollisionCount>0 {soundEvent(EffectSoundEvent(kind:.rainActivity,hitCount:audibleCollisionCount))}
    for selected in impactSounds {soundEvent(selected.event)}
    var cursorWetNow=Set<CGWindowID>()
    if effect.hasWater && ownsWater {
      for surface in water {
        if surface.collide(cursor: cursor, previous: simd_distance(previous,cursor) < 400 ? previous : cursor,
          velocity: velocity, dt: dt) {
          interactive = true
          cursorWetNow.insert(surface.id)
          if !retiring && speed>180 && elapsed-(cursorSplashAt[surface.id] ?? -100)>0.25 {
            cursorSplashAt[surface.id]=elapsed
            soundEvent(EffectSoundEvent(kind:.waterSplash,strength:min(1.3,speed/650),
              pan:cursor.x/max(1,size.x)*2-1,hitCount:0,splashDepth:surface.cursorContactDepth))
          }
          if speed > 8 { addRipple(at: SIMD2(cursor.x,surface.origin.y), strength: min(3,speed/250)) }
        }
        surface.settleMotion(now: elapsed)
        let drying = retiring && localEvaporation == nil ? Self.waterDryingDuration - Float(elapsed - retirementAt) : nil
        surface.step(dt: dt, evaporates: retiring || evaporates || !accumulates,
          clearing: clearing || !accumulates, decay: (localEvaporation == nil ? retirementRate : 1) * (localEvaporation ?? dynamics?.evaporation ?? 1),
          driesWithin: drying)
        // Spend the available samples across this frame's releases, rather than
        // letting an early column fill the pool and delaying the rest for seconds.
        var pending=water.reduce(0) {$0+$1.releases.count}
        if pending>0 && pending>Self.capacity-particleCount-64 {coalesceLiquid()}
        while let release=surface.releases.first, particleCount<Self.capacity-32 {
          let share=max(1,(Self.capacity-particleCount-32)/max(1,pending))
          appendLiquid(release,maximum:share);surface.consumeRelease();pending-=1
        }
        for left in [true,false] {
          let amount=left ? surface.outflow.left:surface.outflow.right
          if amount>0.0001,particleCount<Self.capacity-32 {
            let momentum=left ? surface.outflow.left_momentum:surface.outflow.right_momentum
            let x=surface.origin.x+(left ? 0:surface.width)
            appendLiquid(WaterSurface.Release(amount:amount,point:SIMD2(x,surface.origin.y+surface.depth(at:x)),
              velocity:SIMD2(momentum/amount,surface.supportVelocity.y)))
            surface.consumeOutflow(left:left)
          }
        }
      }
    }
    cursorWetSurfaces=cursorWetNow
    if effect.hasWater {
      storage.withUnsafeMutableBufferPointer { p in
        couplingOccluders.withUnsafeBufferPointer { windows in
          sh_couple_liquid_visible(p.baseAddress,particleCount,dt,cursor.x,cursor.y,velocity.x,velocity.y,windows.baseAddress,windows.count)
        }
      }
    }
    let rippleCount=replicateRippleStep(dt:dt)
    if rippleCount<ripples.count {ripples.removeLast(ripples.count-rippleCount)}
    // Light secondary layers are emitted in the same bounded particle storage.
    if !retiring && !clearing {
      secondaryEmitted +=
        (scene.fireflies > 0 ? scene.fireflies * 0.65
          : effect == .sunlight ? 0 : scene.sunlight * 0.6) * area * multiplier * density * dt
    }
    if secondaryEmitted >= 1 && !clearing && !retiring {
      secondaryEmitted -= 1
      let secondary: WeatherEffect = scene.fireflies > 0 ? .fireflies : .sunlight
      append(makeParticle(initial: false, mode: secondary))
    }
    updateDecorations(dt: dt, multiplier: multiplier, clearing: clearing)
    if retiring {
      // Large shafts and overhead clouds dissipate as volumes; falling particles keep their
      // own staggered ages. Banks already dissipate through their density state.
      let volumeLife = max(0, 1 - Float(elapsed - retirementAt) * retirementRate / 12)
      for i in decorations.indices where decorations[i].motion.w != 7 {
        decorations[i].color.w *= volumeLife
      }
      decorations.removeAll { $0.color.w < 0.001 }
    }
    let smoky =
      (!retiring
        && (effect.hasBanks || effect == .storm || effect == .lightning || scene.clouds > 0))
      || decorations.contains { $0.motion.w == 7 || $0.motion.w == 12 || $0.motion.w == 15 }
      || particles.contains { $0.motion.w == 2 }
    if smoky && multiplier > 0 {
      if smoke == nil { smoke = SmokeSimulation(size: size) }
      smokeSources.removeAll(keepingCapacity: true)
      for p in decorations where p.motion.w == 7 || p.motion.w == 12 {
        smokeSources.append(SIMD4(p.rect.x, p.rect.y, p.rect.z * 0.5, max(22, p.rect.w * 0.5)))
      }
      for p in particles where p.motion.w == 2 {
        smokeSources.append(SIMD4(p.rect.x, p.rect.y, p.rect.z * 0.5, p.rect.w * 0.5))
      }
      smoke?.step(
        dt: dt, time: time, wind: wind, cursor: SIMD4(cursor.x, cursor.y, velocity.x, velocity.y),
        previous: previous, sources: smokeSources)
    } else {
      smoke = nil
    }

  }

  private func updateDecorations(dt: Float, multiplier: Float, clearing: Bool) {
    decorations.removeAll(keepingCapacity: true)
    stormDecorations(dt: dt, multiplier: multiplier, clearing: clearing)
    if effect == .mist && fogAmount > 0.003 {
      // A broad optical veil gives fog its continuous loss of contrast. It is
      // always behind windows; small moving billows add depth within the veil.
      let ceiling = max(1, min(size.y, skyCeiling))
      // An open sky gets a thin upper veil; clouds smoothly take over that volume.
      let cover = dynamics?.cloudCover ?? scene.manualCloudCover ?? scene.clouds
      let upperShare = 1 - min(1, max(0, cover) / 0.75)
      let height = ceiling * (0.62 + fogAmount * 0.20 + upperShare * 0.60)
      decorations.append(WeatherParticle(
        rect: SIMD4(size.x * 0.5, height * 0.5, size.x * 1.04, height),
        motion: SIMD4(0, 0, 0.37, 15), color: SIMD4(0.82, 0.87, 0.90, fogAmount * 0.60),
        life: SIMD4(2, 10000, 1, fogAmount)))
    }
    if effect == .birds {
      birds.step(
        dt: dt, size: size, surfaces: surfaces, wind: wind, airflow: airflow,
        cursor: SIMD2(interaction.x, interaction.y),
        active: !retiring && !clearing && multiplier > 0, reducedMotion: reducedMotion, scheduled: scene.environment != nil)
      decorations.append(contentsOf: birds.particles)
    }
    if effect == .mist || effect == .clouds {
      for bank in banks {
        let target: Float =
          !retiring && !clearing && accumulates && multiplier > 0
          ? min(1.2, 0.8 * multiplier)
            * (dynamics.map { effect == .mist ? 0.5 + $0.haze * 0.7 : $0.cloudCover } ?? 1) : 0
        bank.amount +=
          (target - bank.amount)
          * min(
            1,
            dt * retirementRate
              * (clearing || !accumulates ? 2 : target < bank.amount ? 0.18 : 0.38))
        guard bank.amount > 0.01 else { continue }
        let height: Float = (effect == .mist ? 46 : 36) * bank.amount
        decorations.append(
          WeatherParticle(
            rect: SIMD4(
              bank.origin.x + bank.width * 0.5, bank.origin.y + height * 0.5, bank.width, height),
            motion: SIMD4(0, 0, Float(bank.id % 97) * 0.013, 7),
            color: SIMD4(0.88, 0.91, 0.97, (effect == .mist ? 0.65 : 0.43) * bank.amount),
            life: SIMD4(2, 10000, Float(bank.id), effect == .mist ? 0 : 1)))
      }
    }
    if (effect == .sunlight || scene.sunlight > 0) && multiplier > 0 && !clearing
      && (dynamics == nil || scene.sunlight > 0.001)
    {
      for i in 0..<2 {
        let x = size.x * (0.14 + Float(i) * 0.16) + sin(time * 0.035 + Float(i)) * 12
        decorations.append(
          WeatherParticle(
            rect: SIMD4(
              x, size.y * 0.63, (75 + Float(i) * 22) * min(1.5, multiplier), size.y * 0.88),
            motion: SIMD4(0.32, -1, Float(i) * 0.31, 8),
            color: SIMD4(
              1, 0.84, 0.42,
              0.16 * (dynamics != nil ? scene.sunlight : effect == .sunlight ? 1 : scene.sunlight)),
            life: SIMD4(2, 10000, 0, 0)))
      }
    }
  }

  private func stormDecorations(dt: Float, multiplier: Float, clearing: Bool) {
    if dynamics == nil, scene.manualCloudCover == nil, sky.cover > 0, sky.formation > 0.0001, scene.includesSky, !effect.isStacked {
      // Restore the original broad volumetric canopy for manual scenes.
      let storm = effect == .storm || effect == .lightning
      let height = min(size.y * 0.35, storm ? 220 : 90 + sky.cover * 130) * (0.65 + 0.35 * sky.cover)
      let opacity: Float = storm ? 0.94 : 0.62 * sky.cover
      decorations.append(WeatherParticle(
        rect: SIMD4(size.x * 0.5, size.y - height * 0.35, size.x * 1.1, height * 1.5),
        motion: SIMD4(0, 0, 0.37, 12), color: SIMD4(0.78, 0.83, 0.90, opacity),
        life: SIMD4(2, 10000, sky.formation, storm ? 1 : 0)))
    } else if sky.cover > 0, sky.formation > 0.0001, scene.includesSky, !effect.isStacked {
      // The same broad, soft volume as before. Coverage is a continuous field
      // within it, rather than separately drawn blocks or solid puff models.
      decorations.append(WeatherParticle(
        rect: SIMD4(size.x*0.5, sky.ceiling-sky.depth*(0.35/1.5), size.x*1.1, sky.depth),
        motion: SIMD4(0,0,0.37,12),
        color: SIMD4(0.78,0.83,0.90,0.62+0.32*sky.darkness),
        life: SIMD4(2,10000,sky.formation,sky.darkness)))
    }
    for i in bolts.indices { bolts[i].life.x += dt * retirementRate }
    bolts.removeAll { $0.life.x > $0.life.y }
    flash = max(0, flash - dt * 5)
    if effect == .lightning && emitting && multiplier > 0 && !retiring && !clearing && !reducedMotion
      && elapsed >= nextStrike
    {
      nextStrike = elapsed + Double(range(7, 17))
      let candidates = surfaces.filter {
        $0.frame.maxY < CGFloat(size.y - 80) && $0.frame.width > 50
      }
      var target = SIMD2(range(30, max(31, size.x - 30)), Float(0))
      if !candidates.isEmpty && unit() < 0.72 {
        for _ in 0..<min(24, candidates.count * 4) {
          let surface = candidates[min(candidates.count - 1, Int(unit() * Float(candidates.count)))]
          let x = range(Float(surface.frame.minX + 20), Float(surface.frame.maxX - 20))
          let point = CGPoint(x: CGFloat(x), y: surface.frame.maxY)
          guard !surface.blockers.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(point) })
          else { continue }
          target = SIMD2(x, Float(surface.frame.maxY))
          break
        }
      }
      let struckPool=water.first {abs($0.origin.y-target.y)<4 && $0.accepts(x:target.x)}
      if let pool=struckPool {target.y=pool.origin.y+pool.depth(at:target.x)}
      lastStrikeTarget = target
      soundEvent(EffectSoundEvent(kind:.thunder,strength:range(0.7,1),pan:target.x/max(1,size.x)*2-1,distanceMeters:range(200,1200)))
      let start = SIMD2(
        min(size.x - 15, max(15, target.x + range(-180, 180))), size.y - range(35, 65))
      let segments = max(8, Int(simd_distance(start, target) / 24))
      let depth = LightningDepth(proximity: unit(), touchesWindow: target.y > 4)
      var previous = start
      for i in 1...segments {
        let progress = Float(i) / Float(segments)
        var end = start + (target - start) * progress
        if i != segments { end.x += range(-22, 22) }
        let startDepth = depth.at(Float(i - 1) / Float(segments))
        let endDepth = depth.at(progress)
        addBolt(from: previous, to: end, width: range(5, 8), alpha: 1,
          depths: SIMD2(startDepth, endDepth))
        if i > 2 && i < segments - 2 && unit() < 0.22 {
          let branch = end + SIMD2(range(-65, 65), -range(15, 60))
          addBolt(from: end, to: branch, width: 3, alpha: 0.55,
            depths: SIMD2(endDepth, depth.at(min(1, progress + 0.07))))
        }
        previous = end
      }
      flash = 0.6
      if let pool=struckPool {
        addRipple(at:SIMD2(target.x,pool.origin.y),strength:2)
        pool.hit(x:target.x,amount:0,impulse:8)
        lightningSplash(surface:pool,x:target.x)
      }
    }
    decorations.append(contentsOf: bolts)
  }

  private func addBolt(from a: SIMD2<Float>, to b: SIMD2<Float>, width: Float, alpha: Float,
    depths: SIMD2<Float>) {
    let delta = b - a
    bolts.append(
      WeatherParticle(
        rect: SIMD4((a.x + b.x) / 2, (a.y + b.y) / 2, width, simd_length(delta) + 2),
        motion: SIMD4(delta.x, delta.y, unit(), 11), color: SIMD4(0.79, 0.86, 1, alpha),
        life: SIMD4(0, 0.3, depths.x, depths.y)))
  }

  private func rebuildSurfaces() {
    water = [WaterSurface(id: 0, origin: .zero, width: size.x)]
    banks.removeAll(keepingCapacity: true)
    updateWindows(surfaces, onWindows: onWindows)
  }

  private func makeParticle(initial: Bool, mode: WeatherEffect? = nil) -> WeatherParticle {
    let effect = mode ?? self.effect
    var point = SIMD2(range(-20, size.x + 20), initial ? range(0, size.y) : size.y + range(5, 45))
    if effect.hasWater || effect == .hail, let source = sky.rainSource(unit()) {
      point = source
      if initial { point.y = range(0, max(1, source.y)) }
    }
    switch effect {
    case .rain, .drizzle, .storm, .lightning: return drop(at: point, splash: false)
    case .sleet, .hail:
      if effect == .sleet && unit() < 0.6 { return drop(at: point, splash: false) }
      let diameter = range(effect == .hail ? 3.5 : 2.8, effect == .hail ? 6.5 : 4.2)
      return WeatherParticle(
        rect: SIMD4(point.x, point.y, diameter, diameter),
        motion: SIMD4(wind * 0.5, -range(350, 650), unit(), 1),
        color: SIMD4(0.8, 0.92, 1, 0.9), life: SIMD4(0, 12, 0, 0))
    case .mist:
      let width = range(340, 680)
      // Fog's larger volumes need a stricter foreground budget than wisps.
      let foregroundFree = !particles.contains { $0.motion.w == 2 && $0.life.w < 0.5 && $0.life.z < 0.5 }
      let background: Float = unit() < 0.95 || !foregroundFree ? 1 : 0
      let y = range(size.y * 0.05, size.y * 0.70)
      return WeatherParticle(
        rect: SIMD4(range(0, size.x), y, width, width * range(0.32, 0.50)),
        motion: SIMD4(range(-4, 6), range(-0.6, 0.6), unit(), 2),
        color: SIMD4(0.83, 0.87, 0.91, background > 0.5 ? 0.68 : 0.13),
        life: SIMD4(initial ? range(1, 7) : 0, range(24, 38), background, 0))
    case .clouds:
      let width = range(200, 350)
      // A stable depth choice keeps most cloud wisps behind application content.
      let background: Float = unit() < 0.82 ? 1 : 0
      return WeatherParticle(
        rect: SIMD4(range(0, size.x), range(0, size.y), width, width * range(0.23, 0.39)),
        motion: SIMD4(range(-5, 8), range(-1, 1), unit(), 2),
        color: SIMD4(0.86, 0.9, 0.97, 0.58),
        life: SIMD4(0, range(48, 74), background, 1))
    case .butterflies:
      let diameter = range(17, 28)
      return WeatherParticle(
        rect: SIMD4(
          range(20, size.x - 20), range(size.y * 0.2, size.y * 0.85), diameter, diameter * 0.85),
        motion: SIMD4(range(-30, 30), range(-12, 12), unit(), 13),
        color: unit() < 0.5 ? SIMD4(1, 0.58, 0.17, 0.96) : SIMD4(0.55, 0.72, 1, 0.96),
        life: SIMD4(initial ? 1 : 0, range(18, 30), 0, 0))
    case .sunlight, .fireflies:
      let firefly = effect == .fireflies
      let diameter = range(firefly ? 13 : 2, firefly ? 21 : 4)
      let groups = min(7, max(3, Int(size.x * size.y / 600_000) + 2))
      let group = Float(Int(unit() * Float(groups)))
      return WeatherParticle(
        rect: SIMD4(
          range(25, max(26, size.x - 25)), range(35, max(36, size.y - 35)), diameter, diameter),
        motion: SIMD4(range(-18, 18), range(-12, 12), unit(), firefly ? 4 : 3),
        color: firefly ? SIMD4(1, 0.92, 0.38, 0.95) : SIMD4(1, 0.89, 0.65, 0.28),
        life: SIMD4(
          initial ? range(0.6, 3) : 0, range(firefly ? 18 : 12, firefly ? 32 : 24), group, 0))
    default: return drop(at: point, splash: false)
    }
  }

  private static let fireworkColors: [SIMD4<Float>] = [
    SIMD4(1, 0.67, 0.18, 0.96), SIMD4(1, 0.16, 0.24, 0.96),
    SIMD4(0.24, 0.48, 1, 0.96), SIMD4(0.25, 1, 0.42, 0.96),
    SIMD4(0.75, 0.30, 1, 0.96), SIMD4(1, 0.94, 0.75, 0.96),
    SIMD4(0.18, 0.88, 0.9, 0.96), SIMD4(0.92, 0.96, 1, 0.96),
  ]

  private func nextFireworkStyle() -> FireworkStyle {
    if fireworkBag.isEmpty {
      fireworkBag = FireworkStyle.allCases
      for i in stride(from: fireworkBag.count - 1, through: 1, by: -1) {
        fireworkBag.swapAt(i, min(i, Int(unit() * Float(i + 1))))
      }
      if lastFireworkStyle == nil, let first = fireworkBag.firstIndex(of: .chrysanthemum) {
        return fireworkBag.remove(at: first)
      }
      if fireworkBag.last == lastFireworkStyle { fireworkBag.swapAt(0, fireworkBag.count - 1) }
    }
    return fireworkBag.removeLast()
  }

  func launchFirework(style requested: FireworkStyle? = nil, choreography:FireworkShow.Shot? = nil) {
    let style = choreography?.style ?? requested ?? nextFireworkStyle()
    lastFireworkStyle = style
    if requested != nil { nextFirework = elapsed + 16 }
    let scale = choreography?.scale ?? range(0.62, 1.28)
    if style == .firecrackers {
      let start = size.x * range(0.2, 0.7)
      // A short ground-level string, with uneven fuse delays and tiny local
      // sparks. Reduced Motion spreads out and softens each individual pop.
      var delay: Double = 0
      for i in 0..<(reducedMotion ? 3 : 7) {
        firecrackerPops.append((elapsed + delay,
          SIMD2(min(size.x - 20, start + Float(i) * 13 * scale), size.y * range(0.035, 0.065)), scale))
        delay += Double(range(reducedMotion ? 0.65 : 0.18, reducedMotion ? 0.9 : 0.32))
      }
      return
    }
    let gravity: Float = reducedMotion ? 28 : 65
    let height = size.y * (choreography?.target.y ?? range(reducedMotion ? 0.38 : 0.48, reducedMotion ? 0.58 : 0.74))
    // The fuse burns to the ballistic apex, not to an arbitrary short timer.
    let duration = sqrt(2 * (height + 12) / gravity)
    let startX=size.x*(choreography?.launchX ?? range(0.20,0.80))
    let vx=choreography.map{(size.x*$0.target.x-startX)/duration} ?? range(-18,18)
    soundEvent(EffectSoundEvent(kind:.launch,strength:scale,pan:startX/max(1,size.x)*2-1,duration:duration))
    if requested != nil { nextFirework = elapsed + Double(duration) + 9 }
    let palette = choreography?.palette ?? Int(unit() * Float(Self.fireworkColors.count)) % Self.fireworkColors.count
    append(WeatherParticle(
      rect: SIMD4(startX, -12, 22 * scale, 22 * scale),
      motion: SIMD4(vx, gravity * duration, scale, 16),
      color: Self.fireworkColors[0],
      life: SIMD4(0, duration, Float(style.rawValue * 8 + palette), reducedMotion ? 1 : 0)))
  }

  /// Stars are projected from a 3D shell with natural radial/brightness
  /// variation. Emitted embers retain each star's curved, physical path.
  func burstFirework(at point: SIMD2<Float>, style: FireworkStyle, palette: Int, scale: Float) {
    soundEvent(EffectSoundEvent(kind:style == .firecrackers ? .crackle:.burst,strength:scale,pan:point.x/max(1,size.x)*2-1,shell:style))
    let colorIndex = max(0, palette) % Self.fireworkColors.count
    let color = Self.fireworkColors[colorIndex]
    let nominal = style == .willow ? 128 : style == .brocade ? 160 : style == .palm ? 96 : 144
    let count = max(16, Int(Float(reducedMotion ? 28 : nominal) * min(1.25, max(0.2, density))))
    let reach = min(270, max(65, min(size.x, size.y) * 0.29)) * scale * (reducedMotion ? 0.5 : 1)
    if style == .firecrackers { firecracker(at: point, scale: scale); return }
    if fireworkImpulses.count < 16 {
      fireworkImpulses.append(FireworkImpulse(point: point, radius: reach * 1.35, speed: (reducedMotion ? 65 : 240) * scale))
    }
    let phase = unit() * 2 * Float.pi
    let fronds = reducedMotion ? 5 : 8
    var lighting = FireworkLighting()
    for i in 0..<count {
      let depth = range(-1, 1)
      let projection = sqrt(max(0.025, 1-depth*depth))
      var angle = phase + Float(i) * 2.3999632 + range(-0.035, 0.035)
      var speed = reach * projection * range(0.82, 1.08)
      var trail: Float = 1, lifetime = range(2.5, 3.7)
      var tint = color, width = range(17, 23) * sqrt(scale)
      switch style {
      case .peony:
        trail = 0; lifetime = range(2.0, 3.0)
        if i % 7 == 0 { tint = Self.fireworkColors[(colorIndex + 3) % 8]; speed *= 0.52 }
      case .chrysanthemum:
        trail = 1; lifetime = range(2.8, 4.0)
        if i % 5 == 0 { tint = Self.fireworkColors[7]; speed *= 0.45 }
      case .willow:
        speed *= 0.72; trail = 2; lifetime = range(4.8, 6.4)
        tint = Self.fireworkColors[colorIndex % 2 == 0 ? 0 : 5]
      case .palm:
        // Comet fronds have width, depth and different lengths, not rigid spokes.
        let arm = i % fronds
        angle = Float(arm) * .pi / Float(fronds-1) + range(-0.07, 0.07)
        speed = reach * range(0.48, 1.05)
        trail = 2; width *= 1.2; lifetime = range(3.7, 5.2)
        tint = Self.fireworkColors[i % 6 == 0 ? colorIndex : 0]
      case .brocade:
        // Dense, long-burning gold stars open into a cascading crown.
        trail = 2; lifetime = range(4.0, 5.5); speed *= range(0.65, 0.95)
        tint = Self.fireworkColors[i % 8 == 0 ? colorIndex : 0]
      case .crossette:
        guard i < (reducedMotion ? 4 : 9) else { continue }
        angle = phase + Float(i) * 2 * .pi / Float(reducedMotion ? 4 : 9) + range(-0.06, 0.06)
        speed = reach * range(0.58, 0.8); trail = -1
        lifetime = reducedMotion ? range(1.8, 2.2) : range(1.0, 1.3)
        width *= 1.2
      case .crackle:
        guard i < (reducedMotion ? 8 : 28) else { continue }
        speed *= range(0.35, 0.8); trail = -2
        lifetime = range(reducedMotion ? 1.4 : 0.8, reducedMotion ? 2.3 : 1.7)
        tint = Self.fireworkColors[0]
      case .firecrackers: continue
      case .dahlia:
        // Fewer, larger coloured stars burn slowly with a clear open centre.
        guard i < (reducedMotion ? 16:64) else { continue }
        trail=0;lifetime=range(3.8,5.2);width *= 1.5
        speed *= 0.82;tint=Self.fireworkColors[(colorIndex+i%3*2)%8]
      case .horsetail:
        // A soft break pours long-burning gold down beneath the shell.
        trail=2;lifetime=range(4.5,6.2);width *= 0.95
        angle=range(-.pi*0.88,-.pi*0.12);speed=reach*range(0.12,0.42)
        tint=Self.fireworkColors[i%9 == 0 ? colorIndex:0]
      }
      var velocity = SIMD2(cos(angle), sin(angle)) * speed
      if style == .palm { velocity.y += reach * 0.24 }
      tint.w *= range(0.72, 1) * (0.88 + depth * 0.1)
      if spark(at: point, velocity: velocity, color: tint, width: width,
        lifetime: reducedMotion && trail >= 0 ? max(3.4, lifetime) : lifetime, trail: trail) {
        lighting.record(tint, moving: velocity, width: width)
      }
    }
    registerFireworkLighting(lighting, at: point, radius: reach * 1.64, strength: min(0.76, 0.64 * scale))
    if !reducedMotion, let core = lighting.core {
      append(WeatherParticle(rect: SIMD4(point.x, point.y, reach * 0.32, reach * 0.32),
        motion: SIMD4(0, 0, unit(), 18), color: SIMD4(core, 0.5), life: SIMD4(0, 0.38, 3, 0)))
    }
  }

  @discardableResult private func spark(at point: SIMD2<Float>, velocity: SIMD2<Float>, color: SIMD4<Float>,
    width: Float, lifetime: Float, trail: Float) -> Bool {
    guard particleCount < 3072 else { return false }
    append(WeatherParticle(rect: SIMD4(point.x, point.y, width, width),
      motion: SIMD4(velocity.x, velocity.y, unit(), 17), color: color,
      life: SIMD4(0, lifetime, trail, reducedMotion ? 1 : 0)))
    return true
  }

  private func splitFirework(_ parent: WeatherParticle, at point: SIMD2<Float>) {
    soundEvent(EffectSoundEvent(kind:.crackle,strength:max(0.25,min(0.7,parent.rect.z/30)),pan:point.x/max(1,size.x)*2-1))
    let crossette = parent.life.z == -1
    let count = crossette ? 4 : reducedMotion ? 3 : 6
    var lighting = FireworkLighting()
    let phase = unit() * 2 * Float.pi
    for i in 0..<count {
      let angle = phase + Float(i) * 2 * .pi / Float(count)
      let speed = range(crossette ? 65 : 28, crossette ? 100 : 64) * (reducedMotion ? 0.5 : 1)
      let velocity = SIMD2(cos(angle), sin(angle)) * speed + SIMD2(parent.motion.x, parent.motion.y) * 0.22
      let color = crossette ? parent.color : Self.fireworkColors[i % 2 == 0 ? 0 : 7]
      let width = range(14, 20)
      if spark(at: point, velocity: velocity, color: color,
        width: width, lifetime: crossette ? 2.2 : reducedMotion ? 1.5 : range(0.55, 1.0),
        trail: crossette ? 1 : 0) {
        lighting.record(color, moving: velocity, width: width)
      }
    }
    registerFireworkLighting(lighting, at: point, radius: crossette ? 96 : 48, strength: crossette ? 0.22 : 0.13)
  }

  private func firecracker(at point: SIMD2<Float>, scale: Float) {
    soundEvent(EffectSoundEvent(kind:.crackle,strength:scale*0.45,pan:point.x/max(1,size.x)*2-1))
    if fireworkImpulses.count < 16 {
      fireworkImpulses.append(FireworkImpulse(point:point,radius:60*scale,speed:(reducedMotion ? 20:60)*scale))
    }
    var lighting = FireworkLighting()
    for i in 0..<(reducedMotion ? 5 : 12) {
      let angle = range(0, .pi)
      let speed = range(24, 70) * scale * (reducedMotion ? 0.5 : 1)
      let velocity = SIMD2(cos(angle), sin(angle)) * speed
      let color = Self.fireworkColors[i % 4 == 0 ? 1 : 0]
      let width = range(12, 18)
      if spark(at: point, velocity: velocity, color: color, width: width,
        lifetime: reducedMotion ? 1.3 : range(0.35, 0.7), trail: 0) {
        lighting.record(color, moving: velocity, width: width)
      }
    }
    registerFireworkLighting(lighting, at: point, radius: 82 * scale, strength: 0.2)
  }

  private func drop(at point: SIMD2<Float>, splash: Bool) -> WeatherParticle {
    let drizzle = effect == .drizzle
    let speed: Float
    if let dynamics {
      speed = dynamics.fallSpeed * range(0.82, 1.16)
    } else {
      speed = range(
        drizzle ? 290 : 650, (effect == .storm || effect == .lightning) ? 1200 : drizzle ? 470 : 930
      )
    }
    let width = splash ? range(2.2, 3.2) : range(drizzle ? 2.2 : 2.7, drizzle ? 2.8 : 3.8)
    let streak = splash ? range(3, 6) : speed * (drizzle ? 0.024 : 0.029)
    let vx = splash ? range(-110, 110) : wind
      + ((manualWind || dynamics != nil) ? 0 : (effect == .storm || effect == .lightning ? 80 : 12))
    let vy = splash ? range(50, 160) : -speed
    let seed = unit()
    let perspective = usesWallpaperDepth && !splash ? 0.84 + seed * 0.28 : 1
    return WeatherParticle(
      rect: SIMD4(point.x, point.y, width, streak * perspective),
      motion: SIMD4(vx, vy * perspective, seed, splash ? 5 : 0),
      color: SIMD4(0.74, 0.86, 0.97, splash ? 0.7 : range(0.65, 0.88)),
      life: SIMD4(0, splash ? range(0.35, 0.7) : 16, 0, 0))
  }

  /// Merge nearby old samples only under pressure, preserving mass and momentum.
  private func coalesceLiquid() {
    particleCount = storage.withUnsafeMutableBufferPointer { particles in
      sh_coalesce_liquid(particles.baseAddress, particleCount)
    }
  }

  private func appendLiquid(_ release: WaterSurface.Release, maximum: Int = 128) {
    guard release.amount>0.0001,particleCount<Self.capacity else {return}
    if storage.isEmpty {storage=[WeatherParticle](repeating:WeatherParticle(),count:Self.capacity)}
    var input=SHWaterRelease(point:release.point,velocity:release.velocity,amount:release.amount,
      continuous:release.continuous ? 1:0)
    let phase=unit()*2*Float.pi,count=particleCount
    particleCount=storage.withUnsafeMutableBufferPointer {
      sh_emit_liquid($0.baseAddress,count,$0.count,&input,maximum,phase)
    }
  }

  private func append(_ particle: WeatherParticle) {
    guard particleCount < Self.capacity else { return }
    if storage.isEmpty {
      storage = [WeatherParticle](repeating: WeatherParticle(), count: Self.capacity)
    }
    storage[particleCount] = particle
    particleCount += 1
  }

  private func addRipple(at point: SIMD2<Float>, strength: Float) {
    // Append one initialized scratch slot so the C kernel never writes into
    // uninitialized Swift Array capacity. The logical ripple limit remains 32.
    let previousCount=ripples.count
    if previousCount<32 {ripples.append(WaterRipple())}
    let count=ripples.withUnsafeMutableBufferPointer {
      sh_add_ripple($0.baseAddress,previousCount,$0.count,point.x,point.y,strength)
    }
    if count<ripples.count {ripples.removeLast(ripples.count-count)}
  }
  private func replicateRippleStep(dt:Float)->Int {
    ripples.withUnsafeMutableBufferPointer {sh_step_ripples($0.baseAddress,$0.count,dt)}
  }

  /// Transfer a bounded amount of existing water into an impact crown. Energy sets
  /// launch velocity; no extra water is invented, and large lightning hits scale up.
  func impactSplash(surface:WaterSurface,x:Float,velocity:SIMD2<Float>,amount:Float) {
    let speed=abs(velocity.y),remaining=puddleSplashSamples[surface.id] ?? (reducedMotion ? 4:12)
    guard speed>250,remaining>=2,impactSplashBudget>=2,particleCount<Self.capacity-64,surface.depth(at:x)>0.12 else {return}
    let samples=min(6,remaining/2,impactSplashBudget/2)
    let waterVelocity=surface.velocity(at:x)
    let params=sh_splash_parameters(velocity.x,velocity.y,waterVelocity.x,waterVelocity.y,amount,surface.id==0 ? 1:0)
    let volume=surface.extract(x:x,radius:params.radius,fraction:params.fraction)
    guard volume>0.0001 else {return}
    puddleSplashSamples[surface.id]=remaining-samples*2;impactSplashBudget-=samples*2
    surface.kick(x:x,radius:params.radius,velocity:SIMD2(0,params.kick))
    for side:Float in [-1,1] {
      appendLiquid(WaterSurface.Release(amount:volume*0.5,
        point:SIMD2(x+side*params.radius*0.25,surface.origin.y+surface.depth(at:x)+0.6),
        velocity:SIMD2(params.carriedX+side*params.rise*0.08,params.carriedY)),maximum:samples)
    }
  }

  func lightningSplash(surface:WaterSurface,x:Float) {
    guard surface.volume>0.1 else {return}
    if Self.capacity-particleCount<512 {coalesceLiquid()}
    let budget=min(512,Self.capacity-particleCount-32)
    guard budget>0 else {return}
    let depth=surface.depth(at:x),radius=min(70,max(20,16+depth*3))
    let columns=surface.depths.indices.filter {
      let px=surface.origin.x+Float($0)/Float(surface.depths.count-1)*surface.width
      return abs(px-x)<radius && surface.accepts(x:px) && surface.depth(at:px)>0.12
    }
    guard !columns.isEmpty else {return}
    soundEvent(EffectSoundEvent(kind:.waterSplash,strength:1.3,
      pan:x/max(1,size.x)*2-1,hitCount:0,splashDepth:depth))
    let rise=sqrt(2*950*min(size.y*0.45,180+depth*20))
    let samples=max(1,budget/columns.count)
    for column in columns {
      let px=surface.origin.x+Float(column)/Float(surface.depths.count-1)*surface.width
      let r=(px-x)/radius,weight=max(0,1-r*r)
      let line=surface.origin.y+surface.depth(at:px)
      let mass=surface.extract(x:px,radius:surface.width/Float(surface.depths.count-1)*0.45,fraction:0.55*weight)
      let v=surface.velocity(at:px)
      let first=particleCount
      appendLiquid(WaterSurface.Release(amount:mass,point:SIMD2(px,line+0.8),
        velocity:v+SIMD2(r*rise*0.32,rise*sqrt(max(0.12,weight)))),maximum:samples)
      let count=particleCount-first
      storage.withUnsafeMutableBufferPointer {p in
        sh_lightning_liquid(p.baseAddress?.advanced(by:first),count,x,radius,line,mass,v.x,v.y,rise,weight)
      }

    }
    surface.kick(x:x,radius:radius,velocity:SIMD2(0,rise*0.9),sustained:true)
  }

  private func unit() -> Float {
    rng ^= rng >> 12
    rng ^= rng << 25
    rng ^= rng >> 27
    return Float((rng &* 2_685_821_657_736_338_717) >> 40) / Float(1 << 24)
  }
  private func range(_ low: Float, _ high: Float) -> Float { low + (high - low) * unit() }
}
