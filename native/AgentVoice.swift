import Foundation

// Coordinates the local Coding Agent session during a real-time voice call.
// Shared cleanly by BOTH native-delegation realtime models (GPT Live 1.2, Muse)
// AND function-calling realtime models (OpenAI Realtime, OpenRouter Qwen3.8 Omni,
// Alibaba DashScope, Google Gemini Live, Custom WS).
//
// Invariant: Realtime models converse; the user's chosen local Coding Agent executes.
// A new user utterance never blindly kills a running Coding Agent turn.
@MainActor final class AgentVoice {
  typealias Event = (Object) -> Void

  let policy: String
  private let event: Event
  private(set) var session: AgentSession?
  private var work: Task<Void, Never>?
  let access: TurnAccess

  private var muted = false
  private var run = ""
  private var delegation = ""
  private var revision = 0
  private var syntheticInput = 0
  private var syntheticSerial = 0
  private var ready = false
  private var latestStep = ""

  var activeRun: String? { ready && work != nil ? run : nil }
  var acceptsRequest: Bool { activeRun != nil && !muted }
  var isRunning: Bool { work != nil }
  var isWaitingForUser: Bool { session?.requests.isEmpty == false }

  static let defaultVoicePolicy = """
    你是 Jarvis，用户的 macOS 私人语音与桌面助手，正在通过实时语音陪用户对话并直接帮用户操作电脑、处理日常与技术任务。
    用户看不见终端原始日志，回复会被语音转述并在「字幕与过程」中保留完整文本。
    原则：
    - 直接使用你在本机拥有的工具、应用、浏览器、文件和环境完成真实操作与调查，不要臆测。
    - 回复尽量先给结论与关键事实，再给必要细节，保持自然克制。
    - 如果任务进行期间收到补充、修正或新请求，区分哪些属于原任务、哪些是独立事项；已经执行过的现实改动如实说明，不要假装撤销。
    - 需要用户拍板或权限确认时，简明说明意图与影响。
    """

  init(
    policy: String,
    judge: @escaping DialogueState.Judge,
    event: @escaping Event
  ) {
    self.policy = policy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? Self.defaultVoicePolicy : policy
    self.event = event
    self.access = TurnAccess(judge: judge)
    self.access.recover = { input, serial in
      event(["type": "recover", "input": input, "serial": serial])
    }
  }

  func connect(_ driver: AgentSession) async throws {
    session = driver
    try await driver.connect()
    ready = true
  }

  func report(_ packet: Object) {
    guard let activeRun else { return }
    if let step = packet["step"] as? String, !step.isEmpty {
      latestStep = step
    }
    event(["type": "activity", "turn": activeRun, "change": packet])
  }

  func segment(_ text: String) {
    event(["type": "segment", "text": text])
  }

  func interrupt() {
    access.interrupt()
    if let session { session.cancelRequests(Set(session.requests.keys)) }
  }

  func microphone(muted: Bool) {
    if muted && !self.muted {
      // Muting pauses new voice intake without killing already-running Coding Agent work.
    }
    self.muted = muted
  }

  func speaking(_ input: Int, serial: Int, text: String, reply: String = "") {
    guard ready, !muted else { return }
    syntheticInput = max(syntheticInput, input)
    syntheticSerial = max(syntheticSerial, serial)
    access.hear(input, serial: serial, text: text, reply: reply)
  }

  func stop() {
    ready = false
    work?.cancel()
    work = nil
    interrupt()
    session?.close()
    session = nil
  }

  func disconnected(_ reason: String) {
    guard ready else { return }
    stop()
    event(["type": "end", "reason": reason])
  }

  // MARK: - Native Delegation Path (GPT Live 1.2 / Muse)

  func delegate(_ request: Object) throws {
    guard ready, let session, !session.stopped, !muted,
      let input = request["input"] as? Int, access.canDelegate(input), input > revision,
      let id = request["delegation"] as? String, !id.isEmpty,
      let changes = request["changes"] as? String, !changes.isEmpty, changes.utf8.count <= 65536
    else { throw Notice("这次发言已失效，请再说一遍") }
    let first = revision == 0
    revision = input
    delegation = id
    _ = access.delegate(input)
    let message = "新增通话记录（按说话方标注）：\n\(changes)"
    try enqueueOrStart(input: input, message: message, first: first, session: session)
  }

