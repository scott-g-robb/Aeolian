import MetalKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Aeolian

final class RefractionAndFrost150Tests: XCTestCase {
  func testHeatCaptureDemandHonoursItsOwnToggleAndPreservesWindowOnlyWater() {
    func demand(_ heat:Bool,_ enabled:Bool,_ water:Bool=false) -> DesktopCaptureDemand {
      DesktopCaptureDemand(water:water,fog:false,reflectionsEnabled:water,liveReflections:false,
        bloomEnabled:false,heat:heat,refractionEnabled:enabled)
    }
    XCTAssertFalse(demand(false,true).live)
    XCTAssertFalse(demand(true,false).live)
    XCTAssertFalse(demand(true,false).refraction)
    XCTAssertTrue(demand(true,true).live)
    XCTAssertTrue(demand(true,true,true).snapshots,"Window-only water remains independently available")
  }

  private func texture(_ device:MTLDevice,width:Int=800,height:Int=600) throws -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:width,height:height,mipmapped:false)
    descriptor.storageMode = .shared; descriptor.usage = [.renderTarget,.shaderRead]
    return try XCTUnwrap(device.makeTexture(descriptor:descriptor))
  }
  private func pixels(_ texture:MTLTexture) -> [UInt8] {
    var pixels = [UInt8](repeating:0,count:texture.width*texture.height*4)
    pixels.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!,bytesPerRow:texture.width*4,
      from:MTLRegionMake2D(0,0,texture.width,texture.height),mipmapLevel:0) }
    return pixels
  }
  private func render(_ target:MTLTexture,queue:MTLCommandQueue,draw:(MTLRenderCommandEncoder)->Void) throws {
    let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
    let command = try XCTUnwrap(queue.makeCommandBuffer()), encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor:pass))
    draw(encoder); encoder.endEncoding(); command.commit(); command.waitUntilCompleted(); XCTAssertNil(command.error)
  }
  func testRefractionMovesActualDesktopDetailAndStaysRegisteredInTheDockStrip() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), queue = try XCTUnwrap(device.makeCommandQueue())
    let source = try texture(device), heat = try SurfaceHeat(device:device,format:.rgba8Unorm)
    var pattern = [UInt8](repeating:255,count:800*600*4)
    for y in 0..<600 { for x in 0..<800 {
      let i = (y*800+x)*4, light = (x/5+y/7).isMultiple(of:2)
      pattern[i] = light ? 235:25; pattern[i+1] = light ? 215:55; pattern[i+2] = light ? 185:85
    } }
    pattern.withUnsafeBytes { source.replace(region:MTLRegionMake2D(0,0,800,600),mipmapLevel:0,
      withBytes:$0.baseAddress!,bytesPerRow:3200) }
    let frame = SIMD4<Float>(80,0,720,65)
    let full = try texture(device), strip = try texture(device,width:800,height:120)
    for target in [full,strip] {
      try render(target,queue:queue) { encoder in
        heat.encode(with:encoder,size:SIMD2(800,Float(target.height)),amount:1,time:1.3,frames:[frame],ids:[42],
          occluders:[frame],background:source,screenSize:SIMD2(800,600))
      }
    }
    let a = pixels(full), b = pixels(strip)
    var visiblyRefracted = 0, shiftedEnergy = 0
    for y in 70..<110 { for x in 110..<690 {
      let i = ((599-y)*800+x)*4, j = ((119-y)*800+x)*4
      for channel in 0..<4 { XCTAssertLessThanOrEqual(abs(Int(a[i+channel])-Int(b[j+channel])),2) }
      let alpha = Float(a[i+3])/255
      let composed = Int((Float(a[i])+Float(pattern[i])*(1-alpha)).rounded())
      let delta = abs(composed-Int(pattern[i])); shiftedEnergy += delta
      if delta>10 { visiblyRefracted += 1 }
    } }
    XCTAssertGreaterThan(visiblyRefracted,1000,"Background features must actually move, rather than receiving a tinted wave")
    XCTAssertGreaterThan(shiftedEnergy,40000)
    if let directory = ProcessInfo.processInfo.environment["ATMOS_RENDER_DIR"] {
      let url = URL(fileURLWithPath:directory).appendingPathComponent("heat-refraction.gif")
      let animation = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,UTType.gif.identifier as CFString,20,nil))
      CGImageDestinationSetProperties(animation,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
      for step in 0..<20 {
        try render(full,queue:queue) {
          heat.encode(with:$0,size:SIMD2(800,600),amount:1,time:Float(step)*0.1,frames:[frame],ids:[42],
            occluders:[frame],background:source)
        }
        let overlay = pixels(full)
        var composite = pattern
        for i in stride(from:0,to:composite.count,by:4) {
          let alpha = Float(overlay[i+3])/255
          for channel in 0..<3 { composite[i+channel] = UInt8(min(255,(Float(overlay[i+channel])+Float(pattern[i+channel])*(1-alpha)).rounded())) }
        }
        let provider = try XCTUnwrap(CGDataProvider(data:Data(composite) as CFData))
        let image = try XCTUnwrap(CGImage(width:800,height:600,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:3200,
          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
          provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let crop = try XCTUnwrap(image.cropping(to:CGRect(x:80,y:480,width:640,height:80)))
        CGImageDestinationAddImage(animation,crop,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:0.1]] as CFDictionary)
      }
      XCTAssertTrue(CGImageDestinationFinalize(animation))
    }
    let alternate = try texture(device)
    var colour = [UInt8](repeating:0,count:800*600*4)
    for i in stride(from:0,to:colour.count,by:4) { colour[i+2] = 255; colour[i+3] = 255 }
    colour.withUnsafeBytes { alternate.replace(region:MTLRegionMake2D(0,0,800,600),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:3200) }
    try render(full,queue:queue) {
      heat.encode(with:$0,size:SIMD2(800,600),amount:1,time:1.3,frames:[frame],ids:[42],occluders:[frame],background:alternate)
    }
    XCTAssertNotEqual(a,pixels(full),"Refraction must be driven by the captured background's pixels")
  }

  func testFrostHoverEasesBothWaysWithoutARecoveryDelay() {
    var hover = WindowFrostHover()
    XCTAssertTrue(hover.update(42, at: 1))
    XCTAssertEqual(hover.opacity(for: 42, at: 1), 1)
    XCTAssertGreaterThan(hover.opacity(for: 42, at: 1.15), 0.5)
    XCTAssertEqual(hover.opacity(for: 42, at: 1.35), 0)
    XCTAssertTrue(hover.update(nil, at: 2))
    XCTAssertGreaterThan(hover.opacity(for: 42, at: 2.06), 0)
    XCTAssertLessThan(hover.opacity(for: 42, at: 2.20), 0.5)
    XCTAssertEqual(hover.opacity(for: 42, at: 2.5), 1)
    XCTAssertFalse(hover.isAnimating(at: 2.5))
  }

  func testFrostGrowsInwardOnMaximizedWindowsWithoutCoveringControls() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), queue = try XCTUnwrap(device.makeCommandQueue())
    let target = try texture(device), frost = try WindowFrost(device:device,format:.rgba8Unorm)
    let frame = SIMD4<Float>(0,0,800,576)
    try render(target,queue:queue) { frost.encode(with:$0,size:SIMD2(800,600),amount:1,frames:[frame],ids:[42]) }
    let bytes = pixels(target)
    func alpha(_ x:Int,_ y:Int) -> UInt8 { bytes[((599-y)*800+x)*4+3] }
    var visible = 0, peak:UInt8 = 0
    for x in 110..<780 { for y in 562..<575 {
      let a = alpha(x,y); if a>=15 { visible += 1 }; peak = max(peak,a)
    } }
    XCTAssertGreaterThan(visible,4000,"Frost must extend visibly inward over the glass")
    XCTAssertGreaterThan(peak,60)
    XCTAssertLessThanOrEqual(peak,97,"The soft inner frost remains translucent")
    for x in [20, 42, 64, 90] {
      XCTAssertGreaterThan(alpha(x, 572), 15, "The upper rim stays continuous across the title bar")
    }
    for x in 0..<800 { for y in 576..<600 { XCTAssertEqual(alpha(x,y),0,"No exterior frost") } }
    for (x,y) in [(20,554),(42,554),(64,554),(400,300)] {
      XCTAssertEqual(alpha(x,y),0,"Traffic lights and document content remain clear")
    }
  }
}
