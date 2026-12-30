import Foundation

// Pi JSONL RPC driver (`pi --mode rpc --approve`), adapted from Paseo's PiCliRuntime.
extension AgentSession {
  func piArguments(catalogOnly: Bool) -> [String] {
    var args = ["--mode", "rpc"]
    if profile.isFullAccess { args.append("--approve") }
    if catalogOnly || voice != nil {
      args.append("--no-session")
    } else if let resumeID, !resumeID.isEmpty {
      args += ["--session", resumeID]
    }
    return args
  }

  private func piRequest(_ command: Object) async throws -> Object {
    sequence += 1
    let reqID = "pi-\(sequence)"
    var payload = command
    payload["id"] = reqID
    try line.write(payload)
    while true {
      let row = try await line.next()
      if row["type"] as? String == "extension_ui_request" {
        try handlePiUIRequest(row)
        continue
      }
      guard row["type"] as? String == "response", row["id"] as? String == reqID else { continue }
      guard row["success"] as? Bool == true else {
        throw failure(row["error"])
      }
      return row["data"] as? Object ?? [:]
    }
  }

  func startPi() async throws {
    let state = try await piRequest(["type": "get_state"])
    if let file = state["sessionFile"] as? String, !file.isEmpty {
      sessionID = file
      resumable = voice == nil
      resumed = resumeID != nil
    } else if let sid = state["sessionId"] as? String {
      sessionID = sid
    }
    if let currentModel = state["model"] as? Object,
      let mid = currentModel["id"] as? String
    {
      let prov = currentModel["provider"] as? String ?? ""
      model = prov.isEmpty ? mid : "\(prov)/\(mid)"
    }
    if !profile.model.isEmpty {
      let parts = profile.model.split(separator: "/", maxSplits: 1).map(String.init)
      if parts.count == 2 {
        _ = try? await piRequest(["type": "set_model", "provider": parts[0], "modelId": parts[1]])
        model = profile.model
      }
    }
    if !profile.effort.isEmpty {
      let level = profile.effort == "none" ? "off" : profile.effort
      _ = try? await piRequest(["type": "set_thinking_level", "level": level])
    }
  }

