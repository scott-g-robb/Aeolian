import AppKit

struct WindowUpdate {
  let surfaces: [WindowSurface]
  /// Seconds since the previous poll.
  let interval: Float
  /// Windows that left the list but still exist off screen, where it can't be told whether they were hidden
  /// or left behind on another Space.
  let parked: Set<CGWindowID>
  /// Windows left behind on another Space: their snow waits for them.
  let elsewhere: Set<CGWindowID>
  /// The whole Space is sliding past, as on a switch between Spaces: windows move without being moved.
  let sliding: Bool
  /// How fast the sliding Space carried its windows since the previous poll, in points a second, negative to
  /// the left; zero when it didn't.
  let slideVelocity: Float
  var restoresDesktop = false
}

struct WindowSurface: Equatable {
  static let dockID: CGWindowID = .max - 1
  let id: CGWindowID
  /// Overlay coordinates: origin at the bottom-left of the primary screen.
  let frame: CGRect
  /// Frames of windows in front of this one, in overlay coordinates.
  let blockers: [CGRect]
  /// Top corners as a superellipse quadrant: macOS windows are close to exponent 2.5, Spotlight's capsule is a circle.
  let cornerRadius: CGFloat
  let cornerExponent: CGFloat
  /// The Dock's shelf: its snow is drawn below the Dock, so the icons stay in front of it.
  let isDock: Bool

  func shifted(by dx: CGFloat) -> WindowSurface {
    WindowSurface(
      id: id,
      frame: frame.offsetBy(dx: dx, dy: 0),
      blockers: blockers.map { $0.offsetBy(dx: dx, dy: 0) },
      cornerRadius: cornerRadius,
      cornerExponent: cornerExponent,
      isDock: isDock
    )
  }
}

/// Polls the on-screen window list: a few times a second when nothing moves, every frame while something does.
final class WindowTracker {
  private let suppliedWindowList: ((CFTimeInterval) -> CFArray?)?
  private var cachedList:[ListedWindow]=[]
  private var cachedListAt:CFTimeInterval = -.infinity
  init(windowList: ((CFTimeInterval) -> CFArray?)? = nil) {
    suppliedWindowList = windowList
  }
  private func listedWindows(now: CFTimeInterval) -> [ListedWindow] {
    if now==cachedListAt {return cachedList}
    cachedListAt=now
    if let suppliedWindowList {
      cachedList=ListedWindow.all(in:suppliedWindowList(now)).filter{!Self.ignoredOwners.contains($0.owner ?? "")}
    } else {
      cachedList=Self.windowList(now:now)
    }
    return cachedList
  }
  /// The display tracked, in the window list's global coordinates: origin at the top left of the primary display.
  var screen: CGRect = .zero
  var menuBarHeight: CGFloat = 0
  /// Camera-housing exclusion in points, not the ordinary desktop menu bar.
  var safeAreaTop: CGFloat = 0
  /// The primary display's height, which turns AppKit's coordinates into the window list's.
  var primaryHeight: CGFloat = 0
  /// Measured with ScreenCaptureKit in the sandboxed build, in window-list coordinates.
  var publicDockShelf: CGRect?

  private let ownPID = ProcessInfo.processInfo.processIdentifier
  private let maxLayer = Int(CGWindowLevelForKey(.screenSaverWindow))
  private let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
  /// CursorUIViewService draws the input source badge next to the text caret.
  // Cursor/input and computer-control marker windows can be transparent but
  // still report alpha=1, normal window level and a 126-point square frame.
  // They are neither physical ledges nor occluders. Keep the main app windows.
  private static let ignoredOwners: Set<String> = [
    "Window Server", "CursorUIViewService", "ChatGPT Computer Use", "Codex Computer Use",
  ]
  /// The Dock's windows (the Dock itself, the ⌘Tab switcher) hide snow behind them but don't collect any.
  private let coverOnlyOwners: Set<String> = ["Dock"]
  private var previous: [WindowSurface] = []
  private var lastQuery: CFTimeInterval = 0
  private(set) var queryCount = 0
  private var lastFallbackProbe: CFTimeInterval = -10
  private var changeRevision: UInt64 = .max
  private var lastChange: CFTimeInterval = -10
  /// When an auto-hidden Dock came out; nil while it is away.
  private var dockShownAt: CFTimeInterval?
  /// The Dock's window while a full-screen app keeps the Dock away.
  private var sinkingDock: CGWindowID?
  /// A full-screen app shows on this display, from the moment its Space starts sliding in.
  private(set) var fullScreenInView = false
  /// How much of this display a full-screen app's Space covers, from 0 to 1, as it slides in or away.
  private(set) var fullScreenShare: CGFloat = 0
  private var alphas: [CGWindowID: Double] = [:]
  /// Windows on their way out before the window list shows it, as during a minimize's genie animation;
  /// left out until they're gone or their time is up.
  private var leaving: [CGWindowID: CFTimeInterval] = [:]
  private var departures = WindowDepartureState()
  private var presentationUntil: CFTimeInterval = 0
  private var queried = false
  func hasPresentationTransition(now: CFTimeInterval) -> Bool { now < presentationUntil }
  var hasDepartingWindows: Bool { !leaving.isEmpty }
  var departingWindowIDs:Set<CGWindowID> {Set(leaving.keys)}
  /// Prepare before the click, using already-polled geometry. A global mouse
  /// monitor can be delivered after another app has started its Genie animation.
  /// Hovering affects decoration only, never the physical ledge or deposits.
  func decorationDepartures(at location:CGPoint? = nil)->Set<CGWindowID> {
    guard let hover = hoveredWindowControls(at: location) else { return departingWindowIDs }
    return departingWindowIDs.union([hover])
  }

