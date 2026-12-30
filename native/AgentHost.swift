import Foundation

@MainActor final class AgentHost {
  private let store: ConfigStore
  private var environment: AgentEnvironment?
  private var discovery: Task<AgentEnvironment, Never>?
  private var conversation: AgentSession?
  private var probe: AgentSession?

  private struct Bookmark {
    let profile: AgentProfile
    let directory: URL
    let session: String
  }
  private var bookmarks = [String: Bookmark]()

  var answering: Bool { conversation?.current != nil }
  var waiting: Bool { conversation?.requests.isEmpty == false }

  init(store: ConfigStore) { self.store = store }

  var descriptors: [AgentDescriptor] {
    AgentDescriptor.builtins + store.config.customAgents.map(AgentDescriptor.fromCustom)
  }

  func descriptor(id: String) -> AgentDescriptor? {
    descriptors.first { $0.id == id }
  }

  private var binaryOverrides: [String: String] {
    var map = [String: String]()
    for (id, pref) in store.config.agentPreferences where !pref.customBinaryPath.isEmpty {
      map[id] = pref.customBinaryPath
    }
    return map
  }

  func profile(for id: String) -> AgentProfile? {
    guard let desc = descriptor(id: id) else { return nil }
    let pref = store.config.agentPreferences[id] ?? AgentPreference()
    let mode = pref.permissionMode.isEmpty ? desc.defaultPermissionMode : pref.permissionMode
    return AgentProfile(descriptor: desc, model: pref.model, effort: pref.effort, permissionMode: mode)
  }

  var installedDescriptors: [AgentDescriptor] {
    descriptors.filter { environment?.paths[$0.id] != nil }
  }

  var selectedID: String {
    let saved = store.config.selectedAgentID
    if !saved.isEmpty, descriptor(id: saved) != nil {
      // If saved agent was uninstalled and another agent IS available, keep saved selectable
      // unless no agent was explicitly picked yet. Wait: if user uninstalled saved agent,
      // keep showing it with "未找到" OR if saved is empty auto-pick first installed.
      if environment?.paths[saved] != nil || installedDescriptors.isEmpty {
        return saved
      }
      // Saved agent disappeared while another agent is installed: still return saved if it's
      // in preferences so the UI can clearly tell the user it went missing, or auto-fallback
      // if saved was never manually chosen. Returning saved lets UI show missing status + 1-click switch.
      return saved
    }
    return installedDescriptors.first?.id ?? descriptors.first?.id ?? "codex"
  }

  var currentProfile: AgentProfile? {
    profile(for: selectedID)
  }

  var hasReadyAgent: Bool {
    guard let current = currentProfile else { return false }
    return environment?.paths[current.descriptor.id] != nil
  }

  private var defaultWorkspace: URL {
    store.layout.workspaceDir
  }

