import MetalKit
import QuartzCore

struct Uniforms {
  var viewSize: SIMD2<Float>
  var scale: Float
  var time: Float
  var columnWidth: Float
  var columnCount: Int32 = 0
  var pileTop: Float = 0
  var occluderCount: Int32 = 0
  var origin: SIMD2<Float> = .zero
  var pileBottom: Float = 0
  /// One while leaves fall instead of snow.
  var autumn: Float = 0
  var light = SIMD4<Float>(1, 1, 1, 1)
  var shadowTint = SIMD4<Float>(0, 0, 0, 0)
  var rim = SIMD4<Float>(0, 0, 0, 0)
  /// How far everything is jolted: x and y. For a pile, z is how far along its window its snow has drifted.
  var shake = SIMD4<Float>(0, 0, 0, 0)
}

enum RendererError: Error {
  case unavailable
}

/// A live scene and its outgoing predecessors overlap until their actual particles and piles decay.
final class EffectScene {
  let effect: WeatherEffect
  let dropsBehindWindows: Bool
  let snow: SnowSceneRenderer
  let weather: WeatherRenderer
  private(set) var retiring = false
  var hasContent: Bool {
    snow.simulation.hasSnow || snow.simulation.spriteCount > 0 || weather.simulation.hasContent
  }
  var isEmpty: Bool { snow.simulation.isEmpty && weather.simulation.isEmpty }

  init(
    effect: WeatherEffect, device: MTLDevice, queue: MTLCommandQueue, format: MTLPixelFormat,
    simulation: SnowSimulation, reusing previous: EffectScene? = nil, dropsBehindWindows: Bool = false
  ) throws {
    self.effect = effect
    self.dropsBehindWindows = dropsBehindWindows && (effect.usesSnowSimulation || effect.hasWater || effect == .hail || effect == .clouds)
    snow = try SnowSceneRenderer(
      device: device, queue: queue, format: format, simulation: simulation, reusing: previous?.snow)
    weather = try WeatherRenderer(
      device: device, format: format, size: SIMD2(simulation.width, simulation.height),
      reusing: previous?.weather)
    simulation.botanicalStyle = effect.botanicalStyle
    simulation.autumn = effect.botanicalStyle > 0
    weather.setEffect(effect)
    weather.particlesBehindWindows = self.dropsBehindWindows
  }
  func retire() {
    retiring = true
    snow.simulation.retire()
    weather.simulation.retire()
  }
  func stopEmission() {
    retiring = true
    snow.simulation.stopEmission(); weather.simulation.stopEmission()
  }
  func resume() {
    retiring = false
    snow.simulation.resume()
    weather.simulation.resume()
  }
}

