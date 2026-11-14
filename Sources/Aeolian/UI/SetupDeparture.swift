import AppKit
import QuartzCore

/// One continuous gust: anticipation, a broad rolling curl and a gentle arrival.
/// Native compositor animation ends with the scene; no simulation timer survives it.
final class SetupDepartureView: NSView {
  static let closingDuration = 0.82
  static let arrivalTime = 2.6
  static let duration = 4.7
  static let leafCount = 9
  static let flightDuration = 3.7
  let source: CGRect
  let target: CGPoint

  init(frame: CGRect, source: CGRect, target: CGPoint) {
    self.source = source; self.target = target
    super.init(frame: frame); wantsLayer = true; setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { nil }

  static func route(from start: CGPoint, to end: CGPoint, spread: CGFloat = 0) -> CGPath {
    let curve = GustCurve(start: start, end: end, spread: spread)
    let path = CGMutablePath(); path.move(to: start)
    for i in 0..<curve.count {
      let t = CGFloat(i)/CGFloat(curve.count), dt = 1/CGFloat(curve.count)
      let a = curve.value(at: t), b = curve.value(at: t+dt)
      path.addCurve(to: i == curve.count-1 ? end : b.point,
        control1: CGPoint(x: a.point.x+a.tangent.x*dt/3, y: a.point.y+a.tangent.y*dt/3),
        control2: CGPoint(x: b.point.x-b.tangent.x*dt/3, y: b.point.y-b.tangent.y*dt/3))
    }
    return path
  }
  private struct GustCurve {
    struct Cubic { let a, b, c, d: SIMD2<Double> }
    let segments: [Cubic]
    var count: Int { segments.count }
    init(start: CGPoint, end: CGPoint, spread: CGFloat) {
      let dx = end.x-start.x, dy = end.y-start.y, length = max(1,hypot(dx,dy))
      let nx = dy/length, ny = -dx/length, curl = min(105,length*0.14)
      func point(_ t: CGFloat, _ across: CGFloat) -> SIMD2<Double> {
        SIMD2(Double(start.x+dx*t+nx*across),Double(start.y+dy*t+ny*across))
      }
      let p = [point(0,0),point(0.12,curl*0.35+spread*0.3),point(0.33,curl+spread),
        point(0.49,-curl*0.35+spread),point(0.44,-curl-spread*0.3),
        point(0.35,-curl*0.4-spread*0.3),point(0.55,curl*0.35+spread*0.5),
        point(0.8,curl*0.4+spread*0.5),point(1,0)]
      // A natural cubic retains the rolling loop, with continuous curvature at
      // its joins. Solve its small tridiagonal system once, before animation.
      var weight = [Double](repeating:0,count:p.count)
      var second = [SIMD2<Double>](repeating:.zero,count:p.count)
      for i in 1..<(p.count-1) {
        let divisor = 4-weight[i-1]
        weight[i] = 1/divisor
        second[i] = (6*(p[i+1]-2*p[i]+p[i-1])-second[i-1])/divisor
      }
      for i in stride(from:p.count-2,through:1,by:-1) { second[i] -= weight[i]*second[i+1] }
      segments = (0..<(p.count-1)).map { i in
        Cubic(a:p[i],b:p[i+1]-p[i]-(2*second[i]+second[i+1])/6,c:second[i]/2,d:(second[i+1]-second[i])/6)
      }
    }
    func value(at t: CGFloat) -> (point: CGPoint, tangent: CGPoint) {
      let scaled = min(1,max(0,Double(t)))*Double(count)
      let index = min(count-1,Int(scaled)), u = scaled-Double(index), c = segments[index]
      let p = c.a+c.b*u+c.c*u*u+c.d*u*u*u
      let tangent = (c.b+2*c.c*u+3*c.d*u*u)*Double(count)
      return (CGPoint(x:p.x,y:p.y),CGPoint(x:tangent.x,y:tangent.y))
    }
  }
  static func travelPoints(from start: CGPoint, to end: CGPoint, spread: CGFloat = 0, count: Int = 481) -> [CGPoint] {
    let resolution = 1600
    let curve = GustCurve(start:start,end:end,spread:spread)
    let points = (0...resolution).map { curve.value(at:CGFloat($0)/CGFloat(resolution)).point }
    var distances: [CGFloat] = [0]
    for i in 1...resolution { distances.append(distances[i-1]+hypot(points[i].x-points[i-1].x,points[i].y-points[i-1].y)) }
    let length = distances[resolution]
    var cursor = 1
    return (0..<count).map { i in
      if i == 0 { return start }
      if i == count-1 { return end }
      let t = CGFloat(i)/CGFloat(count-1)
      // One minimum-jerk acceleration/deceleration spans the entire gust.
      // Arc-length lookup prevents every spline join becoming another push.
      let distance = distanceFraction(at:t)*length
      while cursor < resolution && distances[cursor] < distance { cursor += 1 }
      let f = (distance-distances[cursor-1])/max(0.001,distances[cursor]-distances[cursor-1])
      return CGPoint(x: points[cursor-1].x+(points[cursor].x-points[cursor-1].x)*f,
        y: points[cursor-1].y+(points[cursor].y-points[cursor-1].y)*f)
    }
  }
  static func distanceFraction(at t: CGFloat) -> CGFloat {
    let t = min(1,max(0,t))
    return t*t*t*(10+t*(-15+6*t))
  }
  static func carriedPoints(in centre: [CGPoint], index: Int) -> [CGPoint] {
    guard let origin = centre.first, centre.count > 1 else { return centre }
    let dt = CGFloat(flightDuration)/CGFloat(centre.count-1)
    let drag = CGFloat(0.045+Double((index*7)%9)*0.013)
    let response = 1-exp(-dt/drag), phase = CGFloat(index)*2.39996
    var point = origin, velocity = CGPoint.zero, result = [origin]
    // Integrate drag against one continuously changing wind. Different leaf
    // inertia opens the curl naturally; there is no detach event, outward
    // impulse, path handoff or attraction to the arrow.
    for i in 1..<centre.count {
      let t = CGFloat(i)/CGFloat(centre.count-1), envelope = pow(sin(.pi*t),2)
      let wind = CGPoint(x:(centre[i].x-centre[i-1].x)/dt,y:(centre[i].y-centre[i-1].y)/dt)
      let speed = max(0.000001,hypot(wind.x,wind.y))
      let lift = (sin(t*2 * .pi+phase)*speed*(0.018+CGFloat(index%4)*0.004)
        + sin(t*3 * .pi+phase)*8)*envelope
      let slip = 1+0.02*sin(t*2 * .pi+phase)*envelope
      let air = CGPoint(x:wind.x*slip-wind.y/speed*lift,y:wind.y*slip+wind.x/speed*lift)
      let next = CGPoint(x:velocity.x+(air.x-velocity.x)*response,y:velocity.y+(air.y-velocity.y)*response)
      point.x += (velocity.x+next.x)*dt/2; point.y += (velocity.y+next.y)*dt/2
      result.append(point); velocity = next
    }
    return result
  }

  func play(startTime: CFTimeInterval) {
    guard let layer else { return }
    layer.sublayers?.forEach { $0.removeFromSuperlayer() }
    let accent = AeolianAppearance.accent
    let origin = CGPoint(x: source.midX, y: source.midY)
    func keyframes(_ key: String, _ values: [Any], _ times: [NSNumber]) -> CAKeyframeAnimation {
      let animation = CAKeyframeAnimation(keyPath: key); animation.values = values; animation.keyTimes = times
      animation.calculationMode = .cubic
      return animation
    }
    func animate(_ item: CALayer, _ animations: [CAAnimation], delay: Double, duration: Double, key: String, coasting: Bool = false) {
      let group = CAAnimationGroup(); group.animations = animations; group.duration = duration
      for animation in animations where animation.duration == 0 { animation.duration = duration }
      let rate = Float(window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 60)
      group.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
      group.beginTime = item.convertTime(startTime+delay, from: nil); group.fillMode = .backwards
      group.timingFunction = coasting ? CAMediaTimingFunction(name: .linear)
        : CAMediaTimingFunction(controlPoints: 0.3, 0, 0.24, 1)
      item.add(group, forKey: key)
    }
    let finish = target
    // Tapered wakes wind through the same rolling curl as the leaves. Only a
    // moving portion is visible, with a soft second stroke around each strand.
    for i in 0..<4 {
      let path = Self.route(from: origin, to: finish, spread: CGFloat(i-2)*8)
      for halo in [true, false] {
        let ribbon = CAShapeLayer(); ribbon.frame = bounds; ribbon.path = path
        ribbon.strokeColor = accent.withAlphaComponent(halo ? 0.035 : 0.17-Double(i)*0.025).cgColor
        ribbon.fillColor = nil; ribbon.lineWidth = halo ? 5 : 0.8-Double(i)*0.12
        ribbon.lineCap = .round; ribbon.strokeStart = 1; ribbon.strokeEnd = 1
        layer.addSublayer(ribbon)
        let head = CAKeyframeAnimation(keyPath:"strokeEnd"), tail = CAKeyframeAnimation(keyPath:"strokeStart")
        head.values = (0...240).map { NSNumber(value:Double(Self.distanceFraction(at:CGFloat($0)/240))) }
        tail.values = (0...240).map { index in
          let t = CGFloat(index)/240
          return NSNumber(value:Double(max(0,Self.distanceFraction(at:t)-0.2*pow(max(0,sin(.pi*t)),0.6))))
        }
        head.keyTimes = (0...240).map { NSNumber(value:Double($0)/240) }; tail.keyTimes = head.keyTimes
        head.calculationMode = .linear; tail.calculationMode = .linear
        let fade = keyframes("opacity", [0,1,1,0.7,0], [0,0.12,0.65,0.87,1])
        animate(ribbon, [head,tail,fade], delay: 0.24+Double(i)*0.035, duration: Self.flightDuration, key: "rollingWind", coasting: true)
      }
    }

    // Next compresses gently and gives its momentum to the leading real leaf.
    let carrier = CALayer(); carrier.bounds = CGRect(origin: .zero, size: source.size)
    carrier.position = origin; layer.addSublayer(carrier)
    animate(carrier, [keyframes("transform.scale", [1,1.02,1], [0,0.3,1])],
      delay: 0, duration: 0.58, key: "releasingMomentum")
    let capsule = CAShapeLayer(); capsule.frame = carrier.bounds; capsule.fillColor = accent.cgColor; capsule.opacity = 0
    let tiny = CGRect(x: source.width/2-13, y: source.height/2-5, width: 26, height: 10)
    capsule.path = CGPath(roundedRect: tiny, cornerWidth: 5, cornerHeight: 5, transform: nil)
    carrier.addSublayer(capsule)
    let gather = CABasicAnimation(keyPath: "path")
    gather.fromValue = CGPath(roundedRect: carrier.bounds.insetBy(dx: 1, dy: 1), cornerWidth: 18, cornerHeight: 18, transform: nil)
    gather.toValue = capsule.path
    animate(capsule, [gather], delay: 0, duration: 0.52, key: "nextBecomesWind")
    animate(capsule, [keyframes("opacity", [1,1,0], [0,0.6,1])], delay: 0, duration: 0.58, key: "releasingNext")
    let caption = CATextLayer(); caption.frame = CGRect(x: 0, y: source.height/2-8, width: source.width, height: 18)
    caption.string = "Next"; caption.font = NSFont.systemFont(ofSize: 13, weight: .medium); caption.fontSize = 13
    caption.alignmentMode = .center; caption.foregroundColor = AeolianAppearance.onAccent.cgColor
    caption.contentsScale = window?.backingScaleFactor ?? 2; caption.opacity = 0; carrier.addSublayer(caption)
    animate(caption, [keyframes("opacity", [1,1,0], [0,0.15,1])], delay: 0, duration: 0.2, key: "releasingCaption")

    let images = OnboardingLeafArtwork.images
    guard !images.isEmpty else { return }
    let centre = Self.travelPoints(from:origin,to:finish)
    for i in 0..<Self.leafCount {
      // All leaves share the wind, with individual drag and flutter throughout.
      let points = Self.carriedPoints(in:centre,index:i)
      let passenger = CALayer(); passenger.position = points.last ?? finish; passenger.opacity = 0
      layer.addSublayer(passenger)
      let leaf = CALayer(); let side = CGFloat(23+i%4*3)
      leaf.bounds = CGRect(x: 0, y: 0, width: side, height: side)
      leaf.contents = images[i%images.count]; leaf.contentsGravity = .resizeAspect
      leaf.minificationFilter = .trilinear; leaf.magnificationFilter = .linear
      leaf.shadowColor = NSColor.black.cgColor; leaf.shadowOpacity = 0.13; leaf.shadowRadius = 1.5
      leaf.shadowOffset = CGSize(width: 0, height: -1)
      passenger.addSublayer(leaf)
      let flight = CAKeyframeAnimation(keyPath: "position")
      flight.values = points.map { NSValue(point:$0) }
      flight.keyTimes = points.indices.map { NSNumber(value:Double($0)/Double(points.count-1)) }
      flight.calculationMode = .linear
      let linear = CAMediaTimingFunction(name:.linear)
      flight.timingFunction = linear
      flight.timingFunctions = Array(repeating:linear,count:points.count-1)
      let facing = CAKeyframeAnimation(keyPath: "transform.rotation.z")
      var lastAngle: CGFloat = 0
      facing.values = points.indices.map { index -> NSNumber in
        let a = points[max(0,index-1)], b = points[min(points.count-1,index+1)]
        var angle = atan2(b.y-a.y,b.x-a.x)
        if index > 0 {
          while angle-lastAngle > .pi { angle -= 2 * .pi }
          while angle-lastAngle < -.pi { angle += 2 * .pi }
        }
        lastAngle = angle
        return NSNumber(value:Double(angle))
      }
      facing.keyTimes = flight.keyTimes; facing.calculationMode = .linear
      facing.timingFunction = linear; facing.timingFunctions = flight.timingFunctions
      let delay = 0.22+Double((i*5)%9)*0.045, life = Self.flightDuration
      let fade = keyframes("opacity", [0,1,1,0.8,0], [0,0.09,0.72,0.90,1])
      animate(passenger, [flight,facing,fade], delay: delay, duration: life, key: "carriedLeaf", coasting: true)
      let roll = CABasicAnimation(keyPath: "transform.rotation.x")
      roll.fromValue = Double(i)*0.8; roll.toValue = Double(i)*0.8+Double.pi*(i.isMultiple(of: 2) ? 4 : -3)
      roll.timingFunction = CAMediaTimingFunction(name: .linear)
      let sway = CAKeyframeAnimation(keyPath:"transform.rotation.z")
      sway.values = (0...360).map { j -> NSNumber in
        let t = Double(j)/360, phase = Double(i)*1.7
        let flutter = sin(t*(6.0+Double(i)*0.7)+phase)*0.7+sin(t*10.7+phase*0.4)*0.16
        let spin = sin(phase)*t*Double.pi*0.7
        return NSNumber(value:flutter+spin)
      }
      sway.keyTimes = (0...360).map { NSNumber(value:Double($0)/360) }; sway.calculationMode = .linear
      animate(leaf, [roll,sway], delay: delay, duration: life, key: "tumblingLeaf", coasting: true)
    }
  }
}
