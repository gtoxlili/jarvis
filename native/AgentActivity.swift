import Foundation

// The WebView receives an opaque, single-use handle. The CLI request, its
// scope and the continuation that answers it never leave this process.
struct AgentRequest {
  let wireID: AnyHashable
  let finish: (Object?) throws -> Void
}

extension AgentSession {
  var interactionID: String? {
    current?.id ?? voice?.activeRun
  }

  private func report(_ packet: Object) {
    if let key = packet["resolved"] as? String { inbox?.access.resolved(key) }
    if let current { current.update(packet) } else { voice?.report(packet) }
  }

  static func describe(_ raw: Any?) -> String? {
    guard let raw, !(raw is NSNull) else { return nil }
    if let text = raw as? String { return text }
    guard
      let bytes = try? JSONSerialization.data(
        withJSONObject: raw,
        options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes, .prettyPrinted])
    else { return nil }
    return String(decoding: bytes, as: UTF8.self)
  }

  static func content(_ raw: Any?) -> String? {
    if let blocks = raw as? [Object] {
      let text = blocks.compactMap { block -> String? in
        let part = block["content"] as? Object ?? block
        switch part["type"] as? String {
        case "text", "inputText", "output_text": return part["text"] as? String
        case "diff":
          return [part["path"], part["newText"]].compactMap { $0 as? String }.joined(
            separator: "\n")
        case "image", "image_url", "inputImage": return "图像"
        case "resource": return (part["resource"] as? Object)?["text"] as? String ?? "资源"
        default: return nil
        }
      }.joined(separator: "\n")
      return text.isEmpty ? nil : text
    }
    return describe(raw)
  }

  func activity(
    _ id: String, _ kind: String? = nil, _ title: String? = nil, state: String? = nil,
    input: String? = nil, output: String? = nil, note: String? = nil, file: String? = nil,
    duration: Int? = nil
  ) {
    guard interactionID != nil else { return }
    lastActivity = .now
    if let title, !title.isEmpty, state == nil { latestStepLabel = title }
    var row: Object = ["id": id]
    row["kind"] = kind
    row["title"] = title.map { String($0.prefix(220)) }
    row["state"] = state
    row["note"] = note.map { String($0.prefix(500)) }
    row["file"] = file
    row["duration"] = duration
    for (key, text) in [("input", input), ("output", output)] {
      if let text, !text.isEmpty {
        row[key] =
          text.utf8.count > 8192
          ? String(text.prefix(1600)) + "\n… 中间已省略 …\n" + String(text.suffix(1600)) : text
      }
    }
    report(["activity": row])
  }

  func stream(_ id: String, _ delta: String) {
    guard !delta.isEmpty else { return }
    lastActivity = .now
    let used = streamed[id] ?? 0
    guard used < 8192 else { return }
    let bytes = used + delta.utf8.count
    streamed[id] = bytes
    let part = bytes <= 8192 ? delta : String(delta.prefix(8192 - used)) + "\n… 输出已截短"
    report(["activity": ["id": id, "append": part]])
  }

  // ACP and Claude stream public progress messages in the same channel as
  // the final answer. Move the preceding text into the timeline once a tool starts.
  func checkpoint() throws {
    guard !narrative.isEmpty else { return }
    activity(UUID().uuidString, "comment", "进展", state: "done", output: narrative)
    try progress("", replace: true)
  }

  func canAnswer(_ id: Any) -> Bool {
    guard !stopped, interactionID != nil, voice?.acceptsRequest != false,
      let wireID = id as? AnyHashable
    else { return false }
    return !requests.values.contains { $0.wireID == wireID }
  }

  func askUser(
    _ id: Any, title: String, details: String, confirm: String = "允许这次",
    fields: [Object] = [], url: String? = nil, finish: @escaping (Object?) throws -> Void
  ) throws {
    guard canAnswer(id), let interactionID, let wireID = id as? AnyHashable else {
      try finish(nil)
      return
    }
    let key = UUID().uuidString
    requests[key] = AgentRequest(wireID: wireID, finish: finish)
    if let inbox { inbox.access.asked(key, for: inbox.current) }
    var request: Object = [
      "key": key, "turn": interactionID, "title": title, "details": details,
      "confirm": confirm, "fields": fields,
    ]
    request["url"] = url
    lastActivity = .now
    report(["request": request])
  }

  func resolve(_ key: String, allow: Bool, answers: Object) throws {
    if allow, requests[key] != nil, let inbox, !inbox.access.canAnswer(key) {
      throw Notice("正在核对刚才的插话，请稍等")
    }
    guard !stopped, let request = requests.removeValue(forKey: key) else {
      throw Notice("这次请求已结束")
    }
    lastActivity = .now
    do { try request.finish(allow ? answers : nil) } catch {
      close("未能送达你的选择")
      throw error
    }
    if !allow { declined = true }
    report(["resolved": key, "decision": allow ? "allowed" : "denied"])
  }

  func withdraw(_ id: Any?) {
    guard let wireID = id as? AnyHashable,
      let key = requests.first(where: { $0.value.wireID == wireID })?.key
    else { return }
    requests.removeValue(forKey: key)
    report(["resolved": key, "decision": "cancelled"])
  }

  // A corrected instruction must not inherit a still-clickable permission.
  func cancelRequests(_ keys: Set<String>) {
    for key in keys {
      guard let request = requests.removeValue(forKey: key) else { continue }
      declined = true
      do { try request.finish(nil) } catch {
        close("未能撤回请求")
        return
      }
      report(["resolved": key, "decision": "cancelled"])
    }
  }

  // MCP form schemas are flat. Forward the field descriptors rather than
  // interpreting arbitrary server-provided JSON as HTML or executable input.
  func elicit(
    _ id: Any, server: String, params: Object, send: @escaping (Object) throws -> Void
  ) throws {
    let mode = params["mode"] as? String ?? "form"
    let schema = (params["requestedSchema"] ?? params["requested_schema"]) as? Object
    let properties = schema?["properties"] as? [String: Object]
    let address = params["url"] as? String
    guard let message = params["message"] as? String,
      (mode == "url" && address != nil) || (mode == "form" && properties != nil)
    else {
      try send(["action": "cancel"])
      activity(UUID().uuidString, "permission", server, state: "denied", note: "需要在原客户端完成验证")
      return
    }
    let required = schema?["required"] as? [String] ?? []
    let fields: [Object] = (properties ?? [:]).sorted(by: { $0.key < $1.key }).map { key, spec in
      [
        "id": key, "label": spec["title"] as? String ?? key, "spec": spec,
        "required": required.contains(key),
      ]
    }
    let meta = params["_meta"] as? Object
    let tool = meta?["tool_name"] as? String
    let parameters = meta?["tool_params"] ?? meta?["tool_params_display"]
    let details = [message, meta?["tool_description"] as? String, Self.describe(parameters)]
      .compactMap { $0 }.joined(separator: "\n")
    try askUser(
      id, title: tool.map { "\(server) · \($0)" } ?? server, details: details,
      confirm: mode == "url" ? "已完成" : fields.isEmpty ? "允许这次" : "提交",
      fields: fields, url: address
    ) { answers in
      var result: Object = ["action": answers == nil ? "decline" : "accept"]
      if mode != "url" { result["content"] = answers }
      try send(result)
    }
  }
}
