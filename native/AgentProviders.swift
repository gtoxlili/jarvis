import Darwin
import Foundation

// Coding Agent provider catalog, macOS login-shell environment discovery,
// custom ACP registration, and diagnostics.
// Provider launch conventions and ACP quirks adapted from Paseo (Apache-2.0).

enum AgentDriver: String, Sendable {
  case codex
  case claude
  case acp
  case pi
}

enum ACPQuirk: String, Sendable {
  case none
  case antigravity
  case copilot
  case cursor
  case kimi
}

struct AgentPermissionOption: Equatable, Sendable {
  let id: String
  let label: String
  let description: String
  let isFullAccess: Bool

  var payload: Object {
    [
      "id": id,
      "label": label,
      "description": description,
      "isFullAccess": isFullAccess,
    ]
  }
}

struct AgentDescriptor: Equatable, Sendable {
  let id: String
  let title: String
  let shortTitle: String
  let driver: AgentDriver
  let binaries: [String]
  let defaultArgs: [String]
  let loginCommand: String
  let installCommand: String
  let docsURL: String
  let permissionModes: [AgentPermissionOption]
  let defaultPermissionMode: String
  let supportsSteer: Bool
  let supportsEffort: Bool
  let accent: String
  let acpQuirk: ACPQuirk
  let isCustom: Bool
  let customEnv: [String: String]

  static let standardACPModes: [AgentPermissionOption] = [
    AgentPermissionOption(
      id: "full-access", label: "完全访问",
      description: "自动批准单项工具权限，多选提问仍由你回复", isFullAccess: true),
    AgentPermissionOption(
      id: "ask", label: "逐项确认",
      description: "每次工具权限请求都在窗口中征求你的同意", isFullAccess: false),
  ]

  static let codexModes: [AgentPermissionOption] = [
    AgentPermissionOption(
      id: "full-access", label: "完全访问",
      description: "无需逐次确认，可直接读写文件、运行命令与联网", isFullAccess: true),
    AgentPermissionOption(
      id: "auto", label: "默认权限",
      description: "工作目录内可写，超出范围或敏感操作时请求确认", isFullAccess: false),
    AgentPermissionOption(
      id: "auto-review", label: "自动审核",
      description: "工作目录内可写，常规权限由 Codex 自动审核", isFullAccess: false),
  ]

  static let claudeModes: [AgentPermissionOption] = [
    AgentPermissionOption(
      id: "bypassPermissions", label: "完全访问",
      description: "跳过常规权限弹窗（显式提问与托管策略仍会询问）", isFullAccess: true),
    AgentPermissionOption(
      id: "auto", label: "自动审核",
      description: "由 Claude 分类器自动审核工具权限请求", isFullAccess: false),
    AgentPermissionOption(
      id: "acceptEdits", label: "自动接受编辑",
      description: "自动批准文件编辑，命令执行仍询问", isFullAccess: false),
    AgentPermissionOption(
      id: "default", label: "逐项确认",
      description: "首次使用工具或执行操作前询问你", isFullAccess: false),
    AgentPermissionOption(
      id: "plan", label: "规划模式",
      description: "仅分析与规划，不直接修改文件或执行命令", isFullAccess: false),
  ]

  static let copilotModes: [AgentPermissionOption] = [
    AgentPermissionOption(
      id: "allow-all", label: "完全访问",
      description: "自动批准 Copilot 工具、路径与网络访问请求", isFullAccess: true),
    AgentPermissionOption(
      id: "https://agentclientprotocol.com/protocol/session-modes#agent", label: "标准代理",
      description: "默认交互模式，必要时请求权限确认", isFullAccess: false),
    AgentPermissionOption(
      id: "https://agentclientprotocol.com/protocol/session-modes#plan", label: "规划模式",
      description: "制定多步计划而不直接改动文件", isFullAccess: false),
  ]

