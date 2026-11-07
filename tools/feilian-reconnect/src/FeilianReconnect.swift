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

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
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
    while index < queue.count && queue.count < 1500 {
        let (node, depth) = queue[index]
        index += 1
        if depth >= 22 { continue }
        for child in attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            queue.append((child, depth + 1))
            if queue.count >= 1500 { break }
        }
    }
    return queue.map { $0.0 }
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

func switchEvidence(_ element: AXUIElement) -> SwitchEvidence {
    let raw = attribute(element, kAXValueAttribute)
    var value: String?
    if let text = raw as? String { value = text }
    else if let number = raw as? NSNumber { value = number.stringValue }
    else if raw != nil { value = "unsupported" }
    var labels = [stringAttribute(element, kAXTitleAttribute), stringAttribute(element, kAXDescriptionAttribute)]
    for node in descendants(element) where stringAttribute(node, kAXRoleAttribute) == "AXStaticText" {
        labels.append(stringAttribute(node, kAXValueAttribute))
        labels.append(stringAttribute(node, kAXTitleAttribute))
    }
    return SwitchEvidence(value: value, labels: labels,
                          enabled: (attribute(element, kAXEnabledAttribute) as? NSNumber)?.boolValue)
}

func switchState(_ element: AXUIElement) -> VPNState {
    switchEvidence(element).state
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
    AXUIElementSetMessagingTimeout(app, 1)
    let nodes = descendants(app)
    let dashboards = nodes.filter {
        guard stringAttribute($0, kAXRoleAttribute) == "AXWebArea",
              let url = URL(string: stringAttribute($0, kAXURLAttribute)) else { return false }
        return url.scheme == "app" && url.path == "/dashboard"
    }
    guard dashboards.count == 1 else {
        return Snapshot(message: "请将飞连窗口留在 Overview／概览页，可放在后台")
    }
    let pageNodes = descendants(dashboards[0])
    // Only the single switch on the observed Overview page is eligible.
    let switches = pageNodes.filter {
        let role = stringAttribute($0, kAXRoleAttribute)
        let subrole = stringAttribute($0, kAXSubroleAttribute).lowercased()
        return role == "AXSwitch" || (role == "AXCheckBox" && subrole.contains("switch"))
    }
    guard switches.count == 1 else {
        return Snapshot(message: "无法唯一识别 VPN 开关；等待，不操作")
    }
    let control = switches[0]
    let evidence = switchEvidence(control)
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
    var timer: Timer?
    var window: NSWindow!
    var stateText: NSTextField!
    var modeButton: NSButton!
    var lastMessage = ""
    let queue = DispatchQueue(label: "local.feilian.reconnect", qos: .utility)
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
        log(dryRun ? "v1.2 已启动，只读模式：不点击、不改变 VPN 连接" : "v1.2 已启动，恢复用户选择的自动重连模式")
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 230),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "飞连自动重连 1.2"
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
        gate = RetryGate()
        pauseItem.title = paused ? "继续监测" : "暂停监测"
        log(paused ? "用户暂停监测" : "用户继续监测")
        refreshTitle()
        tick()
    }
    @objc func toggleDryRun() {
        dryRun.toggle()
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
        queue.async {
            let snapshot = inspectVPN()
            DispatchQueue.main.async {
                self.busy = false
                guard !self.paused else { return }
                self.statusLine.title = snapshot.message
                self.stateText.stringValue = snapshot.message
                self.log((self.dryRun ? "[只读] " : "") + snapshot.message + (snapshot.evidence.isEmpty ? "" : " [\(snapshot.evidence)]"))
                let now = ProcessInfo.processInfo.systemUptime
                let eligible = self.gate.observe(snapshot.state, now: now)
                guard !self.dryRun, eligible else { return }
                // Reinspect immediately before any action. Never use a shortcut or timer toggle.
                let latest = inspectVPN()
                guard latest.state == .disconnected, let control = latest.control,
                      switchState(control) == .disconnected else {
                    self.log("操作前复核状态已变化，取消本次重连")
                    return
                }
                var actions: CFArray?
                guard AXUIElementCopyActionNames(control, &actions) == .success,
                      (actions as? [String] ?? []).contains(kAXPressAction as String) else {
                    self.log("开关不支持正常点击；等待，不使用快捷键")
                    return
                }
                self.gate.attempted(now: now)
                let result = AXUIElementPerformAction(control, kAXPressAction as CFString)
                self.log("发起正常连接，第 \(self.gate.attempts)/3 次，系统返回 \(result.rawValue)；等待后续状态确认")
                if self.gate.attempts >= 3 {
                    self.log("已达本轮 3 次重试上限；后续只检查，恢复稳定连接或手动暂停/继续后重置")
                }
            }
        }
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
