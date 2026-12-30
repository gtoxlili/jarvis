import AppKit

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let owner = JarvisApp()
  app.delegate = owner
  app.setActivationPolicy(.accessory)
  withExtendedLifetime(owner) { app.run() }
}
