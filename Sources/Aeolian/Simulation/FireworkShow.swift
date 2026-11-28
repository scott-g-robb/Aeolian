import Foundation
import simd

enum FireworkMode:String,Codable,CaseIterable {
  case random,patterns
  var title:String {self == .random ? "Random":"Patterns"}
}

/// A score describes breaks in normalized screen regions. Launch times are
/// derived from each shell's ballistic flight, so a chord breaks together even
/// when its rockets travel to different heights.
struct FireworkShow {
  enum Pattern:Int,CaseIterable {
    case mirroredPairs,wideFans,ascendingStaircase,descendingStaircase
    case zipper,crossingWaves,diamond,arch
    case fourCorners,checkerboard,spiral,orbit
    case callAndResponse,echoes,waterfall,palindrome
    case crown,braidedFans,rollingThunder,heartbeat
    case constellation,cometChase,colourCurtain,triptych
    case outwardBloom,inwardBloom,terraces,alternatingHeights
    case doubleHelix,pendulum,sparklingCanopy,finale
  }
  struct Shot {
    var at:Double
    var target:SIMD2<Float>
    var launchX:Float
    var style:FireworkStyle
    var palette:Int
    var scale:Float
  }
  struct Score {var pattern:Pattern;var shots:[Shot];var nextIn:Double}
  private var bag:[Pattern]=[]
  private(set) var previous:Pattern?
  mutating func next(height:Float,activity:Float,reducedMotion:Bool,random:()->Float)->Score {
    if bag.isEmpty {
      bag=Pattern.allCases
      for i in stride(from:bag.count-1,through:1,by:-1) {bag.swapAt(i,min(i,Int(random()*Float(i+1))))}
      if bag.last == previous {bag.swapAt(0,bag.count-1)}
    }
    let pattern=bag.removeLast();previous=pattern
    return Self.score(pattern,height:height,activity:activity,reducedMotion:reducedMotion,random:random)
  }
  static func score(_ pattern:Pattern,height:Float,activity:Float,reducedMotion:Bool,random:()->Float)->Score {
    let mirrored=random()<0.5,base=Int(random()*8)%8
    let heightVariation=(random()-0.5)*0.025
    let tempo=Double(0.9+random()*0.35)/Double(max(0.85,min(1.55,sqrt(activity))))
    let variants:[FireworkStyle]=[.peony,.chrysanthemum,.willow,.palm,.brocade,.crossette,.crackle,.dahlia,.horsetail]
    let family=Int(random()*Float(variants.count))%variants.count
    let beats=4+Int(random()*3),spacing=1.55*tempo
    var shots:[Shot]=[]
    func emit(_ beat:Double,_ x:Float,_ y:Float,_ voice:Int=0,_ size:Float=1) {
      // Small bounded variation lives inside the intended region; mirrored
      // phrases retain their composition instead of becoming unrelated shells.
      let px=min(0.88,max(0.12,(mirrored ? 1-x:x)+(random()-0.5)*0.025))
      let py=min(0.83,max(0.35,y+heightVariation))
      let duration=sqrt(2*(height*py+12)/(reducedMotion ? 28:65))
      let maxFlight=sqrt(2*(height*0.85+12)/(reducedMotion ? 28:65))
      let at=beat*(reducedMotion ? 1.8:1)+Double(maxFlight-duration)
      shots.append(Shot(at:at,target:SIMD2(px,py),launchX:min(0.82,max(0.18,0.5+(px-0.5)*0.7)),
        style:variants[(family+voice)%variants.count],palette:(base+voice*2)%8,
        scale:size*(0.85+random()*0.18)))
    }
    for i in 0..<beats {
      let t=Double(i)*spacing,u=Float(i)/Float(max(1,beats-1)),x:Float=0.18+u*0.64
      switch pattern {
      case .mirroredPairs:emit(t,0.22,0.63,0);emit(t,0.78,0.63,0)
      case .wideFans:
        for j in 0..<3 {emit(t,0.22+Float(j)*0.28,0.7-abs(Float(j)-1)*0.15,j,0.85)}
      case .ascendingStaircase:emit(t,x,0.4+u*0.4,i)
      case .descendingStaircase:emit(t,x,0.8-u*0.4,i)
      case .zipper:emit(t,i%2 == 0 ? 0.26:0.74,0.42+u*0.36,i%2)
      case .crossingWaves:emit(t,x,0.48+u*0.28,0);emit(t,1-x,0.76-u*0.28,1)
      case .diamond:
        emit(t,0.5,0.8,0,0.9);emit(t+0.45,0.25,0.59,1,0.75);emit(t+0.45,0.75,0.59,1,0.75);emit(t+0.9,0.5,0.39,2,0.7)
      case .arch:emit(t,x,0.48+sin(u*Float.pi)*0.31,i%3)
      case .fourCorners:
        for j in 0..<4 {emit(t, j%2 == 0 ? 0.22:0.78,j<2 ? 0.43:0.77,j%2,0.72)}
      case .checkerboard:emit(t,i%2 == 0 ? 0.27:0.73,i%2 == 0 ? 0.43:0.77,0);emit(t, i%2 == 0 ? 0.73:0.27,i%2 == 0 ? 0.77:0.43,1)
      case .spiral:
        let a=u*Float.pi*3;emit(t,0.5+cos(a)*(0.12+u*0.22),0.6+sin(a)*(0.09+u*0.13),i)
      case .orbit:
        let a=u*Float.pi*2;emit(t,0.5+cos(a)*0.28,0.6+sin(a)*0.2,0);emit(t,0.5-cos(a)*0.28,0.6-sin(a)*0.2,1,0.8)
      case .callAndResponse:emit(t,0.24,0.7,0);emit(t+0.7,0.76,0.55,1);if i%2 == 1 {emit(t+1.15,0.5,0.81,2,1.2)}
      case .echoes:emit(t,0.5,0.77,0,1.1);emit(t+0.55,0.28,0.52,1,0.65);emit(t+0.9,0.72,0.52,1,0.65)
      case .waterfall:emit(t,x,0.79,0);emit(t+0.45,x,0.6,1,0.8);emit(t+0.9,x,0.4,2,0.6)
      case .palindrome:let p:Float=i%2 == 0 ? u:1-u;emit(t,0.2+p*0.6,0.54+sin(u*Float.pi)*0.2,i%2)
      case .crown:emit(t,0.5,0.81,0,1.1);emit(t,0.21,0.55,1,0.75);emit(t,0.79,0.55,1,0.75)
      case .braidedFans:emit(t,x,0.55+sin(u*Float.pi*2)*0.18,0);emit(t,1-x,0.55-sin(u*Float.pi*2)*0.18,1)
      case .rollingThunder:emit(t,x,0.72,i%3,1.15);emit(t+0.35,x+0.035,0.43,i%3,0.65)
      case .heartbeat:emit(t,0.34,0.65,0);emit(t+0.32,0.66,0.65,0);if i%2 == 1 {emit(t+0.95,0.5,0.8,1,1.15)}
      case .constellation:
        for j in 0..<3 {emit(t+Double(j)*0.12,0.2+random()*0.6,0.4+random()*0.4,j,0.65)}
      case .cometChase:emit(t,x,0.71,0);emit(t+0.55,max(0.15,x-0.12),0.51,1,0.7)
      case .colourCurtain:
        for j in 0..<4 {emit(t+Double(j)*0.18,0.2+Float(j)*0.2,0.62,j,0.75)}
      case .triptych:emit(t,0.2,0.5,0,0.8);emit(t+0.6,0.5,0.79,1,1.15);emit(t+1.2,0.8,0.5,0,0.8)
      case .outwardBloom:let d:Float=0.05+u*0.29;emit(t,0.5-d,0.77-u*0.2,0);emit(t,0.5+d,0.77-u*0.2,0)
      case .inwardBloom:let d:Float=0.34-u*0.29;emit(t,0.5-d,0.5+u*0.27,0);emit(t,0.5+d,0.5+u*0.27,0)
      case .terraces:
        let y:Float=0.41+Float(i%3)*0.18;emit(t,0.28,y,i%3,0.8);emit(t,0.72,y,i%3,0.8)
      case .alternatingHeights:emit(t,x,i%2 == 0 ? 0.42:0.79,i%2)
      case .doubleHelix:let d=sin(u*Float.pi*2)*0.3;emit(t,0.5+d,0.42+u*0.36,0);emit(t,0.5-d,0.42+u*0.36,1)
      case .pendulum:emit(t,0.5+sin(Float(i)*1.65)*0.3,0.6+cos(Float(i)*1.65)*0.15,0)
      case .sparklingCanopy:emit(t,0.25,0.75,0,1.1);emit(t+0.6,0.75,0.75,0,1.1);emit(t+1,0.5,0.44,1,0.65)
      case .finale:
        for j in 0..<3 {emit(t,0.23+Float(j)*0.27,0.52+Float((i+j)%2)*0.25,j,0.85+u*0.25)}
      }
    }
    if reducedMotion {
      // Preserve the composition and timing without a dense simultaneous flash.
      shots=shots.enumerated().filter{$0.offset%2 == 0}.map(\.element)
    }
    shots.sort{$0.at<$1.at}
    // The next phrase begins launching before these stars fade. Its first
    // break follows this phrase's last break by a short, varied musical gap.
    let gravity:Float=reducedMotion ? 28:65
    let lastBeat=shots.map {s -> Double in
      let flight:Float=sqrt(2*(height*s.target.y+12)/gravity)
      return s.at+Double(flight)
    }.max() ?? 8
    let lead=Double(sqrt(2*(height*0.85+12)/gravity))
    return Score(pattern:pattern,shots:shots,nextIn:max(3,lastBeat-lead+0.9*tempo))
  }
}