  func piCatalog() async throws -> Object {
    let state = try await piRequest(["type": "get_state"])
    let data = try await piRequest(["type": "get_available_models"])
    let rawModels = data["models"] as? [Object] ?? []
    let standardEfforts = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]
    let models: [Object] = rawModels.compactMap { row in
      guard let id = row["id"] as? String else { return nil }
      let prov = row["provider"] as? String ?? ""
      let fullID = prov.isEmpty ? id : "\(prov)/\(id)"
      let title = (row["name"] as? String).map { prov.isEmpty ? $0 : "\(prov) / \($0)" } ?? fullID
      let reasoning = row["reasoning"] as? Bool ?? false
      return ["id": fullID, "title": title, "efforts": reasoning ? standardEfforts : []]
    }
    var preferred = ""
    if let cur = state["model"] as? Object, let mid = cur["id"] as? String {
      let prov = cur["provider"] as? String ?? ""
      preferred = prov.isEmpty ? mid : "\(prov)/\(mid)"
    }
    return ["models": models, "preferred": preferred, "efforts": standardEfforts]
  }

  private func handlePiUIRequest(_ row: Object) throws {
    guard let id = row["id"] as? String else { return }
    let send: (Object) throws -> Void = { [weak self] payload in
      var out = payload
      out["type"] = "extension_ui_response"
      out["id"] = id
      try self?.line.write(out)
    }
    let method = row["method"] as? String ?? ""
    if profile.isFullAccess && method == "confirm" {
      try send(["confirmed": true])
      return
    }
    let title = (row["title"] as? String) ?? (row["message"] as? String) ?? "Pi 请求确认"
    let details = (row["message"] as? String) ?? ""
    if method == "confirm" {
      try askUser(id, title: title, details: details, confirm: "允许") { answer in
        try send(answer == nil ? ["cancelled": true] : ["confirmed": true])
      }
    } else if method == "select", let options = row["options"] as? [Any] {
      let items: [Object] = options.compactMap { opt in
        if let str = opt as? String { return ["const": str, "title": str] }
        if let obj = opt as? Object, let val = (obj["value"] as? String) ?? (obj["label"] as? String) {
          return ["const": val, "title": obj["label"] as? String ?? val]
        }
        return nil
      }
      let field: Object = [
        "id": "choice", "label": title, "required": true,
        "spec": ["type": "string", "oneOf": items] as Object,
      ]
      try askUser(id, title: "Pi 想问你", details: details, confirm: "回复", fields: [field]) { answer in
        if let val = answer?["choice"] as? String {
          try send(["value": val])
        } else {
          try send(["cancelled": true])
        }
      }
    } else if method == "input" {
      let field: Object = ["id": "value", "label": title, "required": true]
      try askUser(id, title: "Pi 想问你", details: details, confirm: "提交", fields: [field]) { answer in
        if let val = answer?["value"] as? String {
          try send(["value": val])
        } else {
          try send(["cancelled": true])
        }
      }
    } else {
      try send(["cancelled": true])
    }
  }

  func steerPi(_ prompt: String) throws {
    sequence += 1
    try line.write(["id": "pi-\(sequence)", "type": "steer", "message": prompt])
  }

  func piTurn(_ prompt: String) async throws -> String {
    sequence += 1
    let promptID = "pi-\(sequence)"
    try line.write([
      "id": promptID,
      "type": "prompt",
      "message": prompt,
      "streamingBehavior": "followUp",
    ])
    var answer = ""
    while true {
      let row = try await line.next()
      switch row["type"] as? String {
      case "response":
        if row["id"] as? String == promptID, row["success"] as? Bool == false {
          throw failure(row["error"])
        }
      case "extension_ui_request":
        try handlePiUIRequest(row)
      case "message_update":
        guard let ev = row["assistantMessageEvent"] as? Object else { continue }
        if ev["type"] as? String == "text_delta", let delta = ev["delta"] as? String {
          try progress(delta)
          answer += delta
        }
      case "tool_execution_start":
        try checkpoint()
        answer = ""
        if let id = row["toolCallId"] as? String, let name = row["toolName"] as? String {
          let args = row["args"] as? Object ?? [:]
          let kind: String =
            name.lowercased().contains("bash") || name.lowercased().contains("exec")
            ? "command"
            : name.lowercased().contains("read") ? "read"
            : name.lowercased().contains("edit") || name.lowercased().contains("write") ? "file"
            : "tool"
          let title = (args["command"] as? String) ?? (args["path"] as? String) ?? name
          activity(id, kind, title, input: Self.describe(args), file: args["path"] as? String)
        }
      case "tool_execution_update":
        if let id = row["toolCallId"] as? String,
          let text = Self.content(row["partialResult"])
        {
          activity(id, note: text)
        }
      case "tool_execution_end":
        if let id = row["toolCallId"] as? String {
          let failed = row["isError"] as? Bool == true
          activity(
            id, state: failed ? "failed" : "done", output: Self.content(row["result"]))
        }
      case "message_end":
        if let msg = row["message"] as? Object, msg["role"] as? String == "assistant",
          let blocks = msg["content"] as? [Object]
        {
          let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined()
          if !text.isEmpty { answer = text }
          if let err = msg["errorMessage"] as? String, !err.isEmpty {
            throw failure(err)
          }
        }
      case "agent_end":
        if row["willRetry"] as? Bool == true { continue }
        if sessionID.isEmpty, let state = try? await piRequest(["type": "get_state"]),
          let file = state["sessionFile"] as? String, !file.isEmpty
        {
          sessionID = file
          resumable = voice == nil
        }
        return answer
      default: break
      }
    }
  }
}
