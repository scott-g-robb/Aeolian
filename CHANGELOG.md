# Aeolian changes

## 0.16.0 — A living desktop

- Build 100 keeps the cached wallpaper depth mask bound while verifying the desktop after fullscreen. An unchanged wallpaper keeps its lighting and occlusion across the transition.

- Build 99 keeps the last effects frame available as fullscreen video closes. Particles move with the desktop during Space swipes and ease into and out of the pause. Stable wallpaper depth checks complete sooner.

- Build 98 rechecks the displayed wallpaper after fullscreen, unlock, wake, Space changes and screen-saver exit. Settings and Live Weather icons follow the selected Aeolian accent.

- Build 97 keeps the effects frozen and visible while swiping into fullscreen. On returning to the desktop, the effects resume from the retained frame as soon as the desktop settles.

- Build 96 pauses the scene through horizontal Space swipes and full-screen transitions. The overlays stay hidden until the desktop settles, and window and Dock deposits return without a motion impulse.
- Build 96 follows the colours of individual firework stars and lights nearby window edges above frost. Lightning can cross wallpaper features, and drifting leaves have a wider range of depths.
- Build 96 adds a wallpaper depth switch in setup and Weather & Desktop. The accent picker locks hue while you drag its colour field and adds a live swatch, a screen eyedropper and a Match macOS accent option.

- Rain, snow, drifting material, wildlife, clouds, fog and fireworks can pass behind features in the wallpaper. Aeolian estimates depth locally with Vision and Depth Anything V2. It caches depth by wallpaper and adjusts it to each display's crop.
- Native aerial and dynamic wallpapers can use occasional desktop-only samples with Screenshot Access. Aeolian reuses cached depth for a matching scene and suspends occlusion when the wallpaper is moving.
- Live Weather adds Realistic and Immersive modes in Settings → Weather & Desktop → Environment Mode. Both follow live local conditions. Immersive strengthens compatible effects and shortens the gaps between natural events.
- Local conditions shape ground mist, haze, sun shafts, moonlight, pollen, dust and insects. Randomly timed gusts, leaf vortices, migrating flocks, wildlife landings, sunbreaks, meteors and polar auroras vary the scene throughout the day.
- Condensation gathers on window edges and evaporates gradually. Humidity and temperature affect drying puddles and melting snow and frost. Localized lightning and fireworks light the scene and its water reflections. Wind audio follows wind speed, particle density and gusts.

## 0.15.1 — Review stability and updates

- Build 94 renders live rain and drizzle only when Apple Weather reports measurable current precipitation. Splash volume follows local water depth, so shallow puddles stay quiet.

- Build 93 keeps wildlife and existing wisps behind maximised work windows and suspends brush interactions across the covered display. Native background rendering avoids the covered interior.
- Rain uses a quieter, softer drizzle layer. Short, synced lightning claps precede rolling thunder by 0.4–6 seconds. Splashes and thunder have reserved voices and briefly bring rain down in the mix.
- Setup can be skipped after it has previously been completed. Setup and Settings offer ten interface languages with automatic macOS language selection.
- Live Weather uses Apple Weather in both distributions and shows rain when Apple reports measured precipitation with a cloudy condition. Settings remove redundant source, reflection and permission controls.

- Build 92 keeps leaves in a shallow mat on window and Dock ledges. Floating leaves settle at the same density when water dries. Cloud wisps drift longer, with slower fades and staggered arrivals. It preserves the dense water contour while reducing the work needed to select its neighbours and specialize cloud shading.

- Build 91 samples audible rain impacts while tracking rainfall activity from real collisions. Strikes and cursor splashes retain their dedicated voices. Launch gain gets a small increase.
- Dock geometry checks Screenshot Access at capture cadence, keeping repeated permission queries out of the display loop. Smoke projection advances the same eight iterations using fewer GPU dispatches, and fireworks skip shading their transparent edges.
- The rainbow swatch opens an anchored HSV, RGB and hex colour picker. The popup dismisses on outside clicks or when leaving the page.

