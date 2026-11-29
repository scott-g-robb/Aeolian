import AppKit

final class OverlayWindow: NSWindow {
  static let desktopLevel = NSWindow.Level(
    rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
  /// Just under the Dock, so its icons stay in front as they grow under the pointer.
  static let belowDockLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)

  private let frontLevel: NSWindow.Level
  private let fixedSpace: Bool
  private(set) var followsDesktopSpace: Bool

  var behindWindows = false {
    didSet { updateLevel() }
  }
  var behindFullScreenWindow = false {
    didSet { updateLevel() }
  }

  private func updateLevel() {
    var next = behindWindows ? Self.desktopLevel : frontLevel
    if behindFullScreenWindow && next.rawValue >= NSWindow.Level.normal.rawValue {
      next = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
    }
    if level != next { level = next }
  }

  var showsInScreenshots = false {
    didSet { sharingType = showsInScreenshots ? .readOnly : .none }
  }

  init(
    screen: NSScreen,
    level: NSWindow.Level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1),
    fixedSpace: Bool = true,
    followsDesktopSpace: Bool = true
  ) {
    frontLevel = level
    self.fixedSpace = fixedSpace
    self.followsDesktopSpace = followsDesktopSpace
    super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    isReleasedWhenClosed = false
    animationBehavior = .none
    configureCollectionBehavior()
    self.level = level
    sharingType = .none
    setFrame(screen.frame, display: false)
  }

  /// Ordering a window front puts it back on the current Space, so it goes back into the fixed one each time.
  override func orderFrontRegardless() {
    super.orderFrontRegardless()
    holdInPlace()
  }

  /// Keeps the overlay out of the user's Spaces, so a switch between them doesn't carry it off with their windows.
  func holdInPlace() {
    if fixedSpace && !followsDesktopSpace { FixedSpace.hold(self) }
  }

  func followDesktopSpace(_ follows: Bool) {
    guard follows != followsDesktopSpace else { return }
    orderOut(nil)
    followsDesktopSpace = follows
    configureCollectionBehavior()
    orderFrontRegardless()
  }

  private func configureCollectionBehavior() {
    // A managed overlay is a member of the desktop Space. WindowServer
    // translates it with the other desktop windows, including while it is idle.
    collectionBehavior = followsDesktopSpace
      ? [.managed, .fullScreenNone, .ignoresCycle]
      : [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .canJoinAllApplications, .ignoresCycle]
  }

  /// Move only after arriving on a different regular desktop. Keep the window
  /// on its original Space for the entire round trip through fullscreen.
  func onSettledDesktop(_ screen: NSScreen) -> OverlayWindow {
    guard followsDesktopSpace, !isOnActiveSpace else { return self }
    // Ordering an existing managed window front can leave it assigned to its
    // old desktop. Give the same view a window created on the new desktop.
    let replacement = OverlayWindow(screen: screen, level: frontLevel, fixedSpace: fixedSpace)
    replacement.behindWindows = behindWindows
    replacement.behindFullScreenWindow = behindFullScreenWindow
    replacement.showsInScreenshots = showsInScreenshots
    replacement.setFrame(frame, display: false)
    replacement.alphaValue = 0
    replacement.orderFrontRegardless()
    guard replacement.isOnActiveSpace else {
      replacement.orderOut(nil)
      return self
    }
    let view = contentView
    contentView = nil
    replacement.contentView = view
    replacement.alphaValue = alphaValue
    orderOut(nil)
    return replacement
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  // Borderless windows are otherwise pushed below the menu bar.
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
}

/// The live and frozen frame share a native window and the same panel cutouts.
final class OverlaySurfaceView: NSView {
  private let drawableView: NSView
  private let frozenView = NSView()
  private(set) var frozenFrame: CGImage?
  private var frozenTransition = 0
  private let occlusionMask = WindowOcclusionMask()
  private var occludingWindows: [CGRect] = []

