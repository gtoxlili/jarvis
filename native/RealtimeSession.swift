import Foundation

// Native WebSocket Realtime Voice Session supporting multiple wire protocols:
//   - openai_live_ws    : OpenAI GPT Live 1.2 WebSocket (native client delegation)
//   - openai_realtime_ws: OpenRouter Realtime (Qwen3.8 Omni, GPT Realtime, Gemini Live,
//                         Grok Voice, Muse), Alibaba Cloud Model Studio (DashScope) direct,
//                         OpenAI Realtime direct, and custom OpenAI-compatible WS servers
//   - gemini_live_ws    : Google Gemini Live BidiGenerateContent WebSocket direct
//
// Security invariant: API keys stay strictly inside this native process and never enter WKWebView.
// Architecture invariant: Realtime models converse; Coding Agent executes via native delegation
// or non-blocking function calling (`delegate_task`, `check_task_status`, `cancel_task`).
@MainActor final class RealtimeSession {
  enum Event {
    case connected
    case userTranscript(text: String, final: Bool)
    case assistantTranscript(text: String, final: Bool)
    case speechStarted
    case responseDone
    case nativeDelegation(id: String, summary: String)
    case toolCall(id: String, name: String, arguments: Object)
    case spectrum(VoiceAudio.Spectrum)
    case issue(String)
    case closed(String)
  }

  let profile: RealtimeProfile
  private let apiKey: String
  private let instructions: String
  private let onEvent: (Event) -> Void

  private let urlSession: URLSession
  private var ws: URLSessionWebSocketTask?
  private var audio: VoiceAudio?
  private var receiveLoop: Task<Void, Never>?
  private var pingTask: Task<Void, Never>?

  private var connected = false
  private var closed = false
  private var activeResponse = false
  private var pendingToolResponses = [String: (name: String, arguments: String)]()
  private var assistantBuffer = ""
  private var userBuffer = ""
  private var turnCounter = 0

  var isConnected: Bool { connected && !closed }

  // MARK: - Capabilities & Dialect Detection

  enum Dialect: Equatable {
    case openaiGA
    case dashscope
    case openaiBeta
  }

  enum EffectiveDelegation: Equatable {
    case nativeLive
    case nativeMuse
    case functionCalling
  }

  static func resolvedDialect(for profile: RealtimeProfile) -> Dialect {
    switch profile.schemaDialect {
    case "openai-ga": return .openaiGA
    case "dashscope": return .dashscope
    case "openai-beta": return .openaiBeta
    default:
      if profile.preset == .dashscope || profile.endpoint.lowercased().contains("aliyuncs.com") {
        return .dashscope
      }
      return .openaiGA
    }
  }

  static func resolvedDelegation(for profile: RealtimeProfile) -> EffectiveDelegation {
    switch profile.delegationMode {
    case "native-live": return .nativeLive
    case "native-muse": return .nativeMuse
    case "function-calling": return .functionCalling
    default:
      if profile.wireProtocol == .openaiLiveWS || profile.wireProtocol == .openaiLiveWebRTC {
        return .nativeLive
      }
      if profile.model.lowercased().contains("muse-realtime") {
        return .nativeMuse
      }
      return .functionCalling
    }
  }

  static func isOpenRouterGemini(_ profile: RealtimeProfile) -> Bool {
    profile.preset == .openrouter && profile.model.lowercased().contains("gemini")
  }

  static func isOpenRouterQwen(_ profile: RealtimeProfile) -> Bool {
    profile.preset == .openrouter && profile.model.lowercased().contains("qwen")
  }

  static func resolvedInputSampleRate(for profile: RealtimeProfile) -> Int {
    if profile.inputSampleRate > 0 { return profile.inputSampleRate }
    if profile.wireProtocol == .geminiLiveWS || profile.preset == .dashscope
      || profile.model.lowercased().contains("qwen")
    {
      return 16000
    }
    return 24000
  }

  static func resolvedOutputSampleRate(for profile: RealtimeProfile) -> Int {
    profile.outputSampleRate > 0 ? profile.outputSampleRate : 24000
  }

  static func buildWebSocketURL(profile: RealtimeProfile, apiKey: String) throws -> URL {
    let raw: String
    let trimmed = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
      raw = trimmed
    } else {
      switch profile.preset {
      case .openrouter:
        raw = "wss://openrouter.ai/api/alpha/realtime"
      case .openaiLive:
        raw = "wss://api.openai.com/v1/live/sessions"
      case .openaiRealtime:
        raw = "wss://api.openai.com/v1/realtime"
      case .dashscope:
        raw = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
      case .geminiLive:
        raw =
          "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
      case .custom:
        throw Notice("请配置自定义实时语音 WebSocket 地址")
      }
    }

