import Foundation

extension AgentSession {
  func claudeArguments(catalogOnly: Bool) -> [String] {
    var args = [
      "-p", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json",
      "--include-partial-messages", "--prompt-suggestions", "false",
    ]
    if catalogOnly {
      args += [
        "--no-session-persistence", "--permission-mode", "default",
      ]
      return args
    }
    let mode = profile.effectivePermissionMode
    args += ["--permission-mode", mode]
    if mode == "bypassPermissions" {
      args.append("--allow-dangerously-skip-permissions")
    }
    args += ["--permission-prompts", "host", "--permission-prompt-tool", "stdio"]
    args.append("--replay-user-messages")
    if let resumeID { args += ["--resume", resumeID] }
    if voice != nil { args.append("--no-session-persistence") }
    if !profile.model.isEmpty { args += ["--model", profile.model] }
    if !profile.effort.isEmpty { args += ["--effort", profile.effort] }
    return args
  }

  func startClaude(policy: String?) async throws -> Object {
    var request: Object = ["subtype": "initialize"]
    if let policy, !policy.isEmpty {
      request["appendSystemPrompt"] = policy
    }
    try line.write(["type": "control_request", "request_id": "init", "request": request])
    while true {
      let row = try await claudeMessage()
      guard let reply = row["response"] as? Object, reply["request_id"] as? String == "init" else {
        continue
      }
      guard reply["subtype"] as? String == "success", let data = reply["response"] as? Object else {
        throw failure(reply["error"])
      }
      if let resumeID {
        sessionID = resumeID
        resumed = true
      }
      let options = data["models"] as? [Object] ?? []
      let list = options.compactMap { option -> Object? in
        guard let id = option["value"] as? String, id != "default" else { return nil }
        return [
          "id": id, "title": option["displayName"] as? String ?? id,
          "efforts": option["supportedEffortLevels"] as? [String] ?? [],
        ]
      }
      let preferred = options.first { $0["value"] as? String == "default" }
      return [
        "models": list,
        "preferred": preferred?["resolvedModel"] as? String ?? "",
        "efforts": preferred?["supportedEffortLevels"] as? [String] ?? [],
      ]
    }
  }

  private func claudePermission(
    _ id: String, _ request: Object, _ send: @escaping (Object) throws -> Void
  ) throws {
    guard let name = request["tool_name"] as? String, let input = request["input"] as? Object else {
      try send(["behavior": "deny", "message": "请求参数不完整"])
      return
    }
    // In Bypass mode, auto-allow routine safety/workingDir checks while preserving
    // explicit user questions, matched ask rules, and org ceilings (per Paseo).
    if profile.isFullAccess, connected, canAnswer(id), name != "AskUserQuestion",
      name != "ExitPlanMode",
      request["requires_user_interaction"] as? Bool != true,
      request["auto_mode_unchecked"] as? Bool != true,
      request["matched_ask_rule"] == nil,
      let reason = request["decision_reason_type"] as? String,
      ["safetyCheck", "workingDir", "mode", "classifier", "asyncAgent"].contains(reason),
      !["outside_reads_blocked", "org_ask_ceiling"].contains(
        request["decision_reason_code"] as? String ?? "")
    {
      var response: Object = ["behavior": "allow", "updatedInput": input]
      response["toolUseID"] = request["tool_use_id"] as? String
      try send(response)
      return
    }
    let questions = name == "AskUserQuestion" ? input["questions"] as? [Object] : nil
    let fields: [Object] = (questions ?? []).compactMap { q in
      guard let question = q["question"] as? String else { return nil }
      return [
        "id": question, "label": question, "options": q["options"] as? [Object] ?? [],
        "multiple": q["multiSelect"] as? Bool ?? false, "other": true, "required": true,
      ]
    }
    let details = [
      request["decision_reason"] as? String, request["blocked_path"] as? String,
      fields.isEmpty ? Self.describe(input) : nil,
    ].compactMap { $0 }.joined(separator: "\n")
    try askUser(
      id, title: fields.isEmpty ? "允许 Claude 使用 \(name)？" : "Claude 想问你",
      details: details, confirm: fields.isEmpty ? "允许这次" : "回复", fields: fields
    ) { answers in
      guard let answers else {
        try send(["behavior": "deny", "message": "用户未授权这次调用"])
        return
      }
      var result: Object = ["behavior": "allow"]
      if !fields.isEmpty {
        var updated = input
        updated["answers"] = answers.mapValues {
          ($0 as? [String])?.joined(separator: ", ") ?? ($0 as? String ?? "")
        }
        result["updatedInput"] = updated
      }
      try send(result)
    }
  }

