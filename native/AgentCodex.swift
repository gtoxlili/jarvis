import Foundation

extension AgentSession {
  func codexHello() async throws {
    _ = try await request(
      "initialize",
      [
        "clientInfo": ["name": "jarvis", "title": "Jarvis", "version": Self.clientVersion],
        "capabilities": ["experimentalApi": true],
      ])
    try line.write(["method": "initialized", "params": Object()])
  }

  func codexModels() async throws -> Object {
    try await codexHello()
    var models = [Object]()
    var preferred = ""
    var params: Object = ["limit": 100]
    repeat {
      let reply = try await request("model/list", params)
      for row in reply["data"] as? [Object] ?? [] where row["hidden"] as? Bool != true {
        guard let id = row["model"] as? String else { continue }
        let efforts = (row["supportedReasoningEfforts"] as? [Object] ?? []).compactMap {
          $0["reasoningEffort"] as? String
        }
        models.append(["id": id, "title": row["displayName"] as? String ?? id, "efforts": efforts])
        if row["isDefault"] as? Bool == true { preferred = id }
      }
      params["cursor"] = reply["nextCursor"] as? String
    } while params["cursor"] != nil
    return ["models": models, "preferred": preferred]
  }

  func startCodex(_ policy: String) async throws {
    try await codexHello()
    let mode = profile.effectivePermissionMode
    let fullAccess = mode == "full-access"
    var params: Object = [
      "cwd": directory.path,
      "approvalPolicy": fullAccess ? "never" : "on-request",
      "approvalsReviewer": mode == "auto-review" ? "auto" : "user",
      "sandbox": fullAccess ? "danger-full-access" : "workspace-write",
    ]
    if voice != nil {
      params["ephemeral"] = true
      params["allowProviderModelFallback"] = false
    }
    if let resumeID {
      params["threadId"] = resumeID
      params["excludeTurns"] = true
    }
    if !profile.model.isEmpty { params["model"] = profile.model }
    let reply = try await request(resumeID == nil ? "thread/start" : "thread/resume", params)
    guard let thread = reply["thread"] as? Object, let id = thread["id"] as? String,
      let actual = reply["model"] as? String, resumeID == nil || resumeID == id
    else { throw Notice("未能打开 Codex 对话") }
    if fullAccess {
      guard reply["approvalPolicy"] as? String == "never",
        (reply["sandbox"] as? Object)?["type"] as? String == "dangerFullAccess"
      else { throw Notice("Codex 未启用完全访问，请检查本机的权限策略或在设置中切换权限模式") }
    }
    resumable = thread["ephemeral"] as? Bool == false
    resumed = resumeID != nil
    sessionID = id
    model = actual
  }

  func codexRequest(_ id: Any, _ method: String, _ params: Object) throws -> Bool {
    let send: (Object) throws -> Void = { [weak self] result in
      try self?.line.write(["id": id, "result": result])
    }
    let itemID = params["itemId"] as? String ?? ""
    let reason = params["reason"] as? String
    let cwd = params["cwd"] as? String
    switch method {
    case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
      let patch = method == "item/fileChange/requestApproval"
      let command = patch ? fileChanges[itemID] : params["command"] as? String
      let options = params["availableDecisions"] as? [Any]
      let accepts = options?.contains { $0 as? String == "accept" } ?? true
      let deny = options?.contains { $0 as? String == "decline" } == false ? "cancel" : "decline"
      let network = Self.describe(params["networkApprovalContext"])
      let scope = Self.describe(params["additionalPermissions"])
      let root = (params["grantRoot"] as? String).map { "申请写入目录：\($0)" }
      let details = [reason, cwd, command, root, network, scope].compactMap { $0 }.joined(
        separator: "\n")
      guard accepts, command?.isEmpty == false || network != nil || root != nil else {
        try send(["decision": deny])
        activity("approval-\(id)", "permission", "没有可核对的一次性授权", state: "denied", input: details)
        return true
      }
      let title = patch ? "允许修改文件？" : network != nil ? "允许网络访问？" : "允许运行命令？"
      try askUser(id, title: title, details: details) { answer in
        try send(["decision": answer == nil ? deny : "accept"])
      }
    case "item/permissions/requestApproval":
      guard let rights = params["permissions"] as? Object else { return false }
      let details = [reason, cwd, Self.describe(rights)].compactMap { $0 }.joined(separator: "\n")
      try askUser(id, title: "本轮允许额外访问？", details: details, confirm: "仅本轮允许") { answer in
        let accepted = rights.filter { !($0.value is NSNull) }
        try send(["permissions": answer == nil ? Object() : accepted, "scope": "turn"])
      }
    case "item/tool/requestUserInput":
      guard let questions = params["questions"] as? [Object], !questions.isEmpty else {
        return false
      }
      let fields: [Object] = questions.compactMap { q in
        guard let key = q["id"] as? String, let label = q["question"] as? String else { return nil }
        var field: Object = ["id": key, "label": label, "required": true]
        field["options"] = q["options"]
        field["secret"] = q["isSecret"]
        field["other"] = q["isOther"]
        return field
      }
      guard fields.count == questions.count else { return false }
      try askUser(id, title: "Codex 想问你", details: "", confirm: "回复", fields: fields) { answer in
        let replies = (answer ?? [:]).mapValues { value -> Object in
          ["answers": value as? [String] ?? [value as? String ?? ""]]
        }
        try send(["answers": replies])
      }
    case "mcpServer/elicitation/request":
      try elicit(id, server: params["serverName"] as? String ?? "工具请求", params: params, send: send)
    default: return false
    }
    return true
  }

