# Mac App Store distribution

Aeolian 0.14.4 (76) was rejected during review for a weather-warning date comparison
crash on macOS 27.2. Version 0.15.1 removes the affected Foundation imports from
both architectures and retains matching dSYMs for subsequent crash reports.
Builds 81, 82 and 83 were uploaded as internal testing candidates on 20 November 2026.
The final candidate remains subject to TestFlight validation and manual submission.
The original build 75 was rejected for inherited quarantine
metadata on bundled resources; the build now removes that metadata from its own
newly assembled resources before signing, and audits the complete Store app.

The public app name is Aeolian. The registered bundle identifier remains
`dev.grobb.Atmos`, preserving WeatherKit authorization and existing settings.
The GitHub repository is `scott-g-robb/Aeolian`.

The listing uses English (UK), Weather and Entertainment categories, a 4+ age
rating, free pricing and all 175 available territories, including future
territories. There are no purchases, accounts, adverts or subscriptions. The
description, keywords, screenshots, support link and review contact are saved.
Release is manual after review approval.

The privacy disclosure identifies coarse location and other diagnostic data used
for app functionality, with no tracking or link to identity. This accounts for
the weather providers' server logs. Desktop screenshots stay in local memory.
The privacy policy is linked at `https://grobb.dev/projects/aeolian#privacy`.
The page returned HTTP 200 and contained the privacy anchor on 20 November 2026.

The copyright field names Scott Graeme Robb. Required third-party licence notices
remain in LICENSE and NOTICE.md. The maintainer confirmed the intro audio was
supplied under Pixabay's free licence. Keep those notices with every distribution.

## Build and upload

The App Store configuration is separate from the Developer ID download. It enables
App Sandbox, outgoing network access, optional location and WeatherKit. Private
window-server integration, translocation handling and the direct GitHub installer
are excluded from the Store binary. The public update check uses Apple's lookup
feed. TestFlight checks use the public version/build/expiry manifest at
`https://raw.githubusercontent.com/scott-g-robb/Aeolian/updates/testflight.json`.
Publish that manifest only after a processed build is available to every active
beta group; it describes the shared beta release, not individual tester entitlements.
The footer shows availability and the last check. Installation opens the matching
Apple client and never replaces a Store or TestFlight app with a GitHub download.
Public window geometry polling remains available. Store Dock accumulation now
measures only the visible bottom Dock shelf through ScreenCaptureKit, using
optional Screenshot Access. Only a cropped Dock image is processed locally, then
discarded; there is no Accessibility permission or private Dock API. A denied or
stopped capture leaves the Dock bare. Side Docks do not provide a bottom shelf.
Transparent cursor/input helpers are excluded from supporting edges and occlusion.

The Store configuration uses Apple Weather only, including when an older saved
preference selected Open-Meteo. Failed requests retain a recent valid reading and
use the existing bounded retry/error UI. Manual atmospheres work without weather
or location. Direct downloads retain their labelled free Open-Meteo fallback.
Apple Weather's official English attribution image is bundled so a logo download
cannot leave its required trademark missing. Weather-warning agency names wrap.
The Store archive rejects the free Open-Meteo endpoint and private APIs.

