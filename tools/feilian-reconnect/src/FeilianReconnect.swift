import Cocoa
import ApplicationServices

// Uses FeiLian's normal user-facing switch. No credentials, private APIs,
// endpoint settings, session policies, or keyboard shortcuts are accessed.
enum VPNState: String { case connected, disconnected, unknown }

struct RetryGate {
    var offSamples = 0
    var attempts = 0
    var lastAttempt: TimeInterval = -.infinity
    var connectedSince: TimeInterval?

    mutating func observe(_ state: VPNState, now: TimeInterval) -> Bool {
        if state == .connected {
            offSamples = 0
            if connectedSince == nil { connectedSince = now }
            if now - connectedSince! >= 30 { attempts = 0 }
            return false
        }
        connectedSince = nil
        guard state == .disconnected else { offSamples = 0; return false }
        offSamples += 1
        return offSamples >= 2 && attempts < 3 && now - lastAttempt >= 60
    }

    mutating func attempted(now: TimeInterval) {
        attempts += 1
        lastAttempt = now
        offSamples = 0
    }
}

// A deadline for the whole scan complements the per-message AX timeout.
final class AXInspection {
    let deadline: DispatchTime
    private var incomplete = false
    var isComplete: Bool { !incomplete && DispatchTime.now() < deadline }

    init(timeout: DispatchTimeInterval = .seconds(4)) {
        deadline = .now() + timeout
    }

    func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        guard isComplete else { return nil }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, key as CFString, &value)
        if result == .cannotComplete || result == .invalidUIElement { incomplete = true }
        return result == .success ? value : nil
    }

    func stringAttribute(_ element: AXUIElement, _ key: String) -> String {
        guard let value = attribute(element, key) else { return "" }
        if let string = value as? String { return string }
        if let url = value as? URL { return url.absoluteString }
        return ""
    }

    func descendants(_ root: AXUIElement) -> [AXUIElement] {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var index = 0
        while index < queue.count && isComplete {
            let (node, depth) = queue[index]
            index += 1
            if depth >= 22 { continue }
            for child in attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if queue.count >= 1500 {
                    incomplete = true
                    break
                }
                queue.append((child, depth + 1))
            }
        }
        return queue.map { $0.0 }
    }
}

func parseValue(_ text: String) -> VPNState {
    switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "on", "1", "true": return .connected
    case "off", "0", "false": return .disconnected
    default: return .unknown
    }
}

func parseLabel(_ text: String) -> VPNState {
    let words = text.lowercased().split(whereSeparator: { $0.isWhitespace })
    if !words.isEmpty && words.allSatisfy({ $0 == "on" }) { return .connected }
    if !words.isEmpty && words.allSatisfy({ $0 == "off" }) { return .disconnected }
    return .unknown
}

func resolveState(value: String?, labels: [String], enabled: Bool?) -> VPNState {
    guard enabled == true else { return .unknown }
    let textStates = labels.map(parseLabel).filter { $0 != .unknown }
    var states = textStates
    if let raw = value, !raw.isEmpty {
        let parsed = parseValue(raw)
        // An explicit indeterminate value must never be overridden by a label.
        guard parsed != .unknown else { return .unknown }
        states.append(parsed)
    }
    guard let first = states.first, states.allSatisfy({ $0 == first }) else { return .unknown }
    return first
}

struct SwitchEvidence {
    var value: String?
    var labels: [String]
    var enabled: Bool?
    var state: VPNState { resolveState(value: value, labels: labels, enabled: enabled) }
    // Record only the interpretation, never arbitrary UI text.
    var summary: String {
        let valueSummary = value == nil ? "missing" : parseValue(value!).rawValue
        let labelSummary = labels.map(parseLabel).filter { $0 != .unknown }.map { $0.rawValue }.joined(separator: ",")
        return "enabled=\(enabled.map(String.init) ?? "missing"), value=\(valueSummary), labels=\(labelSummary)"
    }
}

func switchEvidence(_ element: AXUIElement, using inspection: AXInspection) -> SwitchEvidence {
    let raw = inspection.attribute(element, kAXValueAttribute)
    var value: String?
    if let text = raw as? String { value = text }
    else if let number = raw as? NSNumber { value = number.stringValue }
    else if raw != nil { value = "unsupported" }
    var labels = [inspection.stringAttribute(element, kAXTitleAttribute), inspection.stringAttribute(element, kAXDescriptionAttribute)]
    for node in inspection.descendants(element) where inspection.stringAttribute(node, kAXRoleAttribute) == "AXStaticText" {
        labels.append(inspection.stringAttribute(node, kAXValueAttribute))
        labels.append(inspection.stringAttribute(node, kAXTitleAttribute))
    }
    return SwitchEvidence(value: value, labels: labels,
                          enabled: (inspection.attribute(element, kAXEnabledAttribute) as? NSNumber)?.boolValue)
}