final class Renderer: NSObject, MTKViewDelegate {
  /// MetalKit can deliver an already queued timer callback after being paused.
  /// A linked layer may only consume drawables supplied by CAMetalDisplayLink.
  weak var displayLinkedView: MTKView?
  private(set) var birthsBehindWindows = false
  func setBirthDepth(behind: Bool, calm: Bool) {
    guard behind != birthsBehindWindows else { return }
    birthsBehindWindows = behind
    setScene(weather.scene, calm: calm)
  }
  var optimizesHiddenLiquid=true
  var foregroundWindow: CGRect?
  var cursorLocation: () -> SIMD2<Float> = { SIMD2(-10_000, -10_000) }
  var windowSurfaces: (CFTimeInterval) -> WindowUpdate? = { _ in nil }
  var sceneLight:
    (CFTimeInterval) -> (
      light: SIMD3<Float>, shadowTint: SIMD4<Float>, rim: SIMD4<Float>
    ) = { _ in (SIMD3(repeating: 1), .zero, .zero) }
  var prepareReflection: (MTLCommandBuffer) -> Double? = { _ in nil }
  var nativeFrameRate = 60
  var budget = PowerBudget.full
  private let activity = FrameActivity()
  private let airflow = WindField()
  private var coverFrames: [SIMD4<Float>] = []
  private var coverIDs: [UInt32] = []
  private var frostBirths: [UInt32: Double] = [:]
  private var decorationFade=WindowDecorationFade()
  private var departingIDs=Set<UInt32>()
  @discardableResult func setDepartingWindows(_ ids:Set<UInt32>,now:Double)->Bool {
    let changed=ids != departingIDs
    let returned=departingIDs.subtracting(ids).intersection(coverIDs)
    if !returned.isEmpty {decorationFade.update(frames:coverFrames,ids:coverIDs,now:now)}
    decorationFade.depart(ids,now:now);departingIDs=ids;return changed
  }
  private var frostState = FrostState()
  private var heatState = HeatState()
  private var heat: SurfaceHeat?
  private var heatUnavailable = false
  private var frost: WindowFrost?
  private var frostUnavailable = false
  private var frostDock: WindowSurface?
  var frostAmount: Float { frostState.amount }
  var heatAmount: Float { heatState.amount }
  var hasHeat: Bool { heatState.amount > 0.003 }
  private var heatSourceArrived: Double = 0
  var heatBackground: MTLTexture? {
    didSet { if oldValue == nil && heatBackground != nil { heatSourceArrived = CACurrentMediaTime() } }
  }
  private var heatSourceBlend: Float {
    let t = Float(min(1,max(0,(CACurrentMediaTime()-heatSourceArrived)/0.6)))
    return t*t*(3-2*t)
  }
  var hasStaticFrost: Bool {
    frostState.amount > 0.001 && heatState.amount == 0 && !heatState.isRecovering && scenes.allSatisfy(\.isEmpty)
      && frostState.isSettled(temperature: intensity == .off ? nil : weather.scene.surfaceTemperature)
  }
  var holdStaticFrame: () -> Void = {}
  var fogCaptureTime: Double?
  var presentationFrameRate: Int { budget == .saver ? min(60,nativeFrameRate):nativeFrameRate }
  func desktopMoved(now: CFTimeInterval) { activity.wake(now: now) }
  var rest: () -> Void = {}
  var dockOverlay: DockOverlay?
  var backgroundFogOverlay: DockOverlay?
  private var backgroundDrawn = false
  var accumulatesOnWindows = true
  var simulation: SnowSimulation { current.snow.simulation }
  var hasDockDeposition: Bool {
    scenes.contains {
      ($0.snow.simulation.accumulates && ($0.effect.usesSnowSimulation || $0.snow.simulation.hasSnow))
        || ($0.weather.simulation.accumulates && $0.effect.hasWater)
    } || frostAmount > 0
  }
  var weather: WeatherSimulation { current.weather.simulation }
  var effect: WeatherEffect { current.effect }
  var hasContent: Bool { frostState.amount > 0.001 || heatState.amount > 0.001 || scenes.contains { $0.hasContent } }
  var hasWater: Bool {
    scenes.contains {
      $0.weather.simulation.effect.hasWater && $0.weather.simulation.ownsWater
        && $0.weather.simulation.water.contains { $0.top > 0.15 && !$0.isOccluded }
    }
  }
  func reflectionRegions(now: Double) -> [CGRect]? {
    if activity.isActive(now:now) { return nil }
    return scenes.flatMap { scene in scene.weather.simulation.water.compactMap { pool in
      guard scene.weather.simulation.ownsWater,pool.top>0.15,!pool.isOccluded else { return nil }
      let h=simulation.height,y=pool.origin.y+pool.top
      let reach=min(420,max(24,h-y))
      return CGRect(x:CGFloat(pool.origin.x-64),y:CGFloat(h-y-reach-16),
        width:CGFloat(pool.width+128),height:CGFloat(reach+180))
    }}
  }
  var fogAmount: Float { scenes.reduce(0) { max($0, $1.weather.simulation.fogAmount) } }
  var hasFog: Bool { fogAmount > 0.003 }
  var fogBloomTexture: MTLTexture?
  var fogWallpaperTexture: MTLTexture?
  var fogBloomRect = SIMD4<Float>(0, 0, 1, 1)
  private var fogBloom: FogBloom?
  private var bloomUnavailable = false
  var contentTop: Float = .greatestFiniteMagnitude {
    didSet { for scene in scenes { scene.weather.contentTop = contentTop } }
  }
  var reflectionRect = SIMD4<Float>(0, 0, 1, 1) {
    didSet {
      if reflectionRect != oldValue {
        for scene in scenes {
          scene.weather.reflectionRect = reflectionRect
        }
      }
    }
  }
  var reflection: MTLTexture? {
    didSet {
      if reflection !== oldValue { for scene in scenes { scene.weather.reflection = reflection } }
    }
  }
  private(set) var current: EffectScene
  private(set) var retiring: [EffectScene] = []
  private var scenes: [EffectScene] = [] {
    didSet {
      // Wildlife (including existing flocks and firefly trails) yields as a
      // whole while a desktop window is maximized. Preserve its simulation.
      for scene in scenes { scene.weather.quietForeground = birthsBehindWindows }
      for scene in scenes {scene.weather.simulation.soundEvent=soundEvent}
    }
  }
  private(set) var overlays: [EffectScene] = []
  var soundEvent: (EffectSoundEvent)->Void = {_ in} {
    didSet {for scene in scenes {scene.weather.simulation.soundEvent=soundEvent}}
  }
  private var intensity = Snowfall.steady
  private let device: MTLDevice
  private let queue: MTLCommandQueue
  private let format: MTLPixelFormat
  private let semaphore: DispatchSemaphore
  private var lastTime: CFTimeInterval = 0
  private let profiling = CommandLine.arguments.contains("--profile-visible-storm") || CommandLine.arguments.contains("--profile-visible-fog") || CommandLine.arguments.contains("--profile-visible-immersive")
  private(set) var profileInput: Double = 0
  private(set) var profileSimulation: Double = 0
  private(set) var profileEncode: Double = 0
  private let profileGPU = RenderGPUProfile()
  var profileGPUTime: Double { profileGPU.total }

  private var lastWindows: WindowUpdate?
  private var dockDrawn = false
  private var ambient: (light: SIMD3<Float>, shadowTint: SIMD4<Float>, rim: SIMD4<Float>) = (
    SIMD3(repeating: 1), .zero, .zero
  )
  private var pointer = SIMD2<Float>(-10_000, -10_000)
  private let epoch = CACurrentMediaTime()