Fireworks is a manual effect and an optional Live Weather celebration overlay.
New Year runs from 00:00 to 00:30 on 1 January in the weather location's time zone;
regional evening celebrations also last exactly 30 minutes. Late launches/wakes
only use the remaining time, and missed events never replay. Country/time-zone
context stays in memory. The reason card opens a Google search only when clicked.
Optional birthday month/day controls are shared by onboarding and Settings.
They store no year or identity, remain in local preferences and default to Off;
Apple Account birthdays are not available through public authentication APIs.
Birthday displays run 20:00–20:30; leap-day birthdays use 28 February in non-leap
years. Birthday searches contain only “Birthday celebration” and the current year.
New Year has stronger overlapping volleys and quieter phases, under the same
particle budget. Reduced Motion keeps slower, single-shell launches.
Diwali dates are verified through 2030, with Singapore's 2027 variant; update the
variable-date table before 2031. Calendar windows are built-in celebration times,
not claims about actual nearby public displays. Automatic celebrations can be
disabled separately from manual Fireworks. Visual recipes use peonies, chrysanthemums,
willows, palms, brocades, crossettes, crackle and small firecracker strings, with bounded
secondary breaks, no audio and Reduced Motion support. Sources for visual forms:
[PBS A Capitol Fourth](https://www.pbs.org/a-capitol-fourth/fireworks-fun/name-that-firework/)
and [Spirit of '76](https://76fireworks.com/2018/06/01/fireworks-effects/).

Full-screen geometry accounts for the camera housing's safe area and window-server
rounding. Browser video on a notched display hides foreground particles, settled
Dock/ground deposits and background atmosphere together. Maximized desktop windows
above the Dock retain their separate birth-depth behavior.

## Review audit — 26 November 2026

Reviewed the complete [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
(last updated 16 October 2026), plus relevant WeatherKit attribution, privacy,
required-reason API and Store distribution documentation. This is a review of
Aeolian's applicable requirements, not a guarantee of Apple's decision.

Verified areas include sandboxing/public APIs, signed universal packaging,
optional permissions, Apple-managed installation of Store updates, local-only
desktop images, data disclosure, links, attribution, metadata, supported OS
declarations, lifecycle and reduced-motion behavior. The app decorates the
existing desktop with click-through windows; it does not replace Finder, change
wallpaper or intercept native window controls. No accounts, IAP, advertisements,
tracking, social content, downloaded executable plug-ins or restricted services
are present.

Paid pricing is pending rights clarification. The checked-in licence requires
noncommercial use and required notices. A comparison with the upstream revision
`0a234df590a766c19524609123f27c4c2dace60f` found substantial matching source,
including 1,302 lines in SnowSimulation and 98 of 114 lines in SceneLight, after
normalizing whitespace. Merely removing the notices would not resolve those
rights. Evidence is saved locally in
`build/verification/review151/provenance-historical-comparison.json`.

The listing's age rating was saved with no location sharing or dating, and the
China AIGC and security-assessment declarations were saved as not applicable and
show Active. The maintainer is updating the website separately. Published privacy
wording should describe Dock geometry, heat refraction, Apple-only Store weather,
the TestFlight metadata check and optional locally stored birthday month/day.
Physical Intel hardware, macOS 14, the reviewer's exact macOS 27.2 build and
multi-display hardware are not available on this Mac; Rosetta execution and
universal binary audits supplement, but do not replace, that coverage.

Diagnostic CLI switches (`--verify-native-weatherkit`, `--verify-store-updates`,
`--verify-dock-geometry`, `--profile-desktop-capture`, `--profile-visible-fog`,
`--profile-visible-storm`) are opt-in checks of production paths and do not send
diagnostics to the developer. Screen-capture probes require existing permission
for the responsible macOS process, so a shell-launched probe can be denied even
while the normally launched app is authorized.

Store certificates and profiles belong in Keychain and Xcode's local profile
directory. Temporary private keys are removed after importing; no signing material
belongs in the repository or source archive.

```sh
APP_STORE_PROFILE=/absolute/path/to/store.provisionprofile ./scripts/build-app-store.sh
xcodebuild -exportArchive \
  -archivePath build/appstore/Aeolian.xcarchive \
  -exportPath build/appstore/upload \
  -exportOptionsPlist build/appstore/ExportOptions.plist \
  -allowProvisioningUpdates
```

Upload uses the signed-in Xcode account. The script validates that the macOS
distribution profile authorizes WeatherKit and the selected signing certificate,
then checks both architectures, sandbox entitlements, resource quarantine metadata
and excluded direct-release APIs before producing the signed installer package.

The exact Store-signed application is intended to launch through TestFlight or the
App Store, rather than directly from an archive. A local copy of the same Store
code, re-signed with Developer ID while retaining App Sandbox, successfully
requested native WeatherKit without personal credentials. Complete TestFlight
installation and permission checks before final submission; Apple's processing
success is not App Review approval.

## Rebrand migration

The new updater accepts both Aeolian and legacy Atmos releases from this publisher.
Older Atmos updaters restrict asset URLs to the former repository path, so the first
Aeolian release may require one manual installation from the new GitHub repository.
After that, updates use the Aeolian release feed. Saved presets and preferences keep
their stable identifiers through the rename.

## Local effect audio

Build 87 adds maintainer-supplied, bundled rain, thunder and firework audio. Playback uses AVAudioEngine with bounded voices, subtle Varispeed variation, normalised/EQ assets and a peak limiter. No microphone, input audio, system-audio capture or network audio is used. Settings has mute and volume; onboarding offers On/Muted. Other recording apps own their audio capture filters; Aeolian does not claim a global opt-out while remaining audible. Minimise decorations fade within 100 ms from the last real bounds and retain zero-opacity stale-capture exclusions briefly.