struct Snapshot {
    var state: VPNState = .unknown
    var message: String
    var control: AXUIElement?
    var evidence: String = ""
}

func inspectVPN() -> Snapshot {
    guard AXIsProcessTrusted() else { return Snapshot(message: "等待辅助功能权限") }
    guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: "com.volcengine.corplink").first else {
        return Snapshot(message: "飞连未运行；请先打开并登录飞连")
    }
    let app = AXUIElementCreateApplication(process.processIdentifier)
    let inspection = AXInspection()
    let unavailable = Snapshot(message: "飞连界面读取超时或已变化，等待下一轮检查")
    let nodes = inspection.descendants(app)
    let dashboards = nodes.filter {
        guard inspection.stringAttribute($0, kAXRoleAttribute) == "AXWebArea",
              let url = URL(string: inspection.stringAttribute($0, kAXURLAttribute)) else { return false }
        return url.scheme == "app" && url.path == "/dashboard"
    }
    guard inspection.isComplete else { return unavailable }
    guard dashboards.count == 1 else {
        return Snapshot(message: "请将飞连窗口留在 Overview／概览页，可放在后台")
    }
    let pageNodes = inspection.descendants(dashboards[0])
    // Only the single switch on the observed Overview page is eligible.
    let switches = pageNodes.filter {
        let role = inspection.stringAttribute($0, kAXRoleAttribute)
        let subrole = inspection.stringAttribute($0, kAXSubroleAttribute).lowercased()
        return role == "AXSwitch" || (role == "AXCheckBox" && subrole.contains("switch"))
    }
    guard inspection.isComplete else { return unavailable }
    guard switches.count == 1 else {
        return Snapshot(message: "无法唯一识别 VPN 开关；等待，不操作")
    }
    let control = switches[0]
    let evidence = switchEvidence(control, using: inspection)
    guard inspection.isComplete else { return unavailable }
    let state = evidence.state
    let message = state == .connected ? "VPN 已连接" : state == .disconnected ? "VPN 已断开" : "连接状态不明确；等待，不操作"
    return Snapshot(state: state, message: message, control: control, evidence: evidence.summary)
}

func selfTest() {
    // Regression: Electron sometimes omits AXValue while retaining On/Off text.
    precondition(resolveState(value: nil, labels: ["On On", "On", "On"], enabled: true) == .connected)
    precondition(resolveState(value: nil, labels: ["Off Off", "Off", "Off"], enabled: true) == .disconnected)
    precondition(resolveState(value: "1", labels: ["On"], enabled: true) == .connected)
    precondition(resolveState(value: "0", labels: ["Off"], enabled: true) == .disconnected)
    precondition(resolveState(value: "1", labels: ["Off"], enabled: true) == .unknown)
    precondition(resolveState(value: nil, labels: ["On", "Off"], enabled: true) == .unknown)
    precondition(resolveState(value: nil, labels: ["Connecting"], enabled: true) == .unknown)
    precondition(resolveState(value: "2", labels: ["Off"], enabled: true) == .unknown)
    precondition(resolveState(value: "0.5", labels: ["Off"], enabled: true) == .unknown)
    precondition(resolveState(value: nil, labels: ["Off"], enabled: false) == .unknown)
    precondition(resolveState(value: nil, labels: ["Off"], enabled: nil) == .unknown)
    var gate = RetryGate()
    for time in stride(from: 0.0, through: 3600.0, by: 10.0) {
        precondition(!gate.observe(.connected, now: time), "connected must never trigger an action")
    }
    precondition(!gate.observe(.disconnected, now: 3610))
    precondition(gate.observe(.disconnected, now: 3620))
    gate.attempted(now: 3620)
    precondition(!gate.observe(.disconnected, now: 3630))
    precondition(!gate.observe(.disconnected, now: 3640))
    precondition(gate.observe(.disconnected, now: 3680))
    gate.attempted(now: 3680)
    precondition(!gate.observe(.unknown, now: 3690))
    precondition(!gate.observe(.disconnected, now: 3740))
    precondition(gate.observe(.disconnected, now: 3750))
    gate.attempted(now: 3750)
    precondition(!gate.observe(.disconnected, now: 3810))
    precondition(!gate.observe(.disconnected, now: 3820))
    precondition(!gate.observe(.connected, now: 3830))
    precondition(!gate.observe(.connected, now: 3860))
    precondition(gate.attempts == 0)
    precondition(!gate.observe(.disconnected, now: 3870))
    precondition(gate.observe(.disconnected, now: 3880))
    print("PASS: missing AXValue label fallback; conflicting/disabled/transitional states rejected; connected/unknown never act; two off samples required; cooldown and retry limits. No UI action performed.")
}

