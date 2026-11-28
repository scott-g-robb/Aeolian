import AppKit

@main
enum AeolianApp {
  static func main() {
    let app = NSApplication.shared
    if CommandLine.arguments.contains("--verify-dock-geometry") {
      app.setActivationPolicy(.prohibited)
      Task { @MainActor in
        guard ScreenshotAccess.shared.isGranted else { print("Dock verification requires existing Screenshot Access"); exit(1) }
        do {
          guard let shelf = try await DockShelfCapture.measure(displayID: CGMainDisplayID())
          else { print("No visible bottom Dock shelf detected"); exit(1) }
          print("Public Dock geometry verified: \(Int(shelf.width)) × \(Int(shelf.height)) points")
          exit(0)
        } catch { print("Dock geometry verification failed: \(error.localizedDescription)"); exit(1) }
      }
      app.run(); return
    }
    if CommandLine.arguments.contains("--verify-store-updates") {
      app.setActivationPolicy(.prohibited)
      Task { @MainActor in
        do { try await StoreUpdater.verifyUpdateAccess(); exit(0) }
        catch { print("Store update verification failed: \(error.localizedDescription)"); exit(1) }
      }
      app.run(); return
    }
    if CommandLine.arguments.contains("--profile-visible-fog") || CommandLine.arguments.contains("--profile-visible-storm") || CommandLine.arguments.contains("--profile-visible-immersive") {
      app.setActivationPolicy(.prohibited)
      Task { @MainActor in
        await CaptureDiagnostics.visibleFog(storm: CommandLine.arguments.contains("--profile-visible-storm") || CommandLine.arguments.contains("--profile-visible-immersive"), immersive:CommandLine.arguments.contains("--profile-visible-immersive"))
        exit(0)
      }
      app.run(); return
    }
    if CommandLine.arguments.contains("--profile-desktop-capture") {
      app.setActivationPolicy(.prohibited)
      Task { @MainActor in await CaptureDiagnostics.run(); exit(0) }
      app.run(); return
    }
    if CommandLine.arguments.contains("--verify-native-weatherkit") {
      app.setActivationPolicy(.prohibited)
      Task { @MainActor in
        do {
          try await AppleWeather.verifyNativeAccess()
          print("Native WeatherKit verified without personal credentials")
          exit(0)
        } catch {
          let failure = error as NSError
          print("Native WeatherKit verification failed: \(failure.domain) (\(failure.code))")
          exit(1)
        }
      }
      app.run()
      return
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
  }
}