  // MARK: - Non-Blocking Function-Calling Bridge (OpenAI Realtime / Qwen3.8 Omni / DashScope / Gemini Live)

  func toolDelegate(request text: String, callId: String) throws -> Object {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return ["status": "ignored", "reason": "请求内容为空"]
    }
    guard ready, let session, !session.stopped else {
      return ["status": "error", "reason": "本机 Coding Agent 未连接"]
    }

    let first = revision == 0
    let input: Int
    if access.input > revision, access.canDelegate(access.input) {
      input = access.input
    } else {
      syntheticInput = max(syntheticInput, revision) + 1
      syntheticSerial += 1
      input = syntheticInput
      access.hear(input, serial: syntheticSerial, text: trimmed, reply: "")
    }
    revision = input
    delegation = callId.isEmpty ? UUID().uuidString : callId
    _ = access.delegate(input)

    let wasRunning = work != nil
    try enqueueOrStart(input: input, message: trimmed, first: first, session: session)

    let queued = session.inbox?.queuedCount ?? 0
    let status: String
    if !wasRunning {
      status = "started"
    } else if queued > 0 {
      status = "queued"
    } else {
      status = "steered"
    }
    return [
      "status": status,
      "taskId": run,
      "queued": queued,
      "running": true,
      "instruction":
        "任务已转交本机 Coding Agent 异步执行。请用一句简短自然的话告诉用户已开始处理或已补充，不要自己编造结果，完成后系统会把结果发给你口播。",
    ]
  }

  func toolStatus() -> Object {
    let pendingRequests = session?.requests.count ?? 0
    let queued = session?.inbox?.queuedCount ?? 0
    return [
      "running": work != nil,
      "queued": queued,
      "waitingForUser": pendingRequests > 0,
      "pendingRequests": pendingRequests,
      "currentStep": latestStep,
      "agent": session?.profile.descriptor.title ?? "",
    ]
  }

  func toolCancel(scope: String) -> Object {
    guard let session, !session.stopped else {
      return ["status": "idle", "note": "当前没有正在运行的任务。"]
    }
    if scope == "queued" {
      let count = session.inbox?.queuedCount ?? 0
      session.inbox?.clearQueued()
      if count > 0 {
        event(["type": "status", "text": "已取消排队的任务。"])
        return ["status": "cancelled_queued", "count": count, "note": "已取消排队的后续任务，当前任务继续。"]
      }
      return ["status": "no_queued", "note": "当前没有排队的后续任务。"]
    }

    guard work != nil else {
      return ["status": "idle", "note": "当前没有正在运行的任务。"]
    }

    // Stop the active turn cleanly and note that already-executed side effects cannot be undone.
    work?.cancel()
    work = nil
    latestStep = ""
    session.inbox?.clear()
    session.inbox = nil
    session.cancelRequests(Set(session.requests.keys))
    session.interruptActiveTurn()
    access.finish()
    event(["type": "status", "text": "已停止当前任务。"])
    return [
      "status": "cancelled",
      "note": "已向本机 Coding Agent 发送停止请求。已经执行完成的本地改动无法自动撤销。",
    ]
  }

  // MARK: - Unified Dispatch

  private func enqueueOrStart(
    input: Int, message: String, first: Bool, session: AgentSession
  ) throws {
    if work == nil {
      run = UUID().uuidString
      latestStep = ""
    }
    let prompt = first ? session.firstPrompt(message, policy: policy) : message
    event(["type": "question", "turn": run, "input": input, "text": message])
    if let inbox = session.inbox {
      inbox.append(input, prompt: prompt)
      return
    }
    session.inbox = AgentInbox(session, access: access, first: input) { [weak self] notice in
      self?.event(["type": "status", "text": notice])
    }
    work = Task { [weak self] in
      do {
        let answer = try await session.converse(prompt)
        guard let self else { return }
        guard ready, !Task.isCancelled, !session.stopped else { return }
        work = nil
        latestStep = ""
        var result: Object = [
          "type": "done",
          "turn": run,
          "delegation": delegation,
          "input": revision,
          "text": answer,
        ]
        result["audibleThrough"] = access.audibleThrough
        session.inbox = nil
        access.finish()
        event(result)
      } catch {
        guard !Task.isCancelled else { return }
        self?.disconnected((error as? Notice)?.message ?? "本机 Agent 的通话已断开")
      }
    }
  }
}
