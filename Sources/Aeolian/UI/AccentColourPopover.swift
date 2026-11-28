import AppKit

final class AccentColourPicker: NSView {
  private let field = SaturationBrightnessField()
  private let hue = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
  private let hex = NSTextField()
  private let preview = AccentColourPreview()
  private lazy var sampler = NSColorSampler()
  private var components: [NSSlider] = []
  private var values: [NSTextField] = []
  private(set) var colour: NSColor
  var changed: (NSColor) -> Void = { _ in }
  var samplingChanged: (Bool) -> Void = { _ in }

  init(colour: NSColor) {
    self.colour = colour.usingColorSpace(.sRGB) ?? Self.rgb(hue: 0.58, saturation: 1, brightness: 1)
    super.init(frame: CGRect(x: 0, y: 0, width: 300, height: 387))

    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -14),
    ])

    let title = NSTextField(labelWithString: L("Custom accent"))
    title.font = .systemFont(ofSize: 13, weight: .semibold)
    stack.addArrangedSubview(title)

    field.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(field)
    field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    field.heightAnchor.constraint(equalToConstant: 152).isActive = true
    field.changed = { [weak self] saturation, brightness in
      self?.select(saturation: saturation, brightness: brightness)
    }

    func row(_ title: String, _ slider: NSSlider, _ value: NSTextField? = nil) {
      let label = NSTextField(labelWithString: L(title))
      label.font = .systemFont(ofSize: 11)
      label.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
      label.setContentCompressionResistancePriority(.required, for: .horizontal)
      let row = NSStackView(views: [label, slider] + (value.map { [$0] } ?? []))
      row.spacing = 8
      stack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    hue.cell = HueSliderCell()
    hue.minValue = 0
    hue.maxValue = 1
    hue.isContinuous = true
    hue.target = self
    hue.action = #selector(hueChanged)
    hue.controlSize = .small
    hue.setAccessibilityLabel(L("Hue"))
    row("Hue", hue)

    preview.widthAnchor.constraint(equalToConstant: 76).isActive = true
    preview.heightAnchor.constraint(equalToConstant: 35).isActive = true
    hex.placeholderString = "#RRGGBB"
    hex.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    hex.target = self
    hex.action = #selector(hexChanged)
    hex.setAccessibilityLabel(L("Hex colour"))
    let eyedropper = NSButton(image: NSImage(systemSymbolName: "eyedropper",
      accessibilityDescription: L("Pick a colour from the screen")) ?? NSImage(),
      target: self, action: #selector(sampleColour(_:)))
    eyedropper.bezelStyle = .rounded
    eyedropper.setAccessibilityLabel(L("Pick a colour from the screen"))
    eyedropper.toolTip = L("Pick a colour from the screen")
    let code = NSStackView(views: [preview, hex, eyedropper])
    code.alignment = .centerY
    code.spacing = 10
    stack.addArrangedSubview(code)
    code.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    for (index, name) in ["Red", "Green", "Blue"].enumerated() {
      let slider = NSSlider(value: 0, minValue: 0, maxValue: 255, target: self, action: #selector(rgbChanged))
      slider.controlSize = .small
      slider.isContinuous = true
      slider.setAccessibilityLabel(L(name))
      let value = NSTextField()
      value.tag = index
      value.target = self
      value.action = #selector(componentChanged(_:))
      value.alignment = .right
      value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
      value.setAccessibilityLabel(L(name))
      let format = NumberFormatter()
      format.minimum = 0
      format.maximum = 255
      format.maximumFractionDigits = 0
      value.formatter = format
      value.widthAnchor.constraint(equalToConstant: 40).isActive = true
      components.append(slider)
      values.append(value)
      row(name, slider, value)
    }
    updateHSV()
    refresh()
  }

  required init?(coder: NSCoder) { nil }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    dirtyRect.fill()
  }

  func setColour(_ value: NSColor) {
    guard let value = value.usingColorSpace(.sRGB) else { return }
    colour = NSColor(srgbRed: min(1, max(0, value.redComponent)),
      green: min(1, max(0, value.greenComponent)), blue: min(1, max(0, value.blueComponent)), alpha: 1)
    updateHSV()
    refresh()
    changed(colour)
  }

  private func updateHSV() {
    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
    colour.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
    if s > 0.0001 && b > 0.0001 { hue.doubleValue = Double(h) }
    field.saturation = s
    field.brightness = b
  }

  // The hue slider and the saturation/brightness field share an sRGB colour model.
  // Keeping the slider value on field drags also preserves hue through black and white.
  func select(saturation: CGFloat, brightness: CGFloat) {
    field.saturation = saturation
    field.brightness = brightness
    colour = Self.rgb(hue: CGFloat(hue.doubleValue), saturation: saturation, brightness: brightness)
    refresh()
    changed(colour)
  }

  fileprivate static func rgb(hue: CGFloat, saturation: CGFloat, brightness: CGFloat) -> NSColor {
    let h = (hue - floor(hue)) * 6
    func channel(_ offset: CGFloat) -> CGFloat {
      let sector = (h + offset).truncatingRemainder(dividingBy: 6)
      return brightness * (1 - saturation * max(0, min(sector, 4 - sector, 1)))
    }
    return NSColor(srgbRed: channel(5), green: channel(3), blue: channel(1), alpha: 1)
  }

  private func refresh() {
    field.hue = CGFloat(hue.doubleValue)
    field.needsDisplay = true
    let rgb = [colour.redComponent, colour.greenComponent, colour.blueComponent].map { Int(($0 * 255).rounded()) }
    for i in rgb.indices {
      components[i].integerValue = rgb[i]
      values[i].integerValue = rgb[i]
    }
    hex.stringValue = String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
    preview.colour = colour
    preview.setAccessibilityValue(hex.stringValue)
  }

  @objc private func sampleColour(_ sender: NSButton) {
    sender.isEnabled = false
    samplingChanged(true)
    sampler.show { [weak self, weak sender] value in
      guard let self else { return }
      sender?.isEnabled = true
      samplingChanged(false)
      if let value { setColour(value) }
    }
  }

  @objc private func hueChanged() { select(saturation: field.saturation, brightness: field.brightness) }
  @objc private func rgbChanged() { applyRGB(components.map(\.integerValue)) }
  @objc private func componentChanged(_ sender: NSTextField) {
    var rgb = components.map(\.integerValue)
    rgb[sender.tag] = sender.integerValue
    applyRGB(rgb)
  }
  private func applyRGB(_ rgb: [Int]) {
    setColour(NSColor(srgbRed: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: 1))
  }
  @objc private func hexChanged() {
    let text = hex.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
    guard digits.count == 6, let n = UInt32(digits, radix: 16) else { refresh(); return }
    applyRGB([Int((n >> 16) & 255), Int((n >> 8) & 255), Int(n & 255)])
  }
}

