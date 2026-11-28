import AppKit

/// Complete RGB/HSV selection inside a transient, anchored popover. No shared
/// NSColorPanel is created, so navigating away cannot leave a utility window.
final class AccentColourPicker:NSView {
  private let field=SaturationBrightnessField()
  private let hue=NSSlider(value:0,minValue:0,maxValue:1,target:nil,action:nil)
  private let hex=NSTextField()
  private let preview=NSView()
  private var components:[NSSlider]=[]
  private var values:[NSTextField]=[]
  private(set) var colour:NSColor
  var changed:(NSColor)->Void = {_ in}
  init(colour:NSColor) {
    self.colour=colour.usingColorSpace(.sRGB) ?? .systemBlue
    super.init(frame:CGRect(x:0,y:0,width:280,height:390))
    let stack=NSStackView();stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=12
    stack.translatesAutoresizingMaskIntoConstraints=false;addSubview(stack)
    NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:leadingAnchor,constant:18),stack.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-18),stack.topAnchor.constraint(equalTo:topAnchor,constant:16),stack.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-16)])
    let title=NSTextField(labelWithString:L("Custom accent"));title.font = .systemFont(ofSize:13,weight:.semibold);stack.addArrangedSubview(title)
    field.translatesAutoresizingMaskIntoConstraints=false;stack.addArrangedSubview(field)
    field.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true;field.heightAnchor.constraint(equalToConstant:158).isActive=true
    field.changed={ [weak self] s,b in guard let self else{return};setColour(NSColor(calibratedHue:CGFloat(hue.doubleValue),saturation:s,brightness:b,alpha:1)) }
    func row(_ title:String,_ control:NSView,_ value:NSView?=nil) {
      let label=NSTextField(labelWithString:L(title));label.font = .systemFont(ofSize:11);label.widthAnchor.constraint(equalToConstant:34).isActive=true
      let row=NSStackView(views:[label,control]+(value.map{[$0]} ?? []));row.spacing=8
      stack.addArrangedSubview(row);row.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
    }
    hue.target=self;hue.action=#selector(hueChanged);hue.controlSize = .small;hue.setAccessibilityLabel(L("Hue"))
    row("Hue",hue)
    preview.wantsLayer=true;preview.layer?.cornerRadius=5
    preview.widthAnchor.constraint(equalToConstant:27).isActive=true;preview.heightAnchor.constraint(equalToConstant:25).isActive=true
    hex.placeholderString="#RRGGBB";hex.font = .monospacedSystemFont(ofSize:12,weight:.regular);hex.target=self;hex.action=#selector(hexChanged)
    hex.setAccessibilityLabel(L("Hex colour"))
    let code=NSStackView(views:[preview,hex]);code.spacing=10;stack.addArrangedSubview(code);code.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
    for (i,name) in ["Red","Green","Blue"].enumerated() {
      let slider=NSSlider(value:0,minValue:0,maxValue:255,target:self,action:#selector(rgbChanged(_:)));slider.controlSize = .small;slider.tag=i;slider.setAccessibilityLabel(L(name))
      let value=NSTextField();value.tag=i;value.target=self;value.action=#selector(componentChanged(_:));value.alignment = .right;value.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular);value.setAccessibilityLabel("\(name) value")
      let format=NumberFormatter();format.minimum=0;format.maximum=255;format.maximumFractionDigits=0;value.formatter=format
      value.widthAnchor.constraint(equalToConstant:40).isActive=true;components.append(slider);values.append(value);row(name,slider,value)
    }
    refresh()
  }
  required init?(coder:NSCoder){nil}
  func setColour(_ value:NSColor) {
    guard let value=value.usingColorSpace(.sRGB) else{return}
    colour=value;refresh();changed(value)
  }
  private func refresh() {
    var h:CGFloat=0,s:CGFloat=0,b:CGFloat=0,a:CGFloat=0
    colour.getHue(&h,saturation:&s,brightness:&b,alpha:&a)
    if s>0.0001 && b>0.0001 {hue.doubleValue=Double(h)}
    field.hue=CGFloat(hue.doubleValue);field.saturation=s;field.brightness=b;field.needsDisplay=true
    let rgb=[colour.redComponent,colour.greenComponent,colour.blueComponent].map{max(0,min(255,Int(($0*255).rounded())))}
    for i in 0..<3 {components[i].integerValue=rgb[i];values[i].integerValue=rgb[i]}
    hex.stringValue=String(format:"#%02X%02X%02X",rgb[0],rgb[1],rgb[2]);preview.layer?.backgroundColor=colour.cgColor
  }
  @objc private func hueChanged() {setColour(NSColor(calibratedHue:CGFloat(hue.doubleValue),saturation:field.saturation,brightness:field.brightness,alpha:1))}
  @objc private func rgbChanged(_ sender:NSSlider) {applyRGB(components.map(\.integerValue))}
  @objc private func componentChanged(_ sender:NSTextField) {var rgb=components.map(\.integerValue);rgb[sender.tag]=sender.integerValue;applyRGB(rgb)}
  private func applyRGB(_ rgb:[Int]) {setColour(NSColor(srgbRed:CGFloat(rgb[0])/255,green:CGFloat(rgb[1])/255,blue:CGFloat(rgb[2])/255,alpha:1))}
  @objc private func hexChanged() {
    let text=hex.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"#",with:"")
    guard text.count==6,let n=UInt32(text,radix:16) else {refresh();return}
    applyRGB([Int((n>>16)&255),Int((n>>8)&255),Int(n&255)])
  }
}

private final class SaturationBrightnessField:NSView {
  var hue:CGFloat=0,saturation:CGFloat=0,brightness:CGFloat=1
  var changed:(CGFloat,CGFloat)->Void={_,_ in}
  override func draw(_ dirtyRect:NSRect) {
    let area=bounds.insetBy(dx:5,dy:5),path=NSBezierPath(roundedRect:area,xRadius:8,yRadius:8)
    NSGraphicsContext.saveGraphicsState();path.addClip()
    NSColor(calibratedHue:hue,saturation:1,brightness:1,alpha:1).setFill();path.fill()
    NSGradient(starting:NSColor.white,ending:NSColor.white.withAlphaComponent(0))?.draw(in:area,angle:0)
    NSGradient(starting:NSColor.black,ending:NSColor.black.withAlphaComponent(0))?.draw(in:area,angle:90)
    NSGraphicsContext.restoreGraphicsState()
    let point=CGPoint(x:area.minX+saturation*area.width,y:area.minY+brightness*area.height)
    let ring=NSBezierPath(ovalIn:CGRect(x:point.x-5,y:point.y-5,width:10,height:10));ring.lineWidth=3
    NSColor.black.withAlphaComponent(0.6).setStroke();ring.stroke();ring.lineWidth=1.5;NSColor.white.setStroke();ring.stroke()
  }
  override func mouseDown(with event:NSEvent) {select(event)}
  override func mouseDragged(with event:NSEvent) {select(event)}
  private func select(_ event:NSEvent) {
    let p=convert(event.locationInWindow,from:nil),area=bounds.insetBy(dx:5,dy:5)
    saturation=max(0,min(1,(p.x-area.minX)/area.width));brightness=max(0,min(1,(p.y-area.minY)/area.height))
    needsDisplay=true;changed(saturation,brightness)
  }
}