  func hoveredWindowControls(at location: CGPoint? = nil) -> CGWindowID? {
    let global=location ?? pointer
    let local=CGPoint(x:global.x-screen.minX,y:screen.maxY-global.y)
    guard let index=covers.firstIndex(where:{$0.contains(local)}),index<coverIDs.count,
      let frame=windowFrames[coverIDs[index]] else {return nil}
    let dx=local.x-frame.minX,dy=frame.maxY-local.y
    return (12...90).contains(dx) && (9...52).contains(dy) ? coverIDs[index] : nil
  }
  func beginMinimizing(_ id:CGWindowID,now:CFTimeInterval) {
    leaving[id]=now+1.2;presentationUntil=max(presentationUntil,now+0.65)
  }
  func noteMouseDown(at point:CGPoint,now:CFTimeInterval)->Bool {
    guard let id=minimizeButton(at:point,now:now) else {return false}
    beginMinimizing(id,now:now);return true
  }
  private var pressedMinimize: CGWindowID?
  private var buttonDown = false
  /// When a modifier of a window shortcut was last seen held.
  private var windowKeysAt: CFTimeInterval = -10
  private var slidingUntil: CFTimeInterval = -10
  private var restoringUntil: CFTimeInterval = -10
  /// The largest window at the last poll, checked every frame until the next: a Space that starts sliding carries
  /// it off well before the next poll would see. A floating panel might stay on every Space; a window that big won't.
  private var watched: (id: CGWindowID, frame: CGRect)?
  /// Every app window on the screen at the last poll, by id, those that carry no snow too: a Space slides them all.
  private var windowFrames: [CGWindowID: CGRect] = [:]
  /// A Space sliding on by itself after a swipe, for the snow to keep up with what the window list reports late.
  private var glide = Glide()
  /// How far ahead of the window list the last update drew the sliding Space's snow.
  private var lead: CGFloat = 0
  /// Windows that stay put while the Space slides, like panels on every Space: no lead for them.
  private var staying: Set<CGWindowID> = []
  /// Mission Control or App Exposé shows every window shrunk, away from where the window list puts it.
  private var exposing = false
  /// When each floating panel carrying snow (Spotlight and the like) first showed.
  private var panelsShownAt: [CGWindowID: CFTimeInterval] = [:]
  /// Every app window on the screen at the last poll, in overlay coordinates, those filling it or too tall to
  /// carry snow too.
  private(set) var covers: [CGRect] = []
  private(set) var coverIDs: [CGWindowID] = []
  /// Normal application windows only, excluding the Dock, menus and transient system panels.
  private(set) var applicationFrames: [CGRect] = []
  var applicationWindows: [CGWindowID: CGRect] { exposing ? [:] : windowFrames }
  private(set) var geometryRevision: UInt64 = 0
  private(set) var reflectionWindows: [ReflectionWindow] = []
  var usesSnapshotReflections = false {
    didSet { if !usesSnapshotReflections { reflectionWindows.removeAll(keepingCapacity: true) } }
  }
  private var cards: [CGWindowID: (bounds: CGRect, card: Bool)] = [:]

  /// Returns the windows when they changed since the last poll.
  /// `eager` polls every frame, e.g. while a mouse button is down and a drag may be starting.
  func poll(now: CFTimeInterval, eager: Bool, frameInterval: Double = 1.0/62) -> WindowUpdate? {
    let interval = now - lastQuery
    let minimizing = watchForMinimize(now: now)
    // Panels like Spotlight vanish on a keystroke; once one has stayed a while it's more likely a long-lived floating window.
    let panelOpen = panelsShownAt.values.contains { now - $0 < 20 }
    // Even while windows move, 60 looks a second are plenty: the snow follows a smoothed path of the window anyway.
    let closely =
      eager || now - lastChange < 0.6
      || (dockShownAt.map { now - $0 < Dock.revealTime + 0.1 } ?? false) || pointerAtBottomEdge
      || panelOpen || exposing || windowsMayChange(now: now)
    // A sliding Space is followed every frame, its snow riding on the windows with no smoothing.
    let changes = WindowChanges.shared
    let notified = changeRevision != changes.revision
    guard
      minimizing || now < slidingUntil || interval >= (closely || notified ? frameInterval : 0.2)
        || (!changes.available && fallbackMoved(now: now))
    else { return nil }
    changeRevision = changes.revision
    #if DEBUG
      if DebugMetrics.enabled {
        DebugMetrics.windowPolls += 1
        let reason =
          eager
          ? "drag"
          : panelOpen
            ? "panel"
            : pointerAtBottomEdge
              ? "edge"
              : now - lastChange < 0.6
                ? "changed" : closely ? "keys" : interval >= 0.2 ? "idle" : "moved"
        DebugMetrics.queryReasons[reason, default: 0] += 1
        DebugMetrics.trackerState =
          "panels:\(panelsShownAt.keys) watched:\(String(describing: watched))"
      }
    #endif
    lastQuery = now
    queryCount += 1
    let before = windowFrames
    let surfaces = query(now: now)
    watched = windowFrames.max {
      $0.value.width * $0.value.height < $1.value.width * $1.value.height
    }.map { ($0.key, $0.value) }
    let shift = NSEvent.pressedMouseButtons == 0 ? Self.slideShift(from: before, to: windowFrames) : nil
    if shift != nil {
      slidingUntil = now + 0.3
      staying = Set(
        surfaces.filter { surface in
          previous.contains { $0.id == surface.id && $0.frame == surface.frame }
        }.map(\.id))
    }
    let sliding = now < slidingUntil
    let ahead: CGFloat
    if sliding {
      if let watched { probe(watched) }
      // Spaces slide past a screen's width and a 64-point gap apart.
      ahead = glide.lead(
        now: now, shift: shift, toRest: distancesToRest(of: surfaces),
        pitch: Double(screen.width) + 64)
    } else {
      glide = Glide()
      ahead = 0
    }
    // Snow drawn ahead of a Space that has just stopped still has to settle back onto its windows.
    guard surfaces != previous || ahead != lead || shift != nil else { return nil }
    lead = ahead
    let vanished = Set(previous.map(\.id)).subtracting(surfaces.map(\.id))
    previous = surfaces
    lastChange = now
    let away = exposing ? (parked: Set<CGWindowID>(), elsewhere: Set<CGWindowID>()) : offscreen(among: vanished)
    // A Space carries its deposits out of view. Exposé instead removes their
    // support: let visible material fall, rather than hiding and restoring it.
    var elsewhere =
      sliding && !exposing ? away.elsewhere.union(vanished.subtracting(away.parked)) : away.elsewhere
    if let dock = sinkingDock { elsewhere.insert(dock) }
    let shown =
      lead == 0
      ? surfaces : surfaces.map { $0.isDock || staying.contains($0.id) ? $0 : $0.shifted(by: lead) }
    let slideVelocity = shift.map { Float($0) / Float(max(interval, 1.0 / 120)) } ?? 0
    return WindowUpdate(
      surfaces: shown, interval: Float(min(interval, 0.25)), parked: away.parked,
      elsewhere: elsewhere, sliding: sliding, slideVelocity: slideVelocity,
      restoresDesktop: now < restoringUntil && !eager)
  }

  /// How far each window carried by the sliding Space is from where it rests on its own Space: the window server keeps
  /// that frame through the slide, while the window list follows the window across the screen.
  private func distancesToRest(of surfaces: [WindowSurface]) -> [Double] {
    surfaces.filter { !$0.isDock && !staying.contains($0.id) }.prefix(4).compactMap { surface in
      SkyLight.bounds(of: surface.id).map { Double($0.minX - screen.minX - surface.frame.minX) }
    }
  }

