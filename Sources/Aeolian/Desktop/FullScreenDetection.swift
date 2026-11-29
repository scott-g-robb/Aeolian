import CoreGraphics

/// Public geometry fallback when a macOS version cannot report managed Spaces.
/// Full-screen windows may stop below a camera housing's safe area. Exclude
/// only that hardware strip; a maximized window still stops above the Dock.
/// The union also handles Split View without requiring private Spaces APIs.
enum FullScreenDetection {
  static func coversDisplay(_ display: CGRect, windows: [CGRect], safeAreaTop: CGFloat = 0) -> Bool {
    let inset = min(max(0, safeAreaTop.isFinite ? safeAreaTop : 0), display.height * 0.1)
    let screen = CGRect(x: display.minX, y: display.minY + inset,
      width: display.width, height: display.height - inset)
    guard screen.width > 0, screen.height > 0 else { return false }
    let clipped = windows.filter { $0.width > 80 && $0.height > 80 }.map { $0.intersection(screen) }
      .filter { !$0.isNull && !$0.isEmpty }
    guard WindowCoverage.fraction(of: screen, windows: clipped) >= 0.995 else { return false }
    // Window-server rounding may add a point below the hardware safe inset.
    let top = CGRect(x: screen.minX, y: screen.minY + 2, width: screen.width, height: 4)
    let bottom = CGRect(x: screen.minX, y: screen.maxY - 4, width: screen.width, height: 4)
    return WindowCoverage.fraction(of: top, windows: clipped) > 0.98
      && WindowCoverage.fraction(of: bottom, windows: clipped) > 0.98
  }
}

extension FullScreenDetection {
  /// Full-height windows that are partly on this display during a horizontal Space swipe.
  static func crossingWindows(_ display: CGRect, windows: [CGRect], safeAreaTop: CGFloat) -> [CGRect] {
    guard display.width > 0, display.height > 0 else { return [] }
    let inset = min(max(0, safeAreaTop), display.height * 0.1)
    return windows.filter { window in
      guard window.width >= display.width - 4, window.minY <= display.minY + inset + 4,
        window.maxY >= display.maxY - 3 else { return false }
      let width = window.intersection(display).width
      return width > 1 && width < display.width - 1
    }
  }

  static func desktopSlide(in display: CGRect, crossing: [CGRect], desktopFrames: [CGRect]) -> DesktopFrameSlide? {
    let translated = desktopFrames.filter { isTranslatedDesktop($0, on: display) }
    if crossing.isEmpty {
      // The fullscreen window may leave the list before the desktop finishes moving.
      let offsets = Set(translated.map { $0.minX - display.minX })
      guard offsets.count == 1, let offset = offsets.first else { return nil }
      return DesktopFrameSlide(offset: offset,
        visible: display.intersection(display.offsetBy(dx: offset, dy: 0)).offsetBy(dx: -display.minX, dy: -display.minY))
    }
    // Two crossing fullscreen apps can leave a small seam, with no desktop in it.
    guard crossing.count == 1, let window = crossing.first else { return nil }
    let exposed = window.minX > display.minX
      ? CGRect(x: display.minX, y: display.minY, width: window.minX - display.minX, height: display.height)
      : CGRect(x: window.maxX, y: display.minY, width: display.maxX - window.maxX, height: display.height)
    let inferredOffset = window.minX > display.minX ? exposed.maxX - display.maxX : exposed.minX - display.minX
    let expected = display.offsetBy(dx: inferredOffset, dy: 0)
    let desktop = translated.filter { frame in
      abs(frame.minX - expected.minX) <= 92 && frame.intersects(exposed)
    }.min { abs($0.minX - expected.minX) < abs($1.minX - expected.minX) }
    // Without a translated desktop window, wait until the visible strip is wider than the Space gap.
    guard desktop != nil || exposed.width > 64 else { return nil }
    let visible = (desktop.map { exposed.intersection($0) } ?? exposed).offsetBy(dx: -display.minX, dy: -display.minY)
    return DesktopFrameSlide(offset: desktop.map { $0.minX - display.minX } ?? inferredOffset, visible: visible)
  }

  static func isTranslatedDesktop(_ frame: CGRect, on display: CGRect) -> Bool {
    abs(frame.width - display.width) <= 4 && abs(frame.height - display.height) <= 4
      && abs(frame.midY - display.midY) < 4 && abs(frame.minX - display.minX) > 1.5 && frame.intersects(display)
  }
}