  private func claudeMessage() async throws -> Object {
    while true {
      let row = try await line.next()
      if row["type"] as? String == "control_cancel_request" {
        withdraw(row["request_id"])
        continue
      }
      guard row["type"] as? String == "control_request" else { return row }
      guard let id = row["request_id"] as? String, let request = row["request"] as? Object else {
        throw Notice("Claude Code 控制消息不完整")
      }
      let send: (Object) throws -> Void = { [weak self] result in
        try self?.line.write([
          "type": "control_response",
          "response": ["subtype": "success", "request_id": id, "response": result],
        ])
      }
      switch request["subtype"] as? String {
      case "can_use_tool": try claudePermission(id, request, send)
      case "elicitation":
        try elicit(
          id, server: request["mcp_server_name"] as? String ?? "工具请求", params: request, send: send)
      default:
        try line.write([
          "type": "control_response",
          "response": ["request_id": id, "subtype": "error", "error": "Unsupported request"],
        ])
      }
    }
  }

  func sendClaude(_ prompt: String) throws {
    let id = UUID().uuidString.lowercased()
    claudeInputs.insert(id)
    let message: Object = [
      "type": "user", "message": ["role": "user", "content": prompt],
      "parent_tool_use_id": NSNull(), "session_id": sessionID, "uuid": id,
    ]
    try line.write(message)
  }

  func claudeTurn(_ prompt: String) async throws -> String {
    try sendClaude(prompt)
    while true {
      let row = try await claudeMessage()
      switch row["type"] as? String {
      case "system" where row["subtype"] as? String == "init":
        guard let sid = row["session_id"] as? String, sessionID.isEmpty || sid == sessionID
        else { throw Notice("Claude Code 会话不匹配") }
        model = row["model"] as? String ?? ""
        sessionID = sid
        resumable = voice == nil
        current?.update(["model": model])
      case "user" where row["isReplay"] as? Bool == true:
        if let id = row["uuid"] as? String { claudeInputs.remove(id) }
        lastActivity = .now
      case "stream_event":
        guard let event = row["event"] as? Object, row["parent_tool_use_id"] as? String == nil
        else { continue }
        if event["type"] as? String == "message_start" { try checkpoint() }
        if let delta = event["delta"] as? Object, delta["type"] as? String == "text_delta",
          let text = delta["text"] as? String
        {
          try progress(text)
        }
      case "assistant", "user":
        guard let message = row["message"] as? Object,
          let content = message["content"] as? [Object]
        else { continue }
        for block in content {
          if block["type"] as? String == "tool_use", let id = block["id"] as? String,
            let tool = block["name"] as? String
          {
            if row["parent_tool_use_id"] as? String == nil { try checkpoint() }
            let args = block["input"] as? Object ?? [:]
            let file = args["file_path"] as? String
            let kind: String
            switch tool {
            case "Bash": kind = "command"
            case "Write", "Edit", "MultiEdit", "NotebookEdit": kind = "file"
            case "Read": kind = "read"
            case "Grep", "Glob", "WebFetch", "WebSearch": kind = "search"
            default: kind = "tool"
            }
            let title =
              args["command"] as? String ?? file.map { ($0 as NSString).lastPathComponent }
              ?? args["query"] as? String ?? args["pattern"] as? String ?? tool
            activity(id, kind, title, input: Self.describe(args), file: file)
          } else if block["type"] as? String == "tool_result",
            let id = block["tool_use_id"] as? String
          {
            activity(
              id, state: block["is_error"] as? Bool == true ? "failed" : "done",
              output: Self.content(block["content"]))
          }
        }
      case "tool_progress":
        if let id = row["tool_use_id"] as? String {
          activity(id, note: row["description"] as? String)
        }
      case "tool_denied":
        if let id = row["tool_use_id"] as? String {
          activity(id, nil, row["tool_name"] as? String, state: "denied")
        }
      case "result":
        guard row["is_error"] as? Bool == false, row["subtype"] as? String == "success",
          let reply = row["result"] as? String, !sessionID.isEmpty,
          row["session_id"] as? String == sessionID
        else { throw failure(row["result"] ?? row["errors"]) }
        if !claudeInputs.isEmpty { continue }
        return reply
      default: break
      }
    }
  }
}
