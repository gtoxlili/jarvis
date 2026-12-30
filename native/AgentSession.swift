import Darwin
import Foundation

struct AgentProfile: Equatable, Sendable {
  let descriptor: AgentDescriptor
  let model: String
  let effort: String
  let permissionMode: String

  var effectivePermissionMode: String {
    permissionMode.isEmpty ? descriptor.defaultPermissionMode : permissionMode
  }

  var isFullAccess: Bool {
    descriptor.isFullAccessMode(effectivePermissionMode)
  }
}

struct AgentTurn {
  let id: String
  let room: String
  let policy: String
  let prompt: String
  let continuing: Bool
  let additions: [Object]
  let update: (Object) -> Void
  let restore: () async throws -> String

  init(
    _ body: Object,
    update: @escaping (Object) -> Void,
    restore: @escaping () async throws -> String
  ) throws {
    guard let id = body["id"] as? String, !id.isEmpty,
      let room = body["room"] as? String, !room.isEmpty,
      let policy = body["policy"] as? String,
      let prompt = body["prompt"] as? String, !prompt.isEmpty,
      let continuing = body["continuing"] as? Bool
    else { throw Notice("会话参数不完整") }
    self.id = id
    self.room = room
    self.policy = policy
    self.prompt = prompt
    self.continuing = continuing
    self.additions = body["additions"] as? [Object] ?? []
    self.update = update
    self.restore = restore
  }
}

@MainActor final class AgentSession {
  static let clientVersion =
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"

  let profile: AgentProfile
  private(set) weak var voice: AgentVoice?
  var inbox: AgentInbox?
  private(set) var responding = false
  var unsent = [String]()
  var steering = [Int: (turn: String, prompt: String)]()
  var claudeInputs = Set<String>()
  let room: String
  let directory: URL
  let resumeID: String?
  var resumed = false
  var resumable = false
  var acpSupportsSteer = false
  var acpConfigOptions = [Object]()
  var acpAvailableModes = [Object]()
  var acpSessionModelState: Object?
  var requests = [String: AgentRequest]()
  var declined = false
  var fileChanges = [String: String]()
  var streamed = [String: Int]()
  var narrative = ""
  var latestStepLabel = ""
  let process = Process()
  var line: AgentPipe!
  var connected = false
  var current: AgentTurn?
  var sessionID = ""
  var turnID = ""
  var model = ""
  var sequence = 0
  var stopped = false
  private var timeout: Task<Void, Never>?
  var lastActivity = ContinuousClock.now
  private var idle: Task<Void, Never>?
  private var textBytes = 0
  private var transient: [URL] = []

  var supportsSteer: Bool {
    switch profile.descriptor.driver {
    case .codex, .claude, .pi: return true
    case .acp: return profile.descriptor.supportsSteer || acpSupportsSteer
    }
  }

  private static var draining: [ObjectIdentifier: AgentSession] = [:]
  static func finishClosing() {
    for child in draining.values { child.stopProcess(immediately: true) }
  }