struct DesktopFrameSlide: Equatable {
  let offset: CGFloat
  let visible: CGRect
}

enum DesktopFramePresentation: Equatable {
  case desktop, slide(DesktopFrameSlide), uncovering([CGRect]), hidden
}

struct DesktopPresentation {
  static let quietTime = 0.08
  private var quietUntil: Double = -.infinity
  private var horizontalUntil: Double = -.infinity
  private var uncoveredSince: Double?
  private(set) var hidden = false
  private(set) var suspended = false
  private(set) var settling = false
  private(set) var frame: DesktopFramePresentation = .desktop

  mutating func hold(at now: Double, horizontal: Bool = false) {
    quietUntil = max(quietUntil, now + Self.quietTime)
    if horizontal { horizontalUntil = now + Self.quietTime * 2 }
  }

  mutating func update(now: Double, fullScreen: Bool, moving: Bool, showOverFullScreen: Bool,
    fullyCovered: Bool = false, crossingFullScreen: Bool = false, slide: DesktopFrameSlide? = nil,
    exitingWindows: [CGRect] = [], desktopPartiallyVisible: Bool = false) {
    if moving {
      hold(at: now, horizontal: crossingFullScreen || slide != nil)
      if slide != nil { quietUntil = max(quietUntil, now + 0.34) }
    }
    settling = now < quietUntil || desktopPartiallyVisible
    if showOverFullScreen {
      hidden = false
      uncoveredSince = nil
    } else if fullScreen {
      uncoveredSince = nil
      if fullyCovered || !settling { hidden = true }
    } else if hidden {
      // Keep the overlay hidden across gaps in geometry between two fullscreen Spaces.
      if desktopPartiallyVisible { uncoveredSince = nil } else if uncoveredSince == nil { uncoveredSince = now }
      if !settling, let uncoveredSince, now - uncoveredSince >= Self.quietTime {
        hidden = false
        self.uncoveredSince = nil
      }
    }
    suspended = hidden || settling

    if showOverFullScreen || !suspended {
      frame = .desktop
    } else if fullyCovered {
      frame = .hidden
    } else if let slide {
      frame = .slide(slide)
    } else if fullScreen || crossingFullScreen {
      frame = .hidden
    } else if now >= horizontalUntil && hidden {
      // Same-space fullscreen exits uncover the old frame before simulation restarts.
      frame = exitingWindows.isEmpty ? .desktop : .uncovering(exitingWindows)
    }
  }

  var needsFastSampling: Bool { settling || uncoveredSince != nil }
  func isTrackingHorizontalMotion(at now: Double) -> Bool { now < horizontalUntil }
}

struct DesktopMotionRate {
  private var start: Double = 1
  private var velocity: Double = 0
  private(set) var target: Float = 1
  private var startedAt: Double = 0
  private var duration: Double = 0

  func rate(at now: Double) -> Float {
    Float(min(1, max(0, sample(at: now).rate)))
  }

  private func sample(at now: Double) -> (rate: Double, velocity: Double) {
    let goal = Double(target)
    guard duration > 0, now - startedAt < duration else { return (goal, 0) }
    let t = max(0, now - startedAt)
    let decay = 9 / duration
    let difference = start - goal
    let slope = velocity + decay * difference
    let envelope = exp(-decay * t)
    return (goal + (difference + slope * t) * envelope, (velocity - decay * slope * t) * envelope)
  }

  mutating func ease(to speed: Float, at now: Double, over duration: Double) {
    let previous = sample(at: now)
    start = min(1, max(0, previous.rate))
    velocity = previous.rate < 0 || previous.rate > 1 ? 0 : previous.velocity
    target = speed
    startedAt = now
    self.duration = duration
  }
}

struct HorizontalSpaceGesture {
  private var origin: CGPoint?
  private var confirmed = false

  mutating func showsSwipe(centre: CGPoint?, fingers: Int) -> Bool {
    guard fingers >= 3, let centre else {
      origin = nil
      confirmed = false
      return false
    }
    guard let origin else {
      self.origin = centre
      return false
    }
    let horizontal = abs(centre.x - origin.x)
    let vertical = abs(centre.y - origin.y)
    confirmed = confirmed || (horizontal > 0.023 && horizontal > vertical * 1.7)
    return confirmed
  }
}
