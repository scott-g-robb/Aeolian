import AppKit
import MetalKit
import XCTest
@testable import Aeolian

final class Immersion89ProfileTests:XCTestCase {
  func testProfileIntensiveSceneWhenRequested() throws {
    guard let output=ProcessInfo.processInfo.environment["AEOLIAN_IMMERSION_PROFILE"] else {throw XCTSkip("Opt-in same-scene CPU/GPU profile")}
    let device=try XCTUnwrap(MTLCreateSystemDefaultDevice()),queue=try XCTUnwrap(device.makeCommandQueue())
    let size=SIMD2<Float>(1512,982)
    let sim=SnowSimulation(width:size.x,height:size.y,snowfall:.heavy)
    let renderer=try Renderer(device:device,pixelFormat:.bgra8Unorm,simulation:sim)
    var scene=WeatherScene(primary:.lightning,stacked:.leaves,wildlife:.birds)
    scene.fireworks=true;scene.manualTemperature = -1;scene.manualCloudCover=1;scene.fog=0.65
    renderer.setScene(scene,calm:false);renderer.setIntensity(.heavy)
    let windows=(0..<6).map {i in WindowSurface(id:UInt32(100+i),frame:CGRect(x:70+i*80,y:160+i*65,width:850,height:550),blockers:[],cornerRadius:18,cornerExponent:2.5,isDock:false)}
    renderer.updateWindows(WindowUpdate(surfaces:windows,interval:0.1,parked:[],elsewhere:[],sliding:false,slideVelocity:0),onWindows:true)
    renderer.setCoverFrames(windows.map{SIMD4(Float($0.frame.minX),Float($0.frame.minY),Float($0.frame.maxX),Float($0.frame.maxY))},ids:windows.map(\.id))
    let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:3024,height:1964,mipmapped:false)
    td.usage=[.renderTarget,.shaderRead];td.storageMode = .private
    let texture=try XCTUnwrap(device.makeTexture(descriptor:td)),pass=MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture=texture;pass.colorAttachments[0].loadAction = .clear;pass.colorAttachments[0].storeAction = .store
    for i in 0..<900 {renderer.step(dt:1/120,cursor:SIMD2(-1000,-1000),now:Double(i)/120)}
    var cpu:[Double]=[],gpu:[Double]=[]
    for i in 0..<180 {
      let start=CACurrentMediaTime();renderer.step(dt:1/120,cursor:SIMD2(750+sin(Float(i)*0.05)*300,300),now:7.5+Double(i)/120)
      let command=try XCTUnwrap(queue.makeCommandBuffer());renderer.encode(into:command,pass:pass,scale:2,time:Float(i)/120)
      cpu.append((CACurrentMediaTime()-start)*1000);command.commit();command.waitUntilCompleted()
      if i>10 {gpu.append((command.gpuEndTime-command.gpuStartTime)*1000)}
    }
    let frost=try WindowFrost(device:device,format:.bgra8Unorm)
    var frostGPU:[Double]=[]
    for i in 0..<100 {
      let c=try XCTUnwrap(queue.makeCommandBuffer()),encoder=try XCTUnwrap(c.makeRenderCommandEncoder(descriptor:pass))
      frost.encode(with:encoder,size:size,amount:1,frames:[SIMD4(0,0,size.x,size.y)],ids:[42])
      encoder.endEncoding();c.commit();c.waitUntilCompleted()
      if i>10 {frostGPU.append((c.gpuEndTime-c.gpuStartTime)*1000)}
    }
    func median(_ x:[Double])->Double {let v=x.sorted();return v[v.count/2]}
    let report:[String:Any]=["scene_cpu_ms_median":median(cpu),"scene_gpu_ms_median":median(gpu),"frost_gpu_ms_median":median(frostGPU),"frames":180,"sizePixels":[3024,1964],"captureIncluded":false]
    try FileManager.default.createDirectory(atPath:output,withIntermediateDirectories:true)
    try JSONSerialization.data(withJSONObject:report,options:.prettyPrinted).write(to:URL(fileURLWithPath:output).appendingPathComponent("profile.json"))
    print(report)
  }
}
