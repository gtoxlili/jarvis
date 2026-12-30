import AppKit
import Foundation

// Pure Swift in-app auto-updater with Ed25519 signature verification and strict
// busy-aware idle restart protection (never interrupts active voice calls,
// running Coding Agent tasks, unanswered permission prompts, or open panels).
@MainActor final class Updater {
  enum BusyReason: String, Equatable {
    case activeCall = "正在进行实时语音通话"
    case agentWorking = "Coding Agent 正在执行任务"
    case waitingForUser = "有待你确认的权限或问题"
    case windowOpen = "窗口处于打开状态"
    case userActive = "屏幕未进入空闲"

    var blocksManualApplyWithoutConfirm: Bool {
      switch self {
      case .activeCall, .agentWorking, .waitingForUser: return true
      case .windowOpen, .userActive: return false
      }
    }
  }

  struct ManifestPlatform: Codable, Equatable {
    let url: String
    let signature: String
    let sha256: String?
  }

  struct Manifest: Codable, Equatable {
    let version: String
    let build: Int?
    let notes: String?
    let pubDate: String?
    let platforms: [String: ManifestPlatform]

    enum CodingKeys: String, CodingKey {
      case version, build, notes, platforms
      case pubDate = "pub_date"
    }
  }

  struct StagedUpdate {
    let version: String
    let notes: String
    let pubDate: String
    let archiveURL: URL
    let stagingDir: URL
    let verifiedAppURL: URL
  }

  enum Phase: String {
    case idle
    case checking
    case upToDate
    case available
    case downloading
    case ready
    case installing
    case error
  }

  static let defaultManifestURL =
    "https://github.com/gtoxlili/jarvis/releases/latest/download/latest.json"

  private let store: ConfigStore
  private let currentVersion: String
  private let currentBuild: String
  private let bundleID: String
  private let bundleURL: URL
  private let publicKeyBase64: String
  private let manifestURLString: String
  private let busyCheck: () -> BusyReason?
  private let onStateChange: (Object) -> Void

  private let session: URLSession
  private var phase: Phase = .idle
  private var latestVersion: String?
  private var latestNotes: String = ""
  private var latestPubDate: String = ""
  private var downloadProgress: Double = 0
  private var errorMessage: String?
  private var lastCheckedAt: Date?
  private var staged: StagedUpdate?
  private var inFlight = false
  private var idleSince: ContinuousClock.Instant?

  private var initialTimer: Task<Void, Never>?
  private var periodicTimer: Task<Void, Never>?
  private var idleTimer: Task<Void, Never>?

  var isUpdateReady: Bool { phase == .ready && staged != nil }
  var readyVersion: String? { staged?.version }

  init(
    store: ConfigStore,
    currentVersion: String? = nil,
    currentBuild: String? = nil,
    bundleID: String? = nil,
    bundleURL: URL? = nil,
    publicKeyBase64: String = UpdaterIdentity.publicKeyBase64,
    manifestURLString: String? = nil,
    busyCheck: @escaping () -> BusyReason?,
    onStateChange: @escaping (Object) -> Void
  ) {
    self.store = store
    self.currentVersion =
      currentVersion
      ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
      ?? "0.1.0"
    self.currentBuild =
      currentBuild
      ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
      ?? "1"
    self.bundleID = bundleID ?? Bundle.main.bundleIdentifier ?? "work.gtio.jarvis"
    self.bundleURL = bundleURL ?? Bundle.main.bundleURL
    self.publicKeyBase64 = publicKeyBase64
    let envOverride = ProcessInfo.processInfo.environment["JARVIS_UPDATE_MANIFEST_URL"]
    let plistURL = Bundle.main.object(forInfoDictionaryKey: "JarvisUpdateManifestURL") as? String
    self.manifestURLString =
      manifestURLString ?? envOverride ?? plistURL ?? Self.defaultManifestURL
    self.busyCheck = busyCheck
    self.onStateChange = onStateChange

    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 20
    cfg.timeoutIntervalForResource = 300
    self.session = URLSession(configuration: cfg)
  }

