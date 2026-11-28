import XCTest
@testable import Aeolian

final class AudioBudget91Tests:XCTestCase {
  func testDeniedDockAccessDoesNotPreflightAtDisplayRate() {
    var checks = 0
    let capture = DockShelfCapture(hasScreenshotAccess: { checks += 1; return false })
    for frame in 0..<600 {
      capture.refresh(displayID: 0, now: Double(frame) / 120, enabled: true)
    }
    XCTAssertEqual(checks, 5)
    XCTAssertFalse(capture.isCapturing)
    XCTAssertNil(capture.frame)
  }

  func testAccumulatedWaterKeepsCollisionActivityButCapsIndividualImpactCommandsPerFrame() {
    let sim=WeatherSimulation(size:SIMD2(1512,982),seed:42);sim.setEffect(.lightning);sim.intensity = .heavy
    for x in stride(from:Float(0),through:1512,by:4){sim.water[0].hit(x:x,amount:18,impulse:0)}
    var frameImpacts=0,totalImpacts=0,activity=0,framesWithActivity=0
    sim.soundEvent={event in
      if event.isParticleImpact {frameImpacts += 1;XCTAssertEqual(event.hitCount,0);XCTAssertGreaterThanOrEqual(event.impactSpeed,120)}
      if event.kind == .rainActivity {activity += event.hitCount;framesWithActivity += 1}
    }
    for i in 0..<480 {
      frameImpacts=0
      sim.step(dt:1/120,cursor:SIMD2(756+600*sin(Float(i)*0.55),8))
      XCTAssertLessThanOrEqual(frameImpacts,3);totalImpacts += frameImpacts
    }
    XCTAssertGreaterThan(totalImpacts,0);XCTAssertGreaterThan(activity,totalImpacts)
    XCTAssertGreaterThan(framesWithActivity,0);XCTAssertLessThanOrEqual(framesWithActivity,480)
  }
}
