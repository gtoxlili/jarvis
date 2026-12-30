import AVFoundation
import AppKit
import Carbon.HIToolbox
import QuartzCore
import ServiceManagement
import WebKit

final class IslandPanel: NSPanel {
  static let regularSize = NSSize(width: 392, height: 608)

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  func installWebView(configuration: WKWebViewConfiguration) -> WKWebView {
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    appearance = NSAppearance(named: .darkAqua)
    colorSpace = .sRGB

    // One silhouette clips the material, the web surface and the rim together.
    let surface = contentView!
    let radius: CGFloat = 26
    surface.wantsLayer = true
    surface.layer?.cornerRadius = radius
    surface.layer?.cornerCurve = .continuous
    surface.layer?.masksToBounds = true
    surface.layer?.borderWidth = 1
    surface.layer?.borderColor = NSColor(srgbRed: 0.84, green: 0.94, blue: 1, alpha: 0.46).cgColor

    // Glass samples the desktop directly. Mix in a little unfiltered light
    // without changing the opacity of the text or WebGPU strokes above it.
    let glass = NSGlassEffectView(frame: surface.bounds)
    glass.style = .regular
    glass.cornerRadius = radius
    glass.alphaValue = 0.93
    glass.autoresizingMask = [.width, .height]
    surface.addSubview(glass)

    let web = WKWebView(frame: surface.bounds, configuration: configuration)
    web.setValue(false, forKey: "drawsBackground")
    web.underPageBackgroundColor = .clear
    web.allowsMagnification = false
    web.allowsBackForwardNavigationGestures = false
    web.autoresizingMask = [.width, .height]
    surface.addSubview(web)
    return web
  }
}