  /// Looks at the watched window again a moment after the poll: a Space sliding on by itself moves its windows on
  /// within a few milliseconds, while one carried by fingers keeps them till the next frame.
  private func probe(_ watched: (id: CGWindowID, frame: CGRect)) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.006) { [weak self] in
      guard let self, let bounds = Self.listedBounds(of: watched.id) else { return }
      glide.noteMovedSoon(abs(bounds.minX - screen.minX - watched.frame.minX) > 0.5)
    }
  }

  /// How far every window that moved slid sideways, by the same amount and unchanged otherwise, with no button held:
  /// nobody drags several windows at once, but a Space switch carries them all. Nil when they didn't.
  static func slideShift(from before: [CGWindowID: CGRect], to now: [CGWindowID: CGRect])
    -> CGFloat?
  {
    var shift: CGFloat?
    var moved = 0
    for (id, frame) in now {
      guard let old = before[id], old != frame else { continue }
      let dx = frame.minX - old.minX
      guard frame.size == old.size, abs(frame.minY - old.minY) < 0.5, abs(dx - (shift ?? dx)) < 1
      else { return nil }
      shift = dx
      moved += 1
    }
    return moved >= 2 ? shift : nil
  }

  /// Catches a minimize as it starts, from the click on the window's minimize button or ⌘M: the window list
  /// shows nothing until the genie animation is over. Returns whether a window just started leaving.
  private func watchForMinimize(now: CFTimeInterval) -> Bool {
    if !leaving.isEmpty { leaving = leaving.filter { $0.value > now } }
    var started = false
    let down = CGEventSource.buttonState(.combinedSessionState,button:.left)
    if down && !buttonDown {
      pressedMinimize = minimizeButton(at: pointer, now: now)
      if let id=pressedMinimize {beginMinimizing(id,now:now);started=true}
    } else if !down && buttonDown, let id = pressedMinimize {
      if minimizeButton(at: pointer, now: now) == id {
        beginMinimizing(id,now:now)
        started = true
      } else {
        leaving.removeValue(forKey:id)
      }
      pressedMinimize = nil
    }
    buttonDown = down

    let flags = CGEventSource.flagsState(.combinedSessionState)
    if !flags.isDisjoint(with: Self.windowKeys) { windowKeysAt = now }
    // 0x2E is the M key.
    if flags.contains(.maskCommand), CGEventSource.keyState(.combinedSessionState, key: 0x2E),
      let app = NSWorkspace.shared.frontmostApplication?.processIdentifier
    {
      let windows = listedWindows(now: now).filter { $0.pid == app && $0.layer == 0 }
      // ⌥⌘M minimizes all of the app's windows.
      for entry in flags.contains(.maskAlternate) ? windows : Array(windows.prefix(1)) {
        guard let id = entry.id, leaving[id] == nil else { continue }
        beginMinimizing(id,now:now)
        started = true
      }
    }
    if started { presentationUntil = max(presentationUntil, now + 0.65) }
    return started
  }

  /// The snowy window whose minimize button is under the pointer. The buttons sit in a row 23 points apart, the
  /// close button as far from the window's left edge as from its top, however tall the title bar.
  private func minimizeButton(at point: CGPoint, now: CFTimeInterval) -> CGWindowID? {
    let front = listedWindows(now: now).first { entry in
      guard let layer = entry.layer, layer >= 0, layer < maxLayer, entry.pid != ownPID,
        (entry.alpha ?? 0) > 0.3, let bounds = entry.bounds
      else { return false }
      return bounds.contains(point)
    }
    guard let front, let id = front.id,
      windowFrames[id] != nil || previous.contains(where: { $0.id == id }),
      let bounds = front.bounds
    else { return nil }
    let dx = point.x - bounds.minX
    let dy = point.y - bounds.minY
    // Traffic lights retain a horizontal inset independently of toolbar
    // height (Safari, Finder and Chromium use different title-bar layouts).
    // Tying x to y misses the real button and detects only the later geometry.
    return (9...52).contains(dy) && (25...68).contains(dx) ? id:nil
  }

  /// The modifiers of the shortcuts that close, hide, minimize or zoom windows (⌘W, ⌘H, ⌘M, ⌃⌘F, fn F); Shift and
  /// Option alone, pressed all along in typing, change none.
  private static let windowKeys: CGEventFlags = [.maskCommand, .maskControl, .maskSecondaryFn]

  /// A click just ended or a window shortcut's modifier was let go: a window may be closing (its close button, ⌘W),
  /// minimizing or hiding, and its snow should fall the moment it does.
  private func windowsMayChange(now: CFTimeInterval) -> Bool {
    now - windowKeysAt < 0.5
      || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseUp)
        < 0.5
  }

  /// Polls every frame for a moment, for changes the mouse doesn't announce (app switching, Spaces).
  func watchClosely(now: CFTimeInterval) {
    lastChange = now
  }

  func reset() {
    geometryRevision &+= 1
    previous = []
    windowFrames = [:]
    watched = nil
    covers = []
    coverIDs = []
    applicationFrames = []
    presentationFrames = [:]
    fullscreenWindows = []
    previousSlide = nil
  }

  /// Whether the watched window left the place the last poll found it, by a look at it alone: a fraction of the
  /// cost of the whole window list, and like the list, it follows the window as its Space slides.
  private func watchedMoved(now:CFTimeInterval) -> Bool {
    guard let watched else {return false}
    // Full-screen detection also takes a census. Reuse that recent geometry
    // instead of making a second synchronous WindowServer round trip.
    let recent: CGRect? = now>=cachedListAt && now-cachedListAt<0.1
      ? cachedList.first(where:{$0.id == watched.id})?.bounds:nil
    guard let bounds=recent ?? Self.listedBounds(of:watched.id) else {return false}
    return abs(bounds.minX - screen.minX - watched.frame.minX) > 0.5
      || abs(screen.maxY - bounds.maxY - watched.frame.minY) > 0.5
  }
  private func fallbackMoved(now: CFTimeInterval) -> Bool {
    // Active drags already poll at presentation rate. With no notification
    // support, probe a still window at most 10 Hz until movement wakes the tracker.
    guard now - lastFallbackProbe >= 0.1 else { return false }
    lastFallbackProbe = now
    return watchedMoved(now:now)
  }

  /// Where the window list puts one window, in its own coordinates.
  private static func listedBounds(of window: CGWindowID) -> CGRect? {
    // CGWindowListCreateDescriptionFromArray takes window numbers stored as raw pointer values.
    var pointer = UnsafeRawPointer(bitPattern: UInt(window))
    guard let array = CFArrayCreate(nil, &pointer, 1, nil) else { return nil }
    return ListedWindow.all(in: CGWindowListCreateDescriptionFromArray(array)).first?.bounds
  }

  /// Sorts windows that left the list: closed ones and ones hidden on the current Space are in neither set.
  private func offscreen(among ids: Set<CGWindowID>) -> (
    parked: Set<CGWindowID>, elsewhere: Set<CGWindowID>
  ) {
    guard !ids.isEmpty else { return ([], []) }
    // CGWindowListCreateDescriptionFromArray takes window numbers stored as raw pointer values.
    var pointers: [UnsafeRawPointer?] = ids.filter { $0 != 0 }.map {
      UnsafeRawPointer(bitPattern: UInt($0))
    }
    guard let array = CFArrayCreate(nil, &pointers, pointers.count, nil) else { return ([], []) }
    var away: [CGWindowID] = []
    var parked = Set<CGWindowID>()
    var elsewhere = Set<CGWindowID>()
    for entry in ListedWindow.all(in: CGWindowListCreateDescriptionFromArray(array)) {
      guard let id = entry.id else { continue }
      // Gone full screen or zoomed to fill it, a window has no room for snow; its snow waits for it to come back to size.
      // Going full screen, it is off screen for the move to its own Space but already has its full-screen size.
      // Only app windows: the Dock's window spans the screen too, and its snow falls when it hides.
      if entry.layer == 0, let bounds = entry.bounds, fillsScreen(bounds) {
        elsewhere.insert(id)
      } else if entry.onScreen != true {
        away.append(id)
      }
    }
    let current = Spaces.current()
    for id in away {
      // A Space switch makes the new Space current before the old one's windows leave the screen.
      guard let current, let spaces = Spaces.of(id) else {
        parked.insert(id)
        continue
      }
      if spaces.isDisjoint(with: current) { elsewhere.insert(id) }
    }
    return (parked, elsewhere)
  }

  /// Whether a window, in the window list's coordinates, covers this display below the menu bar.
  private func fillsScreen(_ bounds: CGRect) -> Bool {
    bounds.intersects(screen)
      && bounds.width * bounds.height >= screen.width * (screen.height - menuBarHeight) * 0.9
  }

  /// Where the pointer reveals an auto-hidden Dock.
  private var pointerAtBottomEdge: Bool {
    pointer.y >= screen.maxY - 3 && pointer.x >= screen.minX && pointer.x < screen.maxX
  }

  /// The pointer in the window list's coordinates.
  private var pointer: CGPoint {
    let location = NSEvent.mouseLocation
    return CGPoint(x: location.x, y: primaryHeight - location.y)
  }

  /// The Dock's shelf while it is out, nil while it is away or leaving.
  private func dockShelf(now: CFTimeInterval) -> CGRect? {
    if let shelf = publicDockShelf {
      dockShownAt = nil
      return shelf
    }
    guard let reserved = Dock.reserved, abs(reserved.maxY - screen.maxY) < 2 else {
      dockShownAt = nil
      return nil
    }
    if reserved.height > 0 {
      dockShownAt = nil
      return Dock.shelf(in: reserved)
    }
    // Auto-hidden: it stays out only while the pointer is on it, and leaves the moment the pointer does.
    let shelf = Dock.shelf(
      in: CGRect(
        x: reserved.minX, y: screen.maxY - Dock.height, width: reserved.width, height: Dock.height))
    let pointer = pointer
    guard pointer.y >= shelf.minY, pointer.x >= reserved.minX - 8, pointer.x <= reserved.maxX + 8
    else {
      dockShownAt = nil
      return nil
    }
    let shownAt = dockShownAt ?? now
    dockShownAt = shownAt
    let progress = min(1, (now - shownAt) / Dock.revealTime)
    let rise = 1 - pow(1 - progress, 3)
    return shelf.offsetBy(dx: 0, dy: (screen.maxY - shelf.minY) * (1 - rise))
  }

  private var presentationFrames: [CGWindowID: CGRect] = [:]
  private var fullscreenWindows: Set<CGWindowID> = []
  private var previousSlide: DesktopFrameSlide?

  /// One public geometry sample covers both video full screen and an animation across the display.
  func fullScreenGeometry(now: CFTimeInterval, observingMotion: Bool = false, trackingDesktop: Bool = false)
    -> (fullScreen: Bool, moving: Bool, missionControl: Bool, crossing: Bool, slide: DesktopFrameSlide?,
      exitingWindows: [CGRect], desktopPartiallyVisible: Bool) {
    let list = listedWindows(now: now)
    let missionControl = missionControlShows(in: list)
    var current: [CGWindowID: CGRect] = [:]
    for entry in list {
      guard entry.layer == 0, entry.pid != ownPID, (entry.alpha ?? 0) > 0.98,
        entry.onScreen != false, entry.owner != "Dock", entry.owner != "WindowManager",
        let id = entry.id, let frame = entry.bounds, frame.intersects(screen) else { continue }
      current[id] = frame
    }
    let previous = presentationFrames
    presentationFrames = current
    let frames = Array(current.values)
    let fullScreen = !missionControl && FullScreenDetection.coversDisplay(screen, windows: frames, safeAreaTop: safeAreaTop)
    if fullScreen {
      fullscreenWindows = Set(current.filter {
        $0.value.width >= screen.width * 0.45 && $0.value.height >= screen.height * 0.85
      }.keys)
    } else if !observingMotion {
      fullscreenWindows.removeAll()
    }
    let crossing = missionControl ? [] : FullScreenDetection.crossingWindows(screen, windows: frames, safeAreaTop: safeAreaTop)
    let readDesktop = !missionControl && !fullScreen && (crossing.count == 1 || (crossing.isEmpty && trackingDesktop))
    let presentationWindows = readDesktop ? (suppliedWindowList == nil
      ? ListedWindow.all(in: CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)) : list) : []
    let desktopFrames = desktopFrames(in: presentationWindows)
    let slide = readDesktop ? FullScreenDetection.desktopSlide(in: screen, crossing: crossing, desktopFrames: desktopFrames) : nil
    let exiting = fullScreen ? [] : fullscreenWindows.sorted().compactMap { id -> CGRect? in
      guard let frame = current[id]?.intersection(screen), !frame.isEmpty else { return nil }
      return CGRect(x: frame.minX - screen.minX, y: screen.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
    // A settled oversized window can look like a crossing Space forever.
    // Only extend the pause for changing desktop or fullscreen geometry.
    let crossingChanged = current.contains { id, frame in crossing.contains(frame) && previous[id] != frame }
    let exitingChanged = observingMotion && fullscreenWindows.contains { previous[$0] != current[$0] }
    let moving = crossingChanged || exitingChanged || slide != previousSlide
    let knownFullScreenCrossing = fullscreenWindows.contains { id in
      current[id].map { crossing.contains($0) } ?? false
    }
    let wallpaperIsTranslated = slide.map { slide in
      desktopFrames.contains { FullScreenDetection.isTranslatedDesktop($0, on: screen) && abs($0.minX - screen.minX - slide.offset) < 0.5 }
    } ?? false
    previousSlide = slide
    return (fullScreen, moving, missionControl, !crossing.isEmpty,
      slide, exiting, knownFullScreenCrossing || wallpaperIsTranslated)
  }

  private func desktopFrames(in entries: [ListedWindow]) -> [CGRect] {
    let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
    return entries.compactMap { entry in
      guard let layer = entry.layer, layer <= icons, entry.onScreen != false, (entry.alpha ?? 0) > 0.98,
        entry.owner == "Wallpaper" || entry.owner == "Finder" else { return nil }
      return entry.bounds
    }
  }

  func geometryShowsFullScreen(now: CFTimeInterval) -> Bool { fullScreenGeometry(now: now).fullScreen }

  /// Start tracking from the settled desktop. Intermediate swipe geometry never reaches physics.
  func restoreDesktop(now: CFTimeInterval) -> WindowUpdate {
    slidingUntil = -10
    restoringUntil = now + 0.48
    glide = Glide()
    lead = 0
    staying.removeAll()
    lastQuery = now
    lastChange = now
    queryCount += 1
    previous = query(now: now)
    watched = windowFrames.max { $0.value.width * $0.value.height < $1.value.width * $1.value.height }
      .map { ($0.key, $0.value) }
    return WindowUpdate(surfaces: previous, interval: 0, parked: [], elsewhere: [],
      sliding: false, slideVelocity: 0, restoresDesktop: true)
  }

  /// Whether Mission Control or App Exposé shows on this display.
  func missionControlShows(now: CFTimeInterval) -> Bool { missionControlShows(in: listedWindows(now: now)) }

  private func missionControlShows(in list: [ListedWindow]) -> Bool {
    list.contains { entry in
      guard entry.owner == "WindowManager", let layer = entry.layer, layer > 0,
        let bounds = entry.bounds
      else { return false }
      return isMissionControl(bounds)
    }
  }

  /// Mission Control and App Exposé lay a shield of their own over the screen, and Mission Control keeps its bar of
  /// Spaces along the top, which stays while the shield drops out, as it does opening over a full-screen app and
  /// between Spaces.
  private func isMissionControl(_ bounds: CGRect) -> Bool {
    guard bounds.intersects(screen) else { return false }
    let shield = bounds.width * bounds.height >= screen.width * screen.height * 0.9
    let bar =
      bounds.width >= screen.width * 0.9 && bounds.minY <= screen.minY + 1
      && bounds.height < screen.height * 0.3
    return shield || bar
  }

  private func fullScreenShare(in list: [ListedWindow]) -> CGFloat {
    let candidates = list.compactMap { entry -> (id: CGWindowID, bounds: CGRect)? in
      guard entry.layer == 0, let id = entry.id, let bounds = entry.bounds, fillsScreen(bounds)
      else { return nil }
      return (id, bounds)
    }
    guard !candidates.isEmpty, let fullScreen = Spaces.fullScreen(), !fullScreen.isEmpty else {
      return 0
    }
    return candidates.reduce(0) { share, candidate in
      guard let spaces = Spaces.of(candidate.id), !spaces.isDisjoint(with: fullScreen) else {
        return share
      }
      return max(share, candidate.bounds.intersection(screen).width / screen.width)
    }
  }

  /// Whether an app in full screen shows on this display, its window reaching down past the Dock: the Dock sinks away
  /// as soon as the app's Space starts sliding in and stays away there, though the window server still reports it out.
  private func fullScreenAppHidesDock(in list: [ListedWindow]) -> Bool {
    let band = CGRect(
      x: screen.minX, y: screen.maxY - Dock.height, width: screen.width, height: Dock.height)
    let candidates = list.compactMap { entry -> CGWindowID? in
      guard entry.layer == 0, let bounds = entry.bounds, bounds.intersects(band),
        fillsScreen(bounds)
      else { return nil }
      return entry.id
    }
    guard !candidates.isEmpty, let fullScreen = Spaces.fullScreen(), !fullScreen.isEmpty else {
      return false
    }
    return candidates.contains { Spaces.of($0).map { !$0.isDisjoint(with: fullScreen) } ?? false }
  }

  private static var shared: (time: CFTimeInterval, list: [ListedWindow])?

  /// One window list serves every display's tracker that polls within the same frame.
  private static func windowList(now: CFTimeInterval) -> [ListedWindow] {
    if let shared, abs(now - shared.time) < 0.008 { return shared.list }
    let list = ListedWindow.all(
      in: CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID))
      .filter { !ignoredOwners.contains($0.owner ?? "") }
    shared = (now, list)
    WindowChanges.shared.observe(
      Set(
        list.compactMap {
          $0.pid == ProcessInfo.processInfo.processIdentifier || ($0.layer ?? -1) < 0 ? nil : $0.id
        }))
    return list
  }

  private func query(now: CFTimeInterval) -> [WindowSurface] {
    guard screen.width > 0 else { return [] }
    let list = listedWindows(now: now)
    if !leaving.isEmpty {
      let visible = Set(list.compactMap { $0.onScreen != false ? $0.id : nil })
      for restored in departures.restored(departing: Set(leaving.keys), visible: visible) {
        leaving.removeValue(forKey: restored)
        presentationUntil = max(presentationUntil, now + 0.4)
      }
    }
    if usesSnapshotReflections {
      reflectionWindows = list.compactMap { entry in
        guard entry.pid != ownPID, let id = entry.id, let bounds = entry.bounds,
          let alpha = entry.alpha, alpha > 0.01, entry.onScreen != false,
          bounds.width > 1, bounds.height > 1, bounds.intersects(screen),
          let layer = entry.layer, layer >= 0, layer < maxLayer,
          entry.owner != "Window Server", entry.owner != "CursorUIViewService", entry.owner != "Aeolian", leaving[id] == nil
        else { return nil }
        return ReflectionWindow(
          id: id, frame: bounds.offsetBy(dx: -screen.minX, dy: -screen.minY), alpha: Float(alpha), ownerPID: entry.pid, occludesOthers: layer == 0)
      }
    }

    var blockers: [CGRect] = []
    var surfaces: [WindowSurface] = []
    var dockOut = false
    var fresh: [CGWindowID: Double] = [:]
    var panels: [CGWindowID: CFTimeInterval] = [:]
    var windows: [CGRect] = []
    var ids: [CGWindowID] = []
    var frames: [CGWindowID: CGRect] = [:]
    var checked: [CGWindowID: (bounds: CGRect, card: Bool)] = [:]
    exposing = false
    sinkingDock = nil
    fullScreenInView = fullScreenAppHidesDock(in: list)
    fullScreenShare = fullScreenShare(in: list)
    defer {
      queried = true
      if exposing { reflectionWindows.removeAll(keepingCapacity:true) }
      alphas = fresh
      panelsShownAt = panels
      let nextCovers = exposing ? [] : windows
      if covers != nextCovers || coverIDs != (exposing ? [] : ids) || windowFrames != frames { geometryRevision &+= 1 }
      covers = nextCovers
      coverIDs = exposing ? [] : ids
      windowFrames = frames
      applicationFrames = exposing ? [] : Array(frames.values)
      cards = checked
    }

    for entry in list {
      guard let pid = entry.pid, pid != ownPID,
        let layer = entry.layer, layer >= 0, layer < maxLayer,
        var bounds = entry.bounds,
        let alpha = entry.alpha, alpha > 0.3
      else { continue }
      let id = entry.id ?? 0
      if queried, layer == 0, id != 0 {
        if windowFrames[id] == nil {
          presentationUntil = max(presentationUntil, now + 0.4)
        } else if let old = windowFrames[id] {
          // Genie/restore bounds change in both dimensions. This is a
          // presentation transform, never a physical resize impulse.
          let widthRatio = bounds.width / max(1, old.width)
          let heightRatio = bounds.height / max(1, old.height)
          if (widthRatio < 0.88 && heightRatio < 0.88) || (widthRatio > 1.14 && heightRatio > 1.14) {
            presentationUntil = max(presentationUntil, now + 0.45)
          }
        }
      }
      fresh[id] = alpha
      if leaving[id] != nil { continue }
      // A window fading out is closing or hiding: its snow falls as the fade begins.
      let fading = alpha < 0.98 && alpha < (alphas[id] ?? 0) - 0.01
      // Context menus fade on dismissal too. Only an application window's
      // presentation can move the entire foreground weather behind windows.
      if fading && layer == 0 { presentationUntil = max(presentationUntil, now + 0.3) }

      let owner = entry.owner ?? ""
      let shelf = owner == "Dock" && layer == dockLevel
      if shelf {
        if dockOut { continue }
        if fullScreenInView {
          sinkingDock = WindowSurface.dockID
          continue
        }
        // The Dock's window spans the screen; only its shelf along the bottom catches snow.
        guard let dock = dockShelf(now: now) else { continue }
        bounds = dock
        dockOut = true
      }
      // Mission Control's shield, its bar of Spaces, their thumbnails and labels carry no snow.
      if owner == "WindowManager" && layer > 0 {
        if isMissionControl(bounds) { exposing = true }
        continue
      }
      guard bounds.intersects(screen) else { continue }
      // Screen-sized windows above the normal layer (Notification Center, Siri) are transparent overlays.
      if layer > 0 && bounds.width * bounds.height >= screen.width * screen.height * 0.9 {
        continue
      }

      let frame = CGRect(
        x: bounds.minX - screen.minX, y: screen.maxY - bounds.maxY, width: bounds.width,
        height: bounds.height)
      // Keep the supporting edge through zoom/maximize and top-edge resizes.
      // The renderer's menu-bar scissor clips it naturally as it moves out of
      // view; removing the surface here used to park then resurrect its leaves.
      let roomAbove = layer == 0 || (bounds.minY - screen.minY >= menuBarHeight + 6 && frame.maxY < screen.height)
      let onScreen = frame.maxX > 0 && frame.minX < screen.width && frame.maxY > 0
      let fills = fillsScreen(bounds)

      if layer < dockLevel && !fading { windows.append(frame); ids.append(id) }
      if layer == 0 && !fading && id != 0 { frames[id] = frame }
      let coverOnly = coverOnlyOwners.contains(owner) && !shelf
      if layer < Int(CGWindowLevelForKey(.popUpMenuWindow)),
        roomAbove && onScreen && (layer == 0 || !fills) && !coverOnly && !fading
        && bounds.width >= (shelf ? 32 : 80) && bounds.height >= (shelf ? 10 : 40), id != 0,
        shelf || !isCard(id, bounds, into: &checked)
      {
        // Search bars like Spotlight are capsules: low and wide, with fully rounded ends.
        let capsule =
          !shelf
          && (owner.lowercased().contains("spotlight")
            || (bounds.height <= 90 && bounds.width >= bounds.height * 3))
        let corner =
          shelf
          ? Dock.cornerRadius(height: bounds.height) : capsule ? min(bounds.height / 2, 32) : 18
        let radius = min(corner, bounds.width / 2, bounds.height / 2)
        let region = CGRect(
          x: frame.minX, y: frame.maxY - radius, width: frame.width, height: 40 + radius)
        if layer > 0 && !shelf { panels[id] = panelsShownAt[id] ?? now }
        surfaces.append(
          WindowSurface(
            id: shelf ? WindowSurface.dockID : id,
            frame: frame,
            blockers: blockers.filter { $0.intersects(region) },
            cornerRadius: radius,
            cornerExponent: capsule ? 2 : 2.5,
            isDock: shelf
          ))
      }
      blockers.append(frame)
    }
    if !dockOut { dockShownAt = nil }
    return exposing ? surfaces.filter(\.isDock) : surfaces
  }

  /// Stage Manager shows the windows of other stages as small tilted cards: the list gives the box around a card,
  /// while the window keeps its real size.
  private func isCard(
    _ id: CGWindowID, _ bounds: CGRect,
    into checked: inout [CGWindowID: (bounds: CGRect, card: Bool)]
  ) -> Bool {
    let card: Bool
    if let known = cards[id], known.bounds.size == bounds.size {
      card = known.card
    } else if let real = SkyLight.bounds(of: id) {
      card = bounds.width < real.width * 0.6 && bounds.height < real.height * 0.6
    } else {
      card = false
    }
    checked[id] = (bounds, card)
    return card
  }
}