  init(drawableView: NSView) {
    self.drawableView = drawableView
    super.init(frame: drawableView.bounds)
    wantsLayer = true
    layer?.masksToBounds = true
    drawableView.autoresizingMask = [.width, .height]
    addSubview(drawableView)
    frozenView.layer = CALayer()
    frozenView.wantsLayer = true
    frozenView.layer?.opacity = 0
    frozenView.isHidden = true
    addSubview(frozenView, positioned: .above, relativeTo: drawableView)
  }

  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    updatePresentation()
  }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    super.resizeSubviews(withOldSize: oldSize)
    updatePresentation()
  }

  func setOccludingWindows(_ frames: [CGRect]) {
    occludingWindows = frames
    updatePresentation()
  }

  func setFrozenFrame(_ image: CGImage?) {
    guard frozenFrame !== image else { return }
    frozenFrame = image
    frozenTransition &+= 1
    let transition = frozenTransition
    let crossfade = window?.occlusionState.contains(.visible) == true
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let image { frozenView.layer?.contents = image; frozenView.isHidden = false }
    if let live = drawableView.layer, let frozen = frozenView.layer {
      setOpacity(image == nil ? 1 : 0, of: live, crossfade: crossfade)
      setOpacity(image == nil ? 0 : 1, of: frozen, crossfade: crossfade)
    }
    updatePresentation()
    CATransaction.commit()
    guard image == nil else { return }
    if crossfade {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
        guard let self, transition == frozenTransition else { return }
        frozenView.isHidden = true
        frozenView.layer?.contents = nil
      }
    } else {
      frozenView.isHidden = true
      frozenView.layer?.contents = nil
    }
  }

  private func setOpacity(_ opacity: Float, of layer: CALayer, crossfade: Bool) {
    let current = layer.presentation()?.opacity ?? layer.opacity
    layer.removeAnimation(forKey: "frozenFrameOpacity")
    layer.opacity = opacity
    if crossfade && current != opacity {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = current
      fade.toValue = opacity
      fade.duration = 0.12
      fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      layer.add(fade, forKey: "frozenFrameOpacity")
    }
  }

  private func updatePresentation() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if frozenFrame != nil, frozenView.frame != drawableView.frame { frozenView.frame = drawableView.frame }
    if let layer { occlusionMask.apply(to: layer, bounds: bounds, excluding: occludingWindows) }
    CATransaction.commit()
  }
}

/// A Space of the app's own that stays on screen through switches between the user's Spaces, the way the Dock and the
/// menu bar do: windows held in it don't slide off with the desktop. Through private SkyLight calls; without them the
/// overlays stay on every Space as before, and slide with them.
#if APP_STORE
enum FixedSpace { static func hold(_ window: NSWindow) {} }
#else
enum FixedSpace {
  private typealias Create = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
  private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
  private typealias Show = @convention(c) (Int32, CFArray) -> Int32
  private typealias Claim = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32

  private static let claim = SkyLight.function(
    "SLSSpaceAddWindowsAndRemoveFromSpaces", as: Claim.self)

  private static let space: UInt64? = {
    guard let connection = SkyLight.connection,
      let create = SkyLight.function("SLSSpaceCreate", as: Create.self),
      let show = SkyLight.function("SLSShowSpaces", as: Show.self)
    else { return nil }
    // 1 keeps Finder from drawing the desktop's icons into it.
    let space = create(connection, 1, nil)
    guard space != 0 else { return nil }
    _ = SkyLight.function("SLSSpaceSetAbsoluteLevel", as: SetLevel.self)?(connection, space, 0)
    _ = show(connection, [NSNumber(value: space)] as CFArray)
    return space
  }()

  static func hold(_ window: NSWindow) {
    guard let connection = SkyLight.connection, let space, let claim, window.windowNumber > 0 else {
      return
    }
    // 7 takes it off every other Space: the current one, the others and the user's.
    _ = claim(connection, space, [NSNumber(value: window.windowNumber)] as CFArray, 7)
  }
}

#endif