  init(device: MTLDevice, pixelFormat: MTLPixelFormat, simulation: SnowSimulation,
    inFlight: DispatchSemaphore = DispatchSemaphore(value: 2)) throws {
    guard let queue = device.makeCommandQueue() else { throw RendererError.unavailable }
    self.device = device
    self.queue = queue
    semaphore = inFlight
    format = pixelFormat
    current = try EffectScene(
      effect: .snow, device: device, queue: queue, format: pixelFormat, simulation: simulation)
    scenes = [current]
    // Compile before presentation starts, so the first fog/bloom frame does
    // not pay for Metal library/pipeline creation on the display callback.
    do { fogBloom = try FogBloom(device: device, format: pixelFormat) }
    catch { bloomUnavailable = true }
    super.init()
  }

  func setEffect(_ effect: WeatherEffect, calm: Bool) {
    let background = birthsBehindWindows && (effect.usesSnowSimulation || effect.hasWater || effect == .hail || effect == .clouds)
    guard effect != current.effect || background != current.dropsBehindWindows else { return }
    let previous = current
    let changingDepth = effect == previous.effect
    if !changingDepth {
      for scene in retiring where scene.effect == previous.effect { scene.retire() }
    }
    let next: EffectScene
    if let index = retiring.firstIndex(where: { $0.effect == effect && $0.dropsBehindWindows == background }) {
      next = retiring.remove(at: index)
      next.resume()
    } else {
      let old = simulation
      let snow = SnowSimulation(
        width: old.width, height: old.height,
        snowfall: effect.usesSnowSimulation ? old.snowfall : .off)
      snow.autumn = effect == .leaves
      snow.accumulates = old.accumulates
      snow.thaws = old.thaws
      snow.weatherWind = old.weatherWind
      snow.density = old.density
      snow.walls = old.walls
      snow.windowFrames = old.windowFrames
      snow.snowfallHeld = old.snowfallHeld
      snow.snowfallReleased = old.snowfallReleased
      snow.stirred = old.stirred
      do {
        next = try EffectScene(
          effect: effect, device: device, queue: queue, format: format, simulation: snow,
          reusing: previous, dropsBehindWindows: background)
      } catch {
        NSLog("Aeolian: scene setup failed: \(error)")
        return
      }
      next.weather.simulation.accumulates = weather.accumulates
      next.weather.simulation.evaporates = weather.evaporates
      next.weather.simulation.wind = weather.wind
      next.weather.simulation.density = weather.density
      next.weather.simulation.intensity = weather.intensity
      next.weather.simulation.reducedMotion = calm
      if changingDepth { next.weather.simulation.startAtScreenTop() }
    }
    if effect.hasWater,
      let donor = ([previous] + retiring).first(where: {
        $0.weather.simulation.ownsWater && $0.effect.hasWater
          && !$0.weather.simulation.water.isEmpty
      }), donor !== next
    {
      next.weather.simulation.adoptWater(from: donor.weather.simulation)
    }
    if previous.hasContent {
      if changingDepth { previous.stopEmission() } else { previous.retire() }
      retiring.append(previous)
    }
    if changingDepth { next.weather.inheritEntrance(from: previous.weather) }
    current = next
    activity.wake(now: CACurrentMediaTime())
    scenes = retiring + [current] + overlays
    let waterScenes = scenes.filter { $0.effect.hasWater }
    if let owner = waterScenes.first(where: { $0.weather.simulation.ownsWater })
      ?? waterScenes.first
    {
      owner.weather.simulation.retainWaterOwnership()
      for other in waterScenes where other !== owner {
        other.weather.simulation.followWater(of: owner.weather.simulation)
      }
    }
    next.weather.contentTop = contentTop
    next.weather.reflection = reflection
    next.weather.reflectionRect = reflectionRect
    if let lastWindows { updateWindows(lastWindows, onWindows: accumulatesOnWindows) }
    resetClock()
  }

