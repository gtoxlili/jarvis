import Foundation

typealias Object = [String: Any]

struct Notice: LocalizedError {
  let message: String
  init(_ text: String) { message = text }
  var errorDescription: String? { message }
}

final class Services: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private lazy var session = URLSession(
    configuration: .ephemeral, delegate: self, delegateQueue: nil)

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    // Do not auto-follow redirects with Authorization headers attached.
    completionHandler(nil)
  }

  static func validatedHTTPSURL(_ raw: String, allowLocalHTTP: Bool = false) throws -> URL {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), url.host != nil
    else { throw Notice("服务地址格式无效") }
    if scheme == "https" { return url }
    if allowLocalHTTP && scheme == "http",
      let host = url.host?.lowercased(),
      ["127.0.0.1", "localhost", "::1"].contains(host)
    {
      return url
    }
    throw Notice("服务地址必须使用 HTTPS")
  }

  // MARK: - OpenAI GPT Live WebRTC SDP Exchange

  // Only the SDP answer crosses into WebKit. The API key stays strictly in this process.
  @MainActor func liveAnswer(
    profile: RealtimeProfile, key: String, offer: Object
  ) async throws -> String {
    guard let sdp = offer["sdp"] as? String, sdp.hasPrefix("v=0"), sdp.utf8.count <= 65536,
      let instructions = offer["voice"] as? String
    else { throw Notice("通话资料不完整") }
    let endpoint =
      profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? "https://api.openai.com/v1/live/sessions"
      : profile.endpoint
    let url = try Self.validatedHTTPSURL(endpoint)
    let model = profile.model.isEmpty ? "gpt-live-1.2" : profile.model
    var config: Object = [
      "model": model,
      "delegation": ["type": "client"],
      "instructions": instructions,
      "store": false,
    ]
    if !profile.voice.isEmpty { config["voice"] = profile.voice }
    if let context = offer["context"] as? String, !context.isEmpty {
      config["input"] = [
        ["role": "developer", "content": [["type": "input_text", "text": context]]] as Object
      ]
    }
    let body: Object = ["session": config, "transport": ["type": "webrtc", "sdp": sdp]]
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(
      withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    let (data, response) = try await session.data(for: request)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    switch code {
    case 200, 201: break
    case 401, 403: throw Notice("实时语音 API 密钥无效或无权访问（\(code)）")
    case 402: throw Notice("实时语音服务余额不足（402）")
    case 429: throw Notice("实时语音额度不足或请求受限（429）")
    default:
      let detail = Self.extractErrorMessage(from: data)
      throw Notice(detail.isEmpty ? "实时语音暂时没有接通（\(code)）" : "未能接通（\(code)）：\(detail)")
    }
    guard let reply = try? JSONSerialization.jsonObject(with: data) as? Object,
      let transport = reply["transport"] as? Object,
      let answer = transport["sdp"] as? String, answer.hasPrefix("v=0")
    else { throw Notice("没有收到可用的通话应答") }
    return answer
  }

  // MARK: - Realtime Model Discovery

  @MainActor func discoverRealtimeModels(
    preset: RealtimePreset, endpoint: String, key: String
  ) async throws -> [Object] {
    let urlString: String
    var useQueryKey = false
    switch preset {
    case .openrouter:
      urlString = "https://openrouter.ai/api/alpha/realtime/models"
    case .openaiLive, .openaiRealtime:
      urlString = "https://api.openai.com/v1/models"
    case .geminiLive:
      urlString = "https://generativelanguage.googleapis.com/v1beta/models"
      useQueryKey = true
    case .dashscope:
      return Self.dashscopeKnownModels()
    case .custom:
      let base = endpoint
        .replacingOccurrences(of: "wss://", with: "https://")
        .replacingOccurrences(of: "ws://", with: "http://")
      guard let parsed = URL(string: base), let host = parsed.host, let scheme = parsed.scheme
      else { throw Notice("无法从自定义地址推断模型列表接口，请手动输入模型 ID") }
      let port = parsed.port.map { ":\($0)" } ?? ""
      urlString = "\(scheme)://\(host)\(port)/v1/models"
    }

    var target = try Self.validatedHTTPSURL(urlString, allowLocalHTTP: true)
    if useQueryKey, !key.isEmpty, var comps = URLComponents(url: target, resolvingAgainstBaseURL: false) {
      var items = comps.queryItems ?? []
      items.append(URLQueryItem(name: "key", value: key))
      comps.queryItems = items
      if let withKey = comps.url { target = withKey }
    }
    var req = URLRequest(url: target, timeoutInterval: 15)
    req.httpMethod = "GET"
    if !useQueryKey && !key.isEmpty {
      req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    }
    let (data, response) = try await session.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard code == 200 else {
      let detail = Self.extractErrorMessage(from: data)
      if code == 401 || code == 403 {
        throw Notice("密钥无效或无权列出模型（\(code)）" + (detail.isEmpty ? "" : "：\(detail)"))
      }
      throw Notice("获取模型列表失败（\(code)）" + (detail.isEmpty ? "" : "：\(detail)"))
    }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? Object else {
      throw Notice("模型列表返回格式无法解析")
    }

    if preset == .openrouter {
      let rows = json["data"] as? [Object] ?? []
      return rows.compactMap { row -> Object? in
        guard let id = row["id"] as? String else { return nil }
        let outMods = (row["output_modalities"] as? [Object] ?? []).compactMap { $0["type"] as? String }
        // Only voice-capable conversation models (skip STT-only / TTS-only).
        guard outMods.contains("audio") else { return nil }
        let endpoints = row["endpoints"] as? [Object] ?? []
        let firstEp = endpoints.first
        let schema = firstEp?["event_schema"] as? String ?? "openai_realtime"
        let proto = firstEp?["protocol"] as? String ?? ""
        let delegations = firstEp?["delegation_modes"] as? [String] ?? []
        return [
          "id": id,
          "title": row["name"] as? String ?? id,
          "eventSchema": schema,
          "providerProtocol": proto,
          "delegationModes": delegations,
          "supportsClientDelegation": delegations.contains("client"),
        ]
      }.sorted { ($0["id"] as! String) < ($1["id"] as! String) }
    }

    if preset == .geminiLive {
      let rows = json["models"] as? [Object] ?? []
      return rows.compactMap { row -> Object? in
        guard let rawName = row["name"] as? String else { return nil }
        let methods = row["supportedGenerationMethods"] as? [String] ?? []
        let lower = rawName.lowercased()
        guard methods.contains("bidiGenerateContent") || lower.contains("live") else { return nil }
        let id = rawName.hasPrefix("models/") ? String(rawName.dropFirst(7)) : rawName
        return [
          "id": id,
          "title": row["displayName"] as? String ?? id,
          "eventSchema": "gemini_live",
          "supportsClientDelegation": false,
        ]
      }
    }

    // OpenAI / Custom OpenAI-compatible /v1/models
    let rows = json["data"] as? [Object] ?? json["models"] as? [Object] ?? []
    let filtered = rows.compactMap { row -> Object? in
      guard let id = (row["id"] as? String) ?? (row["name"] as? String) else { return nil }
      if preset == .openaiLive {
        guard id.lowercased().contains("live") else { return nil }
      } else if preset == .openaiRealtime {
        guard id.lowercased().contains("realtime") else { return nil }
      }
      return [
        "id": id,
        "title": (row["name"] as? String) ?? id,
        "eventSchema": id.lowercased().contains("gpt-live") ? "gpt_live" : "openai_realtime",
        "supportsClientDelegation": id.lowercased().contains("gpt-live"),
      ]
    }.sorted { ($0["id"] as! String) < ($1["id"] as! String) }
    return filtered
  }

  static func dashscopeKnownModels() -> [Object] {
    [
      [
        "id": "qwen3.8-omni-flash-realtime",
        "title": "Qwen3.8 Omni Flash Realtime",
        "eventSchema": "openai_realtime",
        "supportsClientDelegation": false,
      ],
      [
        "id": "qwen3.5-omni-flash-realtime",
        "title": "Qwen3.5 Omni Flash Realtime",
        "eventSchema": "openai_realtime",
        "supportsClientDelegation": false,
      ],
      [
        "id": "qwen-omni-turbo-realtime",
        "title": "Qwen Omni Turbo Realtime",
        "eventSchema": "openai_realtime",
        "supportsClientDelegation": false,
      ],
    ]
  }

  // MARK: - Decision Model (Generalized System One)

  @MainActor func decisionRequest(
    endpoint: String, key: String, body: Object, timeout: TimeInterval
  ) async throws -> Object {
    let target = try Self.validatedHTTPSURL(endpoint, allowLocalHTTP: true)
    var req = URLRequest(url: target, timeoutInterval: timeout)
    req.httpMethod = "POST"
    if !key.isEmpty {
      req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    }
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    req.httpBody = try JSONSerialization.data(
      withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    let (data, res) = try await session.data(for: req)
    let code = (res as? HTTPURLResponse)?.statusCode ?? 0
    if code != 200 {
      let detail = Self.extractErrorMessage(from: data)
      if code == 401 || code == 403 {
        throw Notice("决策服务密钥无效或无权访问（\(code)）")
      }
      if code == 402 || code == 429 {
        throw Notice("决策服务额度不足或请求受限（\(code)）")
      }
      throw Notice(detail.isEmpty ? "决策服务暂不可用（\(code)）" : "决策服务返回错误（\(code)）：\(detail)")
    }
    guard let json = try JSONSerialization.jsonObject(with: data) as? Object else {
      throw Notice("决策服务返回了无法解析的响应")
    }
    return json
  }

  @MainActor func discoverDecisionModels(
    preset: DecisionPreset, modelsEndpoint: String, endpoint: String, key: String
  ) async throws -> [Object] {
    if preset == .openrouter {
      return [
        ["id": "typesafe/jev-latest", "title": "typesafe/jev-latest (Latest Jev)", "description": "Resolves to latest TypeSafe System One model via OpenRouter"],
        ["id": "typesafe/jev-1.16", "title": "typesafe/jev-1.16", "description": "TypeSafe Jev 1.16"],
        ["id": "typesafe/jev-1.14", "title": "typesafe/jev-1.14", "description": "TypeSafe Jev 1.14"],
        ["id": "typesafe/jev-1.13", "title": "typesafe/jev-1.13", "description": "TypeSafe Jev 1.13"],
      ]
    }
    let rawURL: String
    if !modelsEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      rawURL = modelsEndpoint
    } else if preset == .typesafe {
      rawURL = "https://api.typesafe.ai/v1/models"
    } else {
      let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.hasSuffix("/systemone") {
        rawURL = String(trimmed.dropLast("systemone".count)) + "models"
      } else if trimmed.hasSuffix("/decisions") {
        rawURL = String(trimmed.dropLast("decisions".count)) + "models"
      } else {
        throw Notice("未配置模型列表接口，请手动输入模型 ID")
      }
    }
    let url = try Self.validatedHTTPSURL(rawURL, allowLocalHTTP: true)
    var req = URLRequest(url: url, timeoutInterval: 12)
    req.httpMethod = "GET"
    if !key.isEmpty {
      req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    }
    let (data, res) = try await session.data(for: req)
    let code = (res as? HTTPURLResponse)?.statusCode ?? 0
    guard code == 200 else {
      throw Notice("无法获取决策模型列表（\(code)），可手动输入模型 ID")
    }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? Object else {
      throw Notice("模型列表返回格式无法解析")
    }
    if let models = json["models"] as? [Object] {
      return models.compactMap { row -> Object? in
        guard let name = (row["name"] as? String) ?? (row["id"] as? String) else { return nil }
        return [
          "id": name,
          "title": name,
          "description": row["description"] as? String ?? "",
        ]
      }
    }
    if let rows = json["data"] as? [Object] {
      let items = rows.compactMap { row -> Object? in
        guard let id = row["id"] as? String else { return nil }
        if preset == .openrouter && !id.lowercased().contains("jev") && !id.lowercased().contains("typesafe") {
          return nil
        }
        return [
          "id": id,
          "title": row["name"] as? String ?? id,
          "description": row["description"] as? String ?? "",
        ]
      }
      return items
    }
    return []
  }

  static func extractErrorMessage(from data: Data) -> String {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? Object else {
      let text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(
        in: .whitespacesAndNewlines)
      return text
    }
    if let err = obj["error"] as? Object, let msg = err["message"] as? String {
      return String(msg.prefix(180))
    }
    if let msg = obj["error"] as? String { return String(msg.prefix(180)) }
    if let msg = obj["message"] as? String { return String(msg.prefix(180)) }
    if let detail = obj["detail"] as? String { return String(detail.prefix(180)) }
    return ""
  }
}
