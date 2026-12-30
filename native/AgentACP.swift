import Foundation

// Universal Agent Client Protocol (ACP v1) driver.
// Supports Antigravity, OpenCode, Oh My Pi, Gemini CLI, GitHub Copilot CLI,
// Cursor Agent, Kimi Code, Qwen Code, CodeBuddy, TRAE CLI, Qoder, MiniMax Code,
// Kiro CLI, Goose, Cline, and any user-registered Custom ACP agent.
// Provider-specific catalog & mode adaptations follow Paseo's ACP reference logic.
extension AgentSession {
  func startACP(catalogModel: String = "") async throws -> Object {
    let quirk = profile.descriptor.acpQuirk
    var clientCaps: Object = [:]
    if quirk == .cursor {
      clientCaps["_meta"] = ["parameterizedModelPicker": true]
    }
    let capabilities = try await request(
      "initialize",
      [
        "protocolVersion": 1,
        "clientCapabilities": clientCaps,
        "clientInfo": ["name": "jarvis", "title": "Jarvis", "version": Self.clientVersion],
      ])
    guard capabilities["protocolVersion"] as? Int == 1 else {
      throw Notice("\(profile.descriptor.title) 返回了不兼容的协议版本")
    }
    if quirk == .antigravity, let info = capabilities["agentInfo"] as? Object,
      let version = info["version"] as? String,
      version.compare("1.6.4", options: .numeric) == .orderedAscending
    {
      throw Notice("请将 agy 更新至 1.6.4 或更高版本")
    }

    let agentCaps = capabilities["agentCapabilities"] as? Object
    let meta = capabilities["_meta"] as? Object
    let capMeta = agentCaps?["_meta"] as? Object
    let promptCaps = agentCaps?["promptCapabilities"] as? Object
    acpSupportsSteer =
      ((meta?["steering"] as? Object)?["supported"] as? Bool == true)
      || ((capMeta?["steering"] as? Object)?["supported"] as? Bool == true)
      || ((promptCaps?["steering"] as? Object)?["supported"] as? Bool == true)
    resumable = voice == nil && agentCaps?["loadSession"] as? Bool == true

    var params: Object = ["cwd": directory.path, "mcpServers": [Object]()]
    if resumable, let resumeID {
      params["sessionId"] = resumeID
      resumed = true
    }
    let reply = try await request(resumed ? "session/load" : "session/new", params)
    guard let id = resumed ? resumeID : reply["sessionId"] as? String, !id.isEmpty else {
      throw Notice("未取得 \(profile.descriptor.title) 会话")
    }
    sessionID = id
    acpConfigOptions = reply["configOptions"] as? [Object] ?? []
    acpAvailableModes = (reply["modes"] as? Object)?["availableModes"] as? [Object] ?? []
    acpSessionModelState = reply["models"] as? Object

    let isRunningSession = current != nil || voice != nil
    if isRunningSession {
      try await applyACPSettings()
      model = currentACPModelID()
      return [:]
    }
    return try await discoverACPCatalog(requestedModel: catalogModel)
  }

  private func acpOption(category: String, fallbackID: String? = nil) -> Object? {
    if let byCategory = acpConfigOptions.first(where: { $0["category"] as? String == category }) {
      return byCategory
    }
    if let fallbackID {
      return acpConfigOptions.first { $0["id"] as? String == fallbackID }
    }
    return nil
  }

  private func flattenSelectOptions(_ raw: Any?) -> [Object] {
    guard let list = raw as? [Object] else { return [] }
    var out = [Object]()
    for entry in list {
      if entry["value"] is String {
        out.append(entry)
      } else if let group = entry["options"] as? [Object] {
        out.append(contentsOf: group)
      }
    }
    return out
  }

  private func currentACPModelID() -> String {
    if let val = acpOption(category: "model", fallbackID: "model")?["currentValue"] as? String,
      !val.isEmpty
    {
      return val
    }
    if let val = acpSessionModelState?["currentModelId"] as? String, !val.isEmpty {
      return val
    }
    return profile.model
  }

  private func setACPConfig(id: String, value: String) async throws {
    let response = try await request(
      "session/set_config_option", ["sessionId": sessionID, "configId": id, "value": value])
    if let updated = response["configOptions"] as? [Object] {
      acpConfigOptions = updated
    }
  }