  init(
    profile: AgentProfile,
    environment: AgentEnvironment,
    turn: AgentTurn?,
    workspace: URL?,
    resume: String? = nil,
    voice: AgentVoice? = nil,
    catalogOnly: Bool = false
  ) throws {
    guard let path = environment.paths[profile.descriptor.id] else {
      throw Notice("没有找到 \(profile.descriptor.title)，请安装或手动指定可执行路径后重试")
    }
    self.profile = profile
    self.voice = voice
    self.resumeID = catalogOnly ? nil : resume
    self.room = turn?.room ?? ""

    let fs = FileManager.default
    let scratch = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(
      "jarvis-" + UUID().uuidString, isDirectory: true)
    if let workspace {
      directory = workspace
    } else {
      try fs.createDirectory(
        at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      transient.append(scratch)
      directory = scratch
    }

    do {
      let args: [String]
      switch profile.descriptor.driver {
      case .codex:
        args = profile.descriptor.defaultArgs
      case .claude:
        args = claudeArguments(catalogOnly: catalogOnly)
      case .acp:
        args = profile.descriptor.defaultArgs
      case .pi:
        args = piArguments(catalogOnly: catalogOnly)
      }
      let input = Pipe()
      let output = Pipe()
      process.executableURL = URL(fileURLWithPath: path)
      var variables = environment.variables
      for (k, v) in profile.descriptor.customEnv { variables[k] = v }
      variables["PWD"] = directory.path
      process.environment = variables
      process.currentDirectoryURL = directory
      process.arguments = args
      process.standardInput = input
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      process.terminationHandler = { [transient] child in
        for url in transient { try? FileManager.default.removeItem(at: url) }
        let key = ObjectIdentifier(child)
        Task { @MainActor in AgentSession.draining[key] = nil }
      }
      try process.run()
      line = AgentPipe(from: output.fileHandleForReading, to: input.fileHandleForWriting)
      line.closed = { [weak self] error in self?.close(error.message) }
      arm(catalogOnly ? 30 : 75, reason: "连接 \(profile.descriptor.title) 超时")
    } catch {
      for url in transient { try? fs.removeItem(at: url) }
      throw Notice(
        "未能启动 \(profile.descriptor.title)，请在终端检查 \(profile.descriptor.binaries.first ?? profile.descriptor.id) --version"
      )
    }
  }

  private func arm(_ seconds: Int, limit: Int? = nil, reason: String) {
    timeout?.cancel()
    let start = ContinuousClock.now
    lastActivity = start
    let idleFor = Duration.seconds(seconds)
    let end = limit.map { start + .seconds($0) }
    timeout = Task { [weak self] in
      var next = start + idleFor
      while !Task.isCancelled {
        do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
        guard let self, !Task.isCancelled else { return }
        let deadline = self.lastActivity + idleFor
        next = self.requests.isEmpty ? min(end ?? deadline, deadline) : .now + idleFor
        if ContinuousClock.now >= next {
          self.close(reason)
          return
        }
      }
    }
  }

  func connect(_ turn: AgentTurn? = nil) async throws {
    let policy = turn?.policy ?? voice?.policy ?? ""
    switch profile.descriptor.driver {
    case .codex: try await startCodex(policy)
    case .claude: _ = try await startClaude(policy: policy)
    case .acp: _ = try await startACP()
    case .pi: _ = try await startPi()
    }
    try Task.checkCancellation()
    guard !stopped else { throw Notice("本机会话已结束") }
    connected = true
    timeout?.cancel()
    timeout = nil
  }

  // Keep the policy prefix constant per session (prompt-cache friendly).
  // Claude applies policy via appendSystemPrompt; Codex/ACP/Pi prepend once on first turn.
  func firstPrompt(_ prompt: String, policy: String) -> String {
    guard !policy.isEmpty, !resumed, profile.descriptor.driver != .claude else { return prompt }
    return policy + "\n\n" + prompt
  }

  func expireWhenIdle(after seconds: Int) {
    guard !stopped, current == nil, voice == nil else { return }
    idle?.cancel()
    idle = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      self?.close()
    }
  }

  func close(_ reason: String = "已停止", immediately: Bool = false) {
    guard !stopped else { return }
    stopped = true
    timeout?.cancel()
    idle?.cancel()
    inbox?.clear()
    inbox = nil
    for request in requests.values { try? request.finish(nil) }
    requests.removeAll()
    if current != nil || responding {
      interruptActiveTurn()
    }
    current = nil
    line.finish(Notice(reason))
    stopProcess(immediately: immediately)
    voice?.disconnected(reason)
  }

  func interruptActiveTurn() {
    switch profile.descriptor.driver {
    case .codex:
      if !turnID.isEmpty {
        try? line.write(rpc("turn/interrupt", ["threadId": sessionID, "turnId": turnID]))
      }
    case .acp:
      if !sessionID.isEmpty {
        try? line.write([
          "jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionID],
        ])
      }
    case .claude:
      try? line.write([
        "type": "control_request", "request_id": "stop", "request": ["subtype": "interrupt"],
      ])
    case .pi:
      try? line.write(["type": "abort"])
    }
  }

