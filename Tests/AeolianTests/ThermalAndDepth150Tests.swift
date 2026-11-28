import AppKit
import ImageIO
import MetalKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Aeolian

final class ThermalAndDepth150Tests: XCTestCase {
  private let away = SIMD2<Float>(-1000, -1000)
  func testHeatUsesAirTemperatureRisesContinuouslyAndClears() {
    XCTAssertEqual(HeatState.target(temperature: nil), 0)
    XCTAssertEqual(HeatState.target(temperature: .nan), 0)
    XCTAssertEqual(HeatState.target(temperature: 28), 0)
    var last: Float = 0
    for temperature in stride(from: Float(28), through: 45, by: 0.25) {
      let amount = HeatState.target(temperature: temperature)
      XCTAssertGreaterThanOrEqual(amount, last); last = amount
    }
    XCTAssertEqual(last, 1)
    var state = HeatState()
    for _ in 0..<1200 { state.step(temperature: 42, dt: 1/60) }
    XCTAssertGreaterThan(state.amount, 0.8)
    state.clear()
    for _ in 0..<210 { state.step(temperature: 42, dt: 1/60) }
    XCTAssertEqual(state.amount, 0)
    for _ in 0..<1200 { state.step(temperature: 42, dt: 1/60) }
    XCTAssertGreaterThan(state.amount, 0.8)
    for _ in 0..<300 { state.step(temperature: 42, dt: 1/60, permitted: false) }
    XCTAssertEqual(state.amount, 0, "Snow cannot retain a hot surface effect")
  }