  private func applyACPSettings() async throws {
    let quirk = profile.descriptor.acpQuirk
    let mode = profile.effectivePermissionMode

    // Copilot: map synthetic "allow-all" mode to Agent mode + allow_all=on config option (per Paseo).
    if quirk == .copilot {
      let agentMode = "https://agentclientprotocol.com/protocol/session-modes#agent"
      if mode == "allow-all" {
        _ = try? await request("session/set_mode", ["sessionId": sessionID, "modeId": agentMode])
        _ = try? await setACPConfig(id: "allow_all", value: "on")
      } else {
        _ = try? await setACPConfig(id: "allow_all", value: "off")
        if !mode.isEmpty {
          _ = try? await request("session/set_mode", ["sessionId": sessionID, "modeId": mode])
        }
      }
    } else if quirk == .antigravity {
      if let modeOpt = acpOption(category: "mode", fallbackID: "mode"),
        let configId = modeOpt["id"] as? String,
        modeOpt["currentValue"] as? String != "default"
      {
        _ = try? await setACPConfig(id: configId, value: "default")
      }
    } else if !mode.isEmpty && mode != "full-access" && mode != "ask" {
      if acpAvailableModes.contains(where: { $0["id"] as? String == mode }) {
        _ = try? await request("session/set_mode", ["sessionId": sessionID, "modeId": mode])
      } else if let modeOpt = acpOption(category: "mode", fallbackID: "mode"),
        let configId = modeOpt["id"] as? String,
        flattenSelectOptions(modeOpt["options"]).contains(where: { $0["value"] as? String == mode })
      {
        _ = try? await setACPConfig(id: configId, value: mode)
      }
    }

    // Apply model if selected (or explicitly on Copilot so it doesn't drift).
    let targetModel = !profile.model.isEmpty ? profile.model : (quirk == .copilot ? currentACPModelID() : "")
    if !targetModel.isEmpty {
      if let modelOpt = acpOption(category: "model", fallbackID: "model"),
        let configId = modelOpt["id"] as? String
      {
        if modelOpt["currentValue"] as? String != targetModel || quirk == .copilot {
          try await setACPConfig(id: configId, value: targetModel)
        }
      } else if acpSessionModelState != nil {
        _ = try? await request(
          "session/set_model", ["sessionId": sessionID, "modelId": targetModel])
      }
    }

    // Apply reasoning effort / thought_level if supported and selected.
    if !profile.effort.isEmpty,
      let thoughtOpt = acpOption(category: "thought_level", fallbackID: "thought_level"),
      let configId = thoughtOpt["id"] as? String,
      thoughtOpt["currentValue"] as? String != profile.effort
    {
      _ = try? await setACPConfig(id: configId, value: profile.effort)
    }
  }

