import Foundation

// contract: Realtime protocol wire adapters (OpenRouter Qwen3.8 Omni, Alibaba DashScope,
// Google Gemini Live, Meta Muse, OpenAI GPT Live WS).
@MainActor func runRealtimeChecks() async throws {
  // 1. OpenRouter Qwen3.8 Omni Flash Realtime:
  //    - 16kHz input PCM
  //    - MUST OMIT audio.input.transcription when inputTranscription == "auto" (OpenRouter rejects non-null!)
  //    - Exposes non-blocking delegate_task / check_task_status / cancel_task tools
  let qwenProfile = RealtimeProfile(
    id: "rt-qwen",
    name: "OpenRouter Qwen",
    preset: .openrouter,
    wireProtocol: .openaiRealtimeWS,
    endpoint: "wss://openrouter.ai/api/alpha/realtime",
    model: "qwen/qwen3.8-omni-flash-realtime",
    voice: "Tina",
    language: "",
    inputSampleRate: 16000,
    outputSampleRate: 24000,
    vadMode: "server_vad",
    inputTranscription: "auto",
    schemaDialect: "auto",
    delegationMode: "auto")

  let qwenURL = try RealtimeSession.buildWebSocketURL(profile: qwenProfile, apiKey: "sk-or-test")
  try expect(
    qwenURL.absoluteString.contains("model=qwen/qwen3.8-omni-flash-realtime")
      || qwenURL.absoluteString.contains("model=qwen%2Fqwen3.8-omni-flash-realtime"),
    "OpenRouter WS URL must include model query param: \(qwenURL.absoluteString)")
  try expect(!qwenURL.absoluteString.contains("sk-or-test"), "OpenRouter API key must stay in headers, not URL")

  let qwenInit = RealtimeSession.buildSessionInitPayload(profile: qwenProfile, instructions: "Test")
  try expectEqual(qwenInit["type"] as? String, "session.update")
  let qwenSess = qwenInit["session"] as? Object
  try expectEqual(qwenSess?["type"] as? String, "realtime")
  let qwenAudio = qwenSess?["audio"] as? Object
  let qwenInput = qwenAudio?["input"] as? Object
  try expect(qwenInput?["transcription"] == nil, "OpenRouter Qwen MUST omit audio.input.transcription")
  try expectEqual((qwenInput?["format"] as? Object)?["rate"] as? Int, 16000)
  let qwenTools = qwenSess?["tools"] as? [Object] ?? []
  let toolNames = Set(qwenTools.compactMap { $0["name"] as? String })
  try expectEqual(toolNames, Set(["delegate_task", "check_task_status", "cancel_task"]))

  // 2. Alibaba DashScope direct Qwen Omni uses dashscope schema (modalities + pcm16 + qwen3-asr-flash-realtime).
  let dashProfile = RealtimeProfile(
    id: "rt-dash",
    name: "DashScope Qwen",
    preset: .dashscope,
    wireProtocol: .openaiRealtimeWS,
    endpoint: "wss://dashscope.aliyuncs.com/api-ws/v1/realtime",
    model: "qwen3.8-omni-flash-realtime",
    voice: "Cherry",
    language: "",
    inputSampleRate: 16000,
    outputSampleRate: 24000,
    vadMode: "server_vad",
    inputTranscription: "auto",
    schemaDialect: "auto",
    delegationMode: "auto")
  let dashInit = RealtimeSession.buildSessionInitPayload(profile: dashProfile, instructions: "Test")
  let dashSess = dashInit["session"] as? Object
  try expectEqual(dashSess?["input_audio_format"] as? String, "pcm16")
  try expectEqual(
    (dashSess?["input_audio_transcription"] as? Object)?["model"] as? String,
    "qwen3-asr-flash-realtime")

  // 3. Google Gemini Live direct uses BidiGenerateContent + setup payload with functionDeclarations.
  let geminiProfile = RealtimeProfile(
    id: "rt-gem",
    name: "Gemini Live",
    preset: .geminiLive,
    wireProtocol: .geminiLiveWS,
    endpoint: "",
    model: "gemini-2.5-flash-native-audio-preview-12-2025",
    voice: "Puck",
    language: "",
    inputSampleRate: 16000,
    outputSampleRate: 24000,
    vadMode: "server_vad",
    inputTranscription: "auto",
    schemaDialect: "auto",
    delegationMode: "auto")
  let geminiURL = try RealtimeSession.buildWebSocketURL(profile: geminiProfile, apiKey: "AIzaTest")
  try expect(geminiURL.absoluteString.contains("key=AIzaTest"), "Gemini WS uses query key")
  let geminiInit = RealtimeSession.buildSessionInitPayload(profile: geminiProfile, instructions: "Test")
  let setup = geminiInit["setup"] as? Object
  try expectEqual(setup?["model"] as? String, "models/gemini-2.5-flash-native-audio-preview-12-2025")

  // 4. Meta Muse via OpenRouter uses native delegation instead of function tools.
  let museProfile = RealtimeProfile(
    id: "rt-muse",
    name: "Muse",
    preset: .openrouter,
    wireProtocol: .openaiRealtimeWS,
    endpoint: "wss://openrouter.ai/api/alpha/realtime",
    model: "meta/muse-realtime-voice-1.0",
    voice: "",
    language: "",
    inputSampleRate: 24000,
    outputSampleRate: 24000,
    vadMode: "server_vad",
    inputTranscription: "auto",
    schemaDialect: "auto",
    delegationMode: "auto")
  let museInit = RealtimeSession.buildSessionInitPayload(profile: museProfile, instructions: "Test")
  let museSess = museInit["session"] as? Object
  try expectEqual((museSess?["delegation"] as? Object)?["type"] as? String, "client")
  try expect(museSess?["tools"] == nil, "Muse native delegation should not inject duplicate function tools")

  // 5. Inbound event adapter handles GA, Beta/DashScope, function calls, and Gemini Live events.
  var seenEvents = [String]()
  let rt = RealtimeSession(profile: qwenProfile, apiKey: "", instructions: "Test") { ev in
    switch ev {
    case .connected: seenEvents.append("connected")
    case .speechStarted: seenEvents.append("speechStarted")
    case .assistantTranscript(let text, let final): seenEvents.append("out:\(text):\(final)")
    case .userTranscript(let text, let final): seenEvents.append("in:\(text):\(final)")
    case .toolCall(let id, let name, let args):
      seenEvents.append("tool:\(id):\(name):\(args["request"] as? String ?? "")")
    case .responseDone: seenEvents.append("done")
    default: break
    }
  }
  rt.handleInbound(["type": "session.created"])
  rt.handleInbound(["type": "input_audio_buffer.speech_started"])
  rt.handleInbound(["type": "response.output_audio_transcript.delta", "delta": "好的"])
  rt.handleInbound(["type": "response.audio_transcript.delta", "delta": "，马上处理"])
  rt.handleInbound([
    "type": "response.function_call_arguments.done",
    "call_id": "call-1",
    "name": "delegate_task",
    "arguments": "{\"request\":\"检查 git status\"}",
  ])
  rt.handleInbound(["type": "response.done"])
  try expect(seenEvents.contains("connected"), "session.created marks connected")
  try expect(seenEvents.contains("speechStarted"), "speech_started emitted")
  try expect(seenEvents.contains("out:好的:false"), "GA transcript delta parsed")
  try expect(seenEvents.contains("out:，马上处理:false"), "Beta/DashScope transcript delta parsed")
  try expect(seenEvents.contains("tool:call-1:delegate_task:检查 git status"), "function call parsed")
  try expect(seenEvents.contains("done"), "response.done emitted")

  // Gemini inbound adapter
  var gemEvents = [String]()
  let gemRT = RealtimeSession(profile: geminiProfile, apiKey: "", instructions: "Test") { ev in
    switch ev {
    case .connected: gemEvents.append("connected")
    case .toolCall(let id, let name, let args):
      gemEvents.append("tool:\(id):\(name):\(args["scope"] as? String ?? "")")
    case .assistantTranscript(let t, _): gemEvents.append("out:\(t)")
    case .speechStarted: gemEvents.append("interrupted")
    default: break
    }
  }
  gemRT.handleInbound(["setupComplete": [:] as Object])
  gemRT.handleInbound([
    "toolCall": ["functionCalls": [["id": "g1", "name": "cancel_task", "args": ["scope": "queued"]]]]
  ])
  gemRT.handleInbound([
    "serverContent": [
      "interrupted": true,
      "outputTranscription": ["text": "已取消排队任务"],
    ]
  ])
  try expect(gemEvents.contains("connected"), "Gemini setupComplete")
  try expect(gemEvents.contains("tool:g1:cancel_task:queued"), "Gemini toolCall")
  try expect(gemEvents.contains("interrupted"), "Gemini barge-in interrupted")
  try expect(gemEvents.contains("out:已取消排队任务"), "Gemini outputTranscription")
}
