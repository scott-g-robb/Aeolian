import AppKit
import CWeatherCore
import MetalKit
import XCTest
@testable import Aeolian

final class Performance90Tests:XCTestCase {
  func testWorkAreaScissorsKeepEveryExposedPixel() throws {
    let device=try XCTUnwrap(MTLCreateSystemDefaultDevice()),queue=try XCTUnwrap(device.makeCommandQueue())
    let size=SIMD2<Float>(1512,982)
    let renderer=try Renderer(device:device,pixelFormat:.bgra8Unorm,
      simulation:SnowSimulation(width:size.x,height:size.y,snowfall:.heavy))
    renderer.setScene(WeatherScene(primary:.clouds,wildlife:.birds),calm:false)
    for i in 0..<660 {renderer.step(dt:1/60,cursor:SIMD2(-1000,-1000),now:Double(i)/60)}
    let window=CGRect(x:0,y:70,width:1512,height:880)
    let cuts=window.insetBy(dx:18,dy:18)
    let width=3024, height=1964
    func surface() throws -> MTLTexture {
      let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
      d.usage = [.renderTarget,.shaderRead]
      return try XCTUnwrap(device.makeTexture(descriptor:d))
    }
    let background=try surface(),foreground=try surface()
    func snapshot(_ clip:Bool) throws -> [UInt8] {
      renderer.foregroundWindow=clip ? window:nil
      let recording=ProcessInfo.processInfo.environment["AEOLIAN_PROFILE93"] != nil
      var elapsed=[Double]()
      for i in 0..<(recording ? 100:1) {
        let command=try XCTUnwrap(queue.makeCommandBuffer())
        func pass(_ texture:MTLTexture)->MTLRenderPassDescriptor {
          let p=MTLRenderPassDescriptor();p.colorAttachments[0].texture=texture
          p.colorAttachments[0].loadAction = .clear;p.colorAttachments[0].storeAction = .store
          p.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
          return p
        }
        renderer.encode(into:command,pass:pass(foreground),scale:2,time:11,backgroundPass:pass(background))
        if background.storageMode == .managed {
          let blit=try XCTUnwrap(command.makeBlitCommandEncoder());blit.synchronize(resource:background);blit.endEncoding()
        }
        command.commit();command.waitUntilCompleted();XCTAssertNil(command.error)
        if i>=20 {elapsed.append((command.gpuEndTime-command.gpuStartTime)*1000)}
      }
      if recording {print("Covered desktop clip \(clip) median GPU ms \(elapsed.sorted()[elapsed.count/2])")}
      var bytes=[UInt8](repeating:0,count:width*height*4)
      background.getBytes(&bytes,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0)
      return bytes
    }
    let reference=try snapshot(false),clipped=try snapshot(true)
    var cleared=0,changedOutside=0
    for y in 0..<height {for x in 0..<width {
      let at=(y*width+x)*4+3
      let inside=cuts.contains(CGPoint(x:(Double(x)+0.5)/2,y:(Double(height-y)-0.5)/2))
      if inside && reference[at]>0 && clipped[at]==0 {cleared += 1}
      if !inside && reference[(at-3)...at] != clipped[(at-3)...at] {changedOutside += 1}
    }}
    XCTAssertGreaterThan(cleared,100_000)
    XCTAssertEqual(changedOutside,0)
  }
  private func fixture(_ count:Int)->[SHParticle] {
    (0..<count).map {i in SHParticle(rect:SIMD4(40+Float((i*37)%113)*12,40+Float((i*17)%73)*11,1+Float(i%7)*0.2,1.8),
      motion:SIMD4(Float(i%31)*11-160,Float(i%47)*9-200,0,9),color:SIMD4(repeating:1),life:SIMD4(0.1,3,0.03+Float(i%13)*0.017,0.2))}
  }
  func testHiddenLiquidRetainsEveryParticleMassAndMomentumAndVisiblePathIsUnchanged() {
    let input=fixture(7800);var full=input,hidden=input
    let rect=[SIMD4<Float>(0,0,1512,982)]
    full.withUnsafeMutableBufferPointer{sh_couple_liquid($0.baseAddress,$0.count,1/120,-1000,-1000,0,0)}
    hidden.withUnsafeMutableBufferPointer{p in rect.withUnsafeBufferPointer{sh_couple_liquid_visible(p.baseAddress,p.count,1/120,-1000,-1000,0,0,$0.baseAddress,$0.count)}}
    func totals(_ p:[SHParticle])->[Double] {p.reduce(into:[0,0,0]){$0[0]+=Double($1.life.z);$0[1]+=Double($1.life.z)*Double($1.motion.x);$0[2]+=Double($1.life.z)*Double($1.motion.y)}}
    for(a,b) in zip(totals(input),totals(hidden)){XCTAssertEqual(a,b,accuracy:0.02)}
    XCTAssertEqual(hidden.count,input.count)
    XCTAssertTrue(zip(hidden,input).allSatisfy{$0.rect.z==$1.rect.z && $0.rect.w==$1.rect.w && $0.life.z==$1.life.z})
    var noWindows=input
    noWindows.withUnsafeMutableBufferPointer{sh_couple_liquid_visible($0.baseAddress,$0.count,1/120,-1000,-1000,0,0,nil,0)}
    XCTAssertTrue(zip(noWindows,full).allSatisfy{$0.rect == $1.rect && $0.motion == $1.motion && $0.life == $1.life})
  }
  func testNativeCullingPreservesAllPixelsExposedOutsideWindows() throws {
    let device=try XCTUnwrap(MTLCreateSystemDefaultDevice()),queue=try XCTUnwrap(device.makeCommandQueue())
    let renderer=try WeatherRenderer(device:device,format:.rgba8Unorm,size:SIMD2(1000,800),seed:42)
    renderer.setEffect(.fireworks)
    renderer.simulation.burstFirework(at:SIMD2(500,400),style:.brocade,palette:3,scale:1.28)
    for _ in 0..<40 {renderer.simulation.step(dt:1/120,cursor:SIMD2(-1000,-1000))}
    let rect=SIMD4<Float>(210,170,790,630);renderer.windowOccluders=[rect]
    func render(_ cull:Bool) throws->[UInt8] {
      renderer.cullsNativeOccluded=cull
      let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:1000,height:800,mipmapped:false)
      td.usage = .renderTarget;td.storageMode = .shared
      let texture=try XCTUnwrap(device.makeTexture(descriptor:td)),pass=MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture=texture;pass.colorAttachments[0].loadAction = .clear;pass.colorAttachments[0].storeAction = .store
      let command=try XCTUnwrap(queue.makeCommandBuffer()),encoder=try XCTUnwrap(command.makeRenderCommandEncoder(descriptor:pass))
      renderer.prepare(light:SIMD3(repeating:1));renderer.encodeAtmosphere(with:encoder,includeGround:true,placement:.nativeBackground)
      encoder.endEncoding();command.commit();command.waitUntilCompleted();XCTAssertNil(command.error)
      var bytes=[UInt8](repeating:0,count:1000*800*4);texture.getBytes(&bytes,bytesPerRow:4000,from:MTLRegionMake2D(0,0,1000,800),mipmapLevel:0);return bytes
    }
    let a=try render(false),b=try render(true)
    var different=0,visible=0
    for y in 0..<800 {for x in 0..<1000 {
      let worldY=799-y
      if x>=210 && x<=790 && worldY>=170 && worldY<=630 {continue}
      let i=(y*1000+x)*4
      if a[i+3]>0 {visible += 1};if a[i..<(i+4)] != b[i..<(i+4)] {different += 1}
    }}
    XCTAssertGreaterThan(visible,0);XCTAssertEqual(different,0)
  }
  func testProfileAccumulatedWaterAndCombinedPatternSceneWhenRequested() throws {
    guard let path=ProcessInfo.processInfo.environment["AEOLIAN_PROFILE90"] else {throw XCTSkip("Opt-in accumulated-water profiling")}
    let directory=URL(fileURLWithPath:path);try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    let input=fixture(7800),rect=[SIMD4<Float>(0,0,1512,982)]
    var timings:[String:Double]=[:]
    for hidden in [false,true] {
      var durations:[Double]=[],p=input
      for _ in 0..<100 {
        p=input;let begin=CACurrentMediaTime()
        p.withUnsafeMutableBufferPointer {p in
          if hidden {rect.withUnsafeBufferPointer{sh_couple_liquid_visible(p.baseAddress,p.count,1/120,-1000,-1000,0,0,$0.baseAddress,$0.count)}}
          else {sh_couple_liquid(p.baseAddress,p.count,1/120,-1000,-1000,0,0)}
        }
        durations.append((CACurrentMediaTime()-begin)*1000)
      }
      timings[hidden ? "covered_liquid_ms":"full_liquid_ms"]=durations.sorted()[50]
    }
    let device=try XCTUnwrap(MTLCreateSystemDefaultDevice()),queue=try XCTUnwrap(device.makeCommandQueue()),size=SIMD2<Float>(1512,982)
    let renderer=try Renderer(device:device,pixelFormat:.bgra8Unorm,simulation:SnowSimulation(width:size.x,height:size.y,snowfall:.heavy))
    renderer.setBirthDepth(behind:true,calm:false)
    var scene=WeatherScene(primary:.lightning,stacked:.leaves,wildlife:.birds)
    scene.fireworks=true;scene.fireworkMode = .patterns;scene.manualTemperature = -1;scene.fog=0.65;scene.manualCloudCover=1
    renderer.setScene(scene,calm:false);renderer.setIntensity(.heavy)
    let window=WindowSurface(id:42,frame:CGRect(x:20,y:80,width:1472,height:850),blockers:[],cornerRadius:18,cornerExponent:2.5,isDock:false)
    renderer.updateWindows(WindowUpdate(surfaces:[window],interval:0.1,parked:[],elsewhere:[],sliding:false,slideVelocity:0),onWindows:true)
    renderer.setCoverFrames([SIMD4(20,80,1492,930)],ids:[42])
    let sim=renderer.current.weather.simulation
    for x in stride(from:Float(0),through:size.x,by:4){sim.water[0].hit(x:x,amount:18,impulse:0)}
    for i in 0..<900 {renderer.step(dt:1/120,cursor:SIMD2(-1000,-1000),now:Double(i)/120)}
    func texture() throws->MTLTexture {
      let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:3024,height:1964,mipmapped:false);td.usage=[.renderTarget,.shaderRead];td.storageMode = .private
      return try XCTUnwrap(device.makeTexture(descriptor:td))
    }
    let foreground=try texture(),background=try texture()
    var cpu:[Double]=[],gpu:[Double]=[],counts:[Int]=[]
    for i in 0..<264 {
      let start=CACurrentMediaTime()
      renderer.step(dt:1/120,cursor:SIMD2(size.x*(0.5+0.4*sin(Float(i)*0.55)),8),now:7.5+Double(i)/120)
      let command=try XCTUnwrap(queue.makeCommandBuffer())
      func pass(_ texture:MTLTexture)->MTLRenderPassDescriptor {let p=MTLRenderPassDescriptor();p.colorAttachments[0].texture=texture;p.colorAttachments[0].loadAction = .clear;p.colorAttachments[0].storeAction = .store;return p}
      renderer.encode(into:command,pass:pass(foreground),scale:2,time:Float(i)/120,backgroundPass:pass(background))
      let elapsed=(CACurrentMediaTime()-start)*1000
      command.commit();command.waitUntilCompleted();XCTAssertNil(command.error)
      // Warm the same render/compute pipelines before measuring steady state.
      if i>=24 {cpu.append(elapsed);gpu.append((command.gpuEndTime-command.gpuStartTime)*1000);counts.append(sim.particleCount)}
    }
    func stats(_ values:[Double])->[String:Double]{let v=values.sorted();return ["median":v[v.count/2],"p95":v[Int(Double(v.count-1)*0.95)],"maximum":v.last!]}
    let report:[String:Any]=["liquid_solver":timings,"combined_cpu_ms":stats(cpu),"combined_gpu_ms":stats(gpu),"maximum_water_particles":counts.max() ?? 0,"device":device.name,"pixels":[3024,1964],"captureIncluded":false,"frames":240]
    try JSONSerialization.data(withJSONObject:report,options:.prettyPrinted).write(to:directory.appendingPathComponent("performance.json"));print(report)
  }
}