  private func patchActivity(_ id: String, _ changes: [Object], _ state: String?) {
    let paths = changes.compactMap { $0["path"] as? String }
    let diff = changes.map { change in
      let kind = change["kind"] as? Object
      return [change["path"], kind?["move_path"] ?? kind?["movePath"], change["diff"]]
        .compactMap { $0 as? String }.joined(separator: "\n")
    }.joined(separator: "\n\n")
    if !diff.isEmpty { fileChanges[id] = diff }
    let label =
      paths.count > 1
      ? "\(paths.count) 个文件" : paths.first.map { ($0 as NSString).lastPathComponent }
    activity(id, "file", label, state: state, input: diff, file: paths.first)
    if state != nil { fileChanges.removeValue(forKey: id) }
  }

  private func codexItem(_ item: Object, _ done: Bool) {
    guard let id = item["id"] as? String, let kind = item["type"] as? String else { return }
    let status = item["status"] as? String
    let exit = item["exitCode"] as? Int
    let failed = status == "failed" || item["success"] as? Bool == false || (exit ?? 0) != 0
    let state = !done ? nil : status == "declined" ? "denied" : failed ? "failed" : "done"
    let duration = item["durationMs"] as? Int
    switch kind {
    case "commandExecution":
      let command = item["command"] as? String
      let detail = [item["cwd"] as? String, command].compactMap { $0 }.joined(separator: "\n")
      activity(
        id, "command", command, state: state, input: detail,
        output: item["aggregatedOutput"] as? String, note: exit.map { "退出码 \($0)" },
        duration: duration)
    case "fileChange":
      patchActivity(id, item["changes"] as? [Object] ?? [], state)
    case "mcpToolCall":
      let name = [item["server"], item["tool"]].compactMap { $0 as? String }.joined(
        separator: " · ")
      let result = item["result"] as? Object
      let error = item["error"] as? Object
      activity(
        id, "tool", name, state: error == nil ? state : "failed",
        input: Self.describe(item["arguments"]),
        output: error?["message"] as? String ?? Self.content(result?["content"])
          ?? Self.describe(result?["structuredContent"]),
        duration: duration)
    case "dynamicToolCall":
      activity(
        id, "tool", item["tool"] as? String, state: state, input: Self.describe(item["arguments"]),
        output: Self.content(item["contentItems"]), duration: duration)
    case "webSearch":
      activity(
        id, "search", item["query"] as? String, state: state, input: Self.describe(item["action"]))
    case "imageView":
      activity(id, "read", item["path"] as? String, state: state, file: item["path"] as? String)
    case "imageGeneration":
      activity(id, "tool", "生成图片", state: state, file: item["savedPath"] as? String)
    case "collabAgentToolCall":
      activity(
        id, "tool", item["tool"] as? String, state: state, input: item["prompt"] as? String,
        output: Self.describe(item["agentsStates"]))
    case "contextCompaction": activity(id, "tool", "整理上下文", state: state)
    case "plan": activity(id, "plan", "计划", state: state, output: item["text"] as? String)
    default: break
    }
  }