  static let builtins: [AgentDescriptor] = [
    AgentDescriptor(
      id: "codex", title: "Codex", shortTitle: "Codex", driver: .codex,
      binaries: ["codex"], defaultArgs: ["app-server", "--stdio"],
      loginCommand: "codex login",
      installCommand: "npm install -g @openai/codex",
      docsURL: "https://developers.openai.com/codex/cli",
      permissionModes: codexModes, defaultPermissionMode: "full-access",
      supportsSteer: true, supportsEffort: true, accent: "#a5ddd9",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "claude", title: "Claude Code", shortTitle: "Claude", driver: .claude,
      binaries: ["claude"], defaultArgs: [],
      loginCommand: "claude auth login",
      installCommand: "curl -fsSL https://claude.ai/install.sh | bash",
      docsURL: "https://docs.anthropic.com/en/docs/claude-code",
      permissionModes: claudeModes, defaultPermissionMode: "bypassPermissions",
      supportsSteer: true, supportsEffort: true, accent: "#ffb494",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "agy", title: "Antigravity", shortTitle: "Antigravity", driver: .acp,
      binaries: ["agy", "antigravity"], defaultArgs: ["acp", "--disable-telemetry"],
      loginCommand: "agy login",
      installCommand: "安装 Antigravity CLI 后执行 agy login",
      docsURL: "https://antigravity.google",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: true, supportsEffort: true, accent: "#bdafff",
      acpQuirk: .antigravity, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "opencode", title: "OpenCode", shortTitle: "OpenCode", driver: .acp,
      binaries: ["opencode"], defaultArgs: ["acp"],
      loginCommand: "opencode auth login",
      installCommand: "brew install opencode",
      docsURL: "https://opencode.ai/docs",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: true, supportsEffort: true, accent: "#9ed7ff",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "omp", title: "Oh My Pi", shortTitle: "OMP", driver: .acp,
      binaries: ["omp"], defaultArgs: ["--mode", "acp"],
      loginCommand: "omp login",
      installCommand: "npm install -g @oh-my-pi/pi-coding-agent",
      docsURL: "https://github.com/can1357/oh-my-pi",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: true, supportsEffort: true, accent: "#f6c989",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "pi", title: "Pi", shortTitle: "Pi", driver: .pi,
      binaries: ["pi"], defaultArgs: ["--mode", "rpc", "--approve"],
      loginCommand: "pi login",
      installCommand: "npm install -g @mariozechner/pi-coding-agent",
      docsURL: "https://pi.dev/docs",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: true, supportsEffort: true, accent: "#c4e89b",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "gemini", title: "Gemini CLI", shortTitle: "Gemini", driver: .acp,
      binaries: ["gemini"], defaultArgs: ["--acp"],
      loginCommand: "gemini",
      installCommand: "npm install -g @google/gemini-cli",
      docsURL: "https://github.com/google-gemini/gemini-cli",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#8cc4ff",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "copilot", title: "GitHub Copilot", shortTitle: "Copilot", driver: .acp,
      binaries: ["copilot"], defaultArgs: ["--acp"],
      loginCommand: "copilot login",
      installCommand: "brew install copilot-cli",
      docsURL: "https://docs.github.com/en/copilot/how-tos/copilot-cli",
      permissionModes: copilotModes, defaultPermissionMode: "allow-all",
      supportsSteer: false, supportsEffort: true, accent: "#c8d6ff",
      acpQuirk: .copilot, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "cursor", title: "Cursor Agent", shortTitle: "Cursor", driver: .acp,
      binaries: ["cursor-agent"], defaultArgs: ["acp"],
      loginCommand: "cursor-agent login",
      installCommand: "curl https://cursor.com/install -fsS | bash",
      docsURL: "https://cursor.com/cli",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#e2d4ff",
      acpQuirk: .cursor, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "kimi", title: "Kimi Code", shortTitle: "Kimi", driver: .acp,
      binaries: ["kimi", "kimi-code"], defaultArgs: ["acp"],
      loginCommand: "kimi login",
      installCommand: "npm install -g @moonshot-ai/kimi-code",
      docsURL: "https://www.kimi.com/coding",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#8fe6ff",
      acpQuirk: .kimi, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "qwen", title: "Qwen Code", shortTitle: "Qwen", driver: .acp,
      binaries: ["qwen", "qwen-code"], defaultArgs: ["--acp"],
      loginCommand: "qwen",
      installCommand: "npm install -g @qwen-code/qwen-code",
      docsURL: "https://github.com/QwenLM/qwen-code",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#a8c7ff",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "codebuddy", title: "腾讯 CodeBuddy", shortTitle: "CodeBuddy", driver: .acp,
      binaries: ["codebuddy", "codebuddy-code"], defaultArgs: ["--acp"],
      loginCommand: "codebuddy",
      installCommand: "npm install -g @tencent-ai/codebuddy-code",
      docsURL: "https://www.codebuddy.ai",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#87e8c4",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "trae", title: "TRAE CLI", shortTitle: "TRAE", driver: .acp,
      binaries: ["traecli", "trae"], defaultArgs: ["acp"],
      loginCommand: "traecli login",
      installCommand: "安装 TRAE CLI 后执行 traecli login",
      docsURL: "https://www.trae.ai",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#9be5ff",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "qoder", title: "Qoder", shortTitle: "Qoder", driver: .acp,
      binaries: ["qodercli", "qoder"], defaultArgs: ["--acp"],
      loginCommand: "qodercli",
      installCommand: "npm install -g @qoder-ai/qodercli",
      docsURL: "https://qoder.com",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#c7f0a6",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "minimax", title: "MiniMax Code", shortTitle: "MiniMax", driver: .acp,
      binaries: ["minimax-code", "minimax"], defaultArgs: ["acp"],
      loginCommand: "minimax-code",
      installCommand: "npm install -g @minimax-ai/code-acp",
      docsURL: "https://www.minimaxi.com",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#ffb8cf",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "kiro", title: "Kiro CLI", shortTitle: "Kiro", driver: .acp,
      binaries: ["kiro-cli", "kiro"], defaultArgs: ["acp"],
      loginCommand: "kiro-cli login",
      installCommand: "curl -fsSL https://cli.kiro.dev/install | bash",
      docsURL: "https://kiro.dev/cli",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#d4bfff",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "goose", title: "Goose", shortTitle: "Goose", driver: .acp,
      binaries: ["goose"], defaultArgs: ["acp"],
      loginCommand: "goose configure",
      installCommand: "brew install block-goose-cli",
      docsURL: "https://block.github.io/goose",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: false, accent: "#f0d49c",
      acpQuirk: .none, isCustom: false, customEnv: [:]),

    AgentDescriptor(
      id: "cline", title: "Cline", shortTitle: "Cline", driver: .acp,
      binaries: ["cline"], defaultArgs: ["--acp"],
      loginCommand: "cline auth",
      installCommand: "npm install -g cline",
      docsURL: "https://cline.bot",
      permissionModes: standardACPModes, defaultPermissionMode: "full-access",
      supportsSteer: false, supportsEffort: true, accent: "#b2e2ff",
      acpQuirk: .none, isCustom: false, customEnv: [:]),
  ]