  @MainActor func testEveryManualEffectSuggestsAndEnforcesACompatibleTemperature() throws {
    _ = NSApplication.shared
    let defaults = UserDefaults.standard
    let keys = ["manualTemperature", "weatherEffect", "seasonalDrift", "wildlifeEffect", "manualCloudCoverage", "liveWeather", "autumn", "snowfall"]
    let saved = keys.map { defaults.object(forKey: $0) }
    defer { for (key,value) in zip(keys,saved) { if let value { defaults.set(value,forKey:key) } else { defaults.removeObject(forKey:key) } } }
    let app = AppDelegate(), item = app.makeStatusItem()
    let controller = try XCTUnwrap(app.installCustomMenu())
    defer { controller.close(); app.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification)); NSStatusBar.system.removeStatusItem(item) }
    for effect in WeatherEffect.allCases where effect != .none {
      Preferences.manualScene = WeatherScene(primary: .none)
      controller.model.invoke(try XCTUnwrap(controller.model.effect(effect)))
      XCTAssertEqual(Preferences.manualTemperature, SurfaceTemperature.suggested(for: effect), accuracy: 0.0001, effect.title)
      controller.model.temperatureChanged(1)
      let scene = Preferences.manualScene
      XCTAssertEqual(Preferences.manualTemperature, scene.temperatureRange.upperBound)
      if !scene.permitsHeat {
        XCTAssertEqual(HeatState.target(temperature: scene.surfaceTemperature), 0)
        XCTAssertEqual(scene.temperatureRange, -1...0)
      }
      controller.model.temperatureChanged(-1)
      XCTAssertEqual(FrostState.target(temperature: Preferences.manualScene.surfaceTemperature), 1)
    }
    app.beginNewAtmosphere()
    XCTAssertEqual(Preferences.manualTemperature, 0)
    XCTAssertEqual(Preferences.manualScene.temperatureRange, -1...1)
  }

  func testPresetTemperatureRoundTripsAndLegacyPresetsStartNeutral() throws {
    let domain = "Aeolian.thermal.\(UUID())"
    let store = try XCTUnwrap(UserDefaults(suiteName: domain))
    defer { store.removePersistentDomain(forName: domain) }
    let library = AtmosphereLibrary(defaults: store)
    var hot = AtmospherePreset(name: "Hot air", weather: .none, intensity: 2, wind: 4, temperature: 0.8)
    XCTAssertTrue(hot.isValid, "A temperature effect alone is a usable atmosphere")
    library.save(hot)
    XCTAssertEqual(library.presets.first?.temperature, 0.8)
    XCTAssertGreaterThan(HeatState.target(temperature: try XCTUnwrap(library.presets.first).scene.surfaceTemperature), 0.5)
    hot.weather = .snow; library.save(hot)
    XCTAssertEqual(library.presets.first?.temperature, 0)
    var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(hot)) as? [String:Any])
    record.removeValue(forKey: "temperature")
    store.set(try JSONSerialization.data(withJSONObject: [record]), forKey: "atmospherePresets1")
    XCTAssertEqual(library.presets.first?.temperature, 0)
    hot.temperature = .nan; XCTAssertFalse(hot.isValid)
    store.removeObject(forKey: "atmospherePresets1")
  }

  @MainActor func testTemperatureSliderKeepsNeutralInTheMiddleAndClampsNativeActions() throws {
    _ = NSApplication.shared
    var value: Double = 0
    let host = NSHostingView(rootView: TemperatureSlider(value: Binding(get:{value},set:{value=$0}),range:-1...0).frame(width:260,height:36))
    let window = NSWindow(contentRect:CGRect(x:0,y:0,width:260,height:36),styleMask:.borderless,backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
    defer { window.orderOut(nil); window.contentView = nil }
    RunLoop.main.run(until:Date().addingTimeInterval(0.1))
    func slider(in view:NSView) -> NSSlider? { (view as? NSSlider) ?? view.subviews.compactMap { slider(in:$0) }.first }
    let control = try XCTUnwrap(slider(in:host))
    XCTAssertEqual(control.doubleValue,(control.minValue+control.maxValue)/2)
    control.doubleValue = 0.8
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action),to:control.target,from:control))
    XCTAssertEqual(value,0); XCTAssertEqual(control.doubleValue,0)
    control.doubleValue = -0.65
    XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(control.action),to:control.target,from:control))
    XCTAssertEqual(value,-0.65)
  }

  @MainActor func testMaximizeChangesOnlyNewDropsAndReusesBothDepths() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    for effect in WeatherEffect.allCases where effect.usesSnowSimulation || effect.hasWater || effect == .hail || effect == .clouds {
      let renderer = try Renderer(device: device, pixelFormat: .rgba8Unorm,
        simulation: SnowSimulation(width: 480, height: 320, snowfall: .steady))
      renderer.setScene(WeatherScene(primary: effect), calm: false)
      renderer.setIntensity(.steady)
      for frame in 0..<120 { renderer.step(dt: 1/60, cursor: away, now: Double(frame)/60) }
      let old = renderer.current
      let snow = old.snow.simulation.spriteCount, drops = old.weather.simulation.particleCount
      let hadContent = old.hasContent
      renderer.setBirthDepth(behind: true, calm: false)
      XCTAssertFalse(old.dropsBehindWindows)
      XCTAssertTrue(renderer.current.dropsBehindWindows)
      if hadContent { XCTAssertTrue(renderer.retiring.contains { $0 === old }, effect.title) }
      XCTAssertEqual(old.snow.simulation.spriteCount, snow, "\(effect): no existing snow/leaf disappears")
      XCTAssertEqual(old.weather.simulation.particleCount, drops, "\(effect): existing rain/hail stays in front")
      XCTAssertEqual(old.snow.simulation.retirementRate, 1)
      XCTAssertEqual(old.weather.simulation.retirementRate, 1)
      if hadContent { XCTAssertFalse(old.snow.simulation.emitting); XCTAssertFalse(old.weather.simulation.emitting) }
      let background = renderer.current
      for frame in 0..<120 { renderer.step(dt: 1/60, cursor: away, now: 2+Double(frame)/60) }
      for _ in 0..<4 {
        let survivingFront = renderer.retiring.first { $0 === old }
        renderer.setBirthDepth(behind: false, calm: false)
        if survivingFront != nil { XCTAssertTrue(renderer.current === old, "Reuse surviving foreground particles in place: \(effect)") }
        let survivingBack = renderer.retiring.first { $0 === background }
        renderer.setBirthDepth(behind: true, calm: false)
        if survivingBack != nil { XCTAssertTrue(renderer.current === background) }
        XCTAssertLessThanOrEqual(renderer.retiring.filter { $0.effect == effect }.count, 1)
      }
    }
  }

  @MainActor func testGustUsesOriginalLeavesWithContinuousDragAndAGentleArrival() throws {
    let travel = SetupDepartureView.travelPoints(from:CGPoint(x:0,y:0),to:CGPoint(x:500,y:600))
    let distances = (0..<(travel.count-1)).map { i in hypot(travel[i+1].x-travel[i].x,travel[i+1].y-travel[i].y) }
    let peak = try XCTUnwrap(distances.max())
    XCTAssertLessThan(distances.prefix(12).reduce(0,+)/12,peak*0.1)
    XCTAssertLessThan(distances.suffix(12).reduce(0,+)/12,peak*0.1,
      "The entire current slows smoothly as it reaches the arrow")
    XCTAssertEqual(travel.last,CGPoint(x:500,y:600))
    let turnsBack = (1..<travel.count).filter { i in
      (travel[i].x-travel[i-1].x)*500+(travel[i].y-travel[i-1].y)*600 < 0
    }
    XCTAssertGreaterThan(turnsBack.count, 5, "Retain the user's rolling loop while smoothing its momentum")
    XCTAssertEqual(OnboardingLeafArtwork.images.count, OnboardingLeafArtwork.seeds.count)
    let currents = (0..<SetupDepartureView.leafCount).map { SetupDepartureView.carriedPoints(in:travel,index:$0) }
    let destinations = currents.compactMap(\.last)
    XCTAssertEqual(Set(destinations.map { "\($0.x),\($0.y)" }).count, SetupDepartureView.leafCount)
    for i in 0..<100 {
      let first = currents[0][i], last = currents[6][i]
      XCTAssertLessThan(hypot(first.x-last.x,first.y-last.y),40,
        "The main packet shares its rolling current without rigid formation")
    }
    for i in 0..<SetupDepartureView.leafCount {
      let end = try XCTUnwrap(currents[i].last)
      let distance = hypot(end.x-500,end.y-600)
      XCTAssertLessThan(distance,35,"Leaves drift gently near the arrow without forced outward throws")
      let points = currents[i]
      let speed = (1..<points.count).map { hypot(points[$0].x-points[$0-1].x,points[$0].y-points[$0-1].y) }
      XCTAssertLessThan(speed.suffix(12).reduce(0,+)/12,peak*0.1,"Inertia must settle continuously with the wind")
    }
    let view = SetupDepartureView(frame: CGRect(x:0,y:0,width:1000,height:800), source: CGRect(x:100,y:100,width:96,height:36), target: CGPoint(x:800,y:700))
    view.play(startTime: CACurrentMediaTime())
    let passengers = view.layer?.sublayers?.filter { $0.animation(forKey:"carriedLeaf") != nil } ?? []
    XCTAssertEqual(passengers.count, SetupDepartureView.leafCount)
    for passenger in passengers {
      let contents = try XCTUnwrap(passenger.sublayers?.first?.contents)
      XCTAssertEqual(CFGetTypeID(contents as AnyObject), CGImage.typeID)
      let flight = try XCTUnwrap(passenger.animation(forKey:"carriedLeaf") as? CAAnimationGroup)
      let timing = try XCTUnwrap(flight.timingFunction)
      var control = [Float](repeating: 0, count: 2)
      timing.getControlPoint(at: 1, values: &control)
      XCTAssertEqual(control[0], control[1], "Leaves coast through their dissolve")
      timing.getControlPoint(at: 2, values: &control)
      XCTAssertEqual(control[0], control[1])
    }
    if let output = ProcessInfo.processInfo.environment["ATMOS_RENDER_DIR"] {
      for (i,image) in OnboardingLeafArtwork.images.enumerated() { try export(image, to: "\(output)/gust-leaf-\(i).png") }
    }
  }

  @MainActor func testHeatMovesOnlyAboveLedgesAndNeverFiltersWindowContents() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), queue = try XCTUnwrap(device.makeCommandQueue())
    let heat = try SurfaceHeat(device: device, format: .rgba8Unorm)
    let front = SIMD4<Float>(350,120,730,420), back = SIMD4<Float>(70,180,570,470)
    let frames = [front,back]
    var images: [[UInt8]] = []
    for time: Float in [0,0.4] {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:800,height:600,mipmapped:false)
      descriptor.storageMode = .shared; descriptor.usage = [.renderTarget]
      let target = try XCTUnwrap(device.makeTexture(descriptor:descriptor))
      let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = target
      pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
      pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
      let command = try XCTUnwrap(queue.makeCommandBuffer()), encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor:pass))
      heat.encode(with:encoder,size:SIMD2(800,600),amount:1,time:time,frames:frames,ids:[10,20],occluders:frames)
      encoder.endEncoding(); command.commit(); command.waitUntilCompleted(); XCTAssertNil(command.error)
      var pixels = [UInt8](repeating:0,count:800*600*4)
      pixels.withUnsafeMutableBytes { target.getBytes($0.baseAddress!,bytesPerRow:3200,from:MTLRegionMake2D(0,0,800,600),mipmapLevel:0) }
      images.append(pixels)
      var visible = 0, interior = 0, maximum: UInt8 = 0
      for y in 0..<600 { for x in 0..<800 {
        let alpha = pixels[((599-y)*800+x)*4+3]
        if alpha > 0 { visible += 1 }; maximum = max(maximum,alpha)
        if x>370 && x<710 && y>140 && y<400 && alpha>0 { interior += 1 }
      } }
      XCTAssertGreaterThan(visible,1500); XCTAssertEqual(interior,0); XCTAssertLessThan(maximum,30)
      if let output = ProcessInfo.processInfo.environment["ATMOS_RENDER_DIR"], let image = rgbaImage(pixels,width:800,height:600) {
        try export(image,to:"\(output)/heat-\(time).png")
        let preview = NSImage(size:CGSize(width:800,height:600)); preview.lockFocus()
        NSColor(srgbRed:0.22,green:0.29,blue:0.33,alpha:1).setFill()
        NSBezierPath(rect:CGRect(x:0,y:0,width:800,height:600)).fill()
        for frame in [back,front] {
          let rect = CGRect(x:CGFloat(frame.x),y:CGFloat(frame.y),width:CGFloat(frame.z-frame.x),height:CGFloat(frame.w-frame.y))
          NSColor(srgbRed:0.12,green:0.14,blue:0.17,alpha:1).setFill()
          NSBezierPath(roundedRect:rect,xRadius:18,yRadius:18).fill()
          for (i,colour) in [NSColor.systemRed,.systemYellow,.systemGreen].enumerated() {
            colour.setFill(); NSBezierPath(ovalIn:CGRect(x:rect.minX+16+CGFloat(i)*22,y:rect.maxY-28,width:12,height:12)).fill()
          }
        }
        NSImage(cgImage:image,size:CGSize(width:800,height:600)).draw(in:CGRect(x:0,y:0,width:800,height:600))
        preview.unlockFocus()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(preview.tiffRepresentation)))
        try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:"\(output)/heat-context-\(time).png"))
      }
    }
    XCTAssertNotEqual(images[0], images[1], "Heat must shimmer, rather than form a static border")
  }

  private func rgbaImage(_ pixels:[UInt8],width:Int,height:Int) -> CGImage? {
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
  }
  private func export(_ image:CGImage,to path:String) throws {
    try FileManager.default.createDirectory(atPath:URL(fileURLWithPath:path).deletingLastPathComponent().path,withIntermediateDirectories:true)
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(URL(fileURLWithPath:path) as CFURL,UTType.png.identifier as CFString,1,nil))
    CGImageDestinationAddImage(destination,image,nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
  }
}