  func steerCodex() throws {
    guard !turnID.isEmpty, !unsent.isEmpty else { return }
    let prompt = unsent.joined(separator: "\n")
    unsent.removeAll()
    try line.write(
      rpc(
        "turn/steer",
        [
          "threadId": sessionID, "expectedTurnId": turnID,
          "input": [["type": "text", "text": prompt, "text_elements": [Object]()] as Object],
        ]))
    steering[sequence] = (turnID, prompt)
  }

  func codexTurn(_ prompt: String) async throws -> String {
    var params: Object = [
      "threadId": sessionID,
      "input": [["type": "text", "text": prompt, "text_elements": [Object]()]],
    ]
    if !profile.effort.isEmpty { params["effort"] = profile.effort }
    try line.write(rpc("turn/start", params))
    let requestID = sequence
    var text = ""
    var message = ""
    var commentary = false
    var finished = false
    while true {
      let row = try await line.next()
      guard let method = row["method"] as? String else {
        if let id = row["id"] as? Int, let followUp = steering.removeValue(forKey: id) {
          if row["error"] != nil {
            unsent.append(followUp.prompt)
          } else if (row["result"] as? Object)?["turnId"] as? String != followUp.turn {
            throw Notice("Codex 没有确认这次插话，未重发")
          }
          if finished && steering.isEmpty { return text }
        } else if row["id"] as? Int == requestID {
          guard let result = row["result"] as? Object, let turn = result["turn"] as? Object,
            let id = turn["id"] as? String
          else { throw failure(row["error"]) }
          turnID = id
          try steerCodex()
        }
        continue
      }
      let data = row["params"] as? Object ?? [:]
      if let id = row["id"] {
        try answerRequest(id, method, data)
        continue
      }
      guard data["threadId"] as? String == sessionID else { continue }
      if method == "serverRequest/resolved" {
        withdraw(data["requestId"])
        continue
      }
      if method == "turn/started" || method == "turn/completed" {
        guard let turn = data["turn"] as? Object, let id = turn["id"] as? String else { continue }
        if method == "turn/started" {
          if turnID.isEmpty { turnID = id }
          try steerCodex()
        } else if id == turnID {
          switch turn["status"] as? String {
          case "interrupted" where voice != nil && declined: text = interrupted().message
          case "interrupted": throw interrupted()
          case "completed": break
          default: throw failure(turn["error"])
          }
          if steering.isEmpty { return text }
          finished = true
          turnID = ""
        }
        continue
      }
      guard !turnID.isEmpty, data["turnId"] as? String == turnID else { continue }
      let id = data["itemId"] as? String ?? ""
      switch method {
      case "item/started", "item/completed":
        guard let item = data["item"] as? Object else { continue }
        let done = method == "item/completed"
        if inbox != nil, item["type"] as? String == "userMessage", !done { text = "" }
        if item["type"] as? String == "agentMessage" {
          let key = item["id"] as? String ?? ""
          let note = item["phase"] as? String == "commentary"
          if !done {
            message = key
            commentary = note
            if note { activity(key, "comment", "进展") } else { try progress("", replace: true) }
          } else if note {
            activity(key, "comment", "进展", state: "done", output: item["text"] as? String)
          } else if item["phase"] as? String == nil || item["phase"] as? String == "final_answer" {
            text = item["text"] as? String ?? ""
          }
        } else {
          if !done,
            ["commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall", "webSearch"]
              .contains(item["type"] as? String ?? "")
          {
            try checkpoint()
          }
          codexItem(item, done)
        }
      case "item/agentMessage/delta" where !message.isEmpty && message == id:
        if let delta = data["delta"] as? String {
          if commentary { stream(id, delta) } else { try progress(delta) }
        }
      case "item/commandExecution/outputDelta", "item/fileChange/outputDelta", "item/plan/delta":
        if let delta = data["delta"] as? String { stream(id, delta) }
      case "item/fileChange/patchUpdated":
        if let changes = data["changes"] as? [Object] { patchActivity(id, changes, nil) }
      case "item/mcpToolCall/progress": activity(id, note: data["message"] as? String)
      case "turn/plan/updated":
        if let plan = data["plan"] as? [Object] {
          let lines = plan.compactMap { step -> String? in
            guard let label = step["step"] as? String else { return nil }
            let phase = step["status"] as? String
            return (phase == "completed" ? "完成" : phase == "inProgress" ? "进行中" : "待办") + " · "
              + label
          }
          activity("plan", "plan", "计划", state: "done", output: lines.joined(separator: "\n"))
        }
      default: break
      }
    }
  }
}