  func setScene(_ description: WeatherScene, calm: Bool) {
    let previous = current
    setEffect(description.primary, calm: calm)
    weather.scene = description
    if current !== previous {
      current.weather.inheritSky(from: previous.weather)
    }
    let wanted = [description.stacked, description.wildlife,
      description.fog > 0 && description.primary != .mist ? WeatherEffect.mist : nil,
      (description.celebration != nil || description.fireworks) && description.primary != .fireworks ? .fireworks : nil].compactMap { $0 }
    func needsReplacement(_ scene: EffectScene) -> Bool {
      !wanted.contains(scene.effect) || scene.dropsBehindWindows != (birthsBehindWindows && (scene.effect.usesSnowSimulation || scene.effect == .clouds))
    }
    for outgoing in overlays where needsReplacement(outgoing) {
      if outgoing.hasContent {
        if wanted.contains(outgoing.effect) { outgoing.stopEmission() } else { outgoing.retire() }
        retiring.append(outgoing)
      }
    }
    overlays.removeAll(where: needsReplacement)
    for effect in wanted where !overlays.contains(where: { $0.effect == effect }) {
      let next: EffectScene
      let background = birthsBehindWindows && (effect.usesSnowSimulation || effect == .clouds)
      if let index = retiring.firstIndex(where: { $0.effect == effect && $0.dropsBehindWindows == background }) {
        next = retiring.remove(at: index)
        next.resume()
      } else {
        let snow = SnowSimulation(
          width: simulation.width, height: simulation.height, snowfall: .off)
        snow.accumulates = simulation.accumulates
        snow.thaws = simulation.thaws
        snow.density = simulation.density
        snow.walls = simulation.walls
        snow.windowFrames = simulation.windowFrames
        do {
          next = try EffectScene(
            effect: effect, device: device, queue: queue, format: format, simulation: snow,
            reusing: current, dropsBehindWindows: background)
        } catch {
          NSLog("Aeolian: overlay setup failed: \(error)")
          continue
        }
      }
      overlays.append(next)
    }
    scenes = retiring + [current] + overlays
    for overlay in overlays {
      var layer = WeatherScene(primary: overlay.effect)
      layer.dynamics = description.dynamics
      layer.manualTemperature = description.manualTemperature
      layer.strength = overlay.effect == .mist ? description.fog : description.overlayStrength
      layer.fog = overlay.effect == .mist ? description.fog : 0
      layer.includesSky = false
      layer.celebration = overlay.effect == .fireworks ? description.celebration : nil
      layer.fireworkMode = description.fireworkMode
      overlay.weather.simulation.scene = layer
      overlay.weather.simulation.density = weather.density
      overlay.weather.simulation.reducedMotion = calm
      overlay.weather.contentTop = contentTop
    }
    setIntensity(intensity)
    if let lastWindows { updateWindows(lastWindows, onWindows: accumulatesOnWindows) }
  }

  func configureLayers(_ change: (SnowSimulation, WeatherSimulation) -> Void) {
    for scene in scenes { change(scene.snow.simulation, scene.weather.simulation) }
  }

  func setIntensity(_ intensity: Snowfall) {
    self.intensity = intensity
    simulation.snowfall =
      effect.usesSnowSimulation
      ? (weather.scene.dynamics != nil && intensity != .off ? .steady : intensity) : .off
    weather.intensity = intensity
    for overlay in overlays {
      overlay.snow.simulation.snowfall =
        overlay.effect.usesSnowSimulation
        ? (weather.scene.dynamics != nil && intensity != .off ? .steady : intensity) : .off
      overlay.weather.simulation.intensity = overlay.effect.usesSnowSimulation ? .off : intensity
    }
  }
  func updateWindows(_ update: WindowUpdate, onWindows: Bool) {
    lastWindows = update
    accumulatesOnWindows = onWindows
    frostDock = update.surfaces.first(where: \.isDock)
    for scene in scenes {
      scene.snow.simulation.updateWindows(
        onWindows ? update.surfaces : [], interval: update.interval, parked: update.parked,
        elsewhere: update.elsewhere, sliding: update.sliding)
      scene.weather.simulation.updateWindows(
        update.surfaces, onWindows: onWindows, interval: update.interval, sliding: update.sliding,
        elsewhere: update.elsewhere)
      if update.slideVelocity != 0 {
        scene.snow.simulation.spaceSlid(velocity: update.slideVelocity)
      }
    }
  }
  func setCoverFrames(_ frames: [SIMD4<Float>], ids: [UInt32] = []) {
    let now = CACurrentMediaTime()
    decorationFade.update(frames:frames,ids:ids,now:now)
    frostBirths = Dictionary(uniqueKeysWithValues: decorationFade.snapshot(now:now).ids.map { ($0, frostBirths[$0] ?? now) })
    coverFrames = frames
    coverIDs = ids
    for scene in scenes {
      scene.snow.simulation.windowFrames = frames
      scene.weather.windowOccluders = Array(frames.prefix(128))
    }
  }
  func resize(_ size: SIMD2<Float>) {
    for scene in scenes {
      scene.snow.simulation.resize(width: size.x, height: size.y)
      scene.weather.simulation.resize(size)
    }
  }
  func clear(direction: Float, calm: Bool) {
    frostState.clear()
    heatState.clear()
    for scene in scenes {
      if scene.effect.usesSnowSimulation || scene.snow.simulation.hasSnow
        || scene.snow.simulation.spriteCount > 0
      {
        scene.snow.simulation.blowAway(direction: direction, calm: calm)
      }
      scene.weather.simulation.clear()
    }
  }
  func spaceChanged() { for scene in scenes { scene.snow.simulation.spaceChanged() } }
  func resetClock() {
    lastTime = 0
    activity.resetCursor()
    for scene in scenes { scene.weather.simulation.resetCursor() }
  }
  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

