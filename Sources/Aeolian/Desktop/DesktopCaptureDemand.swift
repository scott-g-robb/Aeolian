/// Capture is driven by actual visible consumers, including outgoing wet/foggy scenes.
struct DesktopCaptureDemand {
  let live: Bool
  let snapshots: Bool
  let bloom: Bool
  let refraction: Bool
  init(water: Bool, fog: Bool, reflectionsEnabled: Bool, liveReflections: Bool, bloomEnabled: Bool,
    heat: Bool = false, refractionEnabled: Bool = true) {
    bloom = fog && bloomEnabled
    refraction = heat && refractionEnabled
    snapshots = water && reflectionsEnabled && !liveReflections
    live = bloom || refraction || (water && reflectionsEnabled && liveReflections)
  }
}