private final class HueSliderCell: NSSliderCell {
  private static let spectrum = NSGradient(colors: (0...6).map {
    AccentColourPicker.rgb(hue: CGFloat($0) / 6, saturation: 1, brightness: 0.95)
  })

  override func drawBar(inside rect: NSRect, flipped: Bool) {
    let bar = CGRect(x: rect.minX, y: rect.midY - 2.5, width: rect.width, height: 5)
    Self.spectrum?.draw(in: NSBezierPath(roundedRect: bar, xRadius: 2.5, yRadius: 2.5), angle: 0)
  }
}

private final class AccentColourPreview: NSView {
  var colour = NSColor.systemBlue { didSet { needsDisplay = true } }
  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(true)
    setAccessibilityLabel(L("Colour preview"))
  }
  required init?(coder: NSCoder) { nil }
  override func draw(_ dirtyRect: NSRect) {
    let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
    colour.setFill()
    shape.fill()
    NSColor.labelColor.withAlphaComponent(0.28).setStroke()
    shape.stroke()
  }
}

private final class SaturationBrightnessField: NSView {
  var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 1
  var changed: (CGFloat, CGFloat) -> Void = { _, _ in }

  override func draw(_ dirtyRect: NSRect) {
    let area = bounds.insetBy(dx: 5, dy: 5)
    let path = NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8)
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    let vivid = AccentColourPicker.rgb(hue: hue, saturation: 1, brightness: 1)
    NSGradient(starting: .white, ending: vivid)?.draw(in: area, angle: 0)
    NSGradient(starting: .black, ending: .black.withAlphaComponent(0))?.draw(in: area, angle: 90)
    NSGraphicsContext.restoreGraphicsState()
    let point = CGPoint(x: area.minX + saturation * area.width, y: area.minY + brightness * area.height)
    let ring = NSBezierPath(ovalIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
    ring.lineWidth = 3
    NSColor.black.withAlphaComponent(0.6).setStroke()
    ring.stroke()
    ring.lineWidth = 1.5
    NSColor.white.setStroke()
    ring.stroke()
  }

  override func mouseDown(with event: NSEvent) { updateSelection(event) }
  override func mouseDragged(with event: NSEvent) { updateSelection(event) }

  private func updateSelection(_ event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    let area = bounds.insetBy(dx: 5, dy: 5)
    guard area.width > 0, area.height > 0 else { return }
    changed(max(0, min(1, (p.x - area.minX) / area.width)),
      max(0, min(1, (p.y - area.minY) / area.height)))
  }
}
