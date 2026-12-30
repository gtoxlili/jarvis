import Foundation

// contract: Provider registry, environment sanitization, ACP & Pi wire drivers,
// and TurnAccess/AgentInbox routing with & without Decision model.
@MainActor func runAgentChecks() async throws {
  // 1. Built-in provider catalog covers all required Coding Agents cleanly with unique IDs.
  let ids = Set(AgentDescriptor.builtins.map(\.id))
  try expectEqual(ids.count, AgentDescriptor.builtins.count, "built-in provider IDs must be unique")
  for required in [
    "codex", "claude", "agy", "opencode", "omp", "pi", "gemini", "copilot", "cursor", "kimi",
    "qwen", "codebuddy", "trae", "qoder", "minimax",
  ] {
    try expect(ids.contains(required), "missing required provider \(required)")
  }

  // 2. Environment discovery strips parent Claude nesting vars & preserves loopback NO_PROXY.
  let tmpBin = FileManager.default.temporaryDirectory.appendingPathComponent(
    "jarvis-agent-test-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: tmpBin, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: tmpBin) }

  // Create a lightweight fake ACP v1 agent script to verify the full ACP driver end-to-end.
  let fakeACP = tmpBin.appendingPathComponent("fake-acp")
  let acpScript = """
    #!/usr/bin/env python3
    import json, sys

    for line in sys.stdin:
      line = line.strip()
      if not line:
        continue
      msg = json.loads(line)
      mid = msg.get("id")
      method = msg.get("method", "")
      params = msg.get("params", {})

      if method == "initialize":
        resp = {
          "jsonrpc": "2.0", "id": mid,
          "result": {
            "protocolVersion": 1,
            "agentCapabilities": {
              "loadSession": True,
              "promptCapabilities": {"steering": {"supported": True}}
            }
          }
        }
        print(json.dumps(resp), flush=True)
      elif method == "session/new":
        resp = {
          "jsonrpc": "2.0", "id": mid,
          "result": {
            "sessionId": "sess-acp-1",
            "models": {
              "currentModelId": "fake-pro",
              "availableModels": [{"modelId": "fake-pro", "name": "Fake Pro"}]
            }
          }
        }
        print(json.dumps(resp), flush=True)
      elif method == "session/prompt":
        prompt_text = "".join(b.get("text", "") for b in params.get("prompt", []))
        # Emit a permission request so we prove full-access mode auto-approves cleanly!
        print(json.dumps({
          "jsonrpc": "2.0", "id": 99,
          "method": "session/request_permission",
          "params": {
            "sessionId": "sess-acp-1",
            "toolCall": {"toolCallId": "tc-1", "title": "Read file", "kind": "read"},
            "options": [
              {"optionId": "allow_always", "kind": "allow_always", "name": "Allow"},
              {"optionId": "reject_once", "kind": "reject_once", "name": "Deny"}
            ]
          }
        }), flush=True)
        perm_reply = json.loads(sys.stdin.readline())
        chosen = perm_reply["result"]["outcome"]["optionId"]
        print(json.dumps({
          "jsonrpc": "2.0",
          "method": "session/update",
          "params": {
            "sessionId": "sess-acp-1",
            "update": {
              "sessionUpdate": "agent_message_chunk",
              "content": {"type": "text", "text": f"ACP_OK:{chosen}:{prompt_text.strip()}"}
            }
          }
        }), flush=True)
        print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}}), flush=True)
    """
  try acpScript.write(to: fakeACP, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeACP.path)

  let customCfg = CustomAgentConfig(
    id: "custom-fake-acp",
    title: "Fake ACP",
    command: fakeACP.path,
    args: [],
    env: [:],
    defaultPermissionMode: "full-access")
  let customDesc = AgentDescriptor.fromCustom(customCfg)
  let env = AgentEnvironment.discover(
    descriptors: [customDesc], binaryOverrides: [:])
  try expectEqual(env.paths[customDesc.id], fakeACP.path, "custom ACP executable resolved")
  try expect(env.variables["CLAUDECODE"] == nil, "CLAUDECODE stripped from child env")
  try expect(
    (env.variables["NO_PROXY"] ?? "").contains("127.0.0.1"),
    "NO_PROXY preserves loopback addresses")

  // Run a real turn through AgentSession -> AgentACP!
  let prof = AgentProfile(
    descriptor: customDesc, model: "", effort: "", permissionMode: "full-access")
  let turn = try AgentTurn(
    [
      "id": "t-acp-1",
      "room": "r-acp",
      "policy": "",
      "prompt": "hello-acp",
      "continuing": false,
    ],
    update: { _ in },
    restore: { "" })
  let session = try AgentSession(
    profile: prof, environment: env, turn: turn, workspace: tmpBin)
  let acpRes = try await session.ask(turn, judge: { _ in nil })
  let acpText = acpRes["text"] as? String ?? ""
  try expectEqual(acpText, "ACP_OK:allow_always:hello-acp", "ACP full turn + permission auto-approve")
  try expect(session.acpSupportsSteer, "ACP steering capability detected from handshake")
  session.close()

  // 3. Test Pi RPC driver end-to-end with a lightweight fake Pi JSONL RPC script.
  let fakePi = tmpBin.appendingPathComponent("fake-pi")
  let piScript = """
    #!/usr/bin/env python3
    import json, sys

    for line in sys.stdin:
      line = line.strip()
      if not line:
        continue
      msg = json.loads(line)
      t = msg.get("type", "")
      cid = msg.get("id")
      if t == "get_state":
        print(json.dumps({
          "type": "response", "id": cid, "command": "get_state", "success": True,
          "data": {"sessionId": "pi-sess-1", "model": {"provider": "openai", "id": "gpt-5"}}
        }), flush=True)
      elif t == "get_available_models":
        print(json.dumps({
          "type": "response", "id": cid, "command": "get_available_models", "success": True,
          "data": {"models": [{"provider": "openai", "id": "gpt-5", "name": "GPT-5"}]}
        }), flush=True)
      elif t == "prompt":
        prompt_text = msg.get("message", "")
        print(json.dumps({
          "type": "response", "id": cid, "command": "prompt", "success": True
        }), flush=True)
        print(json.dumps({
          "type": "message_update",
          "assistantMessageEvent": {"type": "text_delta", "delta": f"PI_OK:{prompt_text}"}
        }), flush=True)
        print(json.dumps({"type": "agent_end"}), flush=True)
    """
  try piScript.write(to: fakePi, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePi.path)

  let piDesc = AgentDescriptor.builtins.first { $0.id == "pi" }!
  let piEnv = AgentEnvironment.discover(
    descriptors: [piDesc], binaryOverrides: ["pi": fakePi.path])
  let piProf = AgentProfile(
    descriptor: piDesc, model: "", effort: "", permissionMode: "full-access")
  let piTurn = try AgentTurn(
    [
      "id": "t-pi-1",
      "room": "r-pi",
      "policy": "",
      "prompt": "hello-pi",
      "continuing": false,
    ],
    update: { _ in },
    restore: { "" })
  let piSession = try AgentSession(
    profile: piProf, environment: piEnv, turn: piTurn, workspace: tmpBin)
  let piRes = try await piSession.ask(piTurn, judge: { _ in nil })
  try expectEqual(piRes["text"] as? String ?? "", "PI_OK:hello-pi", "Pi JSONL RPC turn")
  piSession.close()

  // 4. TurnAccess + AgentInbox routing WITH Decision model vs WITHOUT Decision model.
  //    a) Without decision model: canAnswer keeps open requests answerable; route returns nil.
  let noJudgeAccess = TurnAccess(judge: { _ in nil })
  noJudgeAccess.hear(1, serial: 1, text: "分析提交", reply: "")
  try expect(noJudgeAccess.delegate(1), "first utterance delegates")
  noJudgeAccess.asked("req-1", for: 1)
  noJudgeAccess.hear(2, serial: 2, text: "顺便看看天气", reply: "")
  await noJudgeAccess.settle()
  try expect(noJudgeAccess.canAnswer("req-1"), "without decision model, pending request stays answerable")
  let nilPick = await noJudgeAccess.route(2)
  try expect(nilPick == nil, "without decision model, route returns nil")

  //    b) With decision model: separate task does NOT withdraw req-1 when keepRequests contains 1.
  let sepAccess = TurnAccess(judge: { state in
    DialogueState.Decision(
      relation: .separate,
      target: nil,
      recover: false,
      keepRequests: state.waiting)
  })
  sepAccess.hear(1, serial: 1, text: "分析提交", reply: "")
  try expect(sepAccess.delegate(1), "delegate 1")
  sepAccess.asked("req-1", for: 1)
  sepAccess.hear(2, serial: 2, text: "顺便看看明天天气", reply: "")
  await sepAccess.settle()
  try expect(sepAccess.canAnswer("req-1"), "independent task preserves original pending request")
  let sepDecision = await sepAccess.route(2)
  try expectEqual(sepDecision?.relation, .separate, "separate relation routed cleanly")
}