  static func fitDrawable(of view: MTKView) { resize(view, to: view.bounds.size) }
  private static func resize(_ view: MTKView, to size: CGSize) {
    view.drawableSize = size
    (view.layer as? CAMetalLayer)?.drawableSize = size
  }
  func releaseFrames(of view: MTKView) {
    fogBloom?.reset()
    for scene in scenes {
      scene.weather.releaseBuffers()
      scene.snow.releaseBuffers()
    }
  }
  /// A linked layer must only use drawables delivered by its display clock,
  /// including the final transparent frame before setup, sleep or rest.
  func clearForPause(in view: MTKView, drawable: CAMetalDrawable) {
    guard let command = queue.makeCommandBuffer() else { return }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
    command.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
    clearDock(into: command)
    clearBackground(into: command)
    command.present(drawable)
    command.commit()
    Self.resize(view, to: CGSize(width: 1, height: 1))
  }
  private func clearBackground(into command: MTLCommandBuffer) {
    guard backgroundDrawn, let frame = backgroundFogOverlay?.emptyFrame(),
      let encoder = command.makeRenderCommandEncoder(descriptor: frame.pass) else { return }
    encoder.endEncoding(); command.present(frame.drawable); backgroundDrawn = false
  }
  private func clearDock(into command: MTLCommandBuffer) {
    guard let frame = dockOverlay?.emptyFrame(),
      let encoder = command.makeRenderCommandEncoder(descriptor: frame.pass)
    else { return }
    encoder.endEncoding()
    command.present(frame.drawable)
    dockDrawn = false
  }

  func draw(in view: MTKView) {
    draw(in: view, providedDrawable: nil)
  }

  @discardableResult func draw(in view: MTKView, providedDrawable: CAMetalDrawable?) -> Bool {
    guard providedDrawable != nil || view !== displayLinkedView else { return false }
    // If another app is occupying the GPU, do not run capture/input/physics for
    // a frame that cannot be submitted. The next drawable integrates elapsed
    // time and the swept cursor normally; AppKit never waits on the GPU.
    guard semaphore.wait(timeout: .now()) == .success else { return false }
    var submitted = false
    defer { if !submitted { semaphore.signal() } }
    #if DEBUG
      if DebugMetrics.enabled { DebugMetrics.frames += 1 }
    #endif
    #if DEBUG
      var measured = DebugMetrics.begin()
    #endif
    let now = CACurrentMediaTime()
    if let update = windowSurfaces(now) { updateWindows(update, onWindows: accumulatesOnWindows) }
    #if DEBUG
      measured = DebugMetrics.end("windows", since: measured)
    #endif
    pointer = cursorLocation()
    activity.observeCursor(pointer, size: SIMD2(simulation.width, simulation.height), now: now)
    ambient = sceneLight(now)
    let profileInputEnd = profiling ? CACurrentMediaTime() : 0
    if profiling { profileInput += profileInputEnd - now }
    #if DEBUG
      measured = DebugMetrics.end("capture_input", since: measured)
    #endif
    // Presentation and every visible simulation follow this display. Desktop
    // capture can rest independently without freezing the weather itself.
    if view.preferredFramesPerSecond != presentationFrameRate {
      view.preferredFramesPerSecond = presentationFrameRate
    }
    #if DEBUG
      if DebugMetrics.enabled {
        DebugMetrics.pacing =
          "active:\(activity.isActive(now: now)) reason:\(activity.lastReason) screenshots:cached present:\(presentationFrameRate)"
      }
    #endif
    let dt = lastTime > 0 ? Float(min(now - lastTime, 0.05)) : 1 / Float(nativeFrameRate)
    lastTime = now
    step(dt: dt, cursor: pointer, now: now)
    let profileSimulationEnd = profiling ? CACurrentMediaTime() : 0
    if profiling { profileSimulation += profileSimulationEnd - profileInputEnd }
    if current.isEmpty && retiring.isEmpty && overlays.allSatisfy(\.isEmpty)
      && frostState.amount == 0 && !frostState.isRecovering && heatState.amount == 0 && !heatState.isRecovering {
      rest()
      return false
    }
    #if DEBUG
      measured = DebugMetrics.end("simulation", since: measured)
    #endif
    guard let command = queue.makeCommandBuffer() else {
      return false
    }
    let pass: MTLRenderPassDescriptor, drawable: CAMetalDrawable
    if let providedDrawable {
      drawable = providedDrawable
      pass = MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture = drawable.texture
      pass.colorAttachments[0].loadAction = .clear
      pass.colorAttachments[0].storeAction = .store
      pass.colorAttachments[0].clearColor = view.clearColor
    } else {
      guard let nextPass = view.currentRenderPassDescriptor, let nextDrawable = view.currentDrawable else {
        return false
      }
      pass = nextPass; drawable = nextDrawable
    }
    if let stamp = prepareReflection(command) { fogCaptureTime = stamp }
    encode(
      into: command, pass: pass, scale: Float(view.drawableSize.width / max(1, view.bounds.width)),
      time: Float((now - epoch).truncatingRemainder(dividingBy: 1000)))
    command.present(drawable)
    let gpuProfile = profiling ? profileGPU : nil
    command.addCompletedHandler { [semaphore] finished in
      gpuProfile?.record(finished.gpuEndTime - finished.gpuStartTime)
      #if DEBUG
        DebugMetrics.recordGPU(seconds: finished.gpuEndTime - finished.gpuStartTime)
      #endif
      semaphore.signal()
    }
    submitted = true
    command.commit()
    if hasStaticFrost && !activity.isActive(now: now) && !decorationFade.isFading(now:now)
      && frostBirths.values.allSatisfy({ now-$0 >= 1.2 }) { holdStaticFrame() }
    if profiling { profileEncode += CACurrentMediaTime() - profileSimulationEnd }
    #if DEBUG
      _ = DebugMetrics.end("encode_submit", since: measured)
    #endif
    return true
  }