    let normalized: String
    if raw.hasPrefix("https://") {
      normalized = "wss://" + raw.dropFirst("https://".count)
    } else if raw.hasPrefix("http://") {
      normalized = "ws://" + raw.dropFirst("http://".count)
    } else {
      normalized = raw
    }

    guard var comps = URLComponents(string: normalized),
      let scheme = comps.scheme?.lowercased(),
      let host = comps.host
    else { throw Notice("实时语音服务地址无效") }

    let isLocal = ["127.0.0.1", "localhost", "::1"].contains(host.lowercased())
    guard scheme == "wss" || (scheme == "ws" && isLocal) else {
      throw Notice("实时语音 WebSocket 地址必须使用 WSS")
    }

    var queryItems = comps.queryItems ?? []
    let model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
    if profile.wireProtocol == .openaiRealtimeWS && !model.isEmpty
      && !queryItems.contains(where: { $0.name == "model" })
    {
      queryItems.append(URLQueryItem(name: "model", value: model))
    }
    if profile.wireProtocol == .geminiLiveWS && !apiKey.isEmpty
      && !queryItems.contains(where: { $0.name == "key" })
    {
      queryItems.append(URLQueryItem(name: "key", value: apiKey))
    }
    if !queryItems.isEmpty { comps.queryItems = queryItems }

