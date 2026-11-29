import AppKit
import MetalKit

/// The snow on one display: its overlay window, simulation and renderer, the windows tracked on it and its light.
final class ScreenSnow {
  let displayID: CGDirectDisplayID
  private(set) var window: OverlayWindow
  let dock: DockOverlay
  let backgroundFog: DockOverlay
  private var panelFrames: [CGRect] = []
  var simulation: SnowSimulation { renderer.simulation }
  private let view: MTKView
  private let surface: OverlaySurfaceView
  private var frameClock: NativeFrameClock?
  private var renderingPaused: Bool {
    get { frameClock?.isPaused ?? view.isPaused }
    set { if let frameClock { frameClock.isPaused = newValue } else { view.isPaused = newValue } }
  }
  private var exiting = false
  private let renderer: Renderer
  private let reflection: ScreenReflection
  private let dockCapture = DockShelfCapture()
  private var placementTimer: Timer?
  private var presentationTimer: Timer?
  private var nextPresentationCheck: CFTimeInterval = -.infinity
  private var presentation = DesktopPresentation()
  private var frozenFrameRevision = 0
  private var freezeCapturePending = false
  private var leftDesktopSpace = false
  private var checkingPresentation = false
  private var restoredVisibilityUntil: CFTimeInterval = -.infinity
  private var knownFullScreenSpaces: Set<UInt64>?
  private var effect = WeatherEffect.snow
  private var appliedScene: WeatherScene?
  private var appliedIntensity: Snowfall?
  private let tracker: WindowTracker
  private var geometryRevision: UInt64 = .max
  private let light = SceneLight()
  private var environmentTimer: Timer?
  private var wallpaperTimer: Timer?
  private let wallpaperFrames: WallpaperFrameSource
  private var wallpaperDepthEnabled = Preferences.wallpaperDepthEnabled
  private var wallpaperURL: URL?
  private var wallpaperRequest = 0
  private var wallpaperPending = false
  private var wallpaperCapture: Task<Void, Never>?
  private var wallpaperCaptureAt = -Double.infinity
  private var wallpaperCaptureNotBefore = -Double.infinity
  private var wallpaperSignature: WallpaperSignature?
  private var nativeDepthCache: [(signature: WallpaperSignature, depth: WallpaperDepth?)] = []
  private var usesCapturedWallpaper = false
  private var wallpaperWasFullScreen = false
  private var wallpaperNeedsRevalidation = false
  private var wallpaperMap: WallpaperDepth?
  private var wallpaperTexture: MTLTexture?
  private(set) var screen: NSScreen
  /// Awake and showing; at rest with nothing to draw, the view may still be paused.
  private var active = true
  var covered: Bool { presentation.hidden }
  var presentationSuspended: Bool { presentation.suspended }
  var desktopFrame: DesktopFramePresentation { presentation.frame }
  var retainsPresentationFrame: Bool { renderer.retainsPresentationFrame }
  var hasFrozenFrame: Bool { surface.frozenFrame != nil || dock.hasFrozenFrame || backgroundFog.hasFrozenFrame }
  var overFullScreen = false {
    didSet {
      guard overFullScreen != oldValue else { return }
      for overlay in overlayWindows { overlay.followDesktopSpace(!overFullScreen) }
      updatePlacement()
      checkCovered()
    }
  }
  private var overlayWindows: [OverlayWindow] { [window, dock.window, backgroundFog.window] }
  private let snowOnWindows: () -> Bool
  private let fullScreenSpaceShowing: (CGDirectDisplayID) -> Bool
  private var asleep = false
  var activityChanged: () -> Void = {}
  var givesWay: Bool { presentationSuspended }
  private var fadeEndsAt: CFTimeInterval = 0
  var fading: Bool { !presentationSuspended && CACurrentMediaTime() < fadeEndsAt }
  var autumn: Bool {
    get { simulation.autumn }
    set { simulation.autumn = newValue }
  }

