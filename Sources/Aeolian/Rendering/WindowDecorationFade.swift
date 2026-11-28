import simd

/// Fade the last real rectangle; never follow Genie's distorted bounding box.
struct WindowDecorationFade {
  struct Entry {var frame:SIMD4<Float>;var id:UInt32;var departure:Double?;var ready:Double}
  private var entries:[Entry]=[]
  static let duration=0.10
  mutating func update(frames:[SIMD4<Float>],ids:[UInt32],now:Double) {
    let frames=Array(frames.prefix(128))
    var seen=Set<UInt32>()
    let identities=frames.indices.map {i -> UInt32 in
      let candidate=i<ids.count ? ids[i]:UInt32(i+1)
      let id=seen.contains(candidate) ? UInt32.max-UInt32(i):candidate
      seen.insert(id);return id
    }
    let present=Set(identities)
    for i in entries.indices where !present.contains(entries[i].id) && entries[i].departure == nil {entries[i].departure=now}
    let previous=Dictionary(uniqueKeysWithValues:entries.map{($0.id,$0)})
    entries=frames.enumerated().map {i,f in
      let old=previous[identities[i]]
      let resized=old.map{abs(($0.frame.z-$0.frame.x)-(f.z-f.x))>2 && abs(($0.frame.w-$0.frame.y)-(f.w-f.y))>2} ?? false
      let ready=old == nil || old?.departure != nil ? now+1.0:resized ? max(old!.ready,now+0.35):old!.ready
      return Entry(frame:f,id:identities[i],departure:nil,ready:ready)
    }
      + entries.filter{!present.contains($0.id) && now-($0.departure ?? now)<1.2}
    entries=Array(entries.prefix(128))
  }
  mutating func depart(_ ids:Set<UInt32>,now:Double) {
    for i in entries.indices where ids.contains(entries[i].id) && entries[i].departure == nil {entries[i].departure=now}
  }
  func snapshot(now:Double)->(frames:[SIMD4<Float>],ids:[UInt32],opacities:[Float]) {
    let current=entries.filter{$0.departure == nil || now-($0.departure ?? now)<1.2}
    return (current.map(\.frame),current.map(\.id),current.map { entry in
      guard entry.departure == nil else {return 0}
      let t=Float(min(1,max(0,(now-entry.ready)/0.3)))
      return t*t*(3-2*t)
    })
  }
  func isFading(now:Double)->Bool {entries.contains{$0.departure == nil && now<$0.ready+0.3}}
}