/// An entry of the window list, read straight off Core Foundation: bridging the whole list into Swift dictionaries
/// at every poll costs more than all the rest of the poll.
private struct ListedWindow {
  let id: CGWindowID?
  let pid: Int32?
  let layer: Int?
  let bounds: CGRect?
  let alpha: Double?
  let owner: String?
  let onScreen: Bool?

  static func all(in list: CFArray?) -> [ListedWindow] {
    guard let list else { return [] }
    return (0..<CFArrayGetCount(list)).compactMap { i in
      guard let entry = CFArrayGetValueAtIndex(list, i) else { return nil }
      return ListedWindow(Unmanaged<CFDictionary>.fromOpaque(entry).takeUnretainedValue())
    }
  }

  private init(_ entry: CFDictionary) {
    let number: Int64? = Self.number(entry, kCGWindowNumber, .sInt64Type)
    id = number.flatMap { CGWindowID(exactly: $0) }
    pid = Self.number(entry, kCGWindowOwnerPID, .sInt32Type)
    layer = Self.number(entry, kCGWindowLayer, .longType)
    alpha = Self.number(entry, kCGWindowAlpha, .doubleType)
    bounds = Self.value(entry, kCGWindowBounds, CFDictionaryGetTypeID()).flatMap {
      CGRect(dictionaryRepresentation: unsafeBitCast($0, to: CFDictionary.self))
    }
    owner = Self.value(entry, kCGWindowOwnerName, CFStringGetTypeID()).map {
      unsafeBitCast($0, to: CFString.self) as String
    }
    if let flag = Self.value(entry, kCGWindowIsOnscreen, CFBooleanGetTypeID()) {
      onScreen = CFBooleanGetValue(unsafeBitCast(flag, to: CFBoolean.self))
    } else {
      let flag: Int32? = Self.number(entry, kCGWindowIsOnscreen, .sInt32Type)
      onScreen = flag == 0 ? false : flag == 1 ? true : nil
    }
  }