- Build 90 makes launch whooshes much quieter and softer, and groups closely timed launches into one cue. Water interaction splashes have reserved audio voices and stronger gain; continued fast cursor strokes and real lightning splashes now remain audible over heavy rain.
- Audio engine preparation, playback changes and mute resets run on a dedicated queue. Moving the volume slider no longer refreshes display/capture activity or rebuilds the complete menu.
- A foreground maximised window now blocks cursor interactions with the leaves and water behind it. Crossing its edge resets cursor history to prevent a phantom sweep.
- Frost and mist prepare to hide as the pointer reaches a minimise control, before Genie starts. Prediction affects decoration only; real deposits and window surfaces remain in place until minimisation. The existing smooth restoration is retained.
- The rainbow accent swatch opens the native colour picker and saves an arbitrary custom accent for onboarding and later personalisation.
- Regular live-weather refreshes align to local :00, :10, :20, :30, :40 and :50, including after clock/time-zone changes. Startup, manual fetches and bounded recovery remain prompt. Exact celebration boundaries retain their independent timer.
- Profiling accumulated water exposed the liquid-neighbour solver as the main simulation cost. Deeply occluded background liquid retains native-rate advection while exposed water and a 72-point edge margin keep the full neighbour solve. Native background quads and hidden liquid-contour reconstruction skip covered geometry without reducing exposed artwork, resolution, particle count or refresh rate. Conservative whole-cell rejection also trims redundant solver work.

- Build 89 adds 32 coordinated fireworks phrases with shuffled, mirrored, colour-themed variations, simultaneous breaks at planned screen regions and overlapping transitions. Custom atmospheres can save Random or Patterns in Advanced; Live Weather celebrations use Patterns.
- Rain uses preloaded wet-concrete texture and collision recordings in one allocation-free AVAudioEngine source with 64 reusable impact voices, stereo positioning, 0.92–1.08× variation, 3–8% impact gains, size/velocity scaling and collision-rate-smoothed ambience. Water impacts retain the smaller droplets; large water arrivals, fast cursor entries and lightning use a splash recording. Rain fades naturally when it ends.
- Low, high and original firework booms match different shell families. The sharp lightning clap stays with the flash; cloud thunder follows after a random 4–16 seconds.
- Window frost and mist glow hide immediately on detected minimise mouse-down. Restored decorations wait for the window animation to settle before reforming. Edge-only frost drawing and reused window geometry reduce redundant work without reducing particle counts, resolution or frame rate.

- Audio transients now peak with lightning flashes and firework breaks. Each rocket plays one launch variation; secondary clusters follow their visible splits. Rolling thunder follows after a random 4–16 second delay, and boom volume follows shell size within the existing limiter.
- Rain audio now comes only from real surface collisions, with quieter, sparser drizzle; the new ambient layer follows measured collision activity.

- Added locally bundled rain, thunder and firework sounds, with 11 separate, collision-triggered droplet hits, bounded pitch variation and a master limiter. Sound follows display activity and has immediate menu mute, a volume slider and onboarding On/Muted choice.
- Frost, heat and fog light hide from the last real window rectangle immediately on minimise detection. Idle geometry checks detect mouse-down promptly and stale capture pixels cannot retain a bright rectangular halo.

- Custom atmospheres add Fireworks as an Advanced overlay toggle, saved independently of weather, drift and wildlife. Nearby leaves, snow and rain react to size-scaled blast impulses, and existing water ripples without adding volume.
- Added dahlia and horsetail shell styles alongside the existing eight recipes.
- Dock surfaces retain one stable identity through helper-window changes, ignore hover magnification geometry, and rebase deposits without throwing or shifting resting leaves horizontally.

- Fixed a crash while preparing live weather after onboarding when a local weather warning is present on affected macOS 27.2 builds. Alert activity now compares numeric timestamps without the missing Foundation `Date.>=` system symbol.
- Store builds show update availability and last-check time. Public releases use Apple's version feed; TestFlight uses a separate beta version/build/expiry feed, including updates within the same app version. Installation opens the matching Apple client, and failed checks are never reported as up to date.
- Replaced Explore grobb.dev with Read Privacy Policy, linking directly to the Aeolian privacy section.
- New cloud wisps now stay behind maximized windows, matching new precipitation and seasonal particles. Existing wisps finish at their original depth, and restoring a window resumes the usual cloud depth distribution.
- Store Dock accumulation now uses public ScreenCaptureKit geometry with optional Screenshot Access. Cursor helper overlays no longer collect or occlude leaves.
- Sunbeam dust is smaller and sparser and stays behind native windows. Live weather omits imperceptible sunbeams while preserving the reported condition and icon.
- Store weather uses Apple Weather only. The free Open-Meteo fallback remains in direct downloads. Bundled official Apple Weather attribution remains visible without an image download.
- Removed unrelated applications' preference migration and kept weather-warning agency names fully readable.
- Fireworks includes peonies, chrysanthemums, willows, palms, brocades, splitting crossettes, crackle, firecracker strings, dahlias and horsetails. Shells slow to a ballistic apex before breaking into glowing stars with persistent curved ember wakes. Sizes, colours and timing vary; all remain behind desktop windows and support Reduced Motion.
- Live Weather adds regional celebration fireworks in 30-minute local-time windows, including New Year at midnight. A reason card links to a Google search of the event. Settings can disable automatic celebrations; manual Fireworks remains available.
- New Year and other celebrations use overlapping volleys with changing intensity. An optional birthday month/day in customisation adds a 20:00–20:30 birthday display; it stays on this Mac and can be removed by selecting Off.
- Full-screen browser video below a MacBook camera housing now hides every effect layer, including settled leaves, without requiring Screenshot Access or private Spaces APIs.
- Birds, butterflies, fireflies and their trails now all yield behind maximized windows, including wildlife already present. Restoring the window preserves their positions and ongoing motion.
- Ignored stale MetalKit timer callbacks once the native display clock owns a layer, preventing an invalid drawable request during pause and window transitions.
- Added warning boundary, menu refresh and Store update routing regression tests. Universal packages reject the affected date comparison imports and Store archives retain matching crash symbols for both architectures.

