import AppKit
import CryptoKit
import Foundation

// Safe, verifiable macOS .app bundle upgrade primitives modeled on Candlewick & Pier.
// Every step fails closed: Ed25519 signature check -> SHA-256 check -> tar path/symlink
// traversal inspection -> Info.plist bundle ID & SemVer check -> codesign + Team ID check ->
// same-volume atomic two-rename swap with rollback -> detached PID-wait relaunch.
enum UpdateInstall {
  struct SemVer: Comparable, Equatable, CustomStringConvertible, Sendable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?

    init?(_ raw: String) {
      let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
      let mainAndPre = cleaned.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
      let coreParts = mainAndPre[0].split(separator: ".").map(String.init)
      guard coreParts.count == 3,
        let maj = Int(coreParts[0]), maj >= 0,
        let min = Int(coreParts[1]), min >= 0,
        let pat = Int(coreParts[2]), pat >= 0
      else { return nil }
      self.major = maj
      self.minor = min
      self.patch = pat
      self.prerelease = mainAndPre.count > 1 && !mainAndPre[1].isEmpty ? String(mainAndPre[1]) : nil
    }

    var description: String {
      if let prerelease { return "\(major).\(minor).\(patch)-\(prerelease)" }
      return "\(major).\(minor).\(patch)"
    }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
      if lhs.major != rhs.major { return lhs.major < rhs.major }
      if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
      if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
      switch (lhs.prerelease, rhs.prerelease) {
      case (nil, nil): return false
      case (.some, nil): return true   // prerelease < release
      case (nil, .some): return false
      case (.some(let a), .some(let b)): return a < b
      }
    }
  }

  // MARK: - Cryptographic Verification

  static func verifyEd25519Signature(
    archiveData: Data, signatureBase64: String, publicKeyBase64: String
  ) throws {
    guard let pubRaw = Data(base64Encoded: publicKeyBase64),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw)
    else { throw Notice("更新公钥格式无效") }
    guard let sigRaw = Data(base64Encoded: signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
      sigRaw.count == 64
    else { throw Notice("更新包签名格式无效") }
    guard publicKey.isValidSignature(sigRaw, for: archiveData) else {
      throw Notice("更新包 Ed25519 签名校验失败，已拒绝安装")
    }
  }

  static func verifySHA256(archiveData: Data, expectedHex: String?) throws {
    guard let expectedHex = expectedHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !expectedHex.isEmpty
    else { return }
    let digest = SHA256.hash(data: archiveData)
    let actual = digest.map { String(format: "%02x", $0) }.joined()
    guard actual == expectedHex else {
      throw Notice("更新包 SHA-256 校验失败，文件可能已损坏")
    }
  }

  // MARK: - Tar Archive Safety Validation

  static func inspectTarArchive(_ archiveURL: URL) throws -> String {
    let listOut = try runTool("/usr/bin/tar", ["-tzf", archiveURL.path])
    let entries = listOut.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    guard !entries.isEmpty else { throw Notice("更新包为空") }

    var rootApps = Set<String>()
    for rawEntry in entries {
      var entry = rawEntry
      while entry.hasPrefix("./") { entry = String(entry.dropFirst(2)) }
      if entry.isEmpty || entry == "." { continue }
      guard !entry.hasPrefix("/") else {
        throw Notice("更新包包含非法绝对路径：\(entry)")
      }
      let components = entry.split(separator: "/").map(String.init)
      guard !components.contains("..") else {
        throw Notice("更新包包含路径穿越项：\(entry)")
      }
      guard let first = components.first, first.hasSuffix(".app") else {
        throw Notice("更新包顶层内容必须为单个 .app 包")
      }
      rootApps.insert(first)
    }
    guard rootApps.count == 1, let appName = rootApps.first else {
      throw Notice("更新包必须且只能包含一个 .app 包")
    }

    // Also inspect verbose listing (combining stderr for BSD/GNU tar portability) to catch
    // escaping symlinks, hardlinks, or special device nodes. Always fail closed.
    let verbose = try runTool("/usr/bin/tar", ["-tvzf", archiveURL.path], combineStderr: true)
    let verboseLines = verbose.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    guard !verboseLines.isEmpty else {
      throw Notice("无法读取更新包详细清单，已拒绝安装")
    }

    for str in verboseLines {
      guard let mode = str.first else { continue }
      // Only regular files, directories, and verified symlinks are allowed in an app archive.
      if mode == "h" || str.contains(" link to ") {
        throw Notice("更新包包含硬链接，已拒绝安装")
      }
      if mode == "l" {
        guard let arrowRange = str.range(of: " -> ") else {
          throw Notice("更新包包含无法解析的符号链接，已拒绝安装")
        }
        let target = String(str[arrowRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        let beforeArrow = String(str[..<arrowRange.lowerBound])
        guard let entryPath = beforeArrow.split(separator: " ").last.map(String.init),
          !entryPath.isEmpty
        else {
          throw Notice("更新包包含无法解析的符号链接路径，已拒绝安装")
        }
        try validateSymlink(entryPath: entryPath, target: target, appName: appName)
      } else if mode != "-" && mode != "d" {
        throw Notice("更新包包含不支持的文件类型，已拒绝安装")
      }
    }
    return appName
  }

  /// Deterministically verifies a tar symlink target stays strictly inside `appName`
  /// without relying on platform-specific `Foundation.URL.standardized` behavior.
  static func validateSymlink(entryPath: String, target: String, appName: String) throws {
    guard !target.isEmpty else {
      throw Notice("更新包包含空符号链接，已拒绝安装")
    }
    if target.hasPrefix("/") {
      throw Notice("更新包包含绝对路径符号链接，已拒绝安装")
    }
    var normalized = entryPath
    while normalized.hasPrefix("./") { normalized = String(normalized.dropFirst(2)) }
    var stack = normalized.split(separator: "/").map(String.init)
    guard !stack.isEmpty else {
      throw Notice("更新包符号链接路径无效，已拒绝安装")
    }
    // Start from the directory containing the symlink.
    stack.removeLast()
    guard stack.first == appName else {
      throw Notice("更新包符号链接位于应用包之外，已拒绝安装")
    }
    for part in target.split(separator: "/").map(String.init) {
      if part.isEmpty || part == "." { continue }
      if part == ".." {
        if stack.count <= 1 {
          // Stepping above `appName/` escapes the bundle root!
          throw Notice("更新包包含越界符号链接，已拒绝安装")
        }
        stack.removeLast()
      } else {
        stack.append(part)
      }
    }
    guard stack.first == appName else {
      throw Notice("更新包包含越界符号链接，已拒绝安装")
    }
  }

  // MARK: - Extract, Inspect Bundle & Verify Code Signature

  static func extractAndVerifyBundle(
    archiveURL: URL,
    stagingDir: URL,
    expectedBundleID: String,
    currentVersion: String,
    expectedTeamID: String?,
    verifyCodeSign: Bool = true
  ) throws -> (appURL: URL, version: String) {
    let appName = try inspectTarArchive(archiveURL)
    let fs = FileManager.default
    try fs.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    _ = try runTool("/usr/bin/tar", ["-xzf", archiveURL.path, "-C", stagingDir.path])

    let stagedApp = stagingDir.appendingPathComponent(appName, isDirectory: true)
    var isDir: ObjCBool = false
    guard fs.fileExists(atPath: stagedApp.path, isDirectory: &isDir), isDir.boolValue else {
      throw Notice("解压后未找到应用包")
    }

    // Defense-in-depth: walk the extracted bundle and verify every symlink resolves inside stagedApp.
    let canonicalRoot = stagedApp.resolvingSymlinksInPath().path
    if let enumerator = fs.enumerator(
      at: stagedApp, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [])
    {
      for case let itemURL as URL in enumerator {
        if (try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
          let target = try fs.destinationOfSymbolicLink(atPath: itemURL.path)
          let relEntry = itemURL.path.replacingOccurrences(of: stagingDir.path + "/", with: "")
          try validateSymlink(entryPath: relEntry, target: target, appName: appName)
          let resolved = itemURL.resolvingSymlinksInPath().path
          if resolved != canonicalRoot && !resolved.hasPrefix(canonicalRoot + "/") {
            throw Notice("更新包解压后包含越界符号链接，已拒绝安装")
          }
        }
      }
    }

    let plistURL = stagedApp.appendingPathComponent("Contents/Info.plist")
    guard let plistData = try? Data(contentsOf: plistURL),
      let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? Object
    else { throw Notice("更新包缺少有效的 Info.plist") }

    guard let bundleID = plist["CFBundleIdentifier"] as? String, bundleID == expectedBundleID else {
      throw Notice("更新包的应用标识与当前版本不匹配")
    }
    guard let newVerStr = plist["CFBundleShortVersionString"] as? String,
      let newVer = SemVer(newVerStr),
      let curVer = SemVer(currentVersion)
    else { throw Notice("更新包版本号格式无效") }
    guard newVer > curVer else {
      throw Notice("更新包版本 \(newVerStr) 不高于当前版本 \(currentVersion)")
    }
    guard let execName = plist["CFBundleExecutable"] as? String, !execName.isEmpty else {
      throw Notice("更新包缺少主可执行文件声明")
    }
    let execPath = stagedApp.appendingPathComponent("Contents/MacOS/\(execName)").path
    guard fs.isExecutableFile(atPath: execPath) else {
      throw Notice("更新包主程序不可执行")
    }

    if verifyCodeSign {
      _ = try runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedApp.path])
      if let expectedTeamID, !expectedTeamID.isEmpty {
        let actualTeam = teamIdentifier(of: stagedApp)
        guard actualTeam == expectedTeamID else {
          throw Notice("更新包签名团队与当前应用不一致，已拒绝安装")
        }
      }
    }

    return (stagedApp, newVerStr)
  }

  static func teamIdentifier(of appURL: URL) -> String? {
    guard let info = try? runTool("/usr/bin/codesign", ["-dvv", appURL.path], combineStderr: true)
    else { return nil }
    for line in info.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("TeamIdentifier=") {
        let value = String(trimmed.dropFirst("TeamIdentifier=".count))
        return value == "not set" ? nil : value
      }
    }
    return nil
  }

  // MARK: - Same-Volume Atomic Swap & Relaunch

  static func atomicSwap(stagedApp: URL, targetApp: URL) throws {
    let fs = FileManager.default
    let parentDir = targetApp.deletingLastPathComponent()
    guard fs.isWritableFile(atPath: parentDir.path) else {
      throw Notice("无法写入 \(parentDir.path)。请先将 Jarvis 移至「应用程序」文件夹后再更新。")
    }

    // Move staged bundle onto the same volume as targetApp so rename() is atomic.
    let sameVolStage = parentDir.appendingPathComponent(
      ".\(targetApp.lastPathComponent).stage.\(UUID().uuidString)", isDirectory: true)
    let backupApp = parentDir.appendingPathComponent(
      ".\(targetApp.lastPathComponent).old.\(ProcessInfo.processInfo.processIdentifier)",
      isDirectory: true)

    try? fs.removeItem(at: sameVolStage)
    try? fs.removeItem(at: backupApp)
    do {
      try fs.moveItem(at: stagedApp, to: sameVolStage)
    } catch {
      // Cross-volume staging (e.g. /tmp -> /Applications): copy onto target volume first.
      try fs.copyItem(at: stagedApp, to: sameVolStage)
    }

    // Two-rename atomic swap with rollback guarantee.
    do {
      try fs.moveItem(at: targetApp, to: backupApp)
    } catch {
      try? fs.removeItem(at: sameVolStage)
      throw Notice("无法备份当前应用版本：\(error.localizedDescription)")
    }

    do {
      try fs.moveItem(at: sameVolStage, to: targetApp)
    } catch {
      // Restore original app immediately so user is never left without a working app.
      try? fs.moveItem(at: backupApp, to: targetApp)
      try? fs.removeItem(at: sameVolStage)
      throw Notice("替换应用失败，已恢复旧版本：\(error.localizedDescription)")
    }

    // Best-effort cleanup of backup (if still mapped in memory, next startup cleans it).
    try? fs.removeItem(at: backupApp)

    // Notify LaunchServices & Finder of the updated bundle.
    let lsregister =
      "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    if fs.isExecutableFile(atPath: lsregister) {
      _ = try? runTool(lsregister, ["-f", targetApp.path])
    }
    NSWorkspace.shared.noteFileSystemChanged(targetApp.path)
  }

  static func cleanupLeftovers(near targetApp: URL) {
    let fs = FileManager.default
    let parentDir = targetApp.deletingLastPathComponent()
    let appName = targetApp.lastPathComponent
    guard let items = try? fs.contentsOfDirectory(atPath: parentDir.path) else { return }
    for item in items {
      if item.hasPrefix(".\(appName).old.") || item.hasPrefix(".\(appName).stage.") {
        try? fs.removeItem(at: parentDir.appendingPathComponent(item))
      }
    }
  }

  static func spawnRelaunchHelper(targetApp: URL, waitForPID pid: Int32) throws {
    let script = """
      pid="$1"
      app="$2"
      i=0
      while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 150 ]; do
        sleep 0.2
        i=$((i + 1))
      done
      open -n "$app"
      """
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    helper.arguments = ["-c", script, "jarvis-relaunch", "\(pid)", targetApp.path]
    helper.standardInput = FileHandle.nullDevice
    helper.standardOutput = FileHandle.nullDevice
    helper.standardError = FileHandle.nullDevice
    try helper.run()
  }

  @discardableResult
  static func runTool(_ path: String, _ args: [String], combineStderr: Bool = false) throws -> String
  {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = combineStderr ? out : err
    try process.run()
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    let errData = combineStderr ? Data() : err.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let output = String(decoding: outData, as: UTF8.self)
    guard process.terminationStatus == 0 else {
      let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(
        in: .whitespacesAndNewlines)
      let msg = errText.isEmpty ? output.trimmingCharacters(in: .whitespacesAndNewlines) : errText
      throw Notice(msg.isEmpty ? "命令执行失败：\(path)" : msg)
    }
    return output
  }
}
