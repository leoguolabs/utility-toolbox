import Cocoa
import ApplicationServices
import Darwin

// Uses FeiLian's normal user-facing switch. No credentials, private APIs,
// endpoint settings, session policies, or keyboard shortcuts are accessed.
enum VPNState: String { case connected, disconnected, unknown }

// The service's tunnel events can change while Electron still exposes an old AX switch value.
enum TunnelEvent: Equatable {
    case attached(String)
    case detached(String?)

    static func parse(_ line: Substring) -> TunnelEvent? {
        guard line.hasPrefix("CorpLink ") else { return nil }
        if line.range(of: #" vpn\.go:[0-9]+: VPN Disconnected\s*$"#, options: .regularExpression) != nil {
            return .detached(nil)
        }
        guard let range = line.range(of: #" tunc_darwin\.go:[0-9]+: (set|remove) client IP:\s+utun[0-9]+\b"#,
                                     options: .regularExpression),
              let interface = line[range].split(whereSeparator: \.isWhitespace).last else { return nil }
        return line[range].contains("set client IP:") ? .attached(String(interface)) : .detached(String(interface))
    }
}

final class ServiceTunnelReader {
    private let url: URL
    private var inode: ino_t?
    private var offset: UInt64 = 0
    private var partial = Data()
    private var interface: String?
    private var disconnected = false
    private let maxRead = 2 * 1024 * 1024

    init(url: URL = URL(fileURLWithPath: "/usr/local/corplink/logs/corplink.log")) {
        self.url = url
    }

    // Called on the monitor queue. Retain only tunnel events, never raw log lines.
    func read() -> VPNState {
        guard let file = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? file.close() }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_size >= 0 else { return .unknown }
        let end = UInt64(info.st_size)
        var start = inode == info.st_ino && offset <= end ? offset : 0
        var trailing = inode == info.st_ino && offset <= end ? partial : Data()
        let skipPrefix = end - start > UInt64(maxRead)
        if skipPrefix {
            start = end - UInt64(maxRead)
            trailing = Data()
        }
        do {
            try file.seek(toOffset: start)
            let data = start < end ? (try file.read(upToCount: Int(end - start)) ?? Data()) : Data()
            inode = info.st_ino
            offset = start + UInt64(data.count)
            trailing.append(data)
            if skipPrefix, let newline = trailing.firstIndex(of: 10) {
                trailing.removeSubrange(...newline)
            }
            if let newline = trailing.lastIndex(of: 10) {
                let text = String(decoding: trailing[...newline], as: UTF8.self)
                for line in text.split(separator: "\n") where line.contains("vpn.go:") || line.contains("tunc_darwin.go:") {
                    switch TunnelEvent.parse(line) {
                    case .attached(let name):
                        interface = name
                        disconnected = false
                    case .detached(let name) where name == nil || interface == nil || interface == name:
                        disconnected = true
                    default:
                        break
                    }
                }
                trailing.removeSubrange(...newline)
            }
            partial = trailing.count <= 4096 ? trailing : Data()
        } catch {
            return .unknown
        }
        if disconnected { return .disconnected }
        guard let interface else { return .unknown }
        return ipv4IsAssigned(to: interface).map { $0 ? .connected : .disconnected } ?? .unknown
    }

    private func ipv4IsAssigned(to name: String) -> Bool? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(first) }
        var next: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = next {
            let address = entry.pointee
            if String(cString: address.ifa_name) == name,
               address.ifa_addr?.pointee.sa_family == sa_family_t(AF_INET),
               address.ifa_flags & UInt32(IFF_UP) != 0 {
                return true
            }
            next = address.ifa_next
        }
        return false
    }
}

struct RefreshGate {
    private var mismatchedSamples = 0
    private var attempts = 0
    private var lastAttempt: TimeInterval = -.infinity

    mutating func shouldRefresh(ui: VPNState, tunnel: VPNState, now: TimeInterval) -> Bool {
        if tunnel == .connected { self = RefreshGate() }
        guard tunnel == .disconnected, ui != .disconnected else {
            mismatchedSamples = 0
            return false
        }
        mismatchedSamples += 1
        return mismatchedSamples >= 2 && attempts < 3 && now - lastAttempt >= 60
    }