## 0.15.0 — A little continuity

- The customisation panel gathers into Next, then a rolling wind curl carries the
  desktop's existing autumn leaves toward the menu-bar arrow. Leaves flutter
  independently, with different drag and inertia opening the rolling curl as
  it slows gently at the arrow. The arrow fades in during the same scene.
  Reduced Motion keeps a short, stationary handoff.
- Frosted grows inward over window and Dock edges as a soft icy texture without
  cracks or an exterior glow. Traffic lights and the working area stay clear.
- Above 28°C, heat mirages distort the background above window ledges, the Dock
  and the desktop floor, becoming stronger toward 45°C. Heat Refraction uses
  optional Screenshot Access and cached screenshots; without access it retains
  a faint procedural shimmer. Both thermal effects form and fade gradually.
- Advanced atmosphere settings gain a centred Temperature balance, saved with
  each preset. Effects suggest suitable starting values. Snow, sleet, hail, rain,
  storms and mist cannot select heat; old presets and new drafts start neutral.
- Maximizing a desktop window sends only newly emitted drops behind windows.
  Existing drops retain their original depth and lifetime. Both emitter groups
  are reused, retaining sky motion, water and material through repeated zooms.
- High window edges no longer accelerate snow and botanical accumulation by
  immediately recycling every landing. Replacement particles traverse the
  intercepted distance off screen, automatically accounting for the height and
  width of all catching windows without removing existing material.
- Dock deposits stay in a fixed native background layer and remain simulated
  while covered. Resting and floating leaves share their pile's depth; missed
  drawables retain the previous frame and resizing keeps deposits anchored.
- Maximized windows retain supporting ledges. Mission Control releases material
  instead of hiding and restoring it. Settled frost holds its frame while idle,
  then resumes on native geometry changes and clears correctly for sleep/setup.

## 0.14.4 — Aeolian, a continuous sky

- Atmos is now Aeolian. App, installer, menus, project and repository names are
  updated while the bundle identifier, saved settings and WeatherKit access remain stable.
- Dismissing a context menu no longer moves foreground cloud wisps behind all
  windows. Temporary menus no longer collect particles like window ledges.

- Weather refreshes preserve the existing composition. Coverage and rainfall
  interpolate in place; changing precipitation inherits the already formed sky.
- Clouds follow accumulated wind motion consistently: north/west travel left,
  south/east right. Gusts change speed without reversing the prevailing direction.
- Seasonal drift and wildlife use distinct weather scenarios. Unchanged conditions
  retain the same layers across checks, with natural pauses in their emitters.
- Background atmosphere remains active when a foreground overlay is covered;
  menus do not fade all rendering layers away. Rest detection includes stacked effects.
- Public release signing removes debug entitlements, requires secure timestamps
  on both architectures, and verifies Apple's notarization and stapled tickets for
  the app and installer. Updates check Gatekeeper before closing the running app.

## 0.14.3 — Local conditions, smoother desktop motion

- The weather card includes feels-like temperature and the day's high/low. Choose
  Simple, Compact or Full menu-bar weather in Settings; all temperatures follow
  the selected units and Simple preserves the icon-only default.
- Quick customisation follows permissions: choose appearance, an accent colour,
  measurement units (including mixed combinations) and menu-bar style. Settings
  groups personalisation, desktop effects, privacy and app options clearly.
- Clouds retain their own opacity when combined with haze or fog; local visibility
  controls the low atmosphere without fading the sky. The mist veil applies its
  optical density once. Compact shows current temperature; Full shows feels-like
  temperature and condition beside the icon.
- The welcome forms gently with the intro audio's swell, using a shared scheduled
  start, slower text reveals and a steady settle without overshoot.