  /// Shared native-rate step, also used for isolated simulation and rendering measurements.
  func step(dt: Float, cursor: SIMD2<Float>, now: Double) {
    let temperature = intensity == .off ? nil : weather.scene.surfaceTemperature
    frostState.step(temperature: temperature, dt: dt)
    heatState.step(temperature: temperature, dt: dt, permitted: weather.scene.permitsHeat)
    let climate = weather.dynamics ?? weather.scene.dynamics
    let fieldWind=climate?.wind(at:weather.elapsed) ?? weather.wind
    let hasAirflow=climate != nil || abs(fieldWind)>0.01
    if hasAirflow {
      airflow.update(size:weather.size,windows:coverFrames,wind:fieldWind,
        turbulence:climate?.turbulence ?? abs(fieldWind)*0.12,time:now)
    }
    let contact=cursor+SIMD2<Float>(4,-8)
    let overWindow=coverFrames.contains {contact.x>$0.x && contact.x<$0.z && contact.y>$0.y && contact.y<$0.w}
    for scene in scenes {
      // A physical brush spans both sides of the Dock and window edges.
      // Pause that interaction across this display while its work area is covered.
      let enabled = !birthsBehindWindows && !(overWindow && scene.dropsBehindWindows)
      scene.weather.simulation.couplingOccluders=optimizesHiddenLiquid && scene.dropsBehindWindows ? coverFrames:[]
      scene.weather.simulation.setCursorEnabled(enabled)
      scene.snow.simulation.setCursorEnabled(enabled)
    }
    // Step water first, then let every drifting layer collide with the same live or drying puddles.
    for scene in scenes {
      scene.weather.simulation.airflow = hasAirflow ? airflow : nil
      scene.weather.simulation.step(dt: dt, cursor: cursor)
    }
    let blasts=scenes.flatMap { $0.weather.simulation.takeFireworkImpulses() }
    for blast in blasts {
      for scene in scenes {
        scene.weather.simulation.applyFireworkImpulse(blast)
        scene.snow.simulation.applyFireworkImpulse(blast)
      }
    }
    let pools = scenes.filter { $0.effect.hasWater && $0.weather.simulation.ownsWater }
      .flatMap { $0.weather.simulation.water }
    for scene in scenes {
      scene.snow.simulation.waterSurfaces = pools
      scene.snow.simulation.airflow = hasAirflow ? airflow : nil
      scene.weather.simulation.airflow = hasAirflow ? airflow : nil
      let snow = scene.snow.simulation
      let weather = scene.weather.simulation
      if let dynamics = weather.dynamics ?? weather.scene.dynamics {
        snow.weatherWind = dynamics.wind(at: weather.elapsed)
        snow.weatherStrength =
          scene.effect == .snow ? dynamics.precipitationStrength : weather.scene.strength
        snow.meltScale = scene.effect == .snow ? max(0.15, min(3, (dynamics.feelsLike + 3) / 8)) : 1
      } else {
        snow.weatherStrength = 1
        snow.meltScale = 1
      }
      if scene.effect.usesSnowSimulation || scene.snow.simulation.spriteCount > 0
        || scene.snow.simulation.hasSnow
      {
        _ = scene.snow.simulation.step(dt: dt, cursor: cursor)
      }
    }
    let outgoingCount = retiring.count
    retiring.removeAll { $0.isEmpty }
    if outgoingCount != retiring.count { scenes = retiring + [current] + overlays }
  }