  private static func value(_ entry: CFDictionary, _ key: CFString, _ type: CFTypeID) -> AnyObject?
  {
    guard let raw = CFDictionaryGetValue(entry, Unmanaged.passUnretained(key).toOpaque()) else {
      return nil
    }
    let value = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
    return CFGetTypeID(value) == type ? value : nil
  }

  /// Nil unless the number fits `type` exactly, as a cast from NSNumber would be.
  private static func number<T: Numeric & BitwiseCopyable>(
    _ entry: CFDictionary, _ key: CFString, _ type: CFNumberType
  ) -> T? {
    guard let value = value(entry, key, CFNumberGetTypeID()) else { return nil }
    var result: T = 0
    let exact = withUnsafeMutableBytes(of: &result) {
      CFNumberGetValue(unsafeBitCast(value, to: CFNumber.self), type, $0.baseAddress)
    }
    return exact ? result : nil
  }
}

/// A Space sliding on by itself after a swipe. The window list reports it a few frames behind the screen, but the
/// system eases it to a stop like a critically damped spring, always as stiff: a few reports tell its path, and the
/// snow keeps to that path however unevenly the list reports, until the reports leave it.
private struct Glide {
  /// The spring's natural frequency, in radians a second; it settles in about half a second.
  private static let stiffness = 13.0
  /// How far ahead of the window list's last report the screen shows the Space.
  private static let lookahead = 0.042
  private static let samples = 6