  func start() {
    UpdateInstall.cleanupLeftovers(near: bundleURL)
    guard ProcessInfo.processInfo.environment["JARVIS_NO_UPDATE"] != "1" else { return }

    // Initial background check 90s after launch so startup stays fast and quiet.
    initialTimer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(90))
      guard let self, !Task.isCancelled else { return }
      if self.store.config.autoUpdate {
        await self.checkForUpdates(manual: false)
      }
    }

    // Periodic check every 6 hours.
    periodicTimer = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(6 * 3600))
        guard let self, !Task.isCancelled else { return }
        if self.store.config.autoUpdate {
          await self.checkForUpdates(manual: false)
        }
      }
    }

    // Idle poll every 60s to apply a verified background update only when truly idle.
    idleTimer = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(60))
        guard let self, !Task.isCancelled else { return }
        self.evaluateIdleAutoApply()
      }
    }
  }

  func stop() {
    initialTimer?.cancel()
    periodicTimer?.cancel()
    idleTimer?.cancel()
    initialTimer = nil
    periodicTimer = nil
    idleTimer = nil
    session.invalidateAndCancel()
  }

  func onSystemWake() {
    guard ProcessInfo.processInfo.environment["JARVIS_NO_UPDATE"] != "1",
      store.config.autoUpdate
    else { return }
    if let last = lastCheckedAt, Date().timeIntervalSince(last) < 1800 { return }
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(15))
      await self?.checkForUpdates(manual: false)
    }
  }

  func onActivityStateChanged() {
    if busyCheck() != nil {
      idleSince = nil
    } else if staged != nil && idleSince == nil {
      idleSince = .now
    }
  }

  var statePayload: Object {
    let busy = busyCheck()
    var payload: Object = [
      "phase": phase.rawValue,
      "currentVersion": currentVersion,
      "currentBuild": currentBuild,
      "notes": latestNotes,
      "pubDate": latestPubDate,
      "progress": downloadProgress,
      "autoUpdate": store.config.autoUpdate,
      "busy": busy?.blocksManualApplyWithoutConfirm == true,
      "ready": isUpdateReady,
    ]
    if let latestVersion { payload["latestVersion"] = latestVersion }
    if let errorMessage { payload["error"] = errorMessage }
    if let lastCheckedAt { payload["lastCheckedAt"] = Int(lastCheckedAt.timeIntervalSince1970 * 1000) }
    if let busyReason = busy?.rawValue { payload["busyReason"] = busyReason }
    return payload
  }

  private func publish() {
    onStateChange(["type": "update", "data": statePayload])
  }

  func setAutoUpdate(_ enabled: Bool) throws -> Object {
    try store.update { $0.autoUpdate = enabled }
    if enabled && staged != nil {
      onActivityStateChanged()
    }
    publish()
    return statePayload
  }

  // MARK: - Check & Background Download

  func checkForUpdates(manual: Bool) async {
    guard !inFlight else { return }
    inFlight = true
    defer { inFlight = false }

    if manual {
      phase = .checking
      errorMessage = nil
      publish()
    }

    do {
      let url = try Services.validatedHTTPSURL(manifestURLString, allowLocalHTTP: true)
      var req = URLRequest(url: url, timeoutInterval: 20)
      req.cachePolicy = .reloadIgnoringLocalCacheData
      req.setValue("Jarvis/\(currentVersion)", forHTTPHeaderField: "User-Agent")
      let (data, response) = try await session.data(for: req)
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      lastCheckedAt = Date()

      if code == 404 {
        // Private repository or no published release yet: treat silently in background.
        if manual {
          phase = .upToDate
          errorMessage = nil
          publish()
        }
        return
      }
      guard code == 200 else {
        throw Notice("检查更新失败（HTTP \(code)）")
      }
      let manifest = try JSONDecoder().decode(Manifest.self, from: data)
      guard let remoteVer = UpdateInstall.SemVer(manifest.version),
        let localVer = UpdateInstall.SemVer(currentVersion)
      else {
        throw Notice("更新清单中的版本号格式无效")
      }

      if remoteVer <= localVer {
        phase = .upToDate
        latestVersion = nil
        latestNotes = ""
        latestPubDate = ""
        errorMessage = nil
        publish()
        return
      }

      guard let platform = manifest.platforms["macos-aarch64"] else {
        throw Notice("更新清单中缺少 Apple Silicon 安装包信息")
      }

      // If this exact version is already downloaded and verified, stay ready!
      if let staged, staged.version == manifest.version,
        FileManager.default.fileExists(atPath: staged.verifiedAppURL.path)
      {
        latestVersion = manifest.version
        latestNotes = manifest.notes ?? ""
        latestPubDate = manifest.pubDate ?? ""
        phase = .ready
        errorMessage = nil
        publish()
        return
      }

      latestVersion = manifest.version
      latestNotes = manifest.notes ?? ""
      latestPubDate = manifest.pubDate ?? ""
      phase = .available
      errorMessage = nil
      publish()

      // Download and cryptographically verify in the background immediately.
      try await downloadAndStage(manifest: manifest, platform: platform)
    } catch {
      if manual {
        phase = .error
        errorMessage = error.localizedDescription
        publish()
      }
    }
  }

  private func downloadAndStage(manifest: Manifest, platform: ManifestPlatform) async throws {
    let downloadURL = try Services.validatedHTTPSURL(platform.url, allowLocalHTTP: true)
    phase = .downloading
    downloadProgress = 0.05
    publish()

    var req = URLRequest(url: downloadURL, timeoutInterval: 180)
    req.setValue("Jarvis/\(currentVersion)", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await session.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard code == 200, !data.isEmpty else {
      throw Notice("下载更新包失败（HTTP \(code)）")
    }
    downloadProgress = 0.75
    publish()

    // 1. Verify Ed25519 signature over raw archive bytes BEFORE touching disk or tar.
    try UpdateInstall.verifyEd25519Signature(
      archiveData: data, signatureBase64: platform.signature, publicKeyBase64: publicKeyBase64)
    try UpdateInstall.verifySHA256(archiveData: data, expectedHex: platform.sha256)

    downloadProgress = 0.9
    publish()

    // 2. Write verified archive to dedicated staging folder under ~/.jarvis/updates/ and extract + verify bundle.
    let cacheBase = store.layout.updatesDir
    let stagingDir = cacheBase.appendingPathComponent("stage-\(manifest.version)-\(UUID().uuidString.prefix(6))", isDirectory: true)
    let fs = FileManager.default
    try? fs.removeItem(at: cacheBase)
    try fs.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    let archiveURL = stagingDir.appendingPathComponent("update.app.tar.gz")
    try data.write(to: archiveURL, options: .atomic)

    let currentTeam = UpdateInstall.teamIdentifier(of: bundleURL)
    let verifySign = ProcessInfo.processInfo.environment["JARVIS_UPDATE_SKIP_CODESIGN"] != "1"
    let extracted = try await Task.detached(priority: .utility) { [bundleID, currentVersion] in
      try UpdateInstall.extractAndVerifyBundle(
        archiveURL: archiveURL,
        stagingDir: stagingDir.appendingPathComponent("unpacked", isDirectory: true),
        expectedBundleID: bundleID,
        currentVersion: currentVersion,
        expectedTeamID: currentTeam,
        verifyCodeSign: verifySign)
    }.value

    staged = StagedUpdate(
      version: extracted.version,
      notes: manifest.notes ?? "",
      pubDate: manifest.pubDate ?? "",
      archiveURL: archiveURL,
      stagingDir: stagingDir,
      verifiedAppURL: extracted.appURL)
    downloadProgress = 1.0
    phase = .ready
    errorMessage = nil
    idleSince = busyCheck() == nil ? .now : nil
    publish()
  }

  // MARK: - Apply & Idle Guard

  private func evaluateIdleAutoApply() {
    guard store.config.autoUpdate, staged != nil, !inFlight else { return }
    guard busyCheck() == nil else {
      idleSince = nil
      return
    }
    guard let since = idleSince else {
      idleSince = .now
      return
    }
    // Require 60s continuous idle (screen asleep/locked, window hidden, no call, no agent task).
    if since.duration(to: .now) >= .seconds(60) {
      try? applyUpdate(force: false, relaunch: true)
    }
  }

  func applyUpdate(force: Bool, relaunch: Bool = true) throws {
    guard !inFlight else { throw Notice("更新正在处理中") }
    guard let staged else { throw Notice("没有可安装的更新") }
    if let reason = busyCheck() {
      if !force && reason.blocksManualApplyWithoutConfirm {
        throw Notice("\(reason.rawValue)，为避免打断当前工作，请稍后再更新或确认强制重启。")
      }
      if !force && !relaunch {
        throw Notice(reason.rawValue)
      }
    }

    inFlight = true
    phase = .installing
    publish()

    do {
      try UpdateInstall.atomicSwap(stagedApp: staged.verifiedAppURL, targetApp: bundleURL)
      try? FileManager.default.removeItem(at: staged.stagingDir)
      self.staged = nil
      if relaunch {
        try UpdateInstall.spawnRelaunchHelper(
          targetApp: bundleURL, waitForPID: ProcessInfo.processInfo.processIdentifier)
        NSApp.terminate(nil)
      }
      inFlight = false
    } catch {
      inFlight = false
      phase = .error
      errorMessage = error.localizedDescription
      publish()
      throw error
    }
  }
}