  /// One shared pass draws water and atmosphere at the display's native rate.
  func encode(
    into command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, scale: Float, time: Float,
    backgroundPass: MTLRenderPassDescriptor? = nil
  ) {
    let layers = scenes
    // A temporarily unavailable background drawable must never reroute glow
    // into the foreground and filter the user's desktop objects.
    let separatesBackground = backgroundFogOverlay != nil || backgroundPass != nil
    for scene in layers { scene.weather.prepare(light: ambient.light, command: command) }
    var scenePass = pass
    var blooming = false
    let needsScene = !separatesBackground || layers.contains {
      $0.weather.hasForegroundContent || $0.snow.simulation.spriteCount > 0 || $0.snow.simulation.hasSnow
    } || frostState.amount > 0.001 || heatState.amount > 0.001
    if hasFog, fogBloomTexture != nil, !bloomUnavailable,
      let target = pass.colorAttachments[0].texture {
      if fogBloom == nil {
        do { fogBloom = try FogBloom(device: device, format: format) }
        catch { bloomUnavailable = true }
      }
      if let intermediate = fogBloom?.scenePass(for: target, includesScene: needsScene) {
        if needsScene { scenePass = intermediate }
        blooming = true
      }
    } else {
      fogBloom?.reset()
    }
    #if DEBUG
      if DebugMetrics.enabled { DebugMetrics.effectFrames += 1 }
    #endif
    guard let encoder = command.makeRenderCommandEncoder(descriptor: scenePass) else { return }
    if let target = pass.colorAttachments[0].texture {
      clip(encoder, width: target.width, height: target.height)
    }
    let decoration=decorationFade.snapshot(now:CACurrentMediaTime())
    if frostState.amount > 0.001 {
      if frost == nil && !frostUnavailable {
        do { frost = try WindowFrost(device: device, format: format) }
        catch { frostUnavailable = true; NSLog("Aeolian: frost unavailable: \(error)") }
      }
      frost?.encode(with: encoder, size: SIMD2(simulation.width, simulation.height),
        amount: frostState.amount, frames: decoration.frames, ids: decoration.ids,
        opacities: decoration.ids.enumerated().map { index,id in
          // A restored window can report its final rectangular bounds before
          // Genie has finished. Let frost form only after that presentation,
          // instead of drawing a floating outline around the animated window.
          let t = Float(min(1, max(0, (CACurrentMediaTime()-(frostBirths[id] ?? 0)-0.55)/0.65)))
          return t*t*(3-2*t)*decoration.opacities[index]
        })
    }
    if heatState.amount > 0.001 {
      if heat == nil && !heatUnavailable {
        do { heat = try SurfaceHeat(device: device, format: format) }
        catch { heatUnavailable = true; NSLog("Aeolian: heat unavailable: \(error)") }
      }
      let now = CACurrentMediaTime()
      heat?.encode(with: encoder, size: SIMD2(simulation.width, simulation.height), amount: heatState.amount,
        time: weather.reducedMotion ? 0 : time, frames: decoration.frames, ids: decoration.ids, occluders: coverFrames,
        opacities: decoration.ids.enumerated().map { index,id in
          let t = Float(min(1, max(0, (now-(frostBirths[id] ?? 0)-0.55)/0.65)))
          return t*t*(3-2*t)*decoration.opacities[index]
        }, background: heatBackground, sourceBlend: heatSourceBlend)
    }
    for scene in layers {
      scene.weather.encodeWater(with: encoder, includeGround: dockOverlay == nil)
    }
    drawAtmosphere(layers, with: encoder, scale: scale, time: time,
      placement: separatesBackground ? .foreground : .all)
    encoder.endEncoding()
    let hasBackground = layers.contains { $0.weather.hasBackgroundAtmosphere
      || ($0.dropsBehindWindows && ($0.snow.simulation.spriteCount > 0 || $0.snow.simulation.hasSnow)) }
    let backgroundFrame = hasBackground ? backgroundFogOverlay?.nextFrame(reaching: CGFloat(simulation.height)) : nil
    let nativeBackgroundPass = backgroundPass ?? backgroundFrame?.pass
    if let nativeBackgroundPass, let background = command.makeRenderCommandEncoder(descriptor: nativeBackgroundPass) {
      drawOnExposedDesktop(background, pass: nativeBackgroundPass) {
        for scene in layers {
          scene.weather.encodeAtmosphere(with: background, includeGround: true, placement: .nativeBackground)
          if scene.dropsBehindWindows { scene.snow.encodePrepared(with: background, includeGround: dockOverlay == nil) }
        }
      }
      background.endEncoding()
    }
    if blooming, let fogBloom, let fogBloomTexture {
      fogBloom.prepare(desktop: fogBloomTexture, rect: fogBloomRect,
        size: SIMD2(simulation.width, simulation.height), windows: decoration.frames, command: command,
        wallpaper: fogWallpaperTexture, windowIDs: decoration.ids, capturedAt: fogCaptureTime,
        opacities:decoration.opacities,
        geometrySynchronized: true)
      if needsScene, let output = command.makeRenderCommandEncoder(descriptor: pass) {
        if let target = pass.colorAttachments[0].texture {
          clip(output, width: target.width, height: target.height)
        }
        fogBloom.encode(with: output, size: SIMD2(simulation.width, simulation.height),
          amount: fogAmount, windows: coverFrames, contents: separatesBackground ? .scene : .combined)
        output.endEncoding()
      }
      if let nativeBackgroundPass {
        nativeBackgroundPass.colorAttachments[0].loadAction = .load
        if let glow = command.makeRenderCommandEncoder(descriptor: nativeBackgroundPass) {
          drawOnExposedDesktop(glow, pass: nativeBackgroundPass) {
            fogBloom.encode(with: glow, size: SIMD2(simulation.width, simulation.height),
              amount: fogAmount, windows: [], contents: .light)
          }
          glow.endEncoding()
        }
      }
    }
    if let backgroundFrame { command.present(backgroundFrame.drawable); backgroundDrawn = true }
    else if !hasBackground { clearBackground(into: command) }
    encodeDock(layers, into: command, time: time)
  }
  // Scissor away the opaque interior before the GPU shades cloud, liquid and
  // particle fragments. Leave rounded corners and all exposed pixels intact.
  private func drawOnExposedDesktop(_ encoder: MTLRenderCommandEncoder, pass: MTLRenderPassDescriptor,
    draw: () -> Void) {
    guard let foregroundWindow, let texture = pass.colorAttachments[0].texture else { draw();return }
    let size = CGSize(width: Double(simulation.width), height: Double(simulation.height))
    let area = CGRect(origin: .zero, size: size)
    let hidden = foregroundWindow.insetBy(dx: 18, dy: 18).intersection(area)
    guard !hidden.isNull, !hidden.isEmpty else { draw();return }
    let sx = CGFloat(texture.width)/size.width, sy = CGFloat(texture.height)/size.height
    let left = Int(ceil(hidden.minX*sx)), right = Int(floor(hidden.maxX*sx))
    let top = Int(ceil((size.height-hidden.maxY)*sy)), bottom = Int(floor((size.height-hidden.minY)*sy))
    guard right > left, bottom > top else { draw();return }
    let bounds = [(0,0,texture.width,top), (0,bottom,texture.width,texture.height-bottom),
      (0,top,left,bottom-top), (right,top,texture.width-right,bottom-top)]
    for (x,y,width,height) in bounds where width > 0 && height > 0 {
      encoder.setScissorRect(MTLScissorRect(x:x,y:y,width:width,height:height))
      draw()
    }
  }
  private func encodeDock(_ layers: [EffectScene], into command: MTLCommandBuffer, time: Float) {
    if let dockOverlay {
      dockOverlay.setDetailedRendering(layers.contains { $0.weather.simulation.effect.hasWater })
      let effectsTop = layers.map { max(backgroundFogOverlay != nil && ($0.effect == .mist || $0.effect == .clouds) ? 0 : $0.weather.simulation.groundTop, $0.snow.groundTop) }.max() ?? 0
      let frostTop = frostState.amount > 0.001 ? frostDock.map { Float($0.frame.maxY) } ?? 0 : 0
      let heatTop = heatState.amount > 0.001 ? frostDock.map { Float($0.frame.maxY) + 52 } ?? 52 : 0
      let top = max(effectsTop, frostTop, heatTop)
      if top > 0.02, let frame = dockOverlay.nextFrame(reaching: CGFloat(top + 3)),
        let ground = command.makeRenderCommandEncoder(descriptor: frame.pass)
      {
        if let dock = frostDock, frostTop > 0 {
          let frame = dock.frame
          frost?.encode(with: ground, size: SIMD2(simulation.width, Float(dockOverlay.height)),
            amount: frostState.amount, frames: [SIMD4(Float(frame.minX), Float(frame.minY), Float(frame.maxX), Float(frame.maxY))],
            ids: [dock.id], radius: Float(dock.cornerRadius), protectsControls: false)
        }
        if heatTop > 0 {
          let frame = frostDock?.frame ?? CGRect(x: 0, y: -1, width: CGFloat(simulation.width), height: 1)
          heat?.encode(with: ground, size: SIMD2(simulation.width, Float(dockOverlay.height)), amount: heatState.amount,
            time: weather.reducedMotion ? 0 : time, frames: [SIMD4(Float(frame.minX), Float(frame.minY), Float(frame.maxX), Float(frame.maxY))],
            ids: [frostDock?.id ?? 0], occluders: coverFrames, background: heatBackground,
            screenSize: SIMD2(simulation.width,simulation.height), sourceBlend: heatSourceBlend)
        }
        for scene in layers {
          scene.weather.encodeGround(with: ground, height: Float(dockOverlay.height), nativeFogBackground: backgroundFogOverlay != nil)
          scene.snow.encodeGround(
            with: ground, height: Float(dockOverlay.height),
            scale: Float(frame.drawable.texture.width) / max(1, simulation.width))
        }
        ground.endEncoding()
        command.present(frame.drawable)
        dockDrawn = true
      } else if top <= 0.02 && dockDrawn {
        // Drawable starvation is a missed presentation, not an empty scene.
        // Retain the previous Dock frame until the next one is available.
        clearDock(into: command)
      }
    }
  }
  private func drawAtmosphere(
    _ layers: [EffectScene], with encoder: MTLRenderCommandEncoder, scale: Float, time: Float,
    placement: WeatherRenderer.AtmospherePlacement = .all
  ) {
    for scene in layers {
      scene.weather.encodeAtmosphere(with: encoder, includeGround: dockOverlay == nil, placement: placement)
      if scene.effect.usesSnowSimulation || scene.snow.simulation.hasSnow
        || scene.snow.simulation.spriteCount > 0
      {
        scene.snow.encode(
          with: encoder, ambient: ambient, scale: scale, time: time,
          includeGround: dockOverlay == nil,
          drawContent: placement == .all || !scene.dropsBehindWindows)
      }
    }
  }
  private func clip(_ encoder: MTLRenderCommandEncoder, width: Int, height: Int) {
    let top = min(simulation.height, max(0, contentTop))
    let inset = min(
      height - 1,
      max(0, Int(ceil((simulation.height - top) / max(1, simulation.height) * Float(height)))))
    encoder.setScissorRect(MTLScissorRect(x: 0, y: inset, width: width, height: height - inset))
  }
}

/// Used only by the explicit rendering diagnostics. GPU callbacks run outside
/// the AppKit display thread.
private final class RenderGPUProfile: @unchecked Sendable {
  private let lock = NSLock()
  private var seconds: Double = 0
  var total: Double { lock.withLock { seconds } }
  func record(_ duration: Double) {
    guard duration.isFinite, duration >= 0 else { return }
    lock.withLock { seconds += duration }
  }
}