  /// How far the Space has slid since the slide began, as the window list reported it at each recent poll.
  private var path: [(time: Double, offset: Double)] = []
  private var offset = 0.0
  /// Whether, after each of the last few polls, the windows moved on within a few milliseconds.
  private var movedSoon: [Bool] = []
  /// Polls in a row that found the Space where it was.
  private var stills = 0
  /// The path the Space is taken to follow.
  private var spring: Spring?
  /// Reports in a row off that path.
  private var misses = 0
  /// How far the lead has come in, from none of it to all.
  private var weight = 0.0
  private var predicted = 0.0
  /// Where the windows rest on their Spaces, as offsets of the slide: one of them is where the slide stops.
  private var rests: [Double] = []
  /// What's left of the difference between the path given up and the one taking over, eased away over a few frames.
  private var carry = 0.0

  mutating func noteMovedSoon(_ moved: Bool) {
    movedSoon = (movedSoon + [moved]).suffix(5)
  }

  /// How far ahead of the window list to draw the Space's snow at this poll; `pitch` is how far apart Spaces slide past.
  mutating func lead(now: Double, shift: CGFloat?, toRest: [Double], pitch: Double) -> CGFloat {
    var refit = false
    if let shift, shift != 0 {
      offset += Double(shift)
      // A window rests on its own Space; the slide may stop there, or a Space either way along, if that one
      // has no windows to tell.
      rests = toRest.flatMap { [offset + $0, offset + $0 - pitch, offset + $0 + pitch] }
      path = (path + [(now, offset)]).suffix(Self.samples)
      stills = 0
      if let spring {
        // A report may show the Space as it was up to a frame and a half before the poll, under load more so.
        let (early, late) = (spring.offset(at: now - 0.025), spring.offset(at: now))
        if offset < min(early, late) - 6 || offset > max(early, late) + 6 {
          misses += 1
          refit = true
        } else {
          misses = 0
        }
      } else {
        refit = true
      }
    } else {
      stills += 1
    }
    // Fingers on the trackpad again, or a Space that stopped short of where the path ends.
    if movedSoon.filter({ $0 }).count < 2 || stills >= 3 || misses >= 2 {
      spring = nil
      misses = 0
    } else if refit, let fit = fitSpring() ?? (spring == nil ? launch() : nil) {
      if let spring {
        carry += spring.offset(at: now + Self.lookahead) - fit.offset(at: now + Self.lookahead)
      }
      spring = fit
      misses = 0
    }
    carry = spring == nil ? 0 : carry * 0.6
    if let spring {
      predicted = spring.lead(at: now + Self.lookahead, from: offset, carry: carry)
      // A path gone wrong can't fling the snow far: never more than the Space covers in a few frames.
      if let velocity {
        predicted = min(max(predicted, -abs(velocity) * 0.08), abs(velocity) * 0.08)
      }
    }
    weight = min(max(weight + (spring != nil ? 1 : -1) / 6, 0), 1)
    if weight == 0 { predicted = 0 }
    // Eased at both ends, so the snow speeds up to catch the Space, and slows back to it, without a jolt.
    let share = weight * weight * (3 - 2 * weight)
    return CGFloat(share * predicted)
  }

