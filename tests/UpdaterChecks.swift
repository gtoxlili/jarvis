import CryptoKit
import Foundation

// contract: In-app auto-updater cryptographic verification, tar path-traversal defense,
// SemVer ordering, atomic bundle swap + rollback, and strict busy-aware restart guard.
@MainActor func runUpdaterChecks() async throws {
  // 1. SemVer comparison rules
  try expect(UpdateInstall.SemVer("0.1.1")! > UpdateInstall.SemVer("0.1.0")!, "patch bump")
  try expect(UpdateInstall.SemVer("0.2.0")! > UpdateInstall.SemVer("0.1.9")!, "minor bump")
  try expect(UpdateInstall.SemVer("0.1.0")! > UpdateInstall.SemVer("0.1.0-rc.1")!, "release > prerelease")
  try expect(!(UpdateInstall.SemVer("0.1.0")! > UpdateInstall.SemVer("0.1.0")!), "same version not newer")
  try expect(UpdateInstall.SemVer("v1.2.3") == UpdateInstall.SemVer("1.2.3"), "leading v stripped")

  let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
    "jarvis-updater-test-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: tmp) }

  // Helper to construct a real minimal macOS .app bundle
  func makeMockApp(at dir: URL, version: String, bundleID: String = "work.gtio.jarvis") throws -> URL {
    let app = dir.appendingPathComponent("Jarvis.app", isDirectory: true)
    let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
    try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
    let plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>\(bundleID)</string>
        <key>CFBundleShortVersionString</key><string>\(version)</string>
        <key>CFBundleVersion</key><string>2</string>
        <key>CFBundleExecutable</key><string>Jarvis</string>
      </dict></plist>
      """
    try plist.write(
      to: app.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
    let exec = macos.appendingPathComponent("Jarvis")
    try "#!/bin/sh\necho \(version)\n".write(to: exec, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exec.path)
    return app
  }

  // 2. Cross-language Ed25519 interop: sign in Node (scripts/sign-update.mjs), verify in Swift CryptoKit.
  let repoRoot = FileManager.default.currentDirectoryPath
  let signScript = URL(fileURLWithPath: repoRoot).appendingPathComponent("scripts/sign-update.mjs").path
  let keyFile = tmp.appendingPathComponent("test-key.json")
  let keygenJSON = try UpdateInstall.runTool("/usr/bin/env", ["node", signScript, "keygen"])
  try keygenJSON.write(to: keyFile, atomically: true, encoding: .utf8)
  let keyMeta = try JSONSerialization.jsonObject(with: Data(keygenJSON.utf8)) as! Object
  let pubB64 = keyMeta["publicKeyBase64"] as! String

  // Build v0.1.0 installed app and v0.1.1 update archive
  let installDir = tmp.appendingPathComponent("Applications", isDirectory: true)
  try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
  let installedApp = try makeMockApp(at: installDir, version: "0.1.0")

  let buildDir = tmp.appendingPathComponent("build-v2", isDirectory: true)
  _ = try makeMockApp(at: buildDir, version: "0.1.1")
  let archive = tmp.appendingPathComponent("Jarvis-0.1.1-arm64.app.tar.gz")
  _ = try UpdateInstall.runTool("/usr/bin/tar", ["-czf", archive.path, "-C", buildDir.path, "Jarvis.app"])

  let signJSON = try UpdateInstall.runTool(
    "/usr/bin/env", ["node", signScript, "sign", archive.path, "--key-file", keyFile.path])
  let signMeta = try JSONSerialization.jsonObject(with: Data(signJSON.utf8)) as! Object
  let sigB64 = signMeta["signature"] as! String
  let shaHex = signMeta["sha256"] as! String

  let archiveBytes = try Data(contentsOf: archive)
  try UpdateInstall.verifyEd25519Signature(
    archiveData: archiveBytes, signatureBase64: sigB64, publicKeyBase64: pubB64)
  try UpdateInstall.verifySHA256(archiveData: archiveBytes, expectedHex: shaHex)

  // Tampering a single byte must fail signature verification immediately!
  var tampered = archiveBytes
  tampered[tampered.count / 2] ^= 0xFF
  do {
    try UpdateInstall.verifyEd25519Signature(
      archiveData: tampered, signatureBase64: sigB64, publicKeyBase64: pubB64)
    throw CheckFailure.failed("tampered archive MUST fail Ed25519 check")
  } catch is Notice {}

  // 3. Tar path-traversal / escaping symlink defense (+ allow safe intra-bundle symlinks).
  try UpdateInstall.validateSymlink(
    entryPath: "Jarvis.app/Contents/Frameworks/Foo.framework/Current",
    target: "Versions/A",
    appName: "Jarvis.app")
  do {
    try UpdateInstall.validateSymlink(
      entryPath: "Jarvis.app/Contents/escape",
      target: "../../Jarvis.app/Contents/Info.plist",
      appName: "Jarvis.app")
    throw CheckFailure.failed("stepping out and back into appName MUST still be rejected")
  } catch is Notice {}

  let evilDir = tmp.appendingPathComponent("evil", isDirectory: true)
  let evilApp = evilDir.appendingPathComponent("Jarvis.app/Contents", isDirectory: true)
  try FileManager.default.createDirectory(at: evilApp, withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(
    atPath: evilApp.appendingPathComponent("escape").path,
    withDestinationPath: "../../../../etc/passwd")
  let evilTar = tmp.appendingPathComponent("evil.tar.gz")
  _ = try UpdateInstall.runTool("/usr/bin/tar", ["-czf", evilTar.path, "-C", evilDir.path, "Jarvis.app"])
  do {
    _ = try UpdateInstall.inspectTarArchive(evilTar)
    throw CheckFailure.failed("escaping symlink MUST be rejected")
  } catch is Notice {}

  // 4. Reject mismatched bundle identifier & non-newer version.
  let wrongIDDir = tmp.appendingPathComponent("wrong-id", isDirectory: true)
  _ = try makeMockApp(at: wrongIDDir, version: "0.2.0", bundleID: "com.evil.other")
  let wrongIDTar = tmp.appendingPathComponent("wrong-id.tar.gz")
  _ = try UpdateInstall.runTool("/usr/bin/tar", ["-czf", wrongIDTar.path, "-C", wrongIDDir.path, "Jarvis.app"])
  do {
    _ = try UpdateInstall.extractAndVerifyBundle(
      archiveURL: wrongIDTar,
      stagingDir: tmp.appendingPathComponent("stage-wrong"),
      expectedBundleID: "work.gtio.jarvis",
      currentVersion: "0.1.0",
      expectedTeamID: nil,
      verifyCodeSign: false)
    throw CheckFailure.failed("mismatched CFBundleIdentifier MUST be rejected")
  } catch is Notice {}

  // 5. Full extract + atomic swap upgrades 0.1.0 -> 0.1.1 cleanly!
  let extracted = try UpdateInstall.extractAndVerifyBundle(
    archiveURL: archive,
    stagingDir: tmp.appendingPathComponent("stage-good"),
    expectedBundleID: "work.gtio.jarvis",
    currentVersion: "0.1.0",
    expectedTeamID: nil,
    verifyCodeSign: false)
  try expectEqual(extracted.version, "0.1.1")
  try UpdateInstall.atomicSwap(stagedApp: extracted.appURL, targetApp: installedApp)

  let upgradedPlist = try Data(contentsOf: installedApp.appendingPathComponent("Contents/Info.plist"))
  let upgradedObj =
    try PropertyListSerialization.propertyList(from: upgradedPlist, format: nil) as! Object
  try expectEqual(
    upgradedObj["CFBundleShortVersionString"] as? String, "0.1.1",
    "atomicSwap replaced installed app with v0.1.1")

  // 6. Busy-guard blocks non-forced restart while call / agent / waiting request is active.
  let cfgDir = tmp.appendingPathComponent("cfg", isDirectory: true)
  let store = ConfigStore(directory: cfgDir)
  for busyReason: Updater.BusyReason in [.activeCall, .agentWorking, .waitingForUser] {
    try expect(
      busyReason.blocksManualApplyWithoutConfirm,
      "\(busyReason) must block unconfirmed restart")
  }
  // 7. Regression guard: every bridge payload passed to WKScriptMessageHandlerWithReply
  //    MUST be valid JSON/plist (zero Swift Optional<T>.none boxes), AND ~/.jarvis/
  //    layout stores secrets strictly in 0600 credentials.json separate from workspace/.
  try store.secrets.setRealtimeKey("sk-secret-test", for: "rt-1")
  let attrs = try FileManager.default.attributesOfItem(atPath: store.layout.credentialsFile.path)
  let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
  try expectEqual(perms & 0o777, 0o600, "credentials.json must have 0600 POSIX permissions")
  try expectEqual(store.secrets.realtimeKey(for: "rt-1"), "sk-secret-test", "secret round-trip")
  let cfgText = (try? String(contentsOf: store.layout.configFile, encoding: .utf8)) ?? ""
  try expect(!cfgText.contains("sk-secret-test"), "config.json must never contain secret keys")
  try expectEqual(store.layout.workspaceDir.lastPathComponent, "workspace", "default workspace under ~/.jarvis/workspace")

  let host = AgentHost(store: store)
  let up = Updater(
    store: store, currentVersion: "0.1.0", currentBuild: "1",
    bundleID: "work.gtio.jarvis", bundleURL: installedApp,
    busyCheck: { nil }, onStateChange: { _ in })
  try expect(JSONSerialization.isValidJSONObject(store.publicRealtimeState()), "realtimeState must be WebKit-serializable")
  try expect(JSONSerialization.isValidJSONObject(store.publicDecisionState()), "decisionState must be WebKit-serializable")
  try expect(JSONSerialization.isValidJSONObject(up.statePayload), "updateState must be WebKit-serializable")
  try expect(JSONSerialization.isValidJSONObject(host.settingsPayload), "agents settingsPayload must be WebKit-serializable")
}