  private func discoverACPCatalog(requestedModel: String) async throws -> Object {
    let quirk = profile.descriptor.acpQuirk

    // Cursor read-only model catalog extension (avoids persisting CLI preference on probe).
    if quirk == .cursor,
      let cursorReply = try? await request("cursor/list_available_models", [:]),
      let rows = cursorReply["models"] as? [Object], !rows.isEmpty
    {
      let current = currentACPModelID()
      let models: [Object] = rows.compactMap { row in
        guard let id = row["value"] as? String else { return nil }
        let opts = row["configOptions"] as? [Object] ?? []
        let thought = opts.first { $0["category"] as? String == "thought_level" || $0["id"] as? String == "thought_level" }
        let efforts = flattenSelectOptions(thought?["options"]).compactMap { $0["value"] as? String }
        return ["id": id, "title": row["name"] as? String ?? id, "efforts": efforts]
      }
      return ["models": models, "preferred": current, "efforts": [String]()]
    }

    let preferred = currentACPModelID()

    // Antigravity: select requestedModel during probe so thought_level reflects that model.
    if quirk == .antigravity, !requestedModel.isEmpty,
      let modelOpt = acpOption(category: "model", fallbackID: "model"),
      let configId = modelOpt["id"] as? String,
      flattenSelectOptions(modelOpt["options"]).contains(where: { $0["value"] as? String == requestedModel })
    {
      _ = try? await setACPConfig(id: configId, value: requestedModel)
    }

    let activeModel = currentACPModelID()
    let sessionEfforts = flattenSelectOptions(
      acpOption(category: "thought_level", fallbackID: "thought_level")?["options"]
    ).compactMap { $0["value"] as? String }

    var models = [Object]()
    if let modelOpt = acpOption(category: "model", fallbackID: "model") {
      let rawChoices = flattenSelectOptions(modelOpt["options"])
      // Kimi exposes thought_level only for the currently active model; probe each if few models.
      if quirk == .kimi, rawChoices.count > 1, rawChoices.count <= 12,
        let configId = modelOpt["id"] as? String
      {
        for choice in rawChoices {
          guard let id = choice["value"] as? String else { continue }
          var efforts = id == activeModel ? sessionEfforts : [String]()
          if id != activeModel {
            if (try? await setACPConfig(id: configId, value: id)) != nil {
              efforts = flattenSelectOptions(
                acpOption(category: "thought_level", fallbackID: "thought_level")?["options"]
              ).compactMap { $0["value"] as? String }
            }
          }
          models.append([
            "id": id, "title": choice["name"] as? String ?? id, "efforts": efforts,
          ])
        }
      } else {
        for choice in rawChoices {
          guard let id = choice["value"] as? String else { continue }
          let meta = choice["_meta"] as? Object
          let efforts = Self.extractModelEfforts(meta: meta, fallback: id == activeModel ? sessionEfforts : sessionEfforts)
          models.append([
            "id": id, "title": choice["name"] as? String ?? id, "efforts": efforts,
          ])
        }
      }
    } else if let available = acpSessionModelState?["availableModels"] as? [Object] {
      for row in available {
        guard let id = row["modelId"] as? String else { continue }
        let meta = row["_meta"] as? Object
        let efforts = Self.extractModelEfforts(meta: meta, fallback: sessionEfforts)
        models.append([
          "id": id, "title": row["name"] as? String ?? id, "efforts": efforts,
        ])
      }
    }

    // Collect native modes if exposed by ACP provider (excluding standard fallback).
    var nativeModes = [Object]()
    if !acpAvailableModes.isEmpty {
      nativeModes = acpAvailableModes.compactMap { m in
        guard let id = m["id"] as? String, let name = m["name"] as? String else { return nil }
        return ["id": id, "label": name, "description": m["description"] as? String ?? ""]
      }
    } else if let modeOpt = acpOption(category: "mode", fallbackID: "mode") {
      nativeModes = flattenSelectOptions(modeOpt["options"]).compactMap { m in
        guard let id = m["value"] as? String, let name = m["name"] as? String else { return nil }
        return ["id": id, "label": name, "description": m["description"] as? String ?? ""]
      }
    }

    return [
      "models": models,
      "preferred": preferred,
      "efforts": sessionEfforts,
      "modes": nativeModes,
    ]
  }

  private static func extractModelEfforts(meta: Object?, fallback: [String]) -> [String] {
    guard let meta else { return fallback }
    if meta["supportsReasoningEffort"] as? Bool == false { return [] }
    if let list = meta["reasoningEfforts"] as? [Object] {
      let ids = list.compactMap { ($0["value"] as? String) ?? ($0["id"] as? String) }
      if !ids.isEmpty { return ids }
    }
    if let levels = meta["thinking_levels"] as? [String], !levels.isEmpty {
      return levels
    }
    return fallback
  }

  func acpPermission(_ id: Any, _ params: Object) throws {
    let send: (String?) throws -> Void = { [weak self] option in
      var decision: Object = ["outcome": "cancelled"]
      if let option { decision = ["outcome": "selected", "optionId": option] }
      try self?.line.write(["jsonrpc": "2.0", "id": id, "result": ["outcome": decision]])
    }
    guard connected, !stopped, interactionID != nil, !sessionID.isEmpty,
      params["sessionId"] as? String == sessionID,
      let call = params["toolCall"] as? Object, let options = params["options"] as? [Object]
    else {
      try send(nil)
      return
    }
    guard canAnswer(id) else {
      try send(nil)
      return
    }

    // Distinguish a single-grant permission check from an actual multi-choice question.
    let grants = options.filter {
      ["allow_once", "allow_always"].contains($0["kind"] as? String ?? "")
    }
    let once = grants.first { $0["kind"] as? String == "allow_once" }?["optionId"] as? String
    let isMultiChoice = Set(grants.compactMap { $0["kind"] as? String }).count < grants.count

    if profile.isFullAccess && !isMultiChoice, let chosen = once ?? grants.first?["optionId"] as? String {
      try send(chosen)
      return
    }

    let key = call["toolCallId"] as? String ?? ""
    let details =
      Self.content(call["content"]) ?? Self.describe(call["rawInput"]) ?? fileChanges[key] ?? ""

    if isMultiChoice {
      let items: [Object] = grants.compactMap { grant in
        guard let optId = grant["optionId"] as? String, let label = grant["name"] as? String
        else { return nil }
        return ["const": optId, "title": label]
      }
      guard items.count == grants.count else {
        try send(nil)
        return
      }
      let field: Object = [
        "id": "choice",
        "label": call["title"] as? String ?? "选择一项",
        "required": true,
        "spec": ["type": "string", "oneOf": items] as Object,
      ]
      try askUser(
        id, title: "\(profile.descriptor.title) 想问你", details: details, confirm: "回复",
        fields: [field]
      ) { answer in
        let selected = answer?["choice"] as? String
        try send(items.contains { $0["const"] as? String == selected } ? selected : nil)
      }
    } else {
      let title = call["title"] as? String ?? "允许 \(profile.descriptor.title) 执行操作？"
      let allowOption = once ?? grants.first?["optionId"] as? String
      try askUser(id, title: title, details: details, confirm: "允许这次") { answer in
        try send(answer == nil ? nil : allowOption)
      }
    }
  }

