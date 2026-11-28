/// Covered displays suspend rendering and surface simulation.
struct DisplayActivity {
  let renders: Bool
  let pollsWindows: Bool
  init(awake: Bool, fullScreen: Bool, visible: Bool, fading: Bool) {
    renders = awake && (!fullScreen || fading) && (visible || fading)
    pollsWindows = awake && !fullScreen
  }
}
