import Foundation

// Dedicated Ed25519 public key for jarvis-mac in-app updates (raw 32-byte key, Base64).
// The corresponding private key is stored ONLY in the protected GitHub release environment
// (JARVIS_UPDATE_SIGNING_PRIVATE_KEY) and is never committed to the repository.
enum UpdaterIdentity {
  static let bundleIdentifier = "work.gtio.jarvis"
  static let defaultManifestURL =
    "https://github.com/gtoxlili/jarvis-mac/releases/latest/download/latest.json"
  static let publicKeyBase64 = "WSvHwyE/5yyZAfdlZdntyyLFrbEM81vkpvlJ5ZcZ9cE="
}