  func sendACP(_ prompt: String) throws {
    let blocks = [["type": "text", "text": prompt]]
    try line.write(rpc("session/prompt", ["sessionId": sessionID, "prompt": blocks]))
  }

  func acpTurn(_ prompt: String) async throws -> String {
    try sendACP(prompt)
    var receiving = sequence
    var response = ""
    while true {
      let row = try await line.next()
      if receiving != sequence {
        receiving = sequence
        response = ""
      }
      if let method = row["method"] as? String {
        let params = row["params"] as? Object ?? [:]
        if let id = row["id"] {
          try answerRequest(id, method, params)
          continue
        }
        if method == "$/cancelRequest" {
          withdraw(params["id"])
          continue
        }
        guard method == "session/update", params["sessionId"] as? String == sessionID,
          let update = params["update"] as? Object
        else { continue }
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
          if let content = update["content"] as? Object, content["type"] as? String == "text",
            let text = content["text"] as? String
          {
            try progress(text)
            response += text
          }
        case "tool_call", "tool_call_update":
          guard let id = update["toolCallId"] as? String else { continue }
          if update["sessionUpdate"] as? String == "tool_call" {
            try checkpoint()
            response = ""
          }
          guard update["kind"] as? String != "think" else { continue }
          let state: String?
          switch update["status"] as? String {
          case "completed": state = "done"
          case "failed": state = "failed"
          default: state = nil
          }
          let kind =
            update["name"] as? String == "call_mcp_tool"
            ? "tool"
            : (update["kind"] as? String).map {
              [
                "execute": "command", "edit": "file", "read": "read", "search": "search",
                "fetch": "search",
              ][$0] ?? "tool"
            }
          let input = Self.describe(update["rawInput"])
          if let input { fileChanges[id] = input }
          if state != nil { fileChanges.removeValue(forKey: id) }
          activity(
            id, kind, update["title"] as? String ?? update["name"] as? String, state: state,
            input: input,
            output: Self.content(update["content"]) ?? Self.content(update["rawOutput"]),
            file: (update["locations"] as? [Object])?.first?["path"] as? String)
        case "plan":
          let lines = (update["entries"] as? [Object] ?? []).compactMap { $0["content"] as? String }
          if !lines.isEmpty {
            activity("plan", "plan", "计划", state: "done", output: lines.joined(separator: "\n"))
          }
        case "config_option_update":
          if let opts = update["configOptions"] as? [Object] {
            acpConfigOptions = opts
            let m = currentACPModelID()
            if !m.isEmpty && m != model {
              model = m
              current?.update(["model": m])
            }
          }
        default: break
        }
      } else if let reply = row["id"] as? Int {
        if reply != sequence {
          if (row["result"] as? Object)?["stopReason"] != nil {
            response = ""
            narrative = ""
          }
          continue
        }
        if let stopReason = (row["result"] as? Object)?["stopReason"] as? String {
          if stopReason == "cancelled" { throw interrupted() }
          if ["end_turn", "max_tokens", "max_turn_requests"].contains(stopReason) {
            if response.contains("⚠ agent executor error:")
              || response.contains("⚠ failed to construct executor:")
            {
              throw failure(response)
            }
            return response
          }
        }
        throw failure(row["error"])
      }
    }
  }
}