  /// How fast the Space went over the last three frames or more, in points a second: under load the list skips
  /// a frame, then makes up for it in one step.
  private var velocity: Double? {
    guard let to = path.last, let from = path.last(where: { to.time - $0.time >= 0.045 }) else {
      return nil
    }
    return (to.offset - from.offset) / (to.time - from.time)
  }

  /// The nearest place ahead where the slide can stop: it carries the Space on by one, or back where it was.
  private var nextRest: Double? {
    guard let to = path.last, let velocity else { return nil }
    return rests.filter { ($0 - to.offset) * velocity > 0 }.min {
      abs($0 - to.offset) < abs($1 - to.offset)
    }
  }

  /// Before there are reports enough to fit, the spring that leaves the last report as fast as the Space got
  /// there, headed for the nearest place ahead where it could stop.
  private func launch() -> Spring? {
    guard let to = path.last, let velocity, abs(velocity) > 600, let target = nextRest else {
      return nil
    }
    // Through the report, with its slope there the Space's velocity.
    let a = to.offset - target
    return Spring(target: target, a: a, b: velocity + Self.stiffness * a, time: to.time, rms: 0)
  }

  /// The spring through the last few reports. Headed where some window rests, it takes only four; with no window
  /// to tell, five decide on a target of their own.
  private func fitSpring() -> Spring? {
    guard let last = path.last else { return nil }
    let recent = path.filter { last.time - $0.time < 0.2 }
    guard recent.count >= 4 else { return nil }
    let speed = abs(last.offset - recent[0].offset) / Double(recent.count - 1)
    let tolerance = 3 + 0.1 * speed
    if let target = nextRest {
      // The last four only: the ones before may still be the fingers' push.
      let latest = Array(recent.suffix(4))
      guard latest[3].time - latest[0].time < 0.12,
        let held = fit(latest, target: target, at: last.time), held.rms < tolerance
      else { return nil }
      return held
    }
    guard rests.isEmpty, recent.count >= 5, let free = fit(recent, target: nil, at: last.time),
      free.rms < tolerance
    else { return nil }
    return free
  }

  /// Least squares through the reports, with the target given or found with the rest.
  private func fit(_ reports: [(time: Double, offset: Double)], target: Double?, at time: Double)
    -> Spring?
  {
    var m = [[Double]](repeating: [0, 0, 0], count: 3)
    var v = [0.0, 0.0, 0.0]
    for (t, offset) in reports {
      let tau = t - time
      let decay = exp(-Self.stiffness * tau)
      let row = [1, decay, tau * decay]
      for i in 0..<3 {
        v[i] += row[i] * offset
        for j in 0..<3 { m[i][j] += row[i] * row[j] }
      }
    }
    let c: [Double]
    if let target {
      // The two other rows, with the target's share moved to the right.
      let d = m[1][1] * m[2][2] - m[1][2] * m[2][1]
      guard abs(d) > 1e-12 else { return nil }
      let v1 = v[1] - m[1][0] * target
      let v2 = v[2] - m[2][0] * target
      c = [target, (v1 * m[2][2] - m[1][2] * v2) / d, (m[1][1] * v2 - v1 * m[2][1]) / d]
    } else {
      func det(_ a: [[Double]]) -> Double {
        a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1]
          * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
          + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
      }
      let d = det(m)
      guard abs(d) > 1e-12 else { return nil }
      // Cramer's rule: each coefficient from the matrix with its column swapped for the right-hand side.
      c = (0..<3).map { k in
        det((0..<3).map { i in (0..<3).map { j in j == k ? v[i] : m[i][j] } }) / d
      }
    }
    var spring = Spring(target: c[0], a: c[1], b: c[2], time: time, rms: 0)
    spring.rms = sqrt(
      reports.map { pow(spring.offset(at: $0.time) - $0.offset, 2) }.reduce(0, +)
        / Double(reports.count))
    return spring
  }

  /// offset(t) = target + (a + b·τ)·e^(−ωτ), τ from `time`.
  private struct Spring {
    let target, a, b, time: Double
    var rms: Double

    func offset(at t: Double) -> Double {
      let tau = t - time
      return target + (a + b * tau) * exp(-Glide.stiffness * tau)
    }

    /// Never past where the spring comes to rest, nor back the way it came.
    func lead(at t: Double, from offset: Double, carry: Double) -> Double {
      let remaining = target - offset
      let lead = self.offset(at: t) + carry - offset
      return lead * remaining <= 0 ? 0 : abs(lead) > abs(remaining) ? remaining : lead
    }
  }
}

