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
