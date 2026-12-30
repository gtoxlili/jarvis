import Foundation

// Maintainable local directory layout under ~/.jarvis/ (or $JARVIS_HOME in isolated tests).
// Designed for Jarvis to evolve cleanly into a full local Coding Agent orchestrator:
//   ~/.jarvis/
//     config.json       - non-secret settings, agent prefs, custom ACPs, service profiles
//     credentials.json  - 0600 file-mode API keys (never sent to WebView or child agents)
//     workspace/        - default Coding Agent working directory
//     updates/          - verified in-app update staging cache
//     state/            - runtime orchestrator state & session indexes
//     logs/             - local diagnostic logs
struct JarvisLayout: Equatable, Sendable {
  let root: URL

  init(root: URL? = nil) {
    if let root {
      self.root = root
    } else if let override = ProcessInfo.processInfo.environment["JARVIS_HOME"]?
      .trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty
    {
      self.root = URL(
        fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
    } else {
      self.root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".jarvis", isDirectory: true)
    }
  }

  var configFile: URL { root.appendingPathComponent("config.json") }
  var credentialsFile: URL { root.appendingPathComponent("credentials.json") }
  var workspaceDir: URL { root.appendingPathComponent("workspace", isDirectory: true) }
  var updatesDir: URL { root.appendingPathComponent("updates", isDirectory: true) }
  var stateDir: URL { root.appendingPathComponent("state", isDirectory: true) }
  var logsDir: URL { root.appendingPathComponent("logs", isDirectory: true) }

  func ensureBaseDirectories() throws {
    let fs = FileManager.default
    for dir in [root, workspaceDir, stateDir, logsDir] {
      try fs.createDirectory(
        at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
  }
}

// File-backed local credential store at ~/.jarvis/credentials.json (0600 permissions,
// atomic replacement, zero macOS Keychain popups). Secrets never cross into WKWebView,
// config.json, logs, or child Coding Agent subprocess environments.
@MainActor final class SecretStore {
  struct Payload: Codable, Equatable {
    var version: Int = 1
    var realtime: [String: String] = [:]
    var decision: [String: String] = [:]
  }

  let fileURL: URL
  private var payload: Payload

  init(fileURL: URL) {
    self.fileURL = fileURL
    self.payload = Self.loadFromDisk(fileURL)
  }

  private static func loadFromDisk(_ url: URL) -> Payload {
    guard let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode(Payload.self, from: data)
    else { return Payload() }
    return decoded
  }

  private func persist(_ next: Payload) throws {
    let fs = FileManager.default
    let dir = fileURL.deletingLastPathComponent()
    try fs.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(next)
    let tmp = dir.appendingPathComponent(".credentials-\(UUID().uuidString).tmp")
    try data.write(to: tmp, options: .atomic)
    try fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
    _ = try fs.replaceItemAt(fileURL, withItemAt: tmp)
    try? fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
  }

  func realtimeKey(for profileID: String) -> String? {
    let val = payload.realtime[profileID]?.trimmingCharacters(in: .whitespacesAndNewlines)
    return val?.isEmpty == false ? val : nil
  }

  func hasRealtimeKey(for profileID: String) -> Bool {
    realtimeKey(for: profileID) != nil
  }

  func setRealtimeKey(_ value: String?, for profileID: String) throws {
    var next = payload
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmed.isEmpty {
      next.realtime.removeValue(forKey: profileID)
    } else {
      next.realtime[profileID] = trimmed
    }
    try persist(next)
    payload = next
  }

  func decisionKey(for profileID: String) -> String? {
    let val = payload.decision[profileID]?.trimmingCharacters(in: .whitespacesAndNewlines)
    return val?.isEmpty == false ? val : nil
  }

  func hasDecisionKey(for profileID: String) -> Bool {
    decisionKey(for: profileID) != nil
  }

  func setDecisionKey(_ value: String?, for profileID: String) throws {
    var next = payload
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmed.isEmpty {
      next.decision.removeValue(forKey: profileID)
    } else {
      next.decision[profileID] = trimmed
    }
    try persist(next)
    payload = next
  }
}