enum SkyLight {
  #if APP_STORE
  // App Store builds use public window-list geometry and Space notifications.
  static let connection: Int32? = nil
  static func function<T>(_ name: String, as type: T.Type) -> T? { nil }
  static func bounds(of window: CGWindowID) -> CGRect? { nil }
  #else
  private static let handle = dlopen(
    "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

  static let connection: Int32? = function(
    "SLSMainConnectionID", as: (@convention(c) () -> Int32).self
  ).map { $0() }

  static func function<T>(_ name: String, as type: T.Type) -> T? {
    dlsym(handle, name).map { unsafeBitCast($0, to: type) }
  }

  private typealias Bounds =
    @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<CGRect>) -> Int32
  private static let windowBounds = function("SLSGetWindowBounds", as: Bounds.self)

  /// A window's frame on its own Space, in the window list's coordinates: unlike the list, it stays put as the Space slides.
  static func bounds(of window: CGWindowID) -> CGRect? {
    guard let connection, let windowBounds else { return nil }
    var bounds = CGRect.zero
    return windowBounds(connection, window, &bounds) == 0 ? bounds : nil
  }
  #endif
}

/// Which Spaces windows are on, through private SkyLight calls; when they're unavailable, nothing can be told.
#if APP_STORE
enum Spaces {
  static func invalidate() {}
  static func current() -> Set<UInt64>? { nil }
  static func fullScreen() -> Set<UInt64>? { nil }
  static func fullScreen(on display: CGDirectDisplayID) -> (spaces: Set<UInt64>, showing: Bool)? { nil }
  static func of(_ window: CGWindowID) -> Set<UInt64>? { nil }
}
#else
enum Spaces {
  private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
  private typealias DisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

  private static let spacesForWindows = SkyLight.function(
    "SLSCopySpacesForWindows", as: SpacesForWindows.self)
  private static let displaySpaces = SkyLight.function(
    "SLSCopyManagedDisplaySpaces", as: DisplaySpaces.self)
  private static var displaySnapshot: (at: Double, value: [[String: Any]])?
  private static var displayUUIDs: [CGDirectDisplayID: String] = [:]
  private static var memberships = WindowMetadataCache<Set<UInt64>>()
  static func invalidate() { displaySnapshot = nil; memberships.invalidate() }
  private static func displays() -> [[String: Any]]? {
    let now = CACurrentMediaTime()
    if let displaySnapshot, now - displaySnapshot.at < 0.08 { return displaySnapshot.value }
    guard let connection = SkyLight.connection,
      let value = displaySpaces?(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
    displaySnapshot = (now, value)
    return value
  }

  /// The Space showing on each display.
  static func current() -> Set<UInt64>? {
    guard let displays = displays()
    else { return nil }
    let spaces = displays.compactMap { ($0["Current Space"] as? [String: Any]).flatMap(id) }
    return spaces.isEmpty ? nil : Set(spaces)
  }

  /// The Spaces of apps in full screen, on every display.
  static func fullScreen() -> Set<UInt64>? {
    guard let displays = displays()
    else { return nil }
    // Type 4 is a full-screen app's Space; a desktop is type 0.
    let spaces = displays.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }
    return Set(spaces.filter { ($0["type"] as? NSNumber)?.intValue == 4 }.compactMap(id))
  }

  /// The Spaces of apps in full screen on a display, and whether one of them is showing.
  static func fullScreen(on display: CGDirectDisplayID) -> (spaces: Set<UInt64>, showing: Bool)? {
    guard let displays = displays()
    else { return nil }
    if displayUUIDs[display] == nil, let uuid = CGDisplayCreateUUIDFromDisplayID(display) {
      displayUUIDs[display] = CFUUIDCreateString(nil, uuid.takeRetainedValue()) as String
    }
    let uuid = displayUUIDs[display]
    // Without separate Spaces for each display there is one entry, "Main", for them all.
    guard
      let entry = displays.first(where: { $0["Display Identifier"] as? String == uuid })
        ?? (displays.count == 1 ? displays.first : nil)
    else { return nil }
    let spaces = (entry["Spaces"] as? [[String: Any]] ?? []).filter {
      ($0["type"] as? NSNumber)?.intValue == 4
    }.compactMap(id)
    let current = entry["Current Space"] as? [String: Any]
    return (Set(spaces), (current?["type"] as? NSNumber)?.intValue == 4)
  }

  static func of(_ window: CGWindowID) -> Set<UInt64>? {
    memberships.value(for: window, now: CACurrentMediaTime()) { readMembership(of: window) }
  }
  private static func readMembership(of window: CGWindowID) -> Set<UInt64>? {
    // 7 asks for the window's Spaces of every kind.
    guard let connection = SkyLight.connection,
      let spaces = spacesForWindows?(connection, 7, [NSNumber(value: window)] as CFArray)?
        .takeRetainedValue() as? [NSNumber],
      !spaces.isEmpty
    else { return nil }
    return Set(spaces.map(\.uint64Value))
  }

  private static func id(_ space: [String: Any]) -> UInt64? {
    (space["ManagedSpaceID"] as? NSNumber)?.uint64Value ?? (space["id64"] as? NSNumber)?.uint64Value
  }
}

#endif

/// The Dock's shelf. The window list only has a screen-sized window for the Dock, so its place comes from the
/// window server through a private SkyLight call; should that call ever go away, the Dock simply stays bare.
private enum Dock {
  private typealias GetRect =
    @convention(c) (Int32, UnsafeMutablePointer<CGRect>, UnsafeMutablePointer<Int32>) -> Int32

  static let revealTime: CFTimeInterval = 0.2

  #if !APP_STORE
  private static let getRect = SkyLight.function("SLSGetDockRectWithReason", as: GetRect.self)
  #endif

  /// The room the Dock keeps along the screen edge, in the window list's coordinates.
  /// An auto-hidden Dock keeps its span but no height, even while it is out.
  static var reserved: CGRect? {
    #if APP_STORE
    return nil
    #else
    guard let connection = SkyLight.connection, let getRect else { return nil }
    var rect = CGRect.zero
    var reason: Int32 = 0
    guard getRect(connection, &rect, &reason) == 0, rect.width > 0 else { return nil }
    return rect
    #endif
  }

  /// The room a Dock of the current icon size keeps when it stays out.
  static var height: CGFloat {
    #if APP_STORE
    return 72 // Only a search band here; the actual shelf comes from public capture.
    #else
    let tile = UserDefaults(suiteName: "com.apple.dock")?.double(forKey: "tilesize") ?? 0
    return (tile > 0 ? tile : 48) * 86 / 60
    #endif
  }

  /// The visible shelf within the room the Dock keeps: it floats a few points above the screen edge.
  static func shelf(in room: CGRect) -> CGRect {
    CGRect(x: room.minX, y: room.minY + 1, width: room.width, height: room.height - 7)
  }

  static func cornerRadius(height: CGFloat) -> CGFloat {
    height * 0.42
  }
}