  func setEffect(_ effect: WeatherEffect) {
    appliedScene = nil
    self.effect = effect
    renderer.setEffect(effect, calm: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    watchWallpaper()
    startPlacementWatcher()
    wake()
  }

  func setScene(_ scene: WeatherScene) {
    guard scene != appliedScene else { return }
    appliedScene = scene
    effect = scene.primary
    renderer.setScene(scene, calm: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    watchEnvironment()
    watchWallpaper()
    startPlacementWatcher()
    wake()
  }

  func setIntensity(_ intensity: Snowfall) {
    guard intensity != appliedIntensity else { return }
    appliedIntensity = intensity
    renderer.setIntensity(intensity)
    watchEnvironment()
    watchWallpaper()
    startPlacementWatcher()
    wake()
  }

  func setAccumulation(_ on: Bool) {
    renderer.configureLayers {
      $0.accumulates = on
      $1.accumulates = on
    }
    wake()
  }

  func setEvaporation(_ on: Bool) {
    renderer.configureLayers {
      $0.thaws = on
      $1.evaporates = on
    }
    wake()
  }

  func setWind(_ wind: Float, automatic:Bool=false) {
    renderer.configureLayers {
      $0.weatherWind = wind
      $1.wind = wind
      $1.manualWind = !automatic
    }
  }

  func accessibilityChanged() {
    renderer.configureLayers { _, weather in
      weather.reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
  }

  func setBehindWindows(_ behind: Bool) {
    window.behindWindows = behind
    dock.window.behindWindows = behind
    updatePlacement()
  }

  func setReflections(_ enabled: Bool) {
    reflection.enabled = enabled
    reflection.live = Preferences.liveReflections
    tracker.usesSnapshotReflections = enabled || reflection.fogBloomEnabled || reflection.heatRefractionEnabled
    if !enabled && !renderer.hasFog && !renderer.hasHeat {
      reflection.stop()
      renderer.reflection = nil
    }
  }

  func setFogBloom(_ enabled: Bool) {
    reflection.fogBloomEnabled = enabled
    tracker.usesSnapshotReflections = reflection.enabled || enabled || reflection.heatRefractionEnabled
    if !enabled {
      renderer.fogBloomTexture = nil
      if !renderer.hasWater && !renderer.hasHeat { reflection.stop() }
    }
    wake()
  }
  func setHeatRefraction(_ enabled: Bool) {
    reflection.heatRefractionEnabled = enabled
    tracker.usesSnapshotReflections = reflection.enabled || reflection.fogBloomEnabled || enabled
    if !enabled {
      renderer.heatBackground = nil
      if !renderer.hasWater && !renderer.hasFog { reflection.stop() }
    }
    wake()
  }

  var reflectionStatus: String {
    if effect.hasWater && !renderer.weather.water.contains(where: { $0.top > 0.15 }) {
      return "Reflections start when puddles form"
    }
    return reflection.status
  }

  var isCapturingReflections: Bool { reflection.isCapturing || dockCapture.isCapturing }
  var soundEvent:(EffectSoundEvent)->Void {
    get {renderer.soundEvent}
    set {renderer.soundEvent=newValue}
  }
  var frameCounts: (delivered: Int, presented: Int, geometryQueries: Int, cleared: Int) {
    (frameClock?.deliveredFrames ?? 0, frameClock?.presentedFrames ?? 0, tracker.queryCount,
      frameClock?.clearedFrames ?? 0)
  }
  var profileTimings: (input: Double, simulation: Double, encode: Double, particles: Int) {
    (renderer.profileInput, renderer.profileSimulation, renderer.profileEncode, renderer.weather.particleCount)
  }
  var profileGPUTime: Double { renderer.profileGPUTime }
  var profileWaterDepth: Float { renderer.weather.water.map(\.top).max() ?? 0 }
  func refreshCapturePermission() {
    wallpaperChanged()
    guard !reflection.isCapturing else { return }
    reflection.invalidate(); wake()
  }
  var reflectionsStoppedByUser: Bool { reflection.stoppedByUser }

  var hasContent: Bool {
    renderer.hasContent
  }
  var hasWallpaperDepth: Bool { renderer.wallpaperDepth != nil }

  /// Native background fog and the Dock strip can remain visible when the
  /// foreground layer is covered. A context menu must not stop all three.
  var hasVisibleLayer: Bool {
    // WindowServer can still report the old opacity during the reveal transaction.
    CACurrentMediaTime() < restoredVisibilityUntil
      || [window, dock.window, backgroundFog.window].contains { $0.occlusionState.contains(.visible) }
  }

  func clear(direction: Float, calm: Bool) {
    renderer.clear(direction: direction, calm: calm)
    wake()
  }

  init?(screen: NSScreen, device: MTLDevice, tracker: WindowTracker = WindowTracker(),
    fullScreenSpaceShowing: @escaping (CGDirectDisplayID) -> Bool = { Spaces.fullScreen(on: $0)?.showing ?? false },
    wallpaperFrames: WallpaperFrameSource = .desktop,
    snowOnWindows: @escaping () -> Bool) {
    guard let displayID = screen.displayID else { return nil }
    let simulation = SnowSimulation(
      width: Float(screen.frame.width),
      height: Float(screen.frame.height),
      snowfall: Preferences.snowfall
    )
    simulation.thaws = Preferences.meltSnow
    simulation.accumulates = Preferences.accumulate
    let renderer: Renderer
    do {
      renderer = try Renderer(device: device, pixelFormat: .bgra8Unorm, simulation: simulation)
    } catch {
      NSLog("Aeolian: Metal setup failed: \(error)")
      return nil
    }
    self.snowOnWindows = snowOnWindows
    self.fullScreenSpaceShowing = fullScreenSpaceShowing
    self.tracker = tracker
    self.wallpaperFrames = wallpaperFrames
    self.displayID = displayID
    self.screen = screen
    self.renderer = renderer
    reflection = ScreenReflection(device: device, displayID: displayID)
    reflection.enabled = Preferences.screenReflections
    reflection.live = Preferences.liveReflections
    reflection.fogBloomEnabled = Preferences.fogBloom
    reflection.heatRefractionEnabled = Preferences.heatRefraction
    renderer.weather.intensity = Preferences.snowfall
    renderer.weather.accumulates = Preferences.accumulate
    renderer.weather.evaporates = Preferences.meltSnow
    renderer.configureLayers { _, weather in
      weather.reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    let followsDesktop = !Preferences.showOverFullScreen
    window = OverlayWindow(screen: screen, followsDesktopSpace: followsDesktop)
    window.behindWindows = Preferences.behindWindows
    window.showsInScreenshots = Preferences.showInScreenshots
    overFullScreen = Preferences.showOverFullScreen
    // Keep the Dock's material below application windows from the outset.
    // Native occlusion follows zoom/restore continuously without moving or
    // clearing its deposits when a coverage threshold is crossed.
    dock = DockOverlay(screen: screen, device: device, level: OverlayWindow.desktopLevel, followsDesktopSpace: followsDesktop)
    dock.window.behindWindows = Preferences.behindWindows
    dock.window.showsInScreenshots = Preferences.showInScreenshots
    renderer.dockOverlay = dock
    backgroundFog = DockOverlay(screen: screen, device: device,
      level: OverlayWindow.desktopLevel, fixedSpace: false, followsDesktopSpace: followsDesktop)
    backgroundFog.window.showsInScreenshots = Preferences.showInScreenshots
    renderer.backgroundFogOverlay = backgroundFog
    view = Self.makeView(device: device, size: screen.frame.size)
    surface = OverlaySurfaceView(drawableView: view)
    dockCapture.failed = { [weak self] error in
      ScreenshotAccess.shared.invalidateIfDenied(error)
      self?.reflection.captureStopped(with: error)
    }
    tracker.usesSnapshotReflections = reflection.enabled || reflection.fogBloomEnabled || reflection.heatRefractionEnabled

    renderer.cursorLocation = { [unowned self] in
      let mouse = NSEvent.mouseLocation
      return SIMD2(Float(mouse.x - window.frame.minX), Float(mouse.y - window.frame.minY))
    }
    renderer.windowSurfaces = { [unowned self] now in
      // Behind the windows the snow still settles on them: what lies on a window's top edge is above it, in
      // plain view.
      if now >= nextPresentationCheck {
        checkCovered(now: now)
      }
      guard !presentationSuspended else { return nil }
      let onWindows = snowOnWindows()
      #if APP_STORE
      dockCapture.refresh(displayID: displayID, now: now,
        enabled: active && !asleep && !covered && onWindows && renderer.hasDockDeposition
          && !reflection.stoppedByUser)
      tracker.publicDockShelf = dockCapture.frame
      #endif
      let panels = AeolianPanelPresentation.visibleFrames.map { $0.offsetBy(dx: -self.screen.frame.minX, dy: -self.screen.frame.minY) }
      if panels != panelFrames { panelFrames = panels; updatePlacement() }
      let update = tracker.poll(now: now, eager: NSEvent.pressedMouseButtons != 0,
        frameInterval: (renderer.hasFog || renderer.hasWater) ? 1/Double(renderer.presentationFrameRate) : 1.0/62)
      if window.followsDesktopSpace && update?.sliding == true {
        // The native Space carries the whole scene. WindowServer's translated
        // rectangles must never be rendered into it a second time.
        presentation.hold(at: now, horizontal: true)
        checkCovered(now: now)
        return nil
      }
      let geometryChanged = geometryRevision != tracker.geometryRevision
      if tracker.fullScreenInView || update?.sliding == true || (window.followsDesktopSpace && geometryChanged) {
        checkCovered(now: now, verifyDesktopPosition: geometryChanged && window.followsDesktopSpace)
        if presentationSuspended { return nil }
      }
      renderer.setDepartingWindows(tracker.departingWindowIDs, now: now)
      renderer.setFrostHover(tracker.hoveredWindowControls(), now: now)
      if geometryChanged {
        updatePlacement()
        geometryRevision = tracker.geometryRevision
        renderer.desktopMoved(now: now)
      }
      renderer.accumulatesOnWindows = onWindows
      if geometryChanged {
        renderer.setCoverFrames(
          tracker.covers.map {
            SIMD4(Float($0.minX), Float($0.minY), Float($0.maxX), Float($0.maxY))
          }, ids: tracker.coverIDs)
      }
      return update
    }
    renderer.sceneLight = { [unowned self] now in
      guard !presentationSuspended else { return (light.light, light.shadowTint, light.rim) }
      light.update(screen: self.screen, now: now)
      renderer.reflection = reflection.update(
        screen: self.screen, now: now,
        active: (renderer.hasWater || renderer.hasFog || renderer.hasHeat) && active && !asleep && !covered,
        windows: tracker.reflectionWindows, water: renderer.hasWater, fog: renderer.hasFog,
        regions: renderer.reflectionRegions(now:now), heat: renderer.hasHeat)
      renderer.heatBackground = reflection.refractionTexture
      renderer.reflectionRect = reflection.waterRect
      renderer.fogCaptureTime = reflection.compositedAt ?? now
      renderer.fogBloomTexture = reflection.bloomTexture
      renderer.fogWallpaperTexture = reflection.wallpaperTexture
      renderer.fogBloomRect = reflection.bloomRect
      return (light.light, light.shadowTint, light.rim)
    }
    renderer.prepareReflection = { [unowned self] command in
      reflection.prepare(into: command)
      return reflection.compositedAt
    }
    renderer.rest = { [unowned self] in
      // An empty scene has no next draw callback to notice its last puddle dried.
      // End capture here as well, before pausing the display link.
      clearFrozenFrame()
      reflection.stop()
      renderer.heatBackground = nil
      renderer.reflection = nil
      renderer.fogBloomTexture = nil
      watchWallpaper()
      renderingPaused = true
      renderer.releaseFrames(of: view)
      if self.simulation.snowfall == .off && !hasContent {
        placementTimer?.invalidate()
        placementTimer = nil
      }
    }
    renderer.holdStaticFrame = { [unowned self] in
      // Native geometry notifications resume presentation before any movement.
      // Without them, retain the ordinary clock rather than risk a stale rim.
      guard WindowChanges.shared.available, active, !asleep, !presentationSuspended, !fading else { return }
      startPlacementWatcher()
      frameClock?.holdFrame()
    }
    self.simulation.stirred = { [unowned self] in wake() }
    renderer.nativeFrameRate = max(1, screen.maximumFramesPerSecond)
    view.preferredFramesPerSecond = renderer.nativeFrameRate
    measure()
    view.delegate = renderer
    window.contentView = surface
    frameClock = NativeFrameClock(view: view, renderer: renderer)
    window.orderFrontRegardless()
    checkCovered()
    startPlacementWatcher()
  }

  private func startPlacementWatcher() {
    guard simulation.snowfall != .off || hasContent else { return }
    guard placementTimer == nil,
      DisplayActivity(awake: !asleep, fullScreen: presentationSuspended, visible: false, fading: false)
        .pollsWindows
    else { return }
    let timer = Timer(timeInterval: 1.0/60, repeats: true) { [weak self] _ in
      guard let self, !asleep, !presentationSuspended, renderingPaused else { return }
      let now = CACurrentMediaTime()
      if now >= nextPresentationCheck { checkCovered(now: now) }
      guard !presentationSuspended, simulation.snowfall != .off || hasContent else { return }
      if let update = tracker.poll(now: now, eager: false) {
        if window.followsDesktopSpace && update.sliding { presentation.hold(at: now, horizontal: true) }
        let changed = window.followsDesktopSpace && geometryRevision != tracker.geometryRevision
        if tracker.fullScreenInView || update.sliding || changed {
          checkCovered(now: now, verifyDesktopPosition: changed)
        }
        if presentationSuspended { return }
        renderer.updateWindows(update, onWindows: snowOnWindows())
      }
      let departuresChanged = renderer.setDepartingWindows(tracker.departingWindowIDs, now: now)
      let hoverChanged = renderer.setFrostHover(tracker.hoveredWindowControls(), now: now)
      if departuresChanged || hoverChanged { wake() }
      if geometryRevision != tracker.geometryRevision {
        geometryRevision=tracker.geometryRevision
        renderer.setCoverFrames(tracker.covers.map{SIMD4(Float($0.minX),Float($0.minY),Float($0.maxX),Float($0.maxY))},ids:tracker.coverIDs)
        renderer.desktopMoved(now:CACurrentMediaTime())
        if renderer.frostAmount > 0.001 || renderer.hasFog || renderer.hasHeat {wake()}
      }
      updatePlacement()
    }
    timer.tolerance = 0.003
    RunLoop.main.add(timer, forMode: .common)
    placementTimer = timer
  }

  private func watchEnvironment() {
    guard renderer.hasLiveEnvironment, active, !asleep, appliedIntensity != .off else {
      environmentTimer?.invalidate()
      environmentTimer = nil
      return
    }
    guard environmentTimer == nil else { return }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      guard let self, renderingPaused, !asleep, !presentationSuspended else { return }
      renderer.advanceEnvironment(now: CACurrentMediaTime())
      if renderer.hasEnvironmentWork { wake() }
    }
    timer.tolerance = 0.14
    environmentTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func setWallpaperDepthEnabled(_ enabled: Bool) {
    guard wallpaperDepthEnabled != enabled else { return }
    wallpaperDepthEnabled = enabled
    if enabled {
      wallpaperChanged()
    } else {
      wallpaperTimer?.invalidate()
      wallpaperTimer = nil
      cancelWallpaperWork()
      wallpaperSignature = nil
      renderer.wallpaperDepth = nil
    }
    if hasContent { wake() }
  }

  private func watchWallpaper(immediately: Bool = false) {
    guard wallpaperDepthEnabled, active, !asleep, (appliedIntensity != .off || hasContent),
      effect != .none || renderer.hasLiveEnvironment || hasContent else {
      wallpaperTimer?.invalidate()
      wallpaperTimer = nil
      return
    }
    if wallpaperTimer == nil {
      let timer = Timer(timeInterval: 12, repeats: true) { [weak self] _ in self?.refreshWallpaperDepth() }
      timer.tolerance = 2
      wallpaperTimer = timer
      RunLoop.main.add(timer, forMode: .common)
      refreshWallpaperDepth()
    } else if immediately {
      refreshWallpaperDepth()
    }
  }

  func wallpaperChanged(after delay: CFTimeInterval = 0) {
    invalidateWallpaperFrame(after: delay)
    watchWallpaper(immediately: true)
  }

  private func cancelWallpaperWork() {
    wallpaperRequest += 1
    wallpaperPending = false
    wallpaperCapture?.cancel()
    wallpaperCapture = nil
    wallpaperCaptureAt = -.infinity
  }

  private func invalidateWallpaperFrame(after delay: CFTimeInterval = 0) {
    cancelWallpaperWork()
    wallpaperCaptureNotBefore = max(wallpaperCaptureNotBefore, CACurrentMediaTime() + delay)
    wallpaperSignature = nil
    if usesCapturedWallpaper { installWallpaperDepth(nil) }
  }

  private func refreshWallpaperDepth() {
    guard wallpaperDepthEnabled, active, !asleep, !presentationSuspended, !wallpaperWasFullScreen else { return }
    let workspace = NSWorkspace.shared
    let url = workspace.desktopImageURL(for: screen)
    if url != wallpaperURL {
      cancelWallpaperWork()
      wallpaperSignature = nil
      usesCapturedWallpaper = false
      wallpaperURL = url
      installWallpaperDepth(nil)
    }
    if !reflection.stoppedByUser && wallpaperFrames.hasAccess() {
      if !usesCapturedWallpaper {
        usesCapturedWallpaper = true
        installWallpaperDepth(nil)
      }
      probeWallpaper()
      return
    }
    if usesCapturedWallpaper {
      if wallpaperCapture != nil || wallpaperSignature != nil { invalidateWallpaperFrame() }
      return
    }
    guard let url, !wallpaperPending, url.lastPathComponent != "DefaultDesktop.heic",
      !url.path.contains("/.default/"), !url.path.contains("/com.apple.idleassetsd/") else { return }
    bindWallpaperDepth()
    wallpaperPending = true
    let request = wallpaperRequest
    WallpaperDepthService.shared.request(url) { [weak self] map in
      guard let self, request == wallpaperRequest else { return }
      wallpaperPending = false
      guard !usesCapturedWallpaper else { return }
      installWallpaperDepth(map)
    }
  }

  private func installWallpaperDepth(_ map: WallpaperDepth?) {
    let changed = map !== wallpaperMap
    if changed {
      wallpaperMap = map
      wallpaperTexture = view.device.flatMap { device in map?.texture(device: device) }
    }
    bindWallpaperDepth()
    if changed && active && hasContent { wake() }
  }

  private func probeWallpaper() {
    guard wallpaperCapture == nil, CACurrentMediaTime() - wallpaperCaptureAt >= 48 else { return }
    let needsConfirmation = !wallpaperCaptureAt.isFinite && wallpaperSignature != nil
    wallpaperCaptureAt = CACurrentMediaTime()
    let initialDelay = max(0, wallpaperCaptureNotBefore - wallpaperCaptureAt)
    let generation = wallpaperRequest, size = screen.frame.size
    wallpaperCapture = Task { @MainActor [weak self] in
      guard let self else { return }
      var confirmingRetainedFrame = needsConfirmation
      defer {
        if generation == wallpaperRequest {
          wallpaperCapture = nil
          if wallpaperSignature == nil || confirmingRetainedFrame { wallpaperCaptureAt = -.infinity }
        }
      }
      func canValidate() -> Bool {
        generation == wallpaperRequest && !Task.isCancelled && active && !asleep
          && !presentationSuspended && !wallpaperWasFullScreen && !reflection.stoppedByUser
      }
      do {
        if initialDelay > 0 { try await Task.sleep(for: .seconds(initialDelay)) }
        var previous: WallpaperSignature?
        var settleInterval = 0.32
        for attempt in 0..<11 {
          if attempt > 0 { try await Task.sleep(for: .seconds(settleInterval)) }
          guard canValidate() else { return }
          let frame = try await wallpaperFrames.capture(displayID, size)
          guard canValidate() else { return }
          guard let frame, let sample = WallpaperSignature(frame) else {
            previous = nil
            continue
          }
          let prior = previous
          previous = sample
          if let installed = wallpaperSignature {
            let matches = sample.resembles(installed)
            // The first sample after a Space transition can still be from the outgoing frame.
            if confirmingRetainedFrame {
              guard let prior, prior.resembles(installed) == matches else { continue }
              confirmingRetainedFrame = false
            }
            if matches { return }
            wallpaperSignature = nil
            installWallpaperDepth(nil)
          }
          guard let prior else { continue }
          guard sample.isStationary(comparedTo: prior) else {
            settleInterval = 0.58
            continue
          }

          // An aerial can report a familiar frame while it is still settling after unlock.
          if let index = nativeDepthCache.firstIndex(where: { sample.resembles($0.signature) && prior.resembles($0.signature) }) {
            let cached = nativeDepthCache.remove(at: index)
            nativeDepthCache.append(cached)
            wallpaperSignature = cached.signature
            installWallpaperDepth(cached.depth)
            return
          }
          let map = await wallpaperFrames.estimateDepth(frame)
          guard canValidate() else { return }
          let latest = try await wallpaperFrames.capture(displayID, size)
          guard canValidate() else { return }
          previous = latest.flatMap(WallpaperSignature.init)
          guard let previous, sample.isStationary(comparedTo: previous) else {
            settleInterval = 0.58
            continue
          }
          nativeDepthCache.append((sample, map))
          if nativeDepthCache.count > 4 { nativeDepthCache.removeFirst() }
          wallpaperSignature = sample
          installWallpaperDepth(map)
          return
        }
      } catch {
        if canValidate() { ScreenshotAccess.shared.invalidateIfDenied(error) }
      }
    }
  }

  private func bindWallpaperDepth() {
    guard wallpaperDepthEnabled, let map = wallpaperMap, let texture = wallpaperTexture else {
      renderer.wallpaperDepth = nil
      return
    }
    if usesCapturedWallpaper {
      renderer.wallpaperDepth = WallpaperDepth.Binding(texture: texture, coordinates: SIMD4(1, 1, 0, 0))
      return
    }
    let options = NSWorkspace.shared.desktopImageOptions(for: screen)
    let scale = (options?[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) }
    let placement = WallpaperPlacement(
      pixels: CGSize(width: screen.frame.width * screen.backingScaleFactor,
        height: screen.frame.height * screen.backingScaleFactor),
      scaling: scale ?? .scaleProportionallyUpOrDown, clips: options?[.allowClipping] as? Bool ?? true)
    renderer.wallpaperDepth = WallpaperDepth.Binding(texture: texture, coordinates: placement.coordinates(image: map.imageSize))
  }

  func fit(to screen: NSScreen) {
    let resized = self.screen.frame.size != screen.frame.size
    self.screen = screen
    if resized { invalidateWallpaperFrame() }
    watchWallpaper(immediately: true)
    window.setFrame(screen.frame, display: true)
    dock.fit(to: screen)
    backgroundFog.fit(to: screen)
    Renderer.fitDrawable(of: view)
    renderer.resize(SIMD2(Float(screen.frame.width), Float(screen.frame.height)))
    reflection.invalidate()
    light.invalidate()
    renderer.nativeFrameRate = max(1, screen.maximumFramesPerSecond)
    view.preferredFramesPerSecond = renderer.nativeFrameRate
    frameClock?.updateRate()
    measure()
    checkCovered()
  }

  func apply(_ budget: PowerBudget) {
    renderer.budget = budget
    reflection.powerBudget = budget
    view.preferredFramesPerSecond = renderer.presentationFrameRate
    frameClock?.updateRate()
    renderer.configureLayers {
      $0.density = budget == .saver ? 0.75 : 1
      $1.density = budget == .saver ? 0.65 : 1
    }
    reflection.maximumWidth = budget == .full ? 1280 : budget == .battery ? 1024 : 768
  }

  /// `asleep` with the screens off, locked or switched away from: nothing is seen, so the frames are given back.
  func setActive(_ active: Bool, asleep: Bool) {
    let wasAsleep = self.asleep
    self.asleep = asleep
    self.active = active
    if wasAsleep && !asleep {
      invalidateWallpaperFrame(after: 0.45)
      checkCovered(notify: false)
      if !presentationSuspended && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let now = CACurrentMediaTime()
        renderer.easePresentation(to: 0, at: now, duration: 0)
        renderer.easePresentation(to: 1, at: now, duration: 0.28)
      }
    }
    watchEnvironment()
    watchWallpaper()
    watchPresentation()
    if asleep || (!active && !presentationSuspended) {
      // WindowServer can report an occluded window while it is still joining
      // the desktop Space. Preserve the frozen image through that report.
      if asleep || !hasContent { clearFrozenFrame() }
      dockCapture.stop()
      if wallpaperCapture != nil || wallpaperPending { cancelWallpaperWork() }
      reflection.stop()
      renderer.heatBackground = nil
      renderer.reflection = nil
      renderer.fogBloomTexture = nil
    }
    if asleep || presentationSuspended {
      placementTimer?.invalidate()
      placementTimer = nil
    } else {
      startPlacementWatcher()
    }
    if presentationSuspended && !asleep {
      return
    }
    if !active {
      if !asleep && window.followsDesktopSpace && hasContent {
        // Occlusion notifications can lead the Space census. Keep the last
        // frame on its desktop even when the fullscreen geometry arrives late.
        holdPresentationFrame()
        return
      }
      tracker.publicDockShelf = nil
      renderer.releaseFrames(of: view)
      frameClock?.isPaused = true
    }
    guard renderingPaused == active else { return }
    if active {
      Renderer.fitDrawable(of: view)
      prepareFrozenFrameHandoff()
    }
    renderingPaused = !active
    if active { renderer.resetClock() }
  }

  /// Reintroduce the scene after onboarding.
  func resumeAfterSetup() {
    guard !presentationSuspended else { return }
    let duration: Double = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.2 : 1.4
    fadeEndsAt = CACurrentMediaTime()+duration
    for overlay in [window,dock.window,backgroundFog.window] { overlay.alphaValue = 0 }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      context.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
      for overlay in [window,dock.window,backgroundFog.window] { overlay.animator().alphaValue = 1 }
    }
  }

  private func wake() {
    guard active, !presentationSuspended, renderingPaused else { return }
    Renderer.fitDrawable(of: view)
    renderingPaused = false
    renderer.resetClock()
  }
  func noteMinimizeMouseDown(now:Double) {
    if covered && !asleep {
      presentation.hold(at: now)
      checkCovered(now: now)
      return
    }
    let mouse=NSEvent.mouseLocation
    if tracker.noteMouseDown(at:CGPoint(x:mouse.x,y:tracker.primaryHeight-mouse.y),now:now) {
      renderer.setDepartingWindows(tracker.departingWindowIDs,now:now);wake()
    }
  }

  func beginExit(duration: Double) {
    exiting = true
    presentationTimer?.invalidate()
    presentationTimer = nil
    fadeEndsAt = CACurrentMediaTime() + duration
    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      for overlay in [window, dock.window, backgroundFog.window] { overlay.animator().alphaValue = 0 }
    }
  }

  func dropWindowSnow() {
    renderer.updateWindows(
      WindowUpdate(
        surfaces: [], interval: 0.1, parked: [], elsewhere: [], sliding: false, slideVelocity: 0),
      onWindows: false)
    renderer.setCoverFrames([])
    tracker.reset()
  }

  private func updatePlacement() {
    let workingArea = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    let maximized = tracker.fullScreenInView ? nil : WindowCoverage.maximizedWindow(
      in: workingArea, windows: tracker.applicationFrames)
    renderer.foregroundWindow = maximized
    renderer.setBirthDepth(behind: maximized != nil, calm: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    // Depth is a user choice, never a consequence of window coverage, zoom,
    // restoration or a transient presentation transform. Changing the whole
    // overlay's level makes existing particles teleport across real windows.
    surface.setOccludingWindows(panelFrames)
    dock.setOccludingWindows(panelFrames)
  }

  private func checkCovered(now: CFTimeInterval = CACurrentMediaTime(), notify: Bool = true, verifyDesktopPosition: Bool = false) {
    guard !asleep, !exiting, !checkingPresentation else { return }
    checkingPresentation = true
    defer { checkingPresentation = false }
    nextPresentationCheck = now + 0.065
    let geometry = tracker.fullScreenGeometry(now: now, observingMotion: presentationSuspended,
      trackingDesktop: verifyDesktopPosition || presentation.isTrackingHorizontalMotion(at: now)
        || (presentation.needsFastSampling && desktopFrame != .desktop))
    var moving = geometry.moving
    if let spaces = Spaces.fullScreen(on: displayID)?.spaces {
      if let knownFullScreenSpaces, !spaces.isSubset(of: knownFullScreenSpaces) { moving = true }
      knownFullScreenSpaces = spaces
    }
    let fullScreen = geometry.fullScreen || fullScreenSpaceShowing(displayID) || (covered && geometry.missionControl)
    let wasSuspended = presentationSuspended
    let wasCovered = covered
    presentation.update(now: now, fullScreen: fullScreen, moving: moving, showOverFullScreen: overFullScreen,
      fullyCovered: geometry.fullScreen, crossingFullScreen: geometry.crossing, slide: geometry.slide,
      exitingWindows: geometry.exitingWindows, desktopPartiallyVisible: geometry.desktopPartiallyVisible)
    if presentationSuspended && !leftDesktopSpace && window.followsDesktopSpace && !window.isOnActiveSpace {
      leftDesktopSpace = true
    } else if !presentationSuspended {
      leftDesktopSpace = false
    }
    // A separate fullscreen Space keeps the overlay offscreen on its own.
    // Only video on the desktop needs the native player above the frozen scene.
    let lowerForVideo = covered && !leftDesktopSpace
    if window.behindFullScreenWindow != lowerForVideo {
      overlayWindows.forEach { $0.behindFullScreenWindow = lowerForVideo }
    }
    if fullScreen && !wallpaperWasFullScreen {
      wallpaperWasFullScreen = true
      cancelWallpaperWork()
    } else if !fullScreen && !presentationSuspended && (wallpaperWasFullScreen || wallpaperNeedsRevalidation) {
      wallpaperWasFullScreen = false
      wallpaperNeedsRevalidation = false
      // Verify the wallpaper in place. Removing the bound texture would restart
      // the depth blend on the first live frame even for an unchanged desktop.
      cancelWallpaperWork()
      if !wasSuspended { watchWallpaper(immediately: true) }
    }
    if presentationSuspended != wasSuspended {
      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      fadeEndsAt = 0
      if presentationSuspended {
        restoredVisibilityUntil = -.infinity
        renderer.easePresentation(to: 0, at: now, duration: reduceMotion || renderingPaused ? 0 : 0.70)
        dockCapture.pause()
        if wallpaperCapture != nil { cancelWallpaperWork() }
        reflection.pause()
        placementTimer?.invalidate()
        placementTimer = nil
      } else {
        window = window.onSettledDesktop(screen)
        dock.joinSettledDesktop(screen)
        backgroundFog.joinSettledDesktop(screen)
        renderer.setPresentationSuspended(false)
        renderer.easePresentation(to: 1, at: now, duration: reduceMotion ? 0 : 0.95)
        prepareFrozenFrameHandoff()
        restoredVisibilityUntil = now + 0.20
        let update = tracker.restoreDesktop(now: now)
        renderer.spaceChanged()
        renderer.updateWindows(update, onWindows: snowOnWindows())
        renderer.setCoverFrames(tracker.covers.map {
          SIMD4(Float($0.minX), Float($0.minY), Float($0.maxX), Float($0.maxY))
        }, ids: tracker.coverIDs)
        geometryRevision = tracker.geometryRevision
        updatePlacement()
        watchWallpaper(immediately: true)
      }
    }
    if presentationSuspended && !renderer.presentationSuspended
      && (desktopFrame == .hidden || renderer.presentationRate(at: now) <= 0.001) {
      renderer.easePresentation(to: 0, at: now, duration: 0)
      renderer.setPresentationSuspended(true)
      holdPresentationFrame()
    }
    if wasSuspended && !presentationSuspended {
      startPlacementWatcher()
      wake()
    }
    watchPresentation()
    if notify && (presentationSuspended != wasSuspended || covered != wasCovered) { activityChanged() }
  }

  private func holdPresentationFrame() {
    renderer.resetClock()
    if let frameClock { frameClock.holdFrame() } else { view.isPaused = true }
    guard !freezeCapturePending, !hasFrozenFrame, !asleep else { return }
    freezeCapturePending = true
    frozenFrameRevision &+= 1
    let revision = frozenFrameRevision
    let displayColorSpace = screen.colorSpace?.cgColorSpace ?? CGColorSpaceCreateDeviceRGB()
    renderer.snapshotPresentation(colorSpace: displayColorSpace) { [weak self] images in
      guard let self, revision == frozenFrameRevision else { return }
      freezeCapturePending = false
      guard renderingPaused, !asleep, images.contains(where: { $0 != nil }) else { return }
      surface.setFrozenFrame(images[0])
      dock.setFrozenFrame(images[1])
      backgroundFog.setFrozenFrame(images[2])
    }
  }

  private func clearFrozenFrame() {
    frozenFrameRevision &+= 1
    freezeCapturePending = false
    renderer.didPresentAfterResume = nil
    surface.setFrozenFrame(nil)
    dock.setFrozenFrame(nil)
    backgroundFog.setFrozenFrame(nil)
  }

  private func prepareFrozenFrameHandoff() {
    guard hasFrozenFrame || freezeCapturePending else { return }
    let revision = frozenFrameRevision
    renderer.didPresentAfterResume = { [weak self] in
      guard let self, !presentationSuspended, revision == frozenFrameRevision,
        window.occlusionState.contains(.visible) else { return }
      clearFrozenFrame()
    }
  }

  private func watchPresentation() {
    guard !asleep, presentationSuspended, !exiting else {
      presentationTimer?.invalidate()
      presentationTimer = nil
      return
    }
    let interval = presentation.needsFastSampling ? 1.0 / 60 : 0.10
    if presentationTimer?.timeInterval == interval { return }
    presentationTimer?.invalidate()
    let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.checkCovered() }
    timer.tolerance = interval * 0.15
    presentationTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func occlusionChanged() { checkCovered(notify: false) }

  func noteHorizontalSpaceGesture() {
    guard !asleep else { return }
    let now = CACurrentMediaTime()
    presentation.hold(at: now, horizontal: true)
    if !presentation.needsFastSampling { checkCovered(now: now) }
  }

  func spaceChanged() {
    Spaces.invalidate()
    let now = CACurrentMediaTime()
    wallpaperNeedsRevalidation = true
    presentation.hold(at: now)
    checkCovered(now: now)
    light.invalidate()
    reflection.spaceChanged()
    tracker.watchClosely(now: now)
    overlayWindows.forEach { $0.holdInPlace() }
  }

  func windowGeometryChanged() {
    guard !asleep else { return }
    let now = CACurrentMediaTime()
    if now >= nextPresentationCheck { checkCovered(now: now) }
    guard !presentationSuspended else { return }
    if renderingPaused && renderer.frostAmount > 0.001 {
      tracker.watchClosely(now: now)
      wake()
    }
  }

  func watchWindows() {
    let now = CACurrentMediaTime()
    checkCovered(now: now)
    tracker.watchClosely(now: now)
    if renderer.frostAmount > 0.001 { wake() }
  }

  func close() {
    placementTimer?.invalidate()
    presentationTimer?.invalidate()
    environmentTimer?.invalidate()
    wallpaperTimer?.invalidate()
    cancelWallpaperWork()
    dockCapture.stop()
    reflection.stop()
    active = false
    renderingPaused = true
    frameClock?.invalidate()
    view.delegate = nil
    window.orderOut(nil)
    dock.close()
    backgroundFog.close()
  }

  /// Window bounds come in global coordinates with the origin at the top left of the primary display.
  private func measure() {
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
    let frame = screen.frame
    tracker.screen = CGRect(
      x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    tracker.primaryHeight = primaryHeight
    tracker.menuBarHeight = frame.maxY - screen.visibleFrame.maxY
    tracker.safeAreaTop = screen.safeAreaInsets.top
    let menuInset = max(
      tracker.menuBarHeight, screen.safeAreaInsets.top, NSStatusBar.system.thickness)
    renderer.contentTop = Float(frame.height - menuInset)
    tracker.reset()
    let others = NSScreen.screens.map(\.frame).filter {
      $0 != frame && $0.maxY > frame.minY && $0.minY < frame.maxY
    }
    simulation.walls = (
      left: !others.contains { abs($0.maxX - frame.minX) < 1 },
      right: !others.contains { abs($0.minX - frame.maxX) < 1 }
    )
  }

  private static func makeView(device: MTLDevice, size: CGSize) -> MTKView {
    let view = MTKView(frame: CGRect(origin: .zero, size: size), device: device)
    view.wantsLayer = true
    view.layer?.isOpaque = false
    view.colorPixelFormat = .bgra8Unorm
    view.clearColor = MTLClearColorMake(0, 0, 0, 0)
    view.framebufferOnly = false
    (view.layer as? CAMetalLayer)?.maximumDrawableCount = 3
    view.preferredFramesPerSecond = 30
    view.autoresizingMask = [.width, .height]
    view.autoResizeDrawable = false
    Renderer.fitDrawable(of: view)
    return view
  }
}

extension NSScreen {
  var displayID: CGDirectDisplayID? {
    (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
  }
}