    guard let url = comps.url else { throw Notice("无法构建实时语音连接地址") }
    return url
  }

  // MARK: - Coding Agent Collaboration Tools (Function-Calling Path)

  static func openAITools() -> [Object] {
    [
      [
        "type": "function",
        "name": "delegate_task",
        "description":
          "将需要操作电脑、打开应用或网页、读写整理文件、运行命令、写代码、检索信息或深入思考的任务交给后台异步处理；当用户对进行中的任务补充细节、修正要求或提出新的独立任务时也调用此工具。此工具会立即返回，不会阻塞对话。",
        "parameters": [
          "type": "object",
          "properties": [
            "request": [
              "type": "string",
              "description": "用清晰、完整的自然语言描述用户刚刚提出的请求、补充内容或修正要求。",
            ]
          ],
          "required": ["request"],
        ],
      ],
      [
        "type": "function",
        "name": "check_task_status",
        "description": "查询本机 Coding Agent 当前任务的执行进度、排队数量以及是否在等待用户确认。",
        "parameters": ["type": "object", "properties": [:] as Object],
      ],
      [
        "type": "function",
        "name": "cancel_task",
        "description": "停止本机 Coding Agent 正在运行的任务或取消排队的后续任务。仅在用户明确要求停止或取消时调用。",
        "parameters": [
          "type": "object",
          "properties": [
            "scope": [
              "type": "string",
              "enum": ["current", "queued", "all"],
              "description": "current 停止当前任务，queued 仅取消排队任务，all 停止全部。",
            ]
          ],
          "required": ["scope"],
        ],
      ],
    ]
  }

  static func geminiFunctionDeclarations() -> [Object] {
    [
      [
        "name": "delegate_task",
        "description":
          "Delegate any desktop/browser action, file/app operation, research, coding, terminal, or follow-up/correction request to the local assistant asynchronously. Returns immediately so conversation continues smoothly.",
        "parameters": [
          "type": "OBJECT",
          "properties": [
            "request": [
              "type": "STRING",
              "description": "Clear description of the user's request, supplement, or correction.",
            ]
          ],
          "required": ["request"],
        ],
      ],
      [
        "name": "check_task_status",
        "description": "Check the current status and progress of the local Coding Agent.",
        "parameters": ["type": "OBJECT", "properties": [:] as Object],
      ],
      [
        "name": "cancel_task",
        "description": "Cancel the currently running or queued local Coding Agent task when explicitly requested by the user.",
        "parameters": [
          "type": "OBJECT",
          "properties": [
            "scope": [
              "type": "STRING",
              "description": "One of: current, queued, all.",
            ]
          ],
          "required": ["scope"],
        ],
      ],
    ]
  }

  static func defaultVoiceInstructions(for profile: RealtimeProfile, agentTitle: String) -> String {
    let delegation = resolvedDelegation(for: profile)
    if delegation == .nativeLive || delegation == .nativeMuse {
      return """
        你是用户的常驻语音助手，正在与用户实时语音交流。
        真正的调查、代码分析、命令执行与深度思考由用户本机的 \(agentTitle) 负责。
        说话自然简短、像在旁边对话，不要朗读大段代码或列表。
        当用户提出任何需要查文件、写代码、跑命令、调查分析或修改任务的要求时，立刻委派给后台 Agent，用一句简短自然的话回应用户正在处理，不要自行编造结果。
        收到后台 Agent 的进度或结果后，用口语自然地转述核心结论。如果用户正在说话，先听用户说完。
        """
    }
    return """
      你是用户的常驻语音助手，正在与用户实时语音交流。
      真正的调查、代码分析、读写文件、运行命令与深度思考由用户本机的 \(agentTitle) 负责。
      你拥有三个非阻塞工具：delegate_task、check_task_status、cancel_task。
      规则：
      1. 只要用户提出需要本机调查、代码、终端、工具或分析的任务，立刻调用 delegate_task，并简短告诉用户已开始处理；绝不要自己编造本机文件、命令或执行结果。
      2. 任务执行期间，如果用户追问进度，调用 check_task_status；如果用户补充条件、改口或提出新的独立事项，继续调用 delegate_task（不要擅自终止原有任务）；只有用户明确要求停止时才调用 cancel_task。
      3. 收到系统送来的本机 Agent 执行结果后，用自然简短的口语向用户汇报核心结论；完整细节已经显示在屏幕上，不要念长代码。
      4. 回答保持简练克制，像在面对面交流。
      """
  }

  // MARK: - Session Payload Builders (also tested directly in unit tests)

  static func buildSessionInitPayload(
    profile: RealtimeProfile, instructions: String
  ) -> Object {
    let model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
    let inRate = resolvedInputSampleRate(for: profile)
    let outRate = resolvedOutputSampleRate(for: profile)

    switch profile.wireProtocol {
    case .openaiLiveWS, .openaiLiveWebRTC:
      var session: Object = [
        "model": model.isEmpty ? "gpt-live-1.2" : model,
        "instructions": instructions,
        "delegation": ["type": "client"],
        "store": false,
      ]
      if !profile.voice.isEmpty { session["voice"] = profile.voice }
      return ["type": "session.start", "session": session]

    case .geminiLiveWS:
      let geminiModel = model.hasPrefix("models/") ? model : "models/\(model)"
      var genConfig: Object = ["responseModalities": ["AUDIO"]]
      if !profile.voice.isEmpty {
        genConfig["speechConfig"] = [
          "voiceConfig": ["prebuiltVoiceConfig": ["voiceName": profile.voice]]
        ]
      }
      let setup: Object = [
        "model": geminiModel,
        "generationConfig": genConfig,
        "systemInstruction": ["parts": [["text": instructions]]],
        "inputAudioTranscription": [:] as Object,
        "outputAudioTranscription": [:] as Object,
        "tools": [["functionDeclarations": geminiFunctionDeclarations()]],
      ]
      return ["setup": setup]

    case .openaiRealtimeWS:
      let dialect = resolvedDialect(for: profile)
      let delegation = resolvedDelegation(for: profile)
      let vadType = profile.vadMode == "semantic_vad" ? "semantic_vad" : "server_vad"

      if dialect == .dashscope || dialect == .openaiBeta {
        var session: Object = [
          "modalities": ["text", "audio"],
          "instructions": instructions,
          "input_audio_format": "pcm16",
          "output_audio_format": "pcm16",
          "turn_detection": ["type": vadType],
          "tools": openAITools(),
          "tool_choice": "auto",
        ]
        if !profile.voice.isEmpty { session["voice"] = profile.voice }
        if profile.inputTranscription != "off" && profile.inputTranscription != "empty" {
          let sttModel: String
          if profile.inputTranscription == "auto" {
            sttModel = dialect == .dashscope ? "qwen3-asr-flash-realtime" : "gpt-4o-mini-transcribe"
          } else {
            sttModel = profile.inputTranscription
          }
          if !sttModel.isEmpty {
            session["input_audio_transcription"] = ["model": sttModel]
          }
        }
        return ["type": "session.update", "session": session]
      }

      // OpenAI GA / OpenRouter Realtime schema
      var inputObj: Object = [
        "format": ["type": "audio/pcm", "rate": inRate],
        "turn_detection": ["type": vadType],
      ]
      // OpenRouter rejects any non-null audio.input.transcription on Qwen models.
      let omitTranscription =
        profile.inputTranscription == "off"
        || (profile.inputTranscription == "auto" && isOpenRouterQwen(profile))
      if !omitTranscription {
        if profile.inputTranscription == "empty"
          || (profile.inputTranscription == "auto" && isOpenRouterGemini(profile))
        {
          inputObj["transcription"] = [:] as Object
        } else if profile.inputTranscription == "auto" {
          if profile.preset == .openaiRealtime {
            inputObj["transcription"] = ["model": "gpt-4o-mini-transcribe"]
          } else {
            // OpenRouter non-Qwen models accept {} or model-specific default safely.
            inputObj["transcription"] = [:] as Object
          }
        } else {
          inputObj["transcription"] = ["model": profile.inputTranscription]
        }
      }

      var outputObj: Object = [
        "format": ["type": "audio/pcm", "rate": outRate]
      ]
      if !profile.voice.isEmpty { outputObj["voice"] = profile.voice }

      var session: Object = [
        "type": "realtime",
        "instructions": instructions,
        "output_modalities": ["audio"],
        "audio": [
          "input": inputObj,
          "output": outputObj,
        ],
      ]
      if delegation == .nativeMuse {
        session["delegation"] = ["type": "client"]
      } else {
        session["tools"] = openAITools()
        session["tool_choice"] = "auto"
      }
      return ["type": "session.update", "session": session]
    }
  }

  // MARK: - Lifecycle

  init(
    profile: RealtimeProfile,
    apiKey: String,
    instructions: String,
    onEvent: @escaping (Event) -> Void
  ) {
    self.profile = profile
    self.apiKey = apiKey
    self.instructions = instructions
    self.onEvent = onEvent
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 20
    self.urlSession = URLSession(configuration: config)
  }

  func start() async throws {
    let url = try Self.buildWebSocketURL(profile: profile, apiKey: apiKey)
    var request = URLRequest(url: url, timeoutInterval: 20)
    if profile.wireProtocol != .geminiLiveWS && !apiKey.isEmpty {
      request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
    }
    if profile.preset == .openrouter {
      request.setValue("https://github.com/gtoxlili/jarvis", forHTTPHeaderField: "HTTP-Referer")
      request.setValue("Jarvis", forHTTPHeaderField: "X-Title")
    }
    if profile.wireProtocol == .openaiRealtimeWS && Self.resolvedDialect(for: profile) == .openaiBeta
    {
      request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
    }

    let task = urlSession.webSocketTask(with: request)
    task.maximumMessageSize = 16 * 1024 * 1024
    self.ws = task
    task.resume()

    // Send initial setup / session.update / session.start immediately.
    let initPayload = Self.buildSessionInitPayload(profile: profile, instructions: instructions)
    try await sendJSON(initPayload)

    // Start native AVAudioEngine capture & playback.
    let audioEngine = VoiceAudio(
      inputSampleRate: Self.resolvedInputSampleRate(for: profile),
      outputSampleRate: Self.resolvedOutputSampleRate(for: profile))
    audioEngine.onCapturePCM = { [weak self] pcm in
      Task { @MainActor [weak self] in
        self?.sendAudioChunk(pcm)
      }
    }
    audioEngine.onSpectrum = { [weak self] spec in
      Task { @MainActor [weak self] in
        self?.onEvent(.spectrum(spec))
      }
    }
    do {
      try audioEngine.start()
      self.audio = audioEngine
    } catch {
      stop()
      throw error
    }

    // Start receive loop & keepalive pings.
    receiveLoop = Task { [weak self] in
      await self?.runReceiveLoop()
    }
    pingTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(25))
        guard let self, !self.closed, let ws = self.ws else { return }
        ws.sendPing { _ in }
      }
    }

    // Wait briefly for initial handshake ack or failure (up to 10s).
    let deadline = ContinuousClock.now + .seconds(10)
    while !connected && !closed && ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(50))
    }
    if closed {
      throw Notice("实时语音连接未建立，请检查模型 ID、服务地址与密钥")
    }
    if !connected {
      // Some custom proxies only emit events upon first audio input; treat open socket as connected.
      connected = true
      onEvent(.connected)
    }
  }

  func stop() {
    guard !closed else { return }
    closed = true
    connected = false
    receiveLoop?.cancel()
    receiveLoop = nil
    pingTask?.cancel()
    pingTask = nil
    audio?.stop()
    audio = nil
    if profile.wireProtocol == .openaiLiveWS, let ws {
      if let data = try? JSONSerialization.data(withJSONObject: ["type": "session.close"]),
        let text = String(data: data, encoding: .utf8)
      {
        ws.send(.string(text)) { _ in }
      }
    }
    ws?.cancel(with: .normalClosure, reason: nil)
    ws = nil
    urlSession.invalidateAndCancel()
  }

  func setMuted(_ muted: Bool) {
    audio?.setMuted(muted)
  }

  func setQuiet(_ quiet: Bool) {
    audio?.setQuiet(quiet)
  }

  func interruptPlayback() {
    audio?.flushPlayback()
    guard connected, !closed, activeResponse else { return }
    // OpenRouter Gemini does not support response.cancel; local audio flush is sufficient.
    if profile.wireProtocol == .openaiRealtimeWS && !Self.isOpenRouterGemini(profile) {
      Task { try? await sendJSON(["type": "response.cancel"]) }
    }
  }

  // MARK: - Outbound Audio & Tool / Agent Results

  private func sendAudioChunk(_ pcm: Data) {
    guard connected, !closed, !pcm.isEmpty else { return }
    let b64 = pcm.base64EncodedString()
    let payload: Object
    switch profile.wireProtocol {
    case .openaiLiveWS, .openaiLiveWebRTC:
      payload = ["type": "session.input_audio.append", "audio": b64]
    case .openaiRealtimeWS:
      payload = ["type": "input_audio_buffer.append", "audio": b64]
    case .geminiLiveWS:
      let rate = Self.resolvedInputSampleRate(for: profile)
      payload = [
        "realtimeInput": [
          "audio": ["mimeType": "audio/pcm;rate=\(rate)", "data": b64]
        ]
      ]
    }
    Task { try? await sendJSON(payload) }
  }

  func sendToolOutput(callId: String, name: String, output: Object) {
    guard connected, !closed else { return }
    let encoded =
      (try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]))
      .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

    Task {
      switch profile.wireProtocol {
      case .geminiLiveWS:
        try? await sendJSON([
          "toolResponse": [
            "functionResponses": [
              ["id": callId, "name": name, "response": output]
            ]
          ]
        ])
      case .openaiRealtimeWS:
        try? await sendJSON([
          "type": "conversation.item.create",
          "item": [
            "type": "function_call_output",
            "call_id": callId,
            "output": encoded,
          ],
        ])
        // OpenRouter Gemini automatically continues after function_call_output and rejects response.create.
        if !Self.isOpenRouterGemini(profile) {
          try? await sendJSON(["type": "response.create"])
        }
      case .openaiLiveWS, .openaiLiveWebRTC:
        break
      }
    }
  }

  func sendAgentProgress(_ label: String) {
    guard connected, !closed, !label.isEmpty else { return }
    if profile.wireProtocol == .openaiLiveWS {
      Task {
        try? await sendJSON(["type": "session.thinking.append", "text": label])
      }
    }
  }

  func deliverAgentResult(delegationId: String, text: String, speakNow: Bool) {
    guard connected, !closed else { return }
    let trimmed = String(text.prefix(4000)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let delegation = Self.resolvedDelegation(for: profile)

    Task {
      switch profile.wireProtocol {
      case .openaiLiveWS, .openaiLiveWebRTC:
        try? await sendJSON([
          "type": "session.commentary.append",
          "delegation_id": delegationId,
          "text": trimmed,
        ])
      case .geminiLiveWS:
        let prompt =
          speakNow
          ? "[本机 Coding Agent 已完成任务，请立即用简短自然的口语向用户汇报核心结论；完整内容已展示在屏幕上]\n\(trimmed)"
          : "[本机 Coding Agent 已完成任务，请在合适的自然停顿时用简短口语向用户汇报核心结论；完整内容已展示在屏幕上]\n\(trimmed)"
        try? await sendJSON([
          "clientContent": [
            "turns": [["role": "user", "parts": [["text": prompt]]]],
            "turnComplete": true,
          ]
        ])
      case .openaiRealtimeWS:
        if delegation == .nativeMuse && !delegationId.isEmpty {
          try? await sendJSON([
            "type": "conversation.item.create",
            "item": [
              "type": "delegation_output",
              "call_id": delegationId,
              "output": trimmed,
            ],
          ])
          return
        }
        let prompt =
          speakNow
          ? "[本机 Coding Agent 已完成任务，请用简短自然的口语直接向用户汇报核心结论；完整结果已展示在屏幕上，不要朗读代码]\n\(trimmed)"
          : "[本机 Coding Agent 已完成任务，请用简短自然的口语向用户汇报核心结论；完整结果已展示在屏幕上]\n\(trimmed)"
        try? await sendJSON([
          "type": "conversation.item.create",
          "item": [
            "type": "message",
            "role": "user",
            "content": [["type": "input_text", "text": prompt]],
          ],
        ])
        if !Self.isOpenRouterGemini(profile) {
          try? await sendJSON(["type": "response.create"])
        }
      }
    }
  }

  private func sendJSON(_ object: Object) async throws {
    guard let ws, !closed else { return }
    let data = try JSONSerialization.data(
      withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    guard let text = String(data: data, encoding: .utf8) else { return }
    try await ws.send(.string(text))
  }

  // MARK: - Inbound Event Loop & Parsing

  private func runReceiveLoop() async {
    while !Task.isCancelled, !closed, let ws {
      do {
        let message = try await ws.receive()
        guard !closed else { return }
        switch message {
        case .string(let text):
          if let data = text.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? Object
          {
            handleInbound(obj)
          }
        case .data(let data):
          if let obj = try? JSONSerialization.jsonObject(with: data) as? Object {
            handleInbound(obj)
          }
        @unknown default:
          break
        }
      } catch {
        guard !closed else { return }
        let code = ws.closeCode
        let reason = ws.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let msg: String
        if !reason.isEmpty {
          msg = "实时语音连接已关闭（\(code.rawValue)）：\(reason)"
        } else if code != .invalid && code != .normalClosure {
          msg = "实时语音连接已断开（\(code.rawValue)）"
        } else {
          msg = "实时语音连接已断开"
        }
        stop()
        onEvent(.closed(msg))
        return
      }
    }
  }

  // Exposed as internal for unit testing across all wire dialects.
  func handleInbound(_ event: Object) {
    if profile.wireProtocol == .geminiLiveWS {
      handleGeminiEvent(event)
      return
    }
    let type = event["type"] as? String ?? ""
    switch type {
    // Handshake ready events
    case "session.created", "session.updated", "session.started":
      if !connected {
        connected = true
        onEvent(.connected)
      }

    // Speech barge-in
    case "input_audio_buffer.speech_started", "session.input_audio.speech_started":
      audio?.flushPlayback()
      onEvent(.speechStarted)

    // Assistant audio output (GA, Beta/DashScope, GPT Live WS)
    case "response.output_audio.delta", "response.audio.delta", "session.output_audio.delta":
      activeResponse = true
      let b64 = (event["delta"] as? String) ?? (event["audio"] as? String) ?? ""
      if let pcm = Data(base64Encoded: b64), !pcm.isEmpty {
        audio?.enqueueOutputPCM16(pcm)
      }

    // Assistant transcript output (GA, Beta/DashScope, GPT Live WS)
    case "response.output_audio_transcript.delta", "response.audio_transcript.delta",
      "response.output_text.delta", "response.text.delta", "session.output_transcript.delta":
      activeResponse = true
      let delta = (event["delta"] as? String) ?? (event["text"] as? String) ?? ""
      if !delta.isEmpty {
        assistantBuffer += delta
        onEvent(.assistantTranscript(text: delta, final: false))
      }

    case "response.output_audio_transcript.done", "response.audio_transcript.done",
      "response.output_text.done", "session.output_transcript.done":
      let finalText = (event["transcript"] as? String) ?? (event["text"] as? String) ?? ""
      if assistantBuffer.isEmpty && !finalText.isEmpty {
        onEvent(.assistantTranscript(text: finalText, final: true))
      } else if !assistantBuffer.isEmpty {
        onEvent(.assistantTranscript(text: "", final: true))
      }
      assistantBuffer = ""

    // User speech transcription
    case "conversation.item.input_audio_transcription.delta", "session.input_transcript.delta":
      let delta = (event["delta"] as? String) ?? (event["text"] as? String) ?? ""
      if !delta.isEmpty {
        userBuffer += delta
        onEvent(.userTranscript(text: delta, final: false))
      }

    case "conversation.item.input_audio_transcription.completed",
      "session.input_transcript.done":
      let transcript = (event["transcript"] as? String) ?? (event["text"] as? String) ?? ""
      let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
      if userBuffer.isEmpty && !clean.isEmpty {
        onEvent(.userTranscript(text: clean, final: true))
      } else {
        onEvent(.userTranscript(text: "", final: true))
      }
      userBuffer = ""

    // GPT Live WS native delegation
    case "session.delegation.created":
      let id = (event["delegation_id"] as? String) ?? (event["id"] as? String) ?? UUID().uuidString
      let summary = (event["summary"] as? String) ?? (event["request"] as? String) ?? ""
      onEvent(.nativeDelegation(id: id, summary: summary))

    // Function calling (OpenAI Realtime / OpenRouter Qwen3.8 Omni / DashScope / Muse)
    case "response.output_item.added":
      if let item = event["item"] as? Object, item["type"] as? String == "function_call",
        let callId = item["call_id"] as? String, let name = item["name"] as? String
      {
        pendingToolResponses[callId] = (name: name, arguments: "")
      }

    case "response.function_call_arguments.delta":
      if let callId = event["call_id"] as? String, let delta = event["delta"] as? String,
        var entry = pendingToolResponses[callId]
      {
        entry.arguments += delta
        pendingToolResponses[callId] = entry
      }

    case "response.function_call_arguments.done":
      let callId = (event["call_id"] as? String) ?? UUID().uuidString
      let name = (event["name"] as? String) ?? pendingToolResponses[callId]?.name ?? ""
      let rawArgs = (event["arguments"] as? String) ?? pendingToolResponses[callId]?.arguments ?? "{}"
      pendingToolResponses.removeValue(forKey: callId)
      let parsed =
        (rawArgs.data(using: .utf8)
          .flatMap { try? JSONSerialization.jsonObject(with: $0) as? Object }) ?? [:]
      if !name.isEmpty {
        onEvent(.toolCall(id: callId, name: name, arguments: parsed))
      }

    case "response.output_item.done":
      if let item = event["item"] as? Object {
        let itemType = item["type"] as? String ?? ""
        if itemType == "delegation_call" {
          let id = (item["call_id"] as? String) ?? (item["id"] as? String) ?? UUID().uuidString
          let req = (item["request"] as? String) ?? (item["arguments"] as? String) ?? ""
          onEvent(.nativeDelegation(id: id, summary: req))
        } else if itemType == "function_call",
          let callId = item["call_id"] as? String,
          let name = item["name"] as? String,
          pendingToolResponses[callId] != nil
        {
          // Fallback if provider emitted output_item.done without function_call_arguments.done.
          let rawArgs = (item["arguments"] as? String) ?? pendingToolResponses[callId]?.arguments ?? "{}"
          pendingToolResponses.removeValue(forKey: callId)
          let parsed =
            (rawArgs.data(using: .utf8)
              .flatMap { try? JSONSerialization.jsonObject(with: $0) as? Object }) ?? [:]
          onEvent(.toolCall(id: callId, name: name, arguments: parsed))
        }
      }

    case "response.done", "session.response.done":
      activeResponse = false
      assistantBuffer = ""
      onEvent(.responseDone)

    case "error":
      let errObj = event["error"] as? Object
      let msg =
        (errObj?["message"] as? String) ?? (event["message"] as? String) ?? "实时语音服务返回错误"
      let code = (errObj?["code"] as? String) ?? ""
      // Fatal session setup/auth errors close the call; transient warnings surface as issue.
      if !connected || ["invalid_api_key", "authentication_error", "model_not_found", "unsupported_option"]
        .contains(code)
      {
        stop()
        onEvent(.closed(msg))
      } else {
        onEvent(.issue(msg))
      }

    default:
      break
    }
  }

  private func handleGeminiEvent(_ event: Object) {
    if event["setupComplete"] != nil {
      if !connected {
        connected = true
        onEvent(.connected)
      }
      return
    }
    if let err = event["error"] as? Object, let msg = err["message"] as? String {
      if !connected {
        stop()
        onEvent(.closed(msg))
      } else {
        onEvent(.issue(msg))
      }
      return
    }
    if let toolCall = event["toolCall"] as? Object,
      let calls = toolCall["functionCalls"] as? [Object]
    {
      for call in calls {
        let id = (call["id"] as? String) ?? UUID().uuidString
        let name = (call["name"] as? String) ?? ""
        let args = (call["args"] as? Object) ?? [:]
        if !name.isEmpty {
          onEvent(.toolCall(id: id, name: name, arguments: args))
        }
      }
    }
    if let server = event["serverContent"] as? Object {
      if server["interrupted"] as? Bool == true {
        audio?.flushPlayback()
        activeResponse = false
        onEvent(.speechStarted)
      }
      if let inputTrans = server["inputTranscription"] as? Object,
        let text = inputTrans["text"] as? String, !text.isEmpty
      {
        onEvent(.userTranscript(text: text, final: false))
      }
      if let outputTrans = server["outputTranscription"] as? Object,
        let text = outputTrans["text"] as? String, !text.isEmpty
      {
        activeResponse = true
        onEvent(.assistantTranscript(text: text, final: false))
      }
      if let modelTurn = server["modelTurn"] as? Object,
        let parts = modelTurn["parts"] as? [Object]
      {
        for part in parts {
          if let inline = part["inlineData"] as? Object,
            let b64 = inline["data"] as? String,
            let pcm = Data(base64Encoded: b64), !pcm.isEmpty
          {
            activeResponse = true
            audio?.enqueueOutputPCM16(pcm)
          }
        }
      }
      if server["turnComplete"] as? Bool == true {
        activeResponse = false
        turnCounter += 1
        onEvent(.responseDone)
      }
    }
  }

  // MARK: - Non-Destructive Connectivity Test

  @MainActor static func testProfile(
    _ profile: RealtimeProfile, apiKey: String, services: Services
  ) async throws -> Object {
    let start = ContinuousClock.now
    if profile.wireProtocol == .openaiLiveWebRTC {
      // Non-billable check: verify credentials against models endpoint.
      let models = try await services.discoverRealtimeModels(
        preset: profile.preset, endpoint: profile.endpoint, key: apiKey)
      let ms = Int(
        start.duration(to: .now).components.seconds * 1000
          + start.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)
      let target = profile.model.isEmpty ? "gpt-live-1.2" : profile.model
      let found = models.contains { ($0["id"] as? String) == target }
      return [
        "ok": true,
        "latencyMs": ms,
        "detail": found
          ? "凭据有效，已确认模型 \(target) 可用"
          : "凭据有效（共检测到 \(models.count) 个实时模型）",
      ]
    }

    // WebSocket handshake + session.update/setup verification without sending audio.
    let url = try buildWebSocketURL(profile: profile, apiKey: apiKey)
    var req = URLRequest(url: url, timeoutInterval: 12)
    if profile.wireProtocol != .geminiLiveWS && !apiKey.isEmpty {
      req.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
    }
    if profile.preset == .openrouter {
      req.setValue("https://github.com/gtoxlili/jarvis", forHTTPHeaderField: "HTTP-Referer")
      req.setValue("Jarvis", forHTTPHeaderField: "X-Title")
    }
    if profile.wireProtocol == .openaiRealtimeWS && resolvedDialect(for: profile) == .openaiBeta {
      req.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
    }

    let sess = URLSession(configuration: .ephemeral)
    defer { sess.invalidateAndCancel() }
    let task = sess.webSocketTask(with: req)
    task.resume()
    defer { task.cancel(with: .normalClosure, reason: nil) }

    let initPayload = buildSessionInitPayload(
      profile: profile, instructions: "Connection test.")
    let data = try JSONSerialization.data(
      withJSONObject: initPayload, options: [.sortedKeys, .withoutEscapingSlashes])
    guard let text = String(data: data, encoding: .utf8) else {
      throw Notice("无法序列化测试消息")
    }
    try await task.send(.string(text))

    // Read up to 3 messages to catch any immediate session.update rejection (e.g. invalid option/model).
    var confirmedEvent = ""
    for attempt in 0..<3 {
      let msg: URLSessionWebSocketTask.Message
      do {
        msg = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
          group.addTask { try await task.receive() }
          group.addTask {
            try await Task.sleep(for: .seconds(attempt == 0 ? 10 : 1.5))
            throw CancellationError()
          }
          let first = try await group.next()!
          group.cancelAll()
          return first
        }
      } catch is CancellationError {
        if !confirmedEvent.isEmpty { break }
        throw Notice("连接超时，未收到实时服务握手响应")
      }

      let rawData: Data?
      switch msg {
      case .string(let s): rawData = s.data(using: .utf8)
      case .data(let d): rawData = d
      @unknown default: rawData = nil
      }
      guard let rawData, let obj = try? JSONSerialization.jsonObject(with: rawData) as? Object else {
        continue
      }
      if let err = obj["error"] as? Object, let m = err["message"] as? String {
        throw Notice(m)
      }
      if obj["setupComplete"] != nil {
        confirmedEvent = "setupComplete"
        break
      }
      if let type = obj["type"] as? String {
        if type == "error" {
          let m = ((obj["error"] as? Object)?["message"] as? String) ?? "握手被拒绝"
          throw Notice(m)
        }
        if type == "session.updated" || type == "session.started" {
          confirmedEvent = type
          break
        }
        if type == "session.created" {
          confirmedEvent = type
          // Continue one more iteration to ensure our session.update isn't rejected!
        }
      }
    }

    let ms = Int(
      start.duration(to: .now).components.seconds * 1000
        + start.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)
    return [
      "ok": true,
      "latencyMs": ms,
      "detail": "实时 WebSocket 握手通过（\(confirmedEvent.isEmpty ? "已连接" : confirmedEvent)）",
    ]
  }
}
