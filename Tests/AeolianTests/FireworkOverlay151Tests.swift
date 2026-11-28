import AppKit
import MetalKit
import XCTest
import simd
@testable import Aeolian

final class FireworkOverlay151Tests: XCTestCase {
  private let away=SIMD2<Float>(-1000,-1000)

  func testOverlayPresetsRoundTripAndOlderRecordsStillLoad() throws {
    let domain="Aeolian.firework-overlay.\(UUID())"
    let defaults=UserDefaults(suiteName:domain)!
    defer {defaults.removePersistentDomain(forName:domain)}
    let library=AtmosphereLibrary(defaults:defaults)
    var preset=AtmospherePreset(name:"Rain and fireworks",weather:.rain,drift:.leaves,wildlife:.birds,intensity:2,wind:4)
    preset.fireworks=true;library.save(preset)
    let loaded=try XCTUnwrap(library.presets.first)
    XCTAssertTrue(loaded.scene.fireworks);XCTAssertEqual(loaded.scene.primary,.rain)
    XCTAssertEqual(loaded.scene.stacked,.leaves);XCTAssertEqual(loaded.scene.wildlife,.birds)
    var old=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(preset)) as? [String:Any])
    old.removeValue(forKey:"fireworks")
    defaults.set(try JSONSerialization.data(withJSONObject:[old]),forKey:"atmospherePresets1")
    XCTAssertEqual(library.presets.count,1);XCTAssertFalse(library.presets[0].scene.fireworks)
    var standalone=preset;standalone.weather = .none;standalone.drift=nil;standalone.wildlife=nil
    XCTAssertTrue(standalone.isValid);XCTAssertEqual(standalone.icon,.fireworks)
  }

  func testBlastDirectionFalloffSizeAndRainWaterMassArePhysical() {
    let blast=FireworkImpulse(point:SIMD2(500,400),radius:300,speed:240)
    XCTAssertGreaterThan(blast.velocity(at:SIMD2(550,400)).x,0)
    XCTAssertLessThan(blast.velocity(at:SIMD2(450,400)).x,0)
    XCTAssertEqual(blast.velocity(at:SIMD2(900,400)),.zero)
    XCTAssertGreaterThan(simd_length(blast.velocity(at:SIMD2(550,400))),simd_length(blast.velocity(at:SIMD2(700,400))))
    let rain=WeatherSimulation(size:SIMD2(1000,800),seed:4);rain.setEffect(.rain)
    for _ in 0..<360 {rain.step(dt:1/60,cursor:away)}
    let before=Array(rain.particles)
    rain.applyFireworkImpulse(blast)
    var affected=0
    for (a,b) in zip(before,rain.particles) {
      let expected=blast.velocity(at:SIMD2(a.rect.x,a.rect.y))
      XCTAssertEqual(b.motion.x-a.motion.x,expected.x,accuracy:0.001)
      XCTAssertEqual(b.motion.y-a.motion.y,expected.y,accuracy:0.001)
      if simd_length(expected)>1 {affected += 1}
    }
    XCTAssertGreaterThan(affected,0)
    let pool=rain.water[0];pool.hit(x:500,amount:20)
    let volume=pool.volume
    rain.applyFireworkImpulse(FireworkImpulse(point:SIMD2(500,40),radius:200,speed:240))
    XCTAssertEqual(pool.volume,volume,accuracy:0.001,"A blast must not invent water")
  }

  func testAirborneSnowAndLeavesArePushedOutwards() {
    for leaves in [false,true] {
      let sim=SnowSimulation(width:1000,height:800,snowfall:.steady);sim.autumn=leaves
      _=sim.step(dt:1/60,cursor:away)
      let buffer=UnsafeMutablePointer<Sprite>.allocate(capacity:20000);defer{buffer.deallocate()}
      let count=sim.writeSprites(into:buffer,capacity:20000)
      let before=Array(UnsafeBufferPointer(start:buffer,count:count))
      let blast=FireworkImpulse(point:SIMD2(500,400),radius:2000,speed:240)
      sim.applyFireworkImpulse(blast)
      _=sim.writeSprites(into:buffer,capacity:20000)
      XCTAssertGreaterThan(count,0)
      if !leaves {
        XCTAssertTrue((0..<count).contains {simd_dot(buffer[$0].velocity-before[$0].velocity,before[$0].position-blast.point)>10})
      } else {
        // Leaf rendering caches its previous velocity until the next physics step.
        _=sim.step(dt:1/60,cursor:away)
        _=sim.writeSprites(into:buffer,capacity:20000)
        XCTAssertTrue((0..<count).contains {simd_length(buffer[$0].velocity-before[$0].velocity)>10})
      }
    }
  }

  func testRendererKeepsRainDriftAndFireworksAsIndependentLayersAndConsumesEachBlastOnce() throws {
    let device=try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let snow=SnowSimulation(width:1000,height:800,snowfall:.steady)
    let renderer=try Renderer(device:device,pixelFormat:.bgra8Unorm,simulation:snow)
    var scene=WeatherScene(primary:.rain,stacked:.leaves);scene.fireworks=true
    renderer.setScene(scene,calm:false)
    XCTAssertEqual(Set(([renderer.current]+renderer.overlays).map(\.effect)),Set([.rain,.leaves,.fireworks]))
    let fireworks=try XCTUnwrap(renderer.overlays.first{$0.effect == .fireworks})
    fireworks.weather.simulation.burstFirework(at:SIMD2(500,400),style:.willow,palette:0,scale:1)
    var stirred=0;renderer.simulation.stirred={stirred += 1}
    renderer.step(dt:1/60,cursor:away,now:1)
    XCTAssertGreaterThan(stirred,0);XCTAssertTrue(fireworks.weather.simulation.takeFireworkImpulses().isEmpty)
    scene.fireworks=false;renderer.setScene(scene,calm:false)
    XCTAssertEqual(renderer.effect,.rain);XCTAssertNotNil(renderer.overlays.first{$0.effect == .leaves})
  }

  func testDockHoverJitterDoesNotMoveTheSupportingShelf() {
    var filter=DockShelfStability()
    let shelf=CGRect(x:100,y:700,width:800,height:80),away=CGPoint(x:500,y:300)
    XCTAssertEqual(filter.update(shelf,pointer:away),shelf)
    XCTAssertEqual(filter.update(CGRect(x:70,y:680,width:860,height:100),pointer:CGPoint(x:500,y:740)),shelf)
    XCTAssertEqual(filter.update(shelf.offsetBy(dx:1,dy:1),pointer:away),shelf)
    XCTAssertNil(filter.update(nil,pointer:away))
  }

  func testLeavesStayInAShallowMatOnWindowAndDockAfterProlongedAccumulation() throws {
    let sim = SnowSimulation(width: 900, height: 600, snowfall: .heavy)
    sim.autumn = true
    sim.thaws = false
    let window = WindowSurface(id: 92, frame: CGRect(x: 450, y: 100, width: 400, height: 240),
      blockers: [], cornerRadius: 18, cornerExponent: 2.5, isDock: false)
    let dock = WindowSurface(id: WindowSurface.dockID, frame: CGRect(x: 30, y: 0, width: 400, height: 70),
      blockers: [], cornerRadius: 18, cornerExponent: 2.5, isDock: true)
    sim.updateWindows([window, dock], interval: 0.1)
    for _ in 0..<9000 { _ = sim.step(dt: 1/30, cursor: away) }

    let storage = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
    defer { storage.deallocate() }
    let piles = sim.writeLayers(into: storage, capacity: 4096)
    for shelf in [window, dock] {
      let pile = try XCTUnwrap(piles.first { $0.origin.y == Float(shelf.frame.maxY) })
      XCTAssertGreaterThan(pile.top, 0.5, "Leaves still collect on the shelf")
      XCTAssertLessThanOrEqual(pile.top, 4.001, "Even a heavily covered corner stays shallow")
    }
    XCTAssertGreaterThan(sim.pileTop, 4, "Desktop leaves can still form natural drifts")
  }

  func testDockPresentationResizeKeepsRestingLeavesAtTheirWorldPositions() throws {
    let sim=SnowSimulation(width:1000,height:800,snowfall:.heavy);sim.autumn=true
    func shelf(_ left:CGFloat,_ width:CGFloat)->WindowSurface {
      WindowSurface(id:WindowSurface.dockID,frame:CGRect(x:left,y:10,width:width,height:80),blockers:[],cornerRadius:12,cornerExponent:2.5,isDock:true)
    }
    sim.updateWindows([shelf(100,800)],interval:0.1)
    let buffer=UnsafeMutablePointer<Sprite>.allocate(capacity:20000);defer{buffer.deallocate()}
    var resting:Sprite?
    for _ in 0..<3600 {
      _=sim.step(dt:1/30,cursor:away);_=sim.writeSprites(into:buffer,capacity:20000)
      resting=(0..<sim.groundSpriteCount).map{buffer[$0]}.first {
        $0.leaf>0 && $0.velocity == .zero && $0.position.y>80 && $0.position.x>250 && $0.position.x<750
      }
      if resting != nil {break}
    }
    let leaf=try XCTUnwrap(resting)
    for i in 0..<20 {
      sim.updateWindows([shelf(i%2 == 0 ? 70:100,i%2 == 0 ? 860:800)],interval:0.1)
      _=sim.writeSprites(into:buffer,capacity:20000)
      let same=try XCTUnwrap((0..<sim.groundSpriteCount).map{buffer[$0]}.first{$0.leaf==leaf.leaf})
      XCTAssertEqual(same.position.x,leaf.position.x,accuracy:0.01)
      XCTAssertEqual(same.position.y,leaf.position.y,accuracy:0.01)
      XCTAssertEqual(same.velocity,.zero)
    }
  }

  @MainActor func testDockUsesOneStableSurfaceAcrossWindowIDChangesAndHelpers() throws {
    var id:UInt32=70
    let tracker=WindowTracker(windowList:{_ in
      [id,id+1].map { number in
        [kCGWindowNumber as String:number,kCGWindowOwnerPID as String:99999,kCGWindowOwnerName as String:"Dock",
         kCGWindowLayer as String:CGWindowLevelForKey(.dockWindow),kCGWindowAlpha as String:1,
         kCGWindowIsOnscreen as String:true,kCGWindowBounds as String:CGRect(x:0,y:0,width:1000,height:800).dictionaryRepresentation] as [String:Any]
      } as CFArray
    })
    tracker.screen=CGRect(x:0,y:0,width:1000,height:800);tracker.primaryHeight=800
    tracker.publicDockShelf=CGRect(x:80,y:710,width:840,height:84)
    let first=try XCTUnwrap(tracker.poll(now:10,eager:true))
    XCTAssertEqual(first.surfaces.filter(\.isDock).count,1)
    XCTAssertEqual(first.surfaces.first?.id,WindowSurface.dockID)
    id=90
    if let update=tracker.poll(now:11,eager:true) {XCTAssertEqual(update.surfaces.first?.id,WindowSurface.dockID)}
  }
}