    mutating func attempted(now: TimeInterval) {
        attempts += 1
        lastAttempt = now
        mismatchedSamples = 0
    }
}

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
    // Replay the observed service event with a stale background switch value.
    let attached = "CorpLink 2025/02/01 00:00:00.000000 tunc_darwin.go:336: set client IP:  utun10"
    let removed = "CorpLink 2025/02/01 04:00:00.000000 tunc_darwin.go:350: remove client IP:  utun10"
    let disconnected = "CorpLink 2025/02/01 04:00:03.000000 vpn.go:579: VPN Disconnected"
    precondition(TunnelEvent.parse(attached[...]) == .attached("utun10"))
    precondition(TunnelEvent.parse(removed[...]) == .detached("utun10"))
    precondition(TunnelEvent.parse(disconnected[...]) == .detached(nil))
    precondition(TunnelEvent.parse("Unrelated VPN Disconnected") == nil)
    var refresh = RefreshGate()
    precondition(!refresh.shouldRefresh(ui: .connected, tunnel: .disconnected, now: 0))
    precondition(refresh.shouldRefresh(ui: .connected, tunnel: .disconnected, now: 10))
    refresh.attempted(now: 10)
    precondition(!refresh.shouldRefresh(ui: .connected, tunnel: .disconnected, now: 20))
    precondition(!refresh.shouldRefresh(ui: .connected, tunnel: .disconnected, now: 30))
    precondition(!refresh.shouldRefresh(ui: .disconnected, tunnel: .disconnected, now: 70))
    precondition(!refresh.shouldRefresh(ui: .connected, tunnel: .connected, now: 80))
    precondition(!refresh.shouldRefresh(ui: .unknown, tunnel: .unknown, now: 90))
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
    print("PASS: tunnel disconnect replay, stale UI refresh gate, switch evidence, and reconnect retry limits. No UI action performed.")
}

if CommandLine.arguments.contains("--self-test") { selfTest(); exit(0) }
// The system-wide element applies this timeout to AX calls throughout this process.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.75)
if CommandLine.arguments.contains("--status") {
    let snapshot = inspectVPN()
    let tunnel = ServiceTunnelReader().read()
    print("state=\(snapshot.state.rawValue); tunnel=\(tunnel.rawValue); \(snapshot.message); no action performed")
    exit(snapshot.state == .unknown ? 2 : 0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var statusLine: NSMenuItem!
    var pauseItem: NSMenuItem!
    var dryRunItem: NSMenuItem!
    var gate = RetryGate()
    var refreshGate = RefreshGate()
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
    let tunnelReader = ServiceTunnelReader()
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
        refreshGate = RefreshGate()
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
        refreshGate = RefreshGate()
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
            let tunnel = self.tunnelReader.read()
            let snapshot = inspectVPN()
            DispatchQueue.main.async {
                self.handle(snapshot, tunnel: tunnel, revision: revision)
            }
        }
    }

    func handle(_ snapshot: Snapshot, tunnel: VPNState, revision: Int) {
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
        let stale = tunnel == .disconnected && snapshot.state != .disconnected
        let connecting = tunnel == .connected && snapshot.state == .disconnected
        let message: String
        if stale {
            message = "飞连隧道已断开，等待界面更新"
        } else if connecting {
            message = "飞连隧道仍存在，等待界面状态确认"
        } else {
            message = snapshot.message
        }
        statusLine.title = message
        stateText.stringValue = message
        let mode = dryRun ? "[只读] " : ""
        log(mode + message + " [界面=\(snapshot.state.rawValue), 隧道=\(tunnel.rawValue)]")
        if lastHeartbeat.map({ now.timeIntervalSince($0) >= 60 }) ?? true {
            writeLog("后台检查心跳 #\(completedChecks)：\(mode)\(message) [界面=\(snapshot.state.rawValue), 隧道=\(tunnel.rawValue)]")
            lastHeartbeat = now
        }

        let uptime = ProcessInfo.processInfo.systemUptime
        let effectiveState = stale || connecting ? .unknown : snapshot.state
        let eligible = gate.observe(effectiveState, now: uptime)
        let needsRefresh = refreshGate.shouldRefresh(ui: snapshot.state, tunnel: tunnel, now: uptime)
        if !dryRun, needsRefresh, refreshFeilian(now: uptime, revision: revision) { return }
        guard !dryRun, eligible else {
            busy = false
            return
        }

        queue.async {
            let latest = inspectVPN()
            let currentTunnel = self.tunnelReader.read()
            var actions: CFArray?
            let control = latest.state == .disconnected && currentTunnel != .connected ? latest.control : nil
            let canPress = control.map {
                AXUIElementCopyActionNames($0, &actions) == .success &&
                    (actions as? [String] ?? []).contains(kAXPressAction as String)
            } ?? false
            DispatchQueue.main.async {
                self.reconnect(control, canPress: canPress, revision: revision)
            }
        }
    }

    func refreshFeilian(now: TimeInterval, revision: Int) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.volcengine.corplink").first,
              let url = app.bundleURL else { return false }
        refreshGate.attempted(now: now)
        log("飞连隧道断开与界面状态不一致，刷新飞连窗口")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if error != nil { self.log("飞连窗口刷新失败，等待下一轮检查") }
            }
        }
        // Give the existing window a moment to publish fresh accessibility state.
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) {
            self.busy = false
            if revision == self.monitorRevision { self.tick() }
        }
        return true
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