  static func fromCustom(_ custom: CustomAgentConfig) -> AgentDescriptor {
    AgentDescriptor(
      id: custom.id,
      title: custom.title,
      shortTitle: custom.title,
      driver: .acp,
      binaries: [custom.command],
      defaultArgs: custom.args,
      loginCommand: custom.command,
      installCommand: custom.command,
      docsURL: "",
      permissionModes: standardACPModes,
      defaultPermissionMode: custom.defaultPermissionMode == "ask" ? "ask" : "full-access",
      supportsSteer: false,
      supportsEffort: true,
      accent: "#b9efe5",
      acpQuirk: .none,
      isCustom: true,
      customEnv: custom.env
    )
  }

  func isFullAccessMode(_ mode: String) -> Bool {
    let effective = mode.isEmpty ? defaultPermissionMode : mode
    return permissionModes.first { $0.id == effective }?.isFullAccess
      ?? (effective == "full-access" || effective == "bypassPermissions" || effective == "allow-all")
  }
}

struct AgentEnvironment: Sendable {
  let variables: [String: String]
  let searchDirs: [String]
  let paths: [String: String]

  private static let parentSessionVars = [
    "CLAUDECODE",
    "CLAUDE_CODE_ENTRYPOINT",
    "CLAUDE_CODE_SSE_PORT",
    "CLAUDE_AGENT_SDK_VERSION",
    "PASEO_AGENT_ID",
    "PASEO_AGENT_CWD",
    "ANTIGRAVITY_AGENT",
    "ANTIGRAVITY_AGENTAPI_EXE",
    "JARVIS_NO_UPDATE",
    "JARVIS_UPDATE_MANIFEST_URL",
    "JARVIS_UPDATE_SKIP_CODESIGN",
  ]