- Welcome startup, empty scenes and pause/wake clear through the native display
  clock, preventing an invisible running process before the menu icon appears.
- Weather warnings appear on the main Live weather page. Its icon and the menu-bar
  icon describe the actual scene, including fog and partly cloudy conditions.
- Local visibility controls fog under regional warnings: clear visibility means no
  fog, while the official warning remains prominent. Scheduled weather checks renew
  location every 15 minutes and keep the last successful scene until new data arrives.
- Open skies receive a lighter upper fog veil for a balanced desktop. Window glow
  follows the geometry used to composite screenshots, clearing obsolete footprints
  during minimisation and restoration.
- Reflections retain desktop scale, with screenshot content bounds cropped correctly
  and updated textures crossfading without changes in registration.
- Display-linked frame delivery keeps UI input independent of drawable waits. Static
  fog reuses its glow field, and redundant full-screen passes and window-system
  queries are removed while native refresh, appearance and interaction are retained.
- Liquid neighbour traversal reuses exact cell coordinates and skips already
  processed pairs, retaining identical particle physics. GPU contention skips
  work for frames that cannot be submitted instead of wasting simulation work.
- Quitting for a manual or automatic update fades the atmosphere out; relaunch fades
  it back in. Automatic updates remain silent and do not show setup.

## 0.14.2 — A clearer, lighter atmosphere

- See the combined atmosphere at a glance: the Live weather overview shows its
  weather, cloud, haze/fog, seasonal drift and wildlife layers together, without
  scrolling.
- All reported weather measurements now live on one details page, including wind
  direction, gusts and visibility, with clear labels for unavailable readings.
- Metric is the default; a Settings units choice converts all weather displays to
  Imperial without changing physics or saved atmospheres.
- Update checks always run periodically. The menu shows when Atmos last checked and
  whether it is current; an orange menu-bar dot marks available updates. Automatic
  Updates controls silent installation, independently of checking.
- Water reflections and fog bloom now use cached screenshots instead of continuous
  recording. Live geometry keeps movement smooth, 150 ms texture crossfades hide
  refreshes, and content updates are separated from display rendering. Low Power
  Mode lowers screenshot cadence/resolution and limits presentation to 60 Hz.
- Wind shelter, snow and botanical flight, pile transport, cursor collisions,
  buoyancy, wildlife motion and water splash calculations now share allocation-free
  Rust kernels. Window-top mouse splashes use half their previous impulse.
- The welcome entrance plays the supplied introduction audio once; ordinary launches
  without a welcome screen and silent background updates remain quiet.

## 0.14.1 — Your atmosphere, live skies and a native menu

- A compact custom menu brings visual controls, named atmosphere presets and quick
  switching. Weather, Drift, Wildlife and Advanced share one editor with a fixed
  Save button; presets include intensity, wind and cloud coverage.
- Native WeatherKit brings Apple Weather to everyone without personal keys, with a
  clearly labelled Open-Meteo fallback and reliable startup/wake recovery.
- Cloud coverage shapes the sky's occupied width; rainfall drives cloud depth and
  darkness. Precipitation enters from the screen top within cloud-covered areas.
  Visibility adds nuanced haze, and active weather warnings can strengthen scenes.
- Fog gains rolling banks and colour-aware bloom around windows, widgets and icons,
  with native occlusion that follows window animations and preserves desktop content.
- A refined welcome and permissions flow prepares weather before setup completes.
  GitHub updates support verified manual installation and optional silent updates.
- Atmospheres transition gently, bird flocks vary their visits, and permission and
  capture controls keep background activity tied to visible effects.

## 0.14.0 — A dynamic desktop atmosphere

- Live measurements continuously shape weather, with shared wind and shelter.
  Independent Weather, Seasonal Drift and Wildlife layers can mix and be deselected.
- Cherry blossoms, rose petals, dandelions, maple seeds and cottonwood join autumn
  leaves. Whole dandelions burst into seeds; birds, butterflies and fireflies visit
  in seasonal spells. Birds leave shaken windows; Halloween Snow was removed.
- Water responds to the cursor, rainfall, lightning and moving windows. Smooth blobs,
  strings, brief foam, floating material and overflowing puddles bring richer motion.
- Rust physics and GPU simulation reduce work while visible effects retain native
  refresh, including 120 Hz. Adaptive capture remains independent of rendering.

## 0.13.2 — A native macOS icon

- Canonical Icon Composer artwork and native assets give Atmos the correct macOS
  app icon, with legacy ICNS support for Apple silicon and Intel on macOS 14+.