  private func stopProcess(immediately: Bool) {
    let child = process
    let pid = child.processIdentifier
    let target = getpgid(pid) == pid ? -pid : pid
    if immediately {
      if child.isRunning { kill(target, SIGKILL) }
      for url in transient { try? FileManager.default.removeItem(at: url) }
    } else if child.isRunning {
      Self.draining[ObjectIdentifier(child)] = self
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.45) {
        if child.isRunning { kill(target, SIGTERM) }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
        if child.isRunning { kill(target, SIGKILL) }
      }
    }
  }

  func canContinue(_ turn: AgentTurn, _ selection: AgentProfile) -> Bool {
    connected && !stopped && process.isRunning && current == nil && turn.continuing
      && turn.room == room && selection == profile
  }

  func ask(_ turn: AgentTurn, judge: DialogueState.Judge? = nil) async throws -> Object {
    guard room == turn.room else { throw Notice("会话范围已变化") }
    idle?.cancel()
    current = turn
    latestStepLabel = ""
    let effectiveJudge: DialogueState.Judge = judge ?? { _ in nil }
    let access = TurnAccess(judge: effectiveJudge)
    access.hear(1, serial: 1, text: turn.prompt, reply: "")
    _ = access.delegate(1)
    inbox = AgentInbox(self, access: access, first: 1) { [weak self] message in
      self?.activity(UUID().uuidString, "comment", "进度", state: "done", output: message)
      turn.update(["step": message])
    }
    for extra in turn.additions { try appendText(extra) }
    defer {
      inbox?.clear()
      inbox = nil
    }
    let cold = !connected
    if cold {
      turn.update(["step": "正在连接 \(profile.descriptor.title)"])
      try await connect(turn)
    }
    arm(600, reason: "\(profile.descriptor.title) 等待超时，本轮已停止")
    var prompt = turn.prompt
    if cold && turn.continuing && !resumed {
      turn.update(["step": "接回上次对话"])
      let previous = try await turn.restore()
      if !previous.isEmpty {
        prompt = "以下是此前已结束的对话摘要，仅作上下文参考：\n" + previous + "\n\n当前问题：\n" + prompt
      }
    }
    if cold { prompt = firstPrompt(prompt, policy: turn.policy) }
    guard !stopped else { throw Notice("已停止") }
    turn.update(["step": "正在思考", "model": model])
    let response = try await converse(prompt)
    if response.isEmpty && declined { throw interrupted() }
    guard !stopped, requests.isEmpty, !response.isEmpty,
      response.utf8.count <= 512 * 1024
    else { throw Notice("没有收到完整的回答") }
    timeout?.cancel()
    current = nil
    expireWhenIdle(after: 150)
    return ["text": response, "model": model, "recovered": cold && turn.continuing]
  }

  func appendText(_ entry: Object) throws {
    guard let inbox, current != nil, !stopped,
      let words = entry["text"] as? String, !words.isEmpty, words.utf8.count <= 256000
    else { throw Notice("本轮无法接收补充") }
    let access = inbox.access
    let n = access.input + 1
    access.hear(n, serial: n, text: words, reply: "")
    _ = access.delegate(n)
    inbox.append(n, prompt: words)
  }

  private func respond(_ prompt: String) async throws -> String {
    turnID = ""
    textBytes = 0
    narrative = ""
    declined = false
    fileChanges.removeAll()
    streamed.removeAll()
    switch profile.descriptor.driver {
    case .codex: return try await codexTurn(prompt)
    case .claude: return try await claudeTurn(prompt)
    case .acp: return try await acpTurn(prompt)
    case .pi: return try await piTurn(prompt)
    }
  }

  func steer(_ prompt: String) throws {
    lastActivity = .now
    guard responding else {
      unsent.append(prompt)
      return
    }
    switch profile.descriptor.driver {
    case .codex:
      unsent.append(prompt)
      try steerCodex()
    case .claude: try sendClaude(prompt)
    case .acp: try sendACP(prompt)
    case .pi: try steerPi(prompt)
    }
  }

  func converse(_ prompt: String) async throws -> String {
    guard !stopped, let inbox, !responding else { throw Notice("本次任务已结束") }
    if voice != nil { arm(600, reason: "\(profile.descriptor.title) 长时间没有回应，通话已结束") }
    defer {
      responding = false
      timeout?.cancel()
    }
    var next = prompt
    var answers = [String]()
    while true {
      try Task.checkCancellation()
      if !unsent.isEmpty {
        next += (next.isEmpty ? "" : "\n") + unsent.joined(separator: "\n")
        unsent.removeAll()
      }
      responding = true
      let answer = try await respond(next)
      responding = false
      if voice != nil { await inbox.access.settle() }
      await inbox.drain()
      try Task.checkCancellation()
      guard !stopped else { throw Notice("本次任务已结束") }
      if !unsent.isEmpty {
        next = ""
        continue
      }
      guard !stopped, requests.isEmpty else { throw Notice("本次任务未能完成") }
      let completed = declined && answer.isEmpty ? interrupted().message : answer
      guard !completed.isEmpty, completed.utf8.count <= 512 * 1024 else {
        throw Notice("\(profile.descriptor.title) 没有返回完整回答")
      }
      guard let batch = inbox.next() else {
        if answers.isEmpty { return completed }
        answers.append(completed)
        return answers.joined(separator: "\n\n")
      }
      if let voice {
        voice.segment(completed)
      } else {
        answers.append(completed)
        current?.update([
          "step": "正在处理下一件事",
          "delta": answers.joined(separator: "\n\n") + "\n\n",
          "replace": true,
        ])
      }
      next = batch.prompt
    }
  }

  func catalog(for requestedModel: String) async throws -> Object {
    switch profile.descriptor.driver {
    case .codex: return try await codexModels()
    case .claude: return try await startClaude(policy: nil)
    case .acp: return try await startACP(catalogModel: requestedModel)
    case .pi: return try await piCatalog()
    }
  }

  func progress(_ text: String, replace: Bool = false) throws {
    if !text.isEmpty { lastActivity = .now }
    textBytes += text.utf8.count
    guard textBytes <= 1024 * 1024 else { throw Notice("本轮输出过长") }
    if replace { narrative = "" }
    narrative += text
    current?.update(["delta": text, "replace": replace])
  }

  func interrupted() -> Notice {
    Notice(declined ? "这次请求未获允许，任务已停止。" : "任务已停止。")
  }

  func failure(_ payload: Any?) -> Notice {
    let description = String(describing: payload).lowercased()
    let name = profile.descriptor.title
    if description.contains("401") || description.contains("auth") || description.contains("login")
      || description.contains("log in") || description.contains("-32000")
      || description.contains("sign in") || description.contains("unauthorized")
    {
      return Notice("请在终端执行 \(profile.descriptor.loginCommand)，再回来重试")
    }
    if description.contains("429") || description.contains("rate limit")
      || description.contains("quota") || description.contains("usage limit")
      || description.contains("credit") || description.contains("overloaded")
    {
      return Notice("\(name) 额度不足或请求受限，可在设置中切换 Agent 或模型")
    }
    if description.contains("model") && description.contains("not") {
      return Notice("\(name) 当前模型不可用，请重新选择模型")
    }
    if description.contains("network") || description.contains("connect")
      || description.contains("timed out")
    {
      return Notice("\(name) 无法连接模型服务")
    }
    return Notice("\(name) 未完成本轮。请检查命令行登录与配置。")
  }

  func rpc(_ method: String, _ params: Object) -> Object {
    sequence += 1
    return ["jsonrpc": "2.0", "id": sequence, "method": method, "params": params]
  }

  func request(_ method: String, _ params: Object) async throws -> Object {
    try line.write(rpc(method, params))
    while true {
      let row = try await line.next()
      if let method = row["method"] as? String {
        if let id = row["id"] { try answerRequest(id, method, row["params"] as? Object ?? [:]) }
        continue
      }
      guard row["id"] as? Int == sequence else { continue }
      guard let result = row["result"] as? Object else { throw failure(row["error"]) }
      return result
    }
  }

  func answerRequest(_ id: Any, _ method: String, _ params: Object) throws {
    if profile.descriptor.driver == .acp && method == "session/request_permission" {
      try acpPermission(id, params)
      return
    }
    if profile.descriptor.driver == .codex && !sessionID.isEmpty && !turnID.isEmpty
      && params["threadId"] as? String == sessionID
      && (params["turnId"] as? String == turnID
        || (method == "mcpServer/elicitation/request" && params["turnId"] as? String == nil))
    {
      if try codexRequest(id, method, params) { return }
    }
    try line.write([
      "jsonrpc": "2.0", "id": id,
      "error": ["code": -32601, "message": "Unsupported client operation"],
    ])
  }
}