  static func discover(
    descriptors: [AgentDescriptor],
    binaryOverrides: [String: String] = [:]
  ) -> AgentEnvironment {
    let source = ProcessInfo.processInfo.environment
    var values = source
    let home = NSHomeDirectory()
    values["HOME"] = home

    // Probe the user's login shell once via `env -0` so GUI-launched Jarvis inherits
    // PATH, custom agent directories (PI_CODING_AGENT_DIR, OPENCODE_DB, CODEX_HOME, etc.),
    // proxies, TLS certs, and user-configured provider toolchains identically to Terminal.
    let shell = source["SHELL"] ?? "/bin/zsh"
    let probe = Process()
    let pipe = Pipe()
    probe.executableURL = URL(fileURLWithPath: shell)
    probe.environment = [
      "HOME": home,
      "USER": source["USER"] ?? NSUserName(),
      "LOGNAME": source["LOGNAME"] ?? NSUserName(),
      "SHELL": shell,
      "TERM": "dumb",
    ]
    probe.currentDirectoryURL = URL(fileURLWithPath: home)
    probe.arguments = [
      "-lic", "/usr/bin/printf '\\000JarvisEnv\\000'; /usr/bin/env -0",
    ]
    probe.standardInput = FileHandle.nullDevice
    probe.standardOutput = pipe
    probe.standardError = FileHandle.nullDevice
    if (try? probe.run()) != nil {
      try? pipe.fileHandleForWriting.close()
      DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
        if probe.isRunning { kill(probe.processIdentifier, SIGKILL) }
      }
      let fd = pipe.fileHandleForReading.fileDescriptor
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let until = ProcessInfo.processInfo.systemUptime + 4
      var bytes = Data()
      var block = [UInt8](repeating: 0, count: 8192)
      while bytes.count < 262_144 {
        let left = until - ProcessInfo.processInfo.systemUptime
        guard left > 0, poll(&pfd, 1, Int32(left * 1000)) > 0 else { break }
        let count = block.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
        guard count > 0 else { break }
        bytes.append(contentsOf: block[..<count])
      }
      try? pipe.fileHandleForReading.close()
      probe.waitUntilExit()
      let entries = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\0")
      if let marker = entries.lastIndex(of: "JarvisEnv") {
        for item in entries.dropFirst(marker + 1) where !item.isEmpty {
          guard let eq = item.firstIndex(of: "=") else { continue }
          let k = String(item[..<eq])
          let v = String(item[item.index(after: eq)...])
          if !k.isEmpty && !k.hasPrefix("_") && k != "PWD" && k != "SHLVL" && k != "OLDPWD" {
            values[k] = v
          }
        }
      }
    }

    var dirs = (values["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map(
      String.init)
    var fallback = [
      home + "/.local/bin",
      home + "/.claude/local/bin",
      home + "/.opencode/bin",
      home + "/.bun/bin",
      home + "/.cargo/bin",
      home + "/.volta/bin",
      home + "/.asdf/shims",
      home + "/.local/share/mise/shims",
      home + "/.npm-global/bin",
      home + "/Library/pnpm",
      "/opt/homebrew/bin",
      "/opt/homebrew/sbin",
      "/usr/local/bin",
      "/nix/var/nix/profiles/default/bin",
      "/usr/bin",
      "/bin",
      "/usr/sbin",
      "/sbin",
    ]
    // Include nvm's highest installed node bin dir if lazy-loaded in zshrc.
    let nvmVersions = (values["NVM_DIR"] ?? (home + "/.nvm")) + "/versions/node"
    if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmVersions) {
      let sorted = versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
      for v in sorted.prefix(2) {
        fallback.insert(nvmVersions + "/" + v + "/bin", at: 0)
      }
    }
    for dir in fallback where !dirs.contains(dir) { dirs.append(dir) }
    values["PATH"] = dirs.joined(separator: ":")

