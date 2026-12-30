import Foundation

// Persistent app configuration stored under ~/.jarvis/config.json.
// Never contains API keys or secrets (those live strictly in ~/.jarvis/credentials.json, 0600).

enum RealtimeProtocol: String, Codable, CaseIterable, Sendable {
  case openaiLiveWebRTC = "openai_live_webrtc"
  case openaiLiveWS = "openai_live_ws"
  case openaiRealtimeWS = "openai_realtime_ws"
  case geminiLiveWS = "gemini_live_ws"
}

enum RealtimePreset: String, Codable, CaseIterable, Sendable {
  case openaiLive = "openai-live"
  case openrouter = "openrouter"
  case dashscope = "dashscope"
  case openaiRealtime = "openai-realtime"
  case geminiLive = "gemini-live"
  case custom = "custom"
}

struct RealtimeProfile: Codable, Equatable, Sendable {
  var id: String
  var name: String
  var preset: RealtimePreset
  var wireProtocol: RealtimeProtocol
  var endpoint: String
  var model: String
  var voice: String
  var language: String
  var inputSampleRate: Int
  var outputSampleRate: Int
  var vadMode: String            // "server_vad" | "semantic_vad"
  var inputTranscription: String // "auto" | "off" | "empty" | "gpt-transcribe" | "qwen3-asr-flash-realtime"
  var schemaDialect: String      // "auto" | "openai-ga" | "dashscope" | "openai-beta"
  var delegationMode: String     // "auto" | "native-live" | "native-muse" | "function-calling"

  enum CodingKeys: String, CodingKey {
    case id, name, preset, endpoint, model, voice, language
    case wireProtocol = "protocol"
    case inputSampleRate, outputSampleRate, vadMode, inputTranscription, schemaDialect, delegationMode
  }

  func toPublicObject(hasKey: Bool) -> Object {
    [
      "id": id,
      "name": name,
      "preset": preset.rawValue,
      "protocol": wireProtocol.rawValue,
      "endpoint": endpoint,
      "model": model,
      "voice": voice,
      "language": language,
      "inputSampleRate": inputSampleRate,
      "outputSampleRate": outputSampleRate,
      "vadMode": vadMode,
      "inputTranscription": inputTranscription,
      "schemaDialect": schemaDialect,
      "delegationMode": delegationMode,
      "hasKey": hasKey,
    ]
  }
}

enum DecisionPreset: String, Codable, CaseIterable, Sendable {
  case typesafe = "typesafe"
  case openrouter = "openrouter"
  case custom = "custom"
}

struct DecisionProfile: Codable, Equatable, Sendable {
  var id: String
  var name: String
  var preset: DecisionPreset
  var endpoint: String
  var modelsEndpoint: String
  var model: String

  func toPublicObject(hasKey: Bool) -> Object {
    [
      "id": id,
      "name": name,
      "preset": preset.rawValue,
      "endpoint": endpoint,
      "modelsEndpoint": modelsEndpoint,
      "model": model,
      "hasKey": hasKey,
    ]
  }
}

struct AgentPreference: Codable, Equatable, Sendable {
  var model: String = ""
  var effort: String = ""
  var permissionMode: String = ""
  var customBinaryPath: String = ""
}

struct CustomAgentConfig: Codable, Equatable, Sendable {
  var id: String
  var title: String
  var command: String
  var args: [String]
  var env: [String: String]
  var defaultPermissionMode: String // "full-access" | "ask"
}

struct AppConfig: Codable, Equatable, Sendable {
  var version: Int = 1
  var selectedAgentID: String = ""
  var workspacePath: String? = nil
  var agentPreferences: [String: AgentPreference] = [:]
  var customAgents: [CustomAgentConfig] = []

  var activeRealtimeID: String? = nil
  var realtimeProfiles: [RealtimeProfile] = []

  var decisionEnabled: Bool = false
  var activeDecisionID: String? = nil
  var decisionProfiles: [DecisionProfile] = []

  var autoUpdate: Bool = true
}

@MainActor final class ConfigStore {
  let layout: JarvisLayout
  let secrets: SecretStore
  var fileURL: URL { layout.configFile }
  private(set) var config: AppConfig

  init(directory: URL? = nil) {
    self.layout = JarvisLayout(root: directory)
    try? self.layout.ensureBaseDirectories()
    self.secrets = SecretStore(fileURL: layout.credentialsFile)
    self.config = Self.loadFromDisk(layout.configFile)
  }

  private static func loadFromDisk(_ url: URL) -> AppConfig {
    guard let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode(AppConfig.self, from: data)
    else { return AppConfig() }
    return decoded
  }

  func update(_ mutate: (inout AppConfig) -> Void) throws {
    var copy = config
    mutate(&copy)
    try persist(copy)
    config = copy
  }

  private func persist(_ next: AppConfig) throws {
    let fs = FileManager.default
    let dir = fileURL.deletingLastPathComponent()
    try fs.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(next)
    let tmp = dir.appendingPathComponent(".config-\(UUID().uuidString).tmp")
    try data.write(to: tmp, options: .atomic)
    try? fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
    _ = try fs.replaceItemAt(fileURL, withItemAt: tmp)
  }

  // MARK: - Profile Accessors

  var activeRealtime: RealtimeProfile? {
    guard let id = config.activeRealtimeID else { return config.realtimeProfiles.first }
    return config.realtimeProfiles.first { $0.id == id } ?? config.realtimeProfiles.first
  }

  var activeDecision: DecisionProfile? {
    guard config.decisionEnabled else { return nil }
    guard let id = config.activeDecisionID else { return config.decisionProfiles.first }
    return config.decisionProfiles.first { $0.id == id } ?? config.decisionProfiles.first
  }

  func publicRealtimeState() -> Object {
    var payload: Object = [
      "profiles": config.realtimeProfiles.map {
        $0.toPublicObject(hasKey: secrets.hasRealtimeKey(for: $0.id))
      },
    ]
    if let active = activeRealtime?.id { payload["activeId"] = active }
    return payload
  }

  func publicDecisionState() -> Object {
    var payload: Object = [
      "enabled": config.decisionEnabled,
      "profiles": config.decisionProfiles.map {
        $0.toPublicObject(hasKey: secrets.hasDecisionKey(for: $0.id))
      },
    ]
    if let active = config.activeDecisionID { payload["activeId"] = active }
    return payload
  }
}