if CommandLine.arguments.contains("--self-test") { selfTest(); exit(0) }
// The system-wide element applies this timeout to AX calls throughout this process.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.75)
if CommandLine.arguments.contains("--status") {
    let snapshot = inspectVPN()
    print("state=\(snapshot.state.rawValue); \(snapshot.message); no action performed")
    exit(snapshot.state == .unknown ? 2 : 0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var statusLine: NSMenuItem!
    var pauseItem: NSMenuItem!
    var dryRunItem: NSMenuItem!
    var gate = RetryGate()
    var paused = false
    // Remember an explicit selection; first installation still defaults to read-only.
    var dryRun = !UserDefaults.standard.bool(forKey: "autoReconnectEnabled")
    var busy = false
    var timer: DispatchSourceTimer?
    var monitoringActivity: NSObjectProtocol?
    var monitorRevision = 0
    var lastCheck: Date?
    var lastHeartbeat: Date?
    var completedChecks = 0
    var window: NSWindow!
    var stateText: NSTextField!
    var modeButton: NSButton!
    var lastMessage = ""
    let queue = DispatchQueue(label: "local.feilian.reconnect", qos: .utility)
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/FeilianReconnect/reconnect.log")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        refreshTitle()
        let menu = NSMenu()
        statusLine = NSMenuItem(title: "检查中…", action: nil, keyEquivalent: "")
        menu.addItem(statusLine)
        menu.addItem(.separator())
        dryRunItem = NSMenuItem(title: dryRun ? "开启自动重连" : "切换到只读检查", action: #selector(toggleDryRun), keyEquivalent: "")
        dryRunItem.target = self
        menu.addItem(dryRunItem)
        pauseItem = NSMenuItem(title: "暂停监测", action: #selector(togglePause), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)
        for (title, action) in [
            ("显示状态窗口", #selector(showWindow)),
            ("打开辅助功能设置", #selector(openPermissions)),
            ("查看运行日志", #selector(openLog)),
            ("退出（不影响 VPN）", #selector(quit))
        ] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        item.menu = menu
        buildWindow()
        log(dryRun ? "v\(version) 已启动，只读模式" : "v\(version) 已启动，恢复用户选择的自动重连模式")
        updateMonitoringActivity()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(10), repeating: .seconds(10), leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            DispatchQueue.main.async { self?.tick() }
        }
        self.timer = timer
        timer.activate()
        let notifications = NSWorkspace.shared.notificationCenter
        notifications.addObserver(self, selector: #selector(resumeMonitoring(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        notifications.addObserver(self, selector: #selector(resumeMonitoring(_:)), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        tick()
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        paused = true
        updateMonitoringActivity()
    }

    func updateMonitoringActivity() {
        if paused {
            if let activity = monitoringActivity { ProcessInfo.processInfo.endActivity(activity) }
            monitoringActivity = nil
        } else if monitoringActivity == nil {
            monitoringActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Monitor FeiLian VPN status in the background"
            )
        }
    }

    @objc func resumeMonitoring(_ notification: Notification) {
        DispatchQueue.main.async {
            guard !self.paused else { return }
            self.monitorRevision += 1
            self.gate.offSamples = 0
            self.gate.connectedSince = nil
            let reason = notification.name == NSWorkspace.didWakeNotification ? "Mac 已唤醒" : "用户会话已恢复"
            self.log("\(reason)，立即检查 VPN 状态")
            self.tick()
        }
    }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 230),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "飞连自动重连 \(version)"
        window.isReleasedWhenClosed = false
        window.center()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        stateText = NSTextField(labelWithString: "正在检查飞连状态…")
        stateText.font = .systemFont(ofSize: 15, weight: .medium)
        stack.addArrangedSubview(stateText)
        let explanation = NSTextField(wrappingLabelWithString: "仅在确认断开后连接。已连接时不点击开关。\n请把飞连留在 Overview／概览页。")
        stack.addArrangedSubview(explanation)
        modeButton = NSButton(title: dryRun ? "开启自动重连" : "切换到只读检查", target: self, action: #selector(toggleDryRun))
        modeButton.bezelStyle = .rounded
        stack.addArrangedSubview(modeButton)
        let permissionButton = NSButton(title: "打开辅助功能设置", target: self, action: #selector(openPermissions))
        permissionButton.bezelStyle = .rounded
        stack.addArrangedSubview(permissionButton)
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 24)
        ])
        if !CommandLine.arguments.contains("--login-start") { showWindow() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }
    @objc func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func log(_ message: String) {
        guard message != lastMessage else { return }
        lastMessage = message
        writeLog(message)
    }

    func writeLog(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        // Logs contain state messages only, never account details or page contents.
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           (attrs[.size] as? NSNumber)?.intValue ?? 0 > 262144 {
            try? Data().write(to: logURL)
        }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil,
                                           attributes: [.posixPermissions: 0o600])
        }
        if let file = try? FileHandle(forWritingTo: logURL) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data(line.utf8))
        }
    }

    @objc func openPermissions() {
        // This displays the system permission prompt; the user grants access in Settings.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    @objc func openLog() { NSWorkspace.shared.open(logURL) }
    @objc func quit() { log("已退出；未断开 VPN"); NSApp.terminate(nil) }
    @objc func togglePause() {
        paused.toggle()
        monitorRevision += 1
        gate = RetryGate()
        lastCheck = nil
        lastHeartbeat = nil
        updateMonitoringActivity()
        pauseItem.title = paused ? "继续监测" : "暂停监测"
        log(paused ? "用户暂停监测" : "用户继续监测")
        refreshTitle()
        tick()
    }
    @objc func toggleDryRun() {
        dryRun.toggle()
        monitorRevision += 1
        UserDefaults.standard.set(!dryRun, forKey: "autoReconnectEnabled")
        gate = RetryGate()
        dryRunItem.title = dryRun ? "开启自动重连" : "切换到只读检查"
        modeButton.title = dryRunItem.title
        log(dryRun ? "切换为只读：不会点击开关" : "已开启自动重连：仅明确断开时操作")
        refreshTitle()
        tick()
    }
    func refreshTitle() { item.button?.title = paused ? "飞连·暂停" : dryRun ? "飞连·只读" : "飞连↻" }

    func tick() {
        guard !paused, !busy else { return }
        busy = true
        let revision = monitorRevision
        queue.async {
            let snapshot = inspectVPN()
            DispatchQueue.main.async {
                self.handle(snapshot, revision: revision)
            }
        }
    }

    func handle(_ snapshot: Snapshot, revision: Int) {
        guard !paused, revision == monitorRevision else {
            busy = false
            tick()
            return
        }
        let now = Date()
        if let previous = lastCheck, now.timeIntervalSince(previous) >= 30 {
            let gap = Int(now.timeIntervalSince(previous))
            writeLog("距离上次检查 \(gap) 秒，现已恢复检查")
            gate.offSamples = 0
            gate.connectedSince = nil
        }
        lastCheck = now
        completedChecks += 1
        statusLine.title = snapshot.message
        stateText.stringValue = snapshot.message
        let mode = dryRun ? "[只读] " : ""
        log(mode + snapshot.message + (snapshot.evidence.isEmpty ? "" : " [\(snapshot.evidence)]"))
        if lastHeartbeat.map({ now.timeIntervalSince($0) >= 60 }) ?? true {
            writeLog("后台检查心跳 #\(completedChecks)：\(mode)\(snapshot.message)")
            lastHeartbeat = now
        }

        let eligible = gate.observe(snapshot.state, now: ProcessInfo.processInfo.systemUptime)
        guard !dryRun, eligible else {
            busy = false
            return
        }

        queue.async {
            let latest = inspectVPN()
            var actions: CFArray?
            let control = latest.state == .disconnected ? latest.control : nil
            let canPress = control.map {
                AXUIElementCopyActionNames($0, &actions) == .success &&
                    (actions as? [String] ?? []).contains(kAXPressAction as String)
            } ?? false
            DispatchQueue.main.async {
                self.reconnect(control, canPress: canPress, revision: revision)
            }
        }
    }

    func reconnect(_ control: AXUIElement?, canPress: Bool, revision: Int) {
        busy = false
        guard !paused, !dryRun, revision == monitorRevision else {
            tick()
            return
        }
        guard let control else {
            log("操作前复核未确认断开，取消本次重连")
            return
        }
        guard canPress else {
            log("开关不支持正常点击，等待下一轮检查")
            return
        }
        // Check the switch immediately before pressing it. A mode change invalidates the scan.
        let inspection = AXInspection(timeout: .seconds(1))
        guard switchEvidence(control, using: inspection).state == .disconnected, inspection.isComplete else {
            log("操作前复核状态已变化，取消本次重连")
            return
        }
        gate.attempted(now: ProcessInfo.processInfo.systemUptime)
        let result = AXUIElementPerformAction(control, kAXPressAction as CFString)
        log("发起正常连接，第 \(gate.attempts)/3 次，系统返回 \(result.rawValue)，等待后续状态确认")
        if gate.attempts >= 3 {
            log("已达本轮 3 次重试上限。恢复稳定连接或手动暂停并继续后重置")
        }
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