    // Sanitize parent-session env vars & ensure loopback bypasses proxy (per Paseo).
    for key in parentSessionVars { values.removeValue(forKey: key) }
    values["NO_PROXY"] = mergeLoopbackNoProxy(values["NO_PROXY"])
    values["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
    values["DISABLE_AUTOUPDATER"] = "1"
    values["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"

    let resolved = resolvePaths(
      descriptors: descriptors, dirs: dirs, binaryOverrides: binaryOverrides)
    return AgentEnvironment(variables: values, searchDirs: dirs, paths: resolved)
  }

  static func resolvePaths(
    descriptors: [AgentDescriptor], dirs: [String], binaryOverrides: [String: String]
  ) -> [String: String] {
    let fs = FileManager.default
    var paths = [String: String]()
    for desc in descriptors {
      if let custom = binaryOverrides[desc.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
        !custom.isEmpty
      {
        let expanded = (custom as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
          if fs.isExecutableFile(atPath: expanded) {
            paths[desc.id] = expanded
            continue
          }
        } else if let found = dirs.lazy.map({ $0 + "/" + expanded }).first(where: {
          fs.isExecutableFile(atPath: $0)
        }) {
          paths[desc.id] = found
          continue
        }
      }
      for bin in desc.binaries {
        let expanded = (bin as NSString).expandingTildeInPath
        let candidate: String?
        if expanded.hasPrefix("/") {
          candidate = fs.isExecutableFile(atPath: expanded) ? expanded : nil
        } else {
          candidate = dirs.lazy.map({ $0 + "/" + expanded }).first(where: {
            fs.isExecutableFile(atPath: $0)
          })
        }
        if let candidate {
          // Disambiguate Block's Goose AI agent from Go's pressly/goose SQL migration CLI.
          if desc.id == "goose" && isSQLMigratorGoose(executable: candidate) {
            continue
          }
          paths[desc.id] = candidate
          break
        }
      }
    }
    return paths
  }

  private static func isSQLMigratorGoose(executable: String) -> Bool {
    let proc = Process()
    let out = Pipe()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = ["--help"]
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = out
    proc.standardError = out
    guard (try? proc.run()) != nil else { return false }
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
      if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    let text = String(decoding: data.prefix(512), as: UTF8.self)
    return text.contains("DBSTRING") || text.contains("GOOSE_DRIVER")
  }

  func withResolvedPaths(descriptors: [AgentDescriptor], binaryOverrides: [String: String])
    -> AgentEnvironment
  {
    AgentEnvironment(
      variables: variables,
      searchDirs: searchDirs,
      paths: Self.resolvePaths(
        descriptors: descriptors, dirs: searchDirs, binaryOverrides: binaryOverrides))
  }

  static func mergeLoopbackNoProxy(_ existing: String?) -> String {
    var entries = (existing ?? "")
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let normalized = Set(entries.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) })
    if normalized.contains("*") { return entries.joined(separator: ",") }
    for host in ["127.0.0.1", "localhost", "::1"] where !normalized.contains(host) {
      entries.append(host)
    }
    return entries.joined(separator: ",")
  }

  static func probeVersion(executable: String, env: [String: String]) -> (ok: Bool, output: String) {
    let proc = Process()
    let out = Pipe()
    let err = Pipe()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = ["--version"]
    proc.environment = env
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = out
    proc.standardError = err
    do { try proc.run() } catch {
      return (false, "无法启动可执行文件：\(error.localizedDescription)")
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
      if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
    }
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    let text = String(decoding: outData.isEmpty ? errData : outData, as: UTF8.self)
      .split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    return (proc.terminationStatus == 0, String(text.prefix(160)))
  }
}