  var workspace: URL {
    if let path = store.config.workspacePath, !path.isEmpty {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    return defaultWorkspace
  }

  private var picked: URL?
  func pickWorkspace(_ folder: URL?) -> Object {
    let url = folder ?? defaultWorkspace
    picked = url
    return ["workspace": url.path, "customWorkspace": url != defaultWorkspace]
  }

  private func selection(_ path: String?) throws -> URL {
    guard let path, !path.isEmpty, path != workspace.path else { return workspace }
    guard let picked, picked.path == path else { throw Notice("请重新选择工作目录") }
    return picked
  }

  func workingDirectory(_ path: String? = nil) throws -> URL {
    let url = try selection(path)
    let fs = FileManager.default
    if url == defaultWorkspace {
      try fs.createDirectory(
        at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    var folder: ObjCBool = false
    guard fs.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue,
      fs.isReadableFile(atPath: url.path)
    else { throw Notice("工作目录不可用，请在 Agent 设置中重新选择。") }
    return url
  }

  var settingsPayload: Object {
    let all = descriptors
    let rows: [Object] = all.map { desc in
      let pref = store.config.agentPreferences[desc.id] ?? AgentPreference()
      let mode = pref.permissionMode.isEmpty ? desc.defaultPermissionMode : pref.permissionMode
      var row: Object = [
        "id": desc.id,
        "title": desc.title,
        "shortTitle": desc.shortTitle,
        "model": pref.model,
        "effort": pref.effort,
        "permissionMode": mode,
        "permissionModes": desc.permissionModes.map(\.payload),
        "customBinaryPath": pref.customBinaryPath,
        "loginCommand": desc.loginCommand,
        "installCommand": desc.installCommand,
        "docsURL": desc.docsURL,
        "supportsSteer": desc.supportsSteer,
        "supportsEffort": desc.supportsEffort,
        "accent": desc.accent,
        "isCustom": desc.isCustom,
      ]
      row["path"] = environment?.paths[desc.id]
      if desc.isCustom, let custom = store.config.customAgents.first(where: { $0.id == desc.id }) {
        row["command"] = custom.command
        row["args"] = custom.args
      }
      return row
    }
    return [
      "current": selectedID,
      "installedCount": installedDescriptors.count,
      "providers": rows,
      "workspace": workspace.path,
      "customWorkspace": workspace != defaultWorkspace,
    ]
  }

  func discover(refresh: Bool) async -> Object {
    let currentDescriptors = descriptors
    let overrides = binaryOverrides
    if environment == nil || refresh {
      let loading =
        discovery
        ?? Task.detached(priority: .userInitiated) {
          AgentEnvironment.discover(descriptors: currentDescriptors, binaryOverrides: overrides)
        }
      discovery = loading
      environment = await loading.value
      discovery = nil
      // If no agent was saved yet, auto-select the first detected agent silently.
      if store.config.selectedAgentID.isEmpty, let first = installedDescriptors.first {
        try? store.update { $0.selectedAgentID = first.id }
      }
    } else if let env = environment {
      environment = env.withResolvedPaths(
        descriptors: currentDescriptors, binaryOverrides: overrides)
    }
    return settingsPayload
  }

  func choose(_ body: Object) throws -> Object {
    guard let id = body["id"] as? String, let desc = descriptor(id: id) else {
      throw Notice("未知的 Agent")
    }
    let effort = body["effort"] as? String ?? ""
    guard ["", "off", "none", "minimal", "low", "medium", "high", "xhigh", "max"].contains(effort)
    else { throw Notice("推理强度选项无效") }
    let model = (body["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard model.isEmpty
      || model.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_/.:@+-]{0,159}$"#, options: .regularExpression)
        != nil
    else { throw Notice("模型名称格式无效") }
    let permMode = body["permissionMode"] as? String ?? desc.defaultPermissionMode
    let customBin = (body["customBinaryPath"] as? String ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)

    // Allow saving custom binary path even before the binary is found, then re-resolve.
    var nextEnv = environment
    if let env = environment {
      var overrides = binaryOverrides
      overrides[id] = customBin
      nextEnv = env.withResolvedPaths(descriptors: descriptors, binaryOverrides: overrides)
    }
    guard nextEnv?.paths[id] != nil else {
      throw Notice("未找到 \(desc.title) 的可执行文件，请安装或指定正确路径")
    }
    guard !answering else { throw Notice("请先停止正在进行的任务") }
    let directory = try selection(body["workspace"] as? String)
    let nextProfile = AgentProfile(
      descriptor: desc, model: model, effort: effort, permissionMode: permMode)
    if directory != workspace || nextProfile != currentProfile {
      shutdown()
    }
    try store.update { cfg in
      cfg.selectedAgentID = id
      cfg.workspacePath = directory == defaultWorkspace ? nil : directory.path
      cfg.agentPreferences[id] = AgentPreference(
        model: model, effort: effort, permissionMode: permMode, customBinaryPath: customBin)
    }
    picked = nil
    environment = nextEnv
    return settingsPayload
  }

  func setBinaryPath(id: String, path: String) throws -> Object {
    guard descriptor(id: id) != nil else { throw Notice("未知的 Agent") }
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    try store.update { cfg in
      var pref = cfg.agentPreferences[id] ?? AgentPreference()
      pref.customBinaryPath = trimmed
      cfg.agentPreferences[id] = pref
    }
    if let env = environment {
      environment = env.withResolvedPaths(descriptors: descriptors, binaryOverrides: binaryOverrides)
    }
    return settingsPayload
  }

  func saveCustomAgent(_ body: Object) throws -> Object {
    guard let title = (body["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !title.isEmpty,
      let command = (body["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !command.isEmpty
    else { throw Notice("请填写自定义 Agent 的名称和启动命令") }
    let args = (body["args"] as? [String] ?? []).map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
    let mode = (body["defaultPermissionMode"] as? String) == "ask" ? "ask" : "full-access"
    let rawId = (body["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let id = rawId.isEmpty ? "custom-\(UUID().uuidString.prefix(8).lowercased())" : rawId
    let custom = CustomAgentConfig(
      id: id, title: title, command: command, args: args, env: [:], defaultPermissionMode: mode)
    try store.update { cfg in
      if let idx = cfg.customAgents.firstIndex(where: { $0.id == id }) {
        cfg.customAgents[idx] = custom
      } else {
        cfg.customAgents.append(custom)
      }
    }
    if let env = environment {
      environment = env.withResolvedPaths(descriptors: descriptors, binaryOverrides: binaryOverrides)
    }
    return settingsPayload
  }

  func deleteCustomAgent(id: String) throws -> Object {
    guard store.config.customAgents.contains(where: { $0.id == id }) else {
      throw Notice("未找到该自定义 Agent")
    }
    guard !answering || selectedID != id else { throw Notice("请先停止正在进行的任务") }
    if selectedID == id { shutdown() }
    try store.update { cfg in
      cfg.customAgents.removeAll { $0.id == id }
      cfg.agentPreferences.removeValue(forKey: id)
      if cfg.selectedAgentID == id {
        cfg.selectedAgentID = installedDescriptors.first { $0.id != id }?.id ?? ""
      }
    }
    if let env = environment {
      environment = env.withResolvedPaths(descriptors: descriptors, binaryOverrides: binaryOverrides)
    }
    return settingsPayload
  }

  func diagnose(id: String) async -> Object {
    guard let desc = descriptor(id: id) else {
      return ["ok": false, "summary": "未知的 Agent"]
    }
    if environment == nil { _ = await discover(refresh: false) }
    guard let env = environment else {
      return ["ok": false, "summary": "环境尚未就绪"]
    }
    guard let path = env.paths[id] else {
      return [
        "ok": false,
        "found": false,
        "summary": "在当前 PATH 与常见安装目录中未找到 \(desc.binaries.joined(separator: " / "))",
        "installCommand": desc.installCommand,
        "loginCommand": desc.loginCommand,
        "searched": Array(env.searchDirs.prefix(12)),
      ]
    }
    let vars = env.variables
    let version = await Task.detached(priority: .userInitiated) {
      AgentEnvironment.probeVersion(executable: path, env: vars)
    }.value
    return [
      "ok": version.ok,
      "found": true,
      "path": path,
      "version": version.output,
      "loginCommand": desc.loginCommand,
      "summary": version.ok
        ? "已检测到可执行文件：\(path)" + (version.output.isEmpty ? "" : "（\(version.output)）")
        : "找到文件 \(path)，但启动检查失败：\(version.output)",
    ]
  }

  func models(_ body: Object) async throws -> Object {
    guard let env = environment, let id = body["id"] as? String, let prof = profile(for: id) else {
      throw Notice("未找到命令行工具")
    }
    probe?.close()
    let session = try AgentSession(
      profile: prof, environment: env, turn: nil, workspace: nil, catalogOnly: true)
    probe = session
    defer {
      session.close()
      if probe === session { probe = nil }
    }
    return try await session.catalog(for: body["model"] as? String ?? "")
  }

  func voiceSession(_ voice: AgentVoice) throws -> AgentSession {
    guard let environment, let prof = currentProfile else {
      throw Notice("请先配置可用的本机 Coding Agent")
    }
    return try AgentSession(
      profile: prof, environment: environment, turn: nil,
      workspace: try workingDirectory(), voice: voice)
  }

  func access(for key: String) -> TurnAccess? {
    guard let conversation, conversation.requests[key] != nil else { return nil }
    return conversation.inbox?.access
  }

  func follow(_ body: Object) throws -> Bool {
    guard let id = body["id"] as? String, let conversation, conversation.current?.id == id else {
      return false
    }
    try conversation.appendText(body)
    return true
  }

  func run(_ turn: AgentTurn, provider: String, judge: @escaping DialogueState.Judge) async throws
    -> Object
  {
    guard let env = environment, provider == selectedID, let choice = currentProfile else {
      throw Notice("Agent 已变化，请重新发送")
    }
    guard !answering else { throw Notice("上一轮还在进行") }
    let cwd = try workingDirectory()
    let saved = bookmarks.removeValue(forKey: turn.room)
    let session: AgentSession
    if let previous = conversation, previous.directory == cwd, previous.canContinue(turn, choice) {
      session = previous
    } else {
      conversation?.close()
      let resume =
        turn.continuing && saved?.profile == choice && saved?.directory == cwd
        ? saved?.session : nil
      session = try AgentSession(
        profile: choice, environment: env, turn: turn, workspace: cwd, resume: resume)
      conversation = session
    }
    do {
      let result = try await session.ask(turn, judge: judge)
      if conversation === session, session.resumable, !session.sessionID.isEmpty {
        bookmarks[turn.room] = Bookmark(
          profile: choice, directory: session.directory, session: session.sessionID)
      }
      return result
    } catch {
      session.close()
      throw error
    }
  }

  func decide(_ body: Object, call: AgentSession?) throws {
    guard let id = body["id"] as? String, let key = body["request"] as? String,
      let allow = body["allow"] as? Bool,
      let session = call?.requests[key] != nil ? call : conversation,
      session.interactionID == id
    else { throw Notice("这次请求已结束") }
    try session.resolve(key, allow: allow, answers: body["answers"] as? Object ?? [:])
  }

  func cancel(id: String) {
    if conversation?.current?.id == id {
      conversation?.close()
    }
  }

  func forget(room: String) {
    bookmarks.removeValue(forKey: room)
    if conversation?.room == room {
      conversation?.close()
      conversation = nil
    }
  }

  func hide() {
    probe?.close()
    conversation?.expireWhenIdle(after: 45)
  }

  func unload() {
    picked = nil
    bookmarks.removeAll()
    shutdown()
  }

  func shutdown(reason: String = "已停止", immediately: Bool = false) {
    if immediately { AgentSession.finishClosing() }
    for session in [conversation, probe] {
      session?.close(reason, immediately: immediately)
    }
    conversation = nil
    probe = nil
  }
}