@MainActor
final class JarvisApp: NSObject, NSApplicationDelegate, NSWindowDelegate,
  WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate
{
  let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  let panel = IslandPanel(
    contentRect: .init(origin: .zero, size: IslandPanel.regularSize),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

  private(set) var web: WKWebView!
  private let store = ConfigStore()
  private let services = Services()
  private lazy var decisions = DecisionEngine(store: store, services: services)
  private lazy var agents = AgentHost(store: store)
  private lazy var updater = Updater(
    store: store,
    busyCheck: { [weak self] in self?.updateBusyReason() },
    onStateChange: { [weak self] packet in
      self?.send(packet)
      self?.updateMark()
    })

  private var ready = false
  private var keepOpen = false
  private var sleeping = false
  private var displayAsleep = false
  private var screenLocked = false
  private var modal = false
  private var opened = false
  private var unreadAnswer = false
  private var readingAnswer = false
  private var openTarget: String?

  private var presenting: Bool {
    opened && !sleeping && !displayAsleep && panel.occlusionState.contains(.visible)
  }

  private var hotKey: EventHotKeyRef?
  private var voiceKey: EventHotKeyRef?

  // Active voice call state (shared by WebRTC and native WebSocket paths).
  private var callID: String?
  private var callProfile: RealtimeProfile?
  private var callKey: String?
  private var callInk = CallInk()
  private var voice: AgentVoice?
  private var realtimeWS: RealtimeSession?
  private var voiceSetup: Task<Void, Error>?
  private var voiceOffer: Task<String, Error>?
  private var voiceHeartbeat = 0.0
  private var voiceWatch: Timer?
  private var micAllowed = false
  private var wsInputSeq = 0
  private var wsSerial = 0
  private var wsLastAssistantLine = ""
  private var wsLastSpectrumPush = ContinuousClock.now

  private var clickMonitor: Any?
  private var dragMonitor: Any?
  private var statusObserver: NSObjectProtocol?
  private var lastMark: MenuMark?
  private var staticIcon: NSImage?
  private var orbitTimer: Timer?

  private var conversationInk: CallInk? {
    if callID != nil { return callInk }
    if agents.answering { return CallInk(text: true, waiting: agents.waiting) }
    return nil
  }

  // MARK: - App Lifecycle

  func applicationDidFinishLaunching(_ notification: Notification) {
    if let button = status.button {
      button.target = self
      button.action = #selector(statusPress)
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.imagePosition = .imageOnly
      button.setAccessibilityLabel("Jarvis")
    }
    updateMark()

    // Standard Edit menu so ⌘C/⌘V/⌘A/⌘Z work inside WebView inputs.
    let edits = NSMenu(title: "编辑")
    let main = NSMenu()
    for (title, key, action) in [
      ("撤销", "z", "undo:"), ("重做", "Z", "redo:"), ("剪切", "x", "cut:"), ("拷贝", "c", "copy:"),
      ("粘贴", "v", "paste:"), ("全选", "a", "selectAll:"),
    ] {
      edits.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
    }
    let editMenu = main.addItem(withTitle: "编辑", action: nil, keyEquivalent: "")
    editMenu.submenu = edits
    NSApp.mainMenu = main

    let settings = WKWebViewConfiguration()
    settings.websiteDataStore = .nonPersistent()
    settings.mediaTypesRequiringUserActionForPlayback = []
    settings.userContentController.addScriptMessageHandler(
      self, contentWorld: .page, name: "island")
    web = panel.installWebView(configuration: settings)
    web.navigationDelegate = self
    web.uiDelegate = self
    panel.delegate = self
    panel.title = "Jarvis"
    panel.setAccessibilityTitle("Jarvis")
    panel.hidesOnDeactivate = false
    panel.level = .popUpMenu
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.animationBehavior = .none

    if let itemWindow = status.button?.window {
      statusObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didMoveNotification, object: itemWindow, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.opened, !self.keepOpen else { return }
          self.resize()
        }
      }
    }

    dragMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown]
    ) { [weak self] event in
      guard let self, event.window === self.panel, self.keepOpen else { return event }
      let p = event.locationInWindow
      let frame = self.panel.frame
      if p.y > frame.height - 10 {
        self.panel.performDrag(with: event)
        return nil
      }
      return event
    }

    loadPage()
    registerShortcuts()
    registerPowerAndScreenObservers()
    updater.start()
    Task { _ = await agents.discover(refresh: false); updateMark() }

    NSAnimationContext.runAnimationGroup {
      $0.duration = 0
      resize()
    }

    if NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(
      forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem
    {
      show()
    }
  }

  private func registerPowerAndScreenObservers() {
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
      self, selector: #selector(handleSleep), name: NSWorkspace.willSleepNotification, object: nil)
    center.addObserver(
      self, selector: #selector(handleWake), name: NSWorkspace.didWakeNotification, object: nil)
    center.addObserver(
      self, selector: #selector(handleScreenSleep),
      name: NSWorkspace.screensDidSleepNotification, object: nil)
    center.addObserver(
      self, selector: #selector(handleScreenWake),
      name: NSWorkspace.screensDidWakeNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(handlePowerChanged), name: .NSProcessInfoPowerStateDidChange,
      object: nil)
    center.addObserver(
      self, selector: #selector(handlePowerChanged),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)

    let dist = DistributedNotificationCenter.default()
    dist.addObserver(
      self, selector: #selector(handleScreenLocked),
      name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
    dist.addObserver(
      self, selector: #selector(handleScreenUnlocked),
      name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)
  }

  private func loadPage() {
    stopCall()
    agents.unload()
    readingAnswer = false
    ready = false
    let file = Bundle.main.url(
      forResource: "index", withExtension: "html", subdirectory: "Web")!
    web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    let url = navigationAction.request.url
    decisionHandler(
      url?.isFileURL == true && url?.lastPathComponent == "index.html"
        && navigationAction.targetFrame?.isMainFrame == true ? .allow : .cancel)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loadPage() }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
    -> Bool
  {
    show()
    return false
  }

  func applicationDidChangeScreenParameters(_ notification: Notification) { resize() }

  func applicationWillTerminate(_ notification: Notification) {
    stopCall()
    updater.stop()
    agents.shutdown(immediately: true)
    orbitTimer?.invalidate()
    if let key = hotKey { UnregisterEventHotKey(key) }
    if let key = voiceKey { UnregisterEventHotKey(key) }
    if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
    if let statusObserver { NotificationCenter.default.removeObserver(statusObserver) }
  }

  // MARK: - Global Shortcuts (⌃⌥J toggle, ⌃⌥V voice)

  private func registerShortcuts() {
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        var key = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            == noErr,
          key.signature == 0x4A52_5653
        else { return OSStatus(eventNotHandledErr) }
        let isVoice = key.id == 2
        DispatchQueue.main.async {
          guard let app = NSApp.delegate as? JarvisApp, !app.modal else { return }
          if isVoice { app.toggleVoice() } else { app.toggle() }
        }
        return noErr
      }, 1, &spec, nil, nil)

    RegisterEventHotKey(
      UInt32(kVK_ANSI_J), UInt32(controlKey | optionKey),
      EventHotKeyID(signature: 0x4A52_5653, id: 1), GetApplicationEventTarget(), 0, &hotKey)
    RegisterEventHotKey(
      UInt32(kVK_ANSI_V), UInt32(controlKey | optionKey),
      EventHotKeyID(signature: 0x4A52_5653, id: 2), GetApplicationEventTarget(), 0, &voiceKey)
  }

  // MARK: - Panel Layout & Visibility

  private func resize() {
    let anchor = status.button?.window?.frame
    guard let screen = status.button?.window?.screen ?? NSScreen.main else { return }
    let bounds = screen.visibleFrame.insetBy(dx: 7, dy: 7)
    let ideal = IslandPanel.regularSize
    let size = NSSize(
      width: min(bounds.width, ideal.width), height: min(bounds.height, ideal.height))
    let anchorX = anchor.flatMap { $0.maxY >= bounds.maxY ? $0.midX : nil }
    let mid = keepOpen && opened ? panel.frame.midX : (anchorX ?? bounds.maxX - size.width / 2)
    let top = keepOpen && opened ? panel.frame.maxY : bounds.maxY
    let frame = NSRect(
      x: max(bounds.minX, min(bounds.maxX - size.width, mid - size.width / 2)).rounded(),
      y: max(bounds.minY, min(top, bounds.maxY) - size.height).rounded(),
      width: size.width, height: size.height)
    if panel.frame != frame {
      panel.setFrame(frame, display: true)
      panel.invalidateShadow()
    }
  }

  private func show() {
    let entering = !opened
    if entering { resize() }
    opened = true
    updater.onActivityStateChanged()
    let animate = entering && ready && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    panel.alphaValue = animate ? 0.45 : 1
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(web)
    if animate {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.13
        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().alphaValue = 1
      }
    }
    syncView()
    if clickMonitor == nil {
      clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
        .leftMouseDown, .rightMouseDown, .otherMouseDown,
      ]) { [weak self] _ in
        guard let self, !self.keepOpen, !self.modal else { return }
        self.hide()
      }
    }
  }

  private func hide() {
    guard opened else { return }
    // Hiding keeps an active connected call running, never an unfinished permission dialog.
    if !micAllowed { stopCall() }
    opened = false
    openTarget = nil
    agents.hide()
    updateMark()
    updater.onActivityStateChanged()
    if let token = clickMonitor {
      NSEvent.removeMonitor(token)
      clickMonitor = nil
    }
    send(viewState)
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || sleeping {
      panel.orderOut(nil)
      return
    }
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.105
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        if !self.opened { self.panel.orderOut(nil) } else { self.panel.alphaValue = 1 }
      }
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    if !keepOpen && !modal
      && !(status.button?.window?.frame.contains(NSEvent.mouseLocation) ?? false)
    {
      hide()
    }
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    if presenting { syncView() } else { send(viewState) }
  }

  private func toggle() { opened ? hide() : show() }

  // MARK: - Power, Screen & Busy State

  @objc private func handleScreenSleep() {
    stopCall()
    agents.hide()
    displayAsleep = true
    updateMark()
    send(viewState)
    updater.onActivityStateChanged()
  }

  @objc private func handleScreenWake() {
    displayAsleep = false
    updateMark()
    if opened { syncView() }
    updater.onActivityStateChanged()
  }

  @objc private func handleScreenLocked() {
    screenLocked = true
    updater.onActivityStateChanged()
  }

  @objc private func handleScreenUnlocked() {
    screenLocked = false
    updater.onActivityStateChanged()
  }

  @objc private func handlePowerChanged() {
    updateMark()
    send(viewState)
  }

  @objc private func handleSleep() {
    stopCall()
    sleeping = true
    agents.shutdown(reason: "Mac 已休眠，任务已停止")
    send(viewState)
  }

  @objc private func handleWake() {
    sleeping = false
    if opened { syncView() }
    updater.onSystemWake()
  }

  private func updateBusyReason() -> Updater.BusyReason? {
    if callID != nil { return .activeCall }
    if agents.answering { return .agentWorking }
    if agents.waiting || voice?.isWaitingForUser == true { return .waitingForUser }
    if opened { return .windowOpen }
    if !displayAsleep && !screenLocked { return .userActive }
    return nil
  }

  // MARK: - Menu Bar Icon & Right-Click Menu

  private func updateMark() {
    guard let button = status.button else { return }
    let mark = MenuMark(
      ready: agents.hasReadyAgent || agents.installedDescriptors.isEmpty == false,
      unread: unreadAnswer,
      updateReady: updater.isUpdateReady)
    if mark != lastMark {
      staticIcon = mark.image()
      lastMark = mark
    }

    let conversation = conversationInk
    let length = conversation == nil ? MenuMark.idleWidth + 4 : CallInk.width
    if status.length != length { status.length = length }

    let hint: String
    if let conversation {
      hint = conversation.hint + (conversation.text ? "" : "\n点按切换窗口 · 右键静音或挂断")
    } else if let ver = updater.readyVersion {
      hint = "Jarvis · 新版本 v\(ver) 已就绪"
    } else if unreadAnswer {
      hint = "Jarvis · 有未读回复"
    } else {
      hint = "Jarvis"
    }
    if button.toolTip != hint {
      button.toolTip = hint
      button.setAccessibilityValue(hint)
    }

    let awake = !sleeping && !displayAsleep
    let moving =
      conversation != nil && awake && !ProcessInfo.processInfo.isLowPowerModeEnabled
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if moving && orbitTimer == nil {
      let timer = Timer(
        timeInterval: 0.16, target: self, selector: #selector(orbitStep),
        userInfo: nil, repeats: true)
      timer.tolerance = 0.025
      RunLoop.main.add(timer, forMode: .common)
      orbitTimer = timer
    } else if !moving && orbitTimer != nil {
      orbitTimer?.invalidate()
      orbitTimer = nil
    }

    if let conversation {
      button.image = conversation.draw(phase: moving ? orbitPhase : nil)
    } else if button.image !== staticIcon {
      button.image = staticIcon
    }
  }

  private var orbitPhase: CGFloat {
    ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 2.4) / 2.4
  }

  @objc private func orbitStep() {
    guard let conversation = conversationInk else { return }
    status.button?.image = conversation.draw(phase: orbitPhase)
  }

  @objc private func statusPress() {
    let e = NSApp.currentEvent
    if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
      showContextMenu()
    } else {
      toggle()
    }
  }

  private func buildStatusMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    func add(_ title: String, _ sel: Selector, _ checked: Bool = false) -> NSMenuItem {
      let entry = menu.addItem(withTitle: title, action: sel, keyEquivalent: "")
      entry.target = self
      entry.state = checked ? .on : .off
      return entry
    }

    if callID != nil {
      let item = add(opened ? "收起通话" : "回到通话", #selector(menuTogglePanel))
      item.subtitle = callInk.hint
      if callInk.connected {
        _ = add(callInk.muted ? "打开麦克风" : "静音麦克风", #selector(menuToggleMute))
      }
      _ = add(voiceKey == nil ? "结束通话" : "结束通话          ⌃⌥V", #selector(menuToggleVoice))
    } else {
      _ = add(hotKey == nil ? "打开 Jarvis" : "打开 Jarvis        ⌃⌥J", #selector(menuOpenPanel))
      _ = add(voiceKey == nil ? "语音同频" : "语音同频          ⌃⌥V", #selector(menuToggleVoice))
    }

    menu.addItem(.separator())
    _ = add("设置与模型…", #selector(menuOpenSettings))
    if let ver = updater.readyVersion {
      let up = add("安装更新 v\(ver) 并重启", #selector(menuApplyUpdate))
      up.subtitle = "已通过签名校验"
    } else {
      _ = add("检查更新…", #selector(menuCheckUpdates))
    }
    _ = add("固定在桌面", #selector(menuTogglePin), keepOpen)
    _ = add("登录时打开", #selector(menuToggleLogin), SMAppService.mainApp.status == .enabled)
    menu.addItem(.separator())
    _ = add("退出 Jarvis", #selector(menuQuit))
    return menu
  }

  private func showContextMenu() {
    modal = true
    buildStatusMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    modal = false
  }

  @objc private func menuOpenPanel() { show() }
  @objc private func menuTogglePanel() { toggle() }

  @objc private func menuToggleMute() {
    guard let callID, callInk.connected else { return }
    let nextMuted = !callInk.muted
    if let realtimeWS {
      realtimeWS.setMuted(nextMuted)
      callInk.muted = nextMuted
      voice?.microphone(muted: nextMuted)
      updateMark()
    }
    send(["type": "voiceMute", "id": callID, "muted": nextMuted])
  }

  @objc private func menuToggleVoice() { toggleVoice() }

  private func toggleVoice() {
    if callID == nil {
      openTarget = "voice"
      show()
    } else {
      stopCall()
      send(["type": "endVoice"])
    }
  }

  @objc private func menuOpenSettings() {
    openTarget = "settings"
    show()
  }

  @objc private func menuCheckUpdates() {
    openTarget = "settings:general"
    show()
    Task { await updater.checkForUpdates(manual: true) }
  }

  @objc private func menuApplyUpdate() {
    do {
      try updater.applyUpdate(force: false, relaunch: true)
    } catch {
      openTarget = "settings:general"
      show()
      send(["type": "toast", "message": error.localizedDescription])
    }
  }

  @objc private func menuTogglePin() {
    keepOpen = !keepOpen
    if !keepOpen { resize() }
    show()
  }

  @objc private func menuToggleLogin() {
    toggleLoginItem()
  }

  @objc private func menuQuit() { NSApp.terminate(nil) }

  private func toggleLoginItem() {
    let service = SMAppService.mainApp
    do {
      if service.status == .enabled {
        try service.unregister()
      } else {
        try service.register()
        if service.status == .requiresApproval {
          SMAppService.openSystemSettingsLoginItems()
        }
      }
    } catch {
      show()
      send(["type": "toast", "message": "未能更改登录项。请将 Jarvis 移至「应用程序」文件夹后再试。"])
    }
    send(viewState)
  }

  // MARK: - WebView State Sync

  private var viewState: Object {
    var payload: Object = [
      "type": "view",
      "visible": presenting,
      "opened": opened,
      "voice": callID != nil && micAllowed,
      "pinned": keepOpen,
      "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
      "shortcut": hotKey != nil,
      "voiceShortcut": voiceKey != nil,
      "loginItem": SMAppService.mainApp.status == .enabled,
      "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "0.1.0",
    ]
    if let openTarget, presenting {
      payload["openTarget"] = openTarget
      self.openTarget = nil
    }
    return payload
  }

  private func send(_ data: Object) {
    guard ready else { return }
    web.callAsyncJavaScript(
      "window.receive && window.receive(message)", arguments: ["message": data], in: nil,
      in: .page, completionHandler: nil)
  }

  private func syncView() {
    send(viewState)
    send(["type": "update", "data": updater.statePayload])
  }

  // MARK: - Media Permission (WebRTC path)

  func webView(
    _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
  ) {
    let allowed =
      webView === web && frame.isMainFrame && origin.protocol == "file"
      && type == .microphone && presenting && micAllowed && callID != nil
      && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    decisionHandler(allowed ? .grant : .deny)
  }

  // MARK: - Voice Call Management (Unified WebRTC + WebSocket)

  private func prepareCall(_ id: String, config: Object) async throws -> Object {
    guard presenting, callID == nil else { throw Notice("请在 Jarvis 窗口里发起通话") }
    guard let profile = store.activeRealtime else {
      throw Notice("请先在「设置 → 语音」中配置一个实时语音服务")
    }
    let key = store.secrets.realtimeKey(for: profile.id) ?? ""
    if key.isEmpty {
      let isLocalCustom =
        profile.preset == .custom
        && ["127.0.0.1", "localhost", "::1"].contains(
          URL(string: profile.endpoint)?.host?.lowercased() ?? "")
      if !isLocalCustom {
        throw Notice("实时语音服务「\(profile.name)」缺少 API 密钥，请在设置中填写")
      }
    }

    callID = id
    callProfile = profile
    callKey = key
    callInk = CallInk()
    wsInputSeq = 0
    wsSerial = 0
    wsLastAssistantLine = ""
    updateMark()
    updater.onActivityStateChanged()

    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
      modal = true
      _ = await AVCaptureDevice.requestAccess(for: .audio)
      modal = false
    }
    guard callID == id, presenting else { throw Notice("通话已结束") }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      stopCall()
      throw Notice("请在系统设置的「隐私与安全性 → 麦克风」中允许 Jarvis 使用麦克风")
    }

    micAllowed = true
    web.configuration.preferences.inactiveSchedulingPolicy = .none

    // Prepare local Coding Agent session in parallel while realtime transport dials.
    let policy = (config["policy"] as? String) ?? ""
    voiceSetup = Task { [weak self, agents, decisions] in
      _ = await agents.discover(refresh: false)
      guard let self, self.callID == id, !Task.isCancelled else { throw Notice("通话已结束") }
      let brain = AgentVoice(
        policy: policy,
        judge: { try await decisions.decide($0) },
        event: { [weak self] packet in self?.handleAgentVoiceEvent(id, packet) })
      self.voice = brain
      try await brain.connect(agents.voiceSession(brain))
    }

    let agentTitle = agents.currentProfile?.descriptor.title ?? "本机 Agent"
    return [
      "transport": profile.wireProtocol == .openaiLiveWebRTC ? "webrtc" : "websocket",
      "protocol": profile.wireProtocol.rawValue,
      "profileName": profile.name,
      "model": profile.model,
      "agentTitle": agentTitle,
      "instructions": RealtimeSession.defaultVoiceInstructions(for: profile, agentTitle: agentTitle),
      "delegationMode": String(describing: RealtimeSession.resolvedDelegation(for: profile)),
    ]
  }

  private func dialWebRTC(_ request: Object) async throws -> String {
    guard micAllowed, let id = request["id"] as? String, callID == id, let setup = voiceSetup,
      let profile = callProfile, let key = callKey
    else { throw Notice("通话已结束") }
    do {
      try await setup.value
      guard callID == id, !sleeping, micAllowed, voiceSetup == setup, let voice else {
        throw Notice("通话已结束")
      }
      voiceSetup = nil
      let exchange = Task {
        try await services.liveAnswer(profile: profile, key: key, offer: request)
      }
      voiceOffer = exchange
      let sdp = try await exchange.value
      guard callID == id, self.voice === voice else { throw Notice("通话已结束") }
      voiceOffer = nil
      return sdp
    } catch {
      if callID == id { stopCall() }
      throw error
    }
  }

  private func startWebSocketCall(_ request: Object) async throws {
    guard micAllowed, let id = request["id"] as? String, callID == id, let setup = voiceSetup,
      let profile = callProfile, let key = callKey
    else { throw Notice("通话已结束") }
    do {
      try await setup.value
      guard callID == id, !sleeping, micAllowed, voiceSetup == setup, let _ = voice else {
        throw Notice("通话已结束")
      }
      voiceSetup = nil

      let agentTitle = agents.currentProfile?.descriptor.title ?? "Coding Agent"
      let instructions =
        (request["instructions"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        ?? RealtimeSession.defaultVoiceInstructions(for: profile, agentTitle: agentTitle)

      let rt = RealtimeSession(
        profile: profile, apiKey: key, instructions: instructions,
        onEvent: { [weak self] event in
          self?.handleRealtimeWSEvent(id, event)
        })
      realtimeWS = rt
      try await rt.start()
      guard callID == id else {
        rt.stop()
        throw Notice("通话已结束")
      }
      callInk.connected = true
      updateMark()
    } catch {
      if callID == id { stopCall() }
      throw error
    }
  }

  private func handleRealtimeWSEvent(_ id: String, _ event: RealtimeSession.Event) {
    guard callID == id else { return }
    switch event {
    case .connected:
      callInk.connected = true
      updateMark()
      voiceEventToWeb(id, ["type": "wsConnected"])

    case .speechStarted:
      // Barge-in interrupts playback immediately; never blindly kills running Coding Agent!
      voiceEventToWeb(id, ["type": "wsSpeechStarted"])

    case .userTranscript(let text, let final):
      if !text.isEmpty {
        wsSerial += 1
        if wsInputSeq == 0 || final {
          wsInputSeq += 1
        }
        voice?.speaking(wsInputSeq, serial: wsSerial, text: text, reply: wsLastAssistantLine)
      }
      voiceEventToWeb(id, ["type": "wsUserTranscript", "text": text, "final": final])
      if final { wsInputSeq += 1 }

    case .assistantTranscript(let text, let final):
      if !text.isEmpty { wsLastAssistantLine += text }
      if final { wsLastAssistantLine = String(wsLastAssistantLine.suffix(240)) }
      voiceEventToWeb(id, ["type": "wsAssistantTranscript", "text": text, "final": final])

    case .responseDone:
      voiceEventToWeb(id, ["type": "wsResponseDone"])

    case .nativeDelegation(let delegationId, let summary):
      guard let voice else { return }
      do {
        let result = try voice.toolDelegate(request: summary, callId: delegationId)
        voiceEventToWeb(id, ["type": "wsToolResult", "name": "delegate_task", "result": result])
      } catch {
        voiceEventToWeb(id, ["type": "issue", "message": error.localizedDescription])
      }

    case .toolCall(let callId, let name, let args):
      guard let voice, let rt = realtimeWS else { return }
      let output: Object
      switch name {
      case "delegate_task":
        let reqText = (args["request"] as? String) ?? ""
        output = (try? voice.toolDelegate(request: reqText, callId: callId))
          ?? ["status": "error", "reason": "未能转交任务"]
      case "check_task_status":
        output = voice.toolStatus()
      case "cancel_task":
        let scope = (args["scope"] as? String) ?? "current"
        output = voice.toolCancel(scope: scope)
      default:
        output = ["status": "error", "reason": "未知工具 \(name)"]
      }
      rt.sendToolOutput(callId: callId, name: name, output: output)
      voiceEventToWeb(id, ["type": "wsToolResult", "name": name, "result": output])

    case .spectrum(let spec):
      let changed = callInk.input != spec.inputLevel || callInk.output != spec.outputLevel
      callInk.input = spec.inputLevel
      callInk.output = spec.outputLevel
      callInk.reading = voice?.isRunning == true
      if changed { updateMark() }
      // Throttle spectrum packets to WebView (~20fps when visible, skip when hidden).
      if presenting && wsLastSpectrumPush.duration(to: .now) >= .milliseconds(50) {
        wsLastSpectrumPush = .now
        voiceEventToWeb(
          id,
          [
            "type": "wsSpectrum",
            "in": spec.inputBands.map(Double.init),
            "out": spec.outputBands.map(Double.init),
            "inLevel": spec.inputLevel,
            "outLevel": spec.outputLevel,
          ])
      }

    case .issue(let message):
      voiceEventToWeb(id, ["type": "issue", "message": message])

    case .closed(let reason):
      stopCall()
      send(["type": "endVoice", "reason": reason])
    }
  }

  private func handleAgentVoiceEvent(_ id: String, _ packet: Object) {
    guard callID == id else { return }
    let waiting = voice?.isWaitingForUser == true
    let reading = voice?.isRunning == true
    if callInk.waiting != waiting || callInk.reading != reading {
      callInk.waiting = waiting
      callInk.reading = reading
      updateMark()
    }
    voiceEventToWeb(id, packet)

    // For native WebSocket realtime sessions, bridge Coding Agent progress / completion / questions
    // back into the realtime voice model so it speaks naturally to the user!
    guard let rt = realtimeWS, rt.isConnected else { return }
    let type = packet["type"] as? String ?? ""
    if type == "activity", let change = packet["change"] as? Object {
      if let step = change["step"] as? String, !step.isEmpty {
        rt.sendAgentProgress(step)
      }
      if change["request"] != nil {
        rt.deliverAgentResult(
          delegationId: "",
          text: "本机 Agent 需要用户在屏幕上确认一个权限或问题，请用一句话轻声提醒用户看一下窗口。",
          speakNow: true)
      }
    } else if type == "segment", let text = packet["text"] as? String {
      rt.deliverAgentResult(delegationId: "", text: text, speakNow: false)
    } else if type == "done", let text = packet["text"] as? String {
      let delegationId = packet["delegation"] as? String ?? ""
      Task { @MainActor [weak self] in
        guard let self, self.callID == id, let rt = self.realtimeWS, rt.isConnected else { return }
        var speakNow = false
        let state: Object = [
          "items": [["kind": "answer", "summary": String(text.prefix(400))]]
        ]
        if let choices = try? await self.decisions.delivery(state), let first = choices.first {
          if first == "silent" { return }
          speakNow = (first == "now")
        }
        rt.deliverAgentResult(delegationId: delegationId, text: text, speakNow: speakNow)
      }
    }
  }

  private func voiceEventToWeb(_ id: String, _ packet: Object) {
    guard callID == id, ready else { return }
    web.callAsyncJavaScript(
      "window.voiceAgent && window.voiceAgent(id, packet)",
      arguments: ["id": id, "packet": packet],
      in: nil, in: .page, completionHandler: nil)
  }

  private func updateVoiceStatusFromWeb(_ packet: Object) throws {
    guard let callID, callID == packet["id"] as? String, micAllowed else {
      throw Notice("通话已结束")
    }
    voiceHeartbeat = ProcessInfo.processInfo.systemUptime
    if voiceWatch == nil && realtimeWS == nil {
      let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.realtimeWS == nil,
            ProcessInfo.processInfo.systemUptime - self.voiceHeartbeat > 18
          else { return }
          self.stopCall()
          self.send(["type": "endVoice"])
        }
      }
      timer.tolerance = 0.5
      RunLoop.main.add(timer, forMode: .common)
      voiceWatch = timer
    }
    let old = callInk
    let next = CallInk(
      connected: true,
      muted: packet["muted"] as? Bool == true,
      quiet: packet["quiet"] as? Bool == true,
      waiting: voice?.isWaitingForUser == true,
      reading: packet["reading"] as? Bool == true || voice?.isRunning == true,
      input: realtimeWS == nil ? min(10, max(0, packet["input"] as? Int ?? 0)) : old.input,
      output: realtimeWS == nil ? min(10, max(0, packet["output"] as? Int ?? 0)) : old.output)
    callInk = next
    voice?.microphone(muted: next.muted)
    realtimeWS?.setMuted(next.muted)
    realtimeWS?.setQuiet(next.quiet)
    if !old.connected || old.muted != next.muted || old.quiet != next.quiet
      || old.reading != next.reading
    {
      updateMark()
    }
  }

  private func stopCall() {
    guard callID != nil else { return }
    callID = nil
    callProfile = nil
    callKey = nil
    callInk = CallInk()
    if micAllowed {
      micAllowed = false
      web.setMicrophoneCaptureState(.none, completionHandler: nil)
    }
    voiceWatch?.invalidate()
    voiceWatch = nil
    voiceSetup?.cancel()
    voiceSetup = nil
    voiceOffer?.cancel()
    voiceOffer = nil
    realtimeWS?.stop()
    realtimeWS = nil
    voice?.stop()
    voice = nil
    web.configuration.preferences.inactiveSchedulingPolicy = .suspend
    updateMark()
    updater.onActivityStateChanged()
  }

  // MARK: - Profile Persistence Helpers

  private func saveRealtimeProfile(_ body: Object) throws -> Object {
    let preset = RealtimePreset(rawValue: body["preset"] as? String ?? "") ?? .custom
    let wire = RealtimeProtocol(rawValue: body["protocol"] as? String ?? "") ?? .openaiRealtimeWS
    let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let endpoint = (body["endpoint"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let model = (body["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw Notice("请填写配置名称") }
    guard !model.isEmpty else { throw Notice("请填写或选择模型 ID") }
    if !endpoint.isEmpty {
      if wire == .openaiLiveWebRTC {
        _ = try Services.validatedHTTPSURL(endpoint, allowLocalHTTP: true)
      } else {
        let normalized = endpoint.replacingOccurrences(of: "wss://", with: "https://")
          .replacingOccurrences(of: "ws://", with: "http://")
        _ = try Services.validatedHTTPSURL(normalized, allowLocalHTTP: true)
      }
    }

    let rawId = (body["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let id = rawId.isEmpty ? "rt-\(UUID().uuidString.prefix(8).lowercased())" : rawId
    let profile = RealtimeProfile(
      id: id,
      name: name,
      preset: preset,
      wireProtocol: wire,
      endpoint: endpoint,
      model: model,
      voice: (body["voice"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
      language: (body["language"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
      inputSampleRate: body["inputSampleRate"] as? Int ?? 0,
      outputSampleRate: body["outputSampleRate"] as? Int ?? 24000,
      vadMode: body["vadMode"] as? String ?? "server_vad",
      inputTranscription: body["inputTranscription"] as? String ?? "auto",
      schemaDialect: body["schemaDialect"] as? String ?? "auto",
      delegationMode: body["delegationMode"] as? String ?? "auto")

    if let apiKey = body["apiKey"] as? String, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      do {
        try store.secrets.setRealtimeKey(apiKey, for: id)
      } catch {
        throw Notice("未能将密钥写入 ~/.jarvis/credentials.json")
      }
    } else if body["clearKey"] as? Bool == true {
      try? store.secrets.setRealtimeKey(nil, for: id)
    }

    try store.update { cfg in
      if let idx = cfg.realtimeProfiles.firstIndex(where: { $0.id == id }) {
        cfg.realtimeProfiles[idx] = profile
      } else {
        cfg.realtimeProfiles.append(profile)
      }
      if body["activate"] as? Bool == true || cfg.activeRealtimeID == nil {
        cfg.activeRealtimeID = id
      }
    }
    return store.publicRealtimeState()
  }

  private func saveDecisionProfile(_ body: Object) throws -> Object {
    let preset = DecisionPreset(rawValue: body["preset"] as? String ?? "") ?? .custom
    let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let endpoint = (body["endpoint"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let modelsEndpoint = (body["modelsEndpoint"] as? String ?? "").trimmingCharacters(
      in: .whitespacesAndNewlines)
    let model = (body["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw Notice("请填写配置名称") }
    guard !endpoint.isEmpty else { throw Notice("请填写决策服务地址") }
    _ = try Services.validatedHTTPSURL(endpoint, allowLocalHTTP: true)
    if !modelsEndpoint.isEmpty {
      _ = try Services.validatedHTTPSURL(modelsEndpoint, allowLocalHTTP: true)
    }
    guard !model.isEmpty else { throw Notice("请填写或选择模型 ID") }

    let rawId = (body["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let id = rawId.isEmpty ? "dc-\(UUID().uuidString.prefix(8).lowercased())" : rawId
    let profile = DecisionProfile(
      id: id, name: name, preset: preset, endpoint: endpoint,
      modelsEndpoint: modelsEndpoint, model: model)

    if let apiKey = body["apiKey"] as? String, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      do {
        try store.secrets.setDecisionKey(apiKey, for: id)
      } catch {
        throw Notice("未能将密钥写入 ~/.jarvis/credentials.json")
      }
    } else if body["clearKey"] as? Bool == true {
      try? store.secrets.setDecisionKey(nil, for: id)
    }

    try store.update { cfg in
      if let idx = cfg.decisionProfiles.firstIndex(where: { $0.id == id }) {
        cfg.decisionProfiles[idx] = profile
      } else {
        cfg.decisionProfiles.append(profile)
      }
      if body["activate"] as? Bool == true || cfg.activeDecisionID == nil {
        cfg.activeDecisionID = id
      }
      if body["enable"] as? Bool == true {
        cfg.decisionEnabled = true
      }
    }
    decisions.reset()
    return store.publicDecisionState()
  }

  // MARK: - WKScriptMessageHandlerWithReply Bridge

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
    replyHandler reply: @escaping (Any?, String?) -> Void
  ) {
    guard message.frameInfo.isMainFrame, let m = message.body as? Object,
      let op = m["op"] as? String
    else {
      reply(nil, "无法识别的请求")
      return
    }

    // Synchronous fast paths preserving exact ordering for streaming follow-ups & voice events.
    if op == "agentFollow" {
      do {
        guard presenting else { throw Notice("请打开 Jarvis") }
        reply(try agents.follow(m), nil)
      } catch { reply(nil, error.localizedDescription) }
      return
    }

    if op == "voiceSpeech" || op == "voiceInterrupt" || op == "voiceDelegate" {
      guard let voice, let callID, callID == m["id"] as? String else {
        reply(nil, "通话已结束")
        return
      }
      do {
        if op == "voiceDelegate" {
          try voice.delegate(m)
        } else if op == "voiceSpeech", let input = m["input"] as? Int,
          let serial = m["serial"] as? Int, let text = m["text"] as? String
        {
          voice.speaking(input, serial: serial, text: text, reply: m["reply"] as? String ?? "")
        } else {
          realtimeWS?.interruptPlayback()
          voice.interrupt()
        }
        reply(NSNull(), nil)
      } catch { reply(nil, error.localizedDescription) }
      return
    }

    Task { @MainActor [self] in
      do {
        switch op {
        case "ready":
          ready = true
          syncView()
          reply(
            [
              "agents": await agents.discover(refresh: false),
              "realtime": store.publicRealtimeState(),
              "decision": store.publicDecisionState(),
              "update": updater.statePayload,
            ] as Object, nil)
          return

        // Coding Agents
        case "agents":
          let result = await agents.discover(refresh: m["refresh"] as? Bool == true)
          updateMark()
          reply(result, nil)
          return

        case "agentChoose":
          guard opened else { throw Notice("请打开 Jarvis") }
          let result = try agents.choose(m)
          updateMark()
          reply(result, nil)
          return

        case "agentModels":
          guard opened, !sleeping else { throw Notice("请打开 Jarvis") }
          reply(try await agents.models(m), nil)
          return

        case "agentDiagnose":
          guard let id = m["id"] as? String else { throw Notice("缺少 Agent 标识") }
          reply(await agents.diagnose(id: id), nil)
          return

        case "agentSetBinary":
          guard let id = m["id"] as? String else { throw Notice("缺少 Agent 标识") }
          let path = m["path"] as? String ?? ""
          let result = try agents.setBinaryPath(id: id, path: path)
          updateMark()
          reply(result, nil)
          return

        case "agentPickBinary":
          guard opened, !sleeping else { throw Notice("请打开 Jarvis") }
          let picker = NSOpenPanel()
          picker.canChooseDirectories = false
          picker.canChooseFiles = true
          picker.allowsMultipleSelection = false
          picker.showsHiddenFiles = true
          picker.prompt = "选择可执行文件"
          picker.message = "选择本机 Agent 的可执行文件或脚本路径"
          modal = true
          panel.orderOut(nil)
          defer {
            modal = false
            show()
          }
          if picker.runModal() == .OK, let url = picker.url {
            reply(["path": url.path], nil)
          } else {
            reply(NSNull(), nil)
          }
          return

        case "agentCustomSave":
          let result = try agents.saveCustomAgent(m)
          updateMark()
          reply(result, nil)
          return

        case "agentCustomDelete":
          guard let id = m["id"] as? String else { throw Notice("缺少 Agent 标识") }
          let result = try agents.deleteCustomAgent(id: id)
          updateMark()
          reply(result, nil)
          return

        case "agentWorkspace":
          guard opened, !sleeping, !agents.answering else { throw Notice("请先停止正在进行的任务") }
          if m["reset"] as? Bool == true {
            reply(agents.pickWorkspace(nil), nil)
          } else {
            let picker = NSOpenPanel()
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.canCreateDirectories = true
            picker.directoryURL = agents.workspace
            picker.prompt = "选择目录"
            picker.message = "选择受信任的文件夹。Agent 可以在这里工作，并加载项目的工具和配置。"
            modal = true
            panel.orderOut(nil)
            defer {
              modal = false
              show()
            }
            if picker.runModal() == .OK, let chosen = picker.url {
              reply(agents.pickWorkspace(chosen), nil)
            } else {
              reply(NSNull(), nil)
            }
          }
          return

        case "agentTurn":
          guard opened, !sleeping, let id = m["id"] as? String,
            let provider = m["provider"] as? String
          else { throw Notice("请打开 Jarvis") }
          defer {
            updateMark()
            updater.onActivityStateChanged()
          }
          let job = try AgentTurn(
            m,
            update: { [weak self] packet in
              self?.send(["type": "agent", "id": id, "packet": packet])
              if packet["request"] != nil || packet["resolved"] != nil || packet["step"] != nil {
                self?.updateMark()
              }
            },
            restore: { [weak self] in
              guard let self, self.ready else { return "" }
              return (try? await self.pageReply(
                "return await window.agentRestore(id)", ["id": id])) ?? ""
            })
          let answer = try await agents.run(
            job, provider: provider, judge: { [decisions] in try await decisions.decide($0) })
          if !presenting || !readingAnswer {
            unreadAnswer = true
            if !opened { agents.hide() }
          }
          reply(answer, nil)
          return

        case "agentDecision":
          if m["allow"] as? Bool == true, let key = m["request"] as? String {
            let access =
              voice?.session?.requests[key] != nil ? voice?.access : agents.access(for: key)
            await access?.settle()
          }
          guard presenting else { throw Notice("请打开 Jarvis 再确认") }
          try agents.decide(m, call: voice?.session)
          updateMark()

        case "agentStop":
          agents.cancel(id: m["id"] as? String ?? "")
          updateMark()
          updater.onActivityStateChanged()

        case "agentForget":
          agents.forget(room: m["room"] as? String ?? "")

        case "agentCopy":
          guard opened, let text = m["text"] as? String else { throw Notice("无法拷贝内容") }
          NSPasteboard.general.clearContents()
          guard NSPasteboard.general.setString(text, forType: .string) else {
            throw Notice("无法拷贝内容")
          }

        case "agentReveal":
          guard opened, !sleeping else { throw Notice("请打开 Jarvis") }
          if let file = m["file"] as? String {
            let root = try voice?.session?.directory ?? agents.workingDirectory()
            let url = URL(fileURLWithPath: file, relativeTo: root).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else {
              throw Notice("未找到该文件")
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
          } else {
            NSWorkspace.shared.open(try agents.workingDirectory(m["workspace"] as? String))
          }

        case "agentURL":
          guard opened, !sleeping, let href = m["url"] as? String, let url = URL(string: href),
            ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
            url.host != nil, url.user == nil, url.password == nil
          else { throw Notice("无法打开链接") }
          NSWorkspace.shared.open(url)

        case "agentFocus":
          readingAnswer = m["reading"] as? Bool == true && presenting
          if readingAnswer && unreadAnswer {
            unreadAnswer = false
            updateMark()
          }

        // Realtime Providers
        case "realtimeState":
          reply(store.publicRealtimeState(), nil)
          return

        case "realtimeSave":
          reply(try saveRealtimeProfile(m), nil)
          return

        case "realtimeDelete":
          guard let id = m["id"] as? String else { throw Notice("缺少配置标识") }
          try? store.secrets.setRealtimeKey(nil, for: id)
          try store.update { cfg in
            cfg.realtimeProfiles.removeAll { $0.id == id }
            if cfg.activeRealtimeID == id {
              cfg.activeRealtimeID = cfg.realtimeProfiles.first?.id
            }
          }
          reply(store.publicRealtimeState(), nil)
          return

        case "realtimeSelect":
          let id = m["id"] as? String
          try store.update { $0.activeRealtimeID = id }
          reply(store.publicRealtimeState(), nil)
          return

        case "realtimeModels":
          let preset = RealtimePreset(rawValue: m["preset"] as? String ?? "") ?? .openrouter
          let endpoint = m["endpoint"] as? String ?? ""
          let existingId = m["id"] as? String ?? ""
          let rawKey = (m["apiKey"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let key =
            rawKey.isEmpty && !existingId.isEmpty
            ? (store.secrets.realtimeKey(for: existingId) ?? "") : rawKey
          reply(
            try await services.discoverRealtimeModels(preset: preset, endpoint: endpoint, key: key),
            nil)
          return

        case "realtimeTest":
          let preset = RealtimePreset(rawValue: m["preset"] as? String ?? "") ?? .custom
          let wire = RealtimeProtocol(rawValue: m["protocol"] as? String ?? "") ?? .openaiRealtimeWS
          let existingId = m["id"] as? String ?? ""
          let rawKey = (m["apiKey"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let key =
            rawKey.isEmpty && !existingId.isEmpty
            ? (store.secrets.realtimeKey(for: existingId) ?? "") : rawKey
          let profile = RealtimeProfile(
            id: existingId,
            name: m["name"] as? String ?? "Test",
            preset: preset,
            wireProtocol: wire,
            endpoint: m["endpoint"] as? String ?? "",
            model: m["model"] as? String ?? "",
            voice: m["voice"] as? String ?? "",
            language: m["language"] as? String ?? "",
            inputSampleRate: m["inputSampleRate"] as? Int ?? 0,
            outputSampleRate: m["outputSampleRate"] as? Int ?? 24000,
            vadMode: m["vadMode"] as? String ?? "server_vad",
            inputTranscription: m["inputTranscription"] as? String ?? "auto",
            schemaDialect: m["schemaDialect"] as? String ?? "auto",
            delegationMode: m["delegationMode"] as? String ?? "auto")
          reply(try await RealtimeSession.testProfile(profile, apiKey: key, services: services), nil)
          return

        // Decision Providers
        case "decisionState":
          reply(store.publicDecisionState(), nil)
          return

        case "decisionSave":
          reply(try saveDecisionProfile(m), nil)
          return

        case "decisionDelete":
          guard let id = m["id"] as? String else { throw Notice("缺少配置标识") }
          try? store.secrets.setDecisionKey(nil, for: id)
          try store.update { cfg in
            cfg.decisionProfiles.removeAll { $0.id == id }
            if cfg.activeDecisionID == id {
              cfg.activeDecisionID = cfg.decisionProfiles.first?.id
            }
            if cfg.decisionProfiles.isEmpty { cfg.decisionEnabled = false }
          }
          decisions.reset()
          reply(store.publicDecisionState(), nil)
          return

        case "decisionSelect":
          let id = m["id"] as? String
          try store.update { $0.activeDecisionID = id }
          decisions.reset()
          reply(store.publicDecisionState(), nil)
          return

        case "decisionToggle":
          let enabled = m["enabled"] as? Bool == true
          try store.update { $0.decisionEnabled = enabled }
          decisions.reset()
          reply(store.publicDecisionState(), nil)
          return

        case "decisionModels":
          let preset = DecisionPreset(rawValue: m["preset"] as? String ?? "") ?? .typesafe
          let endpoint = m["endpoint"] as? String ?? ""
          let modelsEndpoint = m["modelsEndpoint"] as? String ?? ""
          let existingId = m["id"] as? String ?? ""
          let rawKey = (m["apiKey"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let key =
            rawKey.isEmpty && !existingId.isEmpty
            ? (store.secrets.decisionKey(for: existingId) ?? "") : rawKey
          reply(
            try await services.discoverDecisionModels(
              preset: preset, modelsEndpoint: modelsEndpoint, endpoint: endpoint, key: key), nil)
          return

        case "decisionTest":
          let preset = DecisionPreset(rawValue: m["preset"] as? String ?? "") ?? .custom
          let existingId = m["id"] as? String ?? ""
          let rawKey = (m["apiKey"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let key =
            rawKey.isEmpty && !existingId.isEmpty
            ? (store.secrets.decisionKey(for: existingId) ?? "") : rawKey
          let profile = DecisionProfile(
            id: existingId,
            name: m["name"] as? String ?? "Test",
            preset: preset,
            endpoint: m["endpoint"] as? String ?? "",
            modelsEndpoint: m["modelsEndpoint"] as? String ?? "",
            model: m["model"] as? String ?? "")
          reply(try await decisions.test(profile: profile, key: key), nil)
          return

        // Voice Call Operations
        case "voicePrepare":
          guard let id = m["id"] as? String, UUID(uuidString: id) != nil else {
            throw Notice("无法发起通话")
          }
          reply(try await prepareCall(id, config: m), nil)
          return

        case "voiceDial":
          reply(try await dialWebRTC(m), nil)
          return

        case "voiceStartWS":
          try await startWebSocketCall(m)

        case "voiceStatus":
          try updateVoiceStatusFromWeb(m)

        case "voiceDelivery":
          guard let id = m["id"] as? String, callID == id, let state = m["state"] as? Object
          else { throw Notice("通话已结束") }
          let choices = try await decisions.delivery(state)
          guard callID == id else { throw Notice("通话已结束") }
          if let choices { reply(choices, nil) } else { reply(NSNull(), nil) }
          return

        case "voiceEnd":
          if callID == m["id"] as? String { stopCall() }

        // Auto-Update & System
        case "updateState":
          reply(updater.statePayload, nil)
          return

        case "updateCheck":
          await updater.checkForUpdates(manual: true)
          reply(updater.statePayload, nil)
          return

        case "updateApply":
          let force = m["force"] as? Bool == true
          try updater.applyUpdate(force: force, relaunch: true)

        case "updateToggleAuto":
          let enabled = m["enabled"] as? Bool == true
          reply(try updater.setAutoUpdate(enabled), nil)
          return

        case "loginItemToggle":
          toggleLoginItem()

        case "detent":
          if presenting {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
          }

        case "hide": hide()
        case "pin": menuTogglePin()
        case "menu": DispatchQueue.main.async { self.showContextMenu() }

        default:
          throw Notice("未知请求")
        }
        reply(NSNull(), nil)
      } catch {
        reply(nil, error.localizedDescription)
      }
    }
  }

  private func pageReply<T>(_ script: String, _ arguments: Object) async throws -> T {
    try await withCheckedThrowingContinuation { reply in
      web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
        if case .success(let value as T) = result {
          reply.resume(returning: value)
        } else {
          reply.resume(throwing: Notice("页面未响应"))
        }
      }
    }
  }
}
