import XCTest
@testable import Aeolian

final class Deposition150Tests: XCTestCase {
  private let away = SIMD2<Float>(-1000,-1000)
  private func window(_ id:UInt32 = 1,x:CGFloat = -60,width:CGFloat = 1120,top:CGFloat = 776) -> WindowSurface {
    WindowSurface(id:id,frame:CGRect(x:x,y:0,width:width,height:top),blockers:[],
      cornerRadius:0,cornerExponent:2.5,isDock:false)
  }

  func testEveryBotanicalMaterialRetainsItsLandingWithoutImmediatelyReplacingIt() throws {
    let storage = UnsafeMutablePointer<Sprite>.allocate(capacity:32)
    defer { storage.deallocate() }
    for effect in WeatherEffect.seasonal {
      let sim = SnowSimulation(width:1000,height:800,snowfall:.heavy)
      sim.botanicalStyle = effect.botanicalStyle; sim.autumn = true
      // One falling item makes its first landing and subsequent refill observable.
      sim.density = effect.botanicalStyle == 3 ? 0.15 : effect.botanicalStyle == 5 ? 0.055 : 0.035
      sim.updateWindows([window()],interval:0.1)
      var landed = false
      for _ in 0..<6000 {
        _ = sim.step(dt:1/30,cursor:away)
        let count = sim.writeSprites(into:storage,capacity:32)
        let resting = (0..<count).filter {
          storage[$0].leaf>0 && storage[$0].velocity == .zero && storage[$0].position.y>750
        }
        guard !resting.isEmpty else { continue }
        let replacement = try XCTUnwrap((0..<count).first { storage[$0].velocity.y < -1 },effect.title)
        XCTAssertGreaterThan(storage[replacement].position.y,1300,
          "\(effect): a high ledge must not immediately receive the replacement")
        let seed = storage[resting[0]].leaf
        for _ in 0..<90 { _ = sim.step(dt:1/30,cursor:away) }
        let later = sim.writeSprites(into:storage,capacity:32)
        XCTAssertTrue((0..<later).contains { storage[$0].leaf == seed && storage[$0].velocity == .zero },
          "The existing leaf stays on its ledge")
        XCTAssertEqual((0..<later).filter {
          storage[$0].leaf>0 && storage[$0].velocity == .zero && storage[$0].position.y>750
        }.count,1,
          "Three seconds at a maximized edge must not become several new landings")
        landed = true; break
      }
      XCTAssertTrue(landed,effect.title)
    }
  }

  func testSupplyDoesNotAccelerateWithHighWindowCoverageOrMultipleTopEdges() {
    let storage = UnsafeMutablePointer<Sprite>.allocate(capacity:20000)
    defer { storage.deallocate() }
    let scenarios:[[WindowSurface]] = [[],[window(x:0,width:250)],
      [window(x:0,width:500)],[window()],
      [window(1,x:-60,width:560),window(2,x:500,width:560)]]
    var supplies:[Int] = []
    for windows in scenarios {
      let sim = SnowSimulation(width:1000,height:800,snowfall:.heavy)
      sim.autumn = true; sim.updateWindows(windows,interval:0.1)
      var seeds = Set<UInt32>()
      for _ in 0..<5400 {
        _ = sim.step(dt:1/30,cursor:away)
        let count = sim.writeSprites(into:storage,capacity:20000)
        for i in 0..<count where storage[i].leaf>0 && storage[i].velocity.y < -1 {
          seeds.insert(storage[i].leaf.bitPattern)
        }
      }
      supplies.append(seeds.count)
    }
    let ordinary = Float(supplies[0])
    XCTAssertGreaterThan(ordinary,100)
    for (i,count) in supplies.enumerated().dropFirst() {
      XCTAssertGreaterThan(Float(count),ordinary*0.6,"Scenario \(i): drift must continue")
      XCTAssertLessThan(Float(count),ordinary*1.5,
        "Scenario \(i): covering more of the top must not multiply the leaf supply: \(supplies)")
    }
  }
}
