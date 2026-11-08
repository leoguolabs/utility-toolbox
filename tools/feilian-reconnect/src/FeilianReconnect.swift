import Cocoa
import ApplicationServices
import Darwin
import SystemConfiguration

// Uses FeiLian's normal user-facing switch. No credentials, private APIs,
// endpoint settings, session policies, or keyboard shortcuts are accessed.
enum VPNState: String { case connected, disconnected, unknown }

struct TunnelSample {
    var state: VPNState = .unknown
    var interface: String?
    var generation: Int = 0
    var dnsTimeouts: Int = 0
}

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
    private var generation = 0
    private var dnsTimeouts: [Date] = []
    private let logTimestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return formatter
    }()
    private let maxRead = 2 * 1024 * 1024

    init(url: URL = URL(fileURLWithPath: "/usr/local/corplink/logs/corplink.log")) {
        self.url = url
    }

    // Retain the latest tunnel state and recent DNS timeout times.
    func read() -> TunnelSample {
        guard let file = try? FileHandle(forReadingFrom: url) else { return TunnelSample() }
        defer { try? file.close() }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_size >= 0 else { return TunnelSample() }
        let now = Date()
        let cutoff = now.addingTimeInterval(-60)
        dnsTimeouts.removeAll { $0 < cutoff }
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
                for line in text.split(separator: "\n") {
                    if line.contains("vpn.go:") || line.contains("tunc_darwin.go:") {
                        switch TunnelEvent.parse(line) {
                        case .attached(let name):
                            interface = name
                            disconnected = false
                            generation += 1
                            dnsTimeouts.removeAll()
                        case .detached(let name) where name == nil || interface == nil || interface == name:
                            disconnected = true
                            generation += 1
                            dnsTimeouts.removeAll()
                        default:
                            break
                        }
                    } else if !disconnected, line.hasPrefix("CorpLink "),
                              line.contains("DNSProxy2 receiveFromRemote failed"), line.contains("i/o timeout"),
                              let time = logTimestamp.date(from: String(line.dropFirst(9).prefix(19))),
                              time >= cutoff, time <= now {
                        dnsTimeouts.append(time)
                        if dnsTimeouts.count > 30 { dnsTimeouts.removeFirst() }
                    }
                }
                trailing.removeSubrange(...newline)
            }
            partial = trailing.count <= 4096 ? trailing : Data()
        } catch {
            return TunnelSample()
        }
        if disconnected { return TunnelSample(state: .disconnected, generation: generation) }
        guard let interface, let assigned = ipv4IsAssigned(to: interface) else { return TunnelSample() }
        return TunnelSample(state: assigned ? .connected : .disconnected,
                            interface: assigned ? interface : nil, generation: generation,
                            dnsTimeouts: assigned ? dnsTimeouts.count : 0)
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

enum NetworkHealth: Equatable {
    case responding
    case dnsFailure
    case inconclusive

    var message: String {
        switch self {
        case .responding: return "连通性检查通过"
        case .dnsFailure: return "公网 IP 可达，DNS 检查失败"
        case .inconclusive: return "连通性检查未能确认故障"
        }
    }
}

enum DNSProbeResult: Equatable {
    case response
    case failure
    case inconclusive
}

func classifyDNSProbe(status: Int32, output: String) -> DNSProbeResult {
    if status == 0, output.contains("status: NOERROR,") || output.contains("status: NXDOMAIN,") { return .response }
    if status == 0, output.contains("status: SERVFAIL,") { return .failure }
    if status == 9, output.contains("no servers could be reached") { return .failure }
    return .inconclusive
}

private func probeCommand(_ executable: String, _ arguments: [String]) -> (Int32, String)? {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

private func publicProbeUsesTunnel(_ interface: String) -> Bool {
    guard let (code, route) = probeCommand("/sbin/route", ["-n", "get", "1.1.1.1"]), code == 0 else { return false }
    return route.split(separator: "\n").contains { $0.split(whereSeparator: \.isWhitespace) == ["interface:", Substring(interface)] }
}

func checkNetworkHealth(interface: String) -> NetworkHealth {
    let dnsKey = "State:/Network/Global/DNS" as CFString
    guard let dns = SCDynamicStoreCopyValue(nil, dnsKey) as? [String: Any],
          let resolvers = dns[kSCPropNetDNSServerAddresses as String] as? [String],
          !resolvers.isEmpty, resolvers.allSatisfy({ $0 == "127.0.0.1" || $0 == "::1" }),
          publicProbeUsesTunnel(interface) else { return .inconclusive }
    guard let (ipStatus, http) = probeCommand("/usr/bin/curl", [
        "-q", "-4", "--noproxy", "*", "--connect-timeout", "3", "--max-time", "5",
        "--head", "--silent", "--output", "/dev/null", "--write-out", "%{http_code}",
        "https://1.1.1.1/cdn-cgi/trace"
    ]), ipStatus == 0, let httpCode = Int(http), (100...599).contains(httpCode) else { return .inconclusive }

    var allFailed = true
    for domain in ["example.com.", "example.org."] {
        let label = "vpn-check-" + UUID().uuidString.prefix(12)
        for resolver in Set(resolvers) {
            guard let (code, output) = probeCommand("/usr/bin/dig", [
                "+time=2", "+tries=1", "+noall", "+comments", "@" + resolver,
                label + "." + domain, "A"
            ]) else { return .inconclusive }
            switch classifyDNSProbe(status: code, output: output) {
            case .response: return .responding
            case .failure: break
            case .inconclusive: allFailed = false
            }
        }
    }
    return allFailed && publicProbeUsesTunnel(interface) ? .dnsFailure : .inconclusive
}

struct DNSRecoveryGate {
    private(set) var generation: Int?
    private(set) var result: NetworkHealth?
    private var failures = 0
    private var nextProbe: TimeInterval = .infinity
    private var lastResult: TimeInterval = -.infinity

    mutating func observe(generation: Int?, now: TimeInterval) {
        guard generation != self.generation else { return }
        self.generation = generation
        result = nil
        failures = 0
        nextProbe = generation == nil ? .infinity : now + 20
    }

    func shouldProbe(timeouts: Int, incidentAttempted: Bool, now: TimeInterval) -> Bool {
        generation != nil && now >= nextProbe && (result == nil || timeouts >= 5 || failures > 0 || incidentAttempted)
    }

    mutating func record(_ result: NetworkHealth, now: TimeInterval, incidentAttempted: Bool = false) {
        self.result = result
        lastResult = now
        failures = result == .dnsFailure ? failures + 1 : 0
        nextProbe = now + (result == .dnsFailure && !incidentAttempted ? 20 : 60)
    }

    func shouldRecover(incidentAttempted: Bool, secondsSinceLastRepair: TimeInterval, now: TimeInterval) -> Bool {
        generation != nil && failures >= 2 && now - lastResult <= 30 && !incidentAttempted && secondsSinceLastRepair >= 1800
    }

    func recentResult(now: TimeInterval) -> NetworkHealth? {
        now - lastResult <= 90 ? result : nil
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
    precondition(classifyDNSProbe(status: 0, output: "status: NXDOMAIN,") == .response)
    precondition(classifyDNSProbe(status: 0, output: "status: SERVFAIL,") == .failure)
    precondition(classifyDNSProbe(status: 9, output: "no servers could be reached") == .failure)
    precondition(classifyDNSProbe(status: 0, output: "status: REFUSED,") == .inconclusive)
    var dnsRecovery = DNSRecoveryGate()
    dnsRecovery.observe(generation: 1, now: 0)
    precondition(!dnsRecovery.shouldProbe(timeouts: 10, incidentAttempted: false, now: 19))
    precondition(dnsRecovery.shouldProbe(timeouts: 0, incidentAttempted: false, now: 20))
    dnsRecovery.record(.dnsFailure, now: 20)
    precondition(!dnsRecovery.shouldRecover(incidentAttempted: false, secondsSinceLastRepair: .infinity, now: 20))
    precondition(!dnsRecovery.shouldProbe(timeouts: 10, incidentAttempted: false, now: 39))
    precondition(dnsRecovery.shouldProbe(timeouts: 0, incidentAttempted: false, now: 40))
    dnsRecovery.record(.dnsFailure, now: 40)
    precondition(dnsRecovery.shouldRecover(incidentAttempted: false, secondsSinceLastRepair: .infinity, now: 40))
    precondition(!dnsRecovery.shouldRecover(incidentAttempted: true, secondsSinceLastRepair: .infinity, now: 40))
    precondition(!dnsRecovery.shouldRecover(incidentAttempted: false, secondsSinceLastRepair: 1799, now: 40))
    precondition(!dnsRecovery.shouldRecover(incidentAttempted: false, secondsSinceLastRepair: .infinity, now: 71))
    dnsRecovery.observe(generation: 2, now: 42)
    precondition(!dnsRecovery.shouldRecover(incidentAttempted: false, secondsSinceLastRepair: .infinity, now: 42))
    dnsRecovery.record(.dnsFailure, now: 62)
    dnsRecovery.record(.inconclusive, now: 82)
    dnsRecovery.record(.dnsFailure, now: 142)
    precondition(!dnsRecovery.shouldRecover(incidentAttempted: false, secondsSinceLastRepair: .infinity, now: 142))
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
    print("PASS: DNS failure confirmation and recovery limits, tunnel disconnect replay, switch evidence, and reconnect retry limits. No UI action performed.")
}

if CommandLine.arguments.contains("--self-test") { selfTest(); exit(0) }
if CommandLine.arguments.contains("--check-network") {
    let tunnel = ServiceTunnelReader().read()
    let health = tunnel.interface.map(checkNetworkHealth(interface:)) ?? .inconclusive
    print("\(health.message) [隧道=\(tunnel.state.rawValue)]")
    exit(health == .responding ? 0 : health == .dnsFailure ? 1 : 2)
}
// The system-wide element applies this timeout to AX calls throughout this process.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.75)
if CommandLine.arguments.contains("--status") {
    let snapshot = inspectVPN()
    let tunnel = ServiceTunnelReader().read()
    print("state=\(snapshot.state.rawValue); tunnel=\(tunnel.state.rawValue); \(snapshot.message); no action performed")
    exit(snapshot.state == .unknown ? 2 : 0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var statusLine: NSMenuItem!
    var pauseItem: NSMenuItem!
    var dryRunItem: NSMenuItem!
    var gate = RetryGate()
    var refreshGate = RefreshGate()
    var dnsRecovery = DNSRecoveryGate()
    var probeInFlight = false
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
    let healthQueue = DispatchQueue(label: "local.feilian.reconnect.health", qos: .utility)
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
        let explanation = NSTextField(wrappingLabelWithString: "自动恢复断开的连接。确认 DNS 故障后会重连一次。\n请把飞连留在 Overview／概览页。")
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
        dnsRecovery = DNSRecoveryGate()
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
        dnsRecovery = DNSRecoveryGate()
        dryRunItem.title = dryRun ? "开启自动重连" : "切换到只读检查"
        modeButton.title = dryRunItem.title
        log(dryRun ? "切换为只读检查" : "已开启自动重连和 DNS 故障恢复")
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

    func handle(_ snapshot: Snapshot, tunnel: TunnelSample, revision: Int) {
        guard !paused, revision == monitorRevision else {
            busy = false
            tick()
            return
        }
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        if let previous = lastCheck, now.timeIntervalSince(previous) >= 30 {
            let gap = Int(now.timeIntervalSince(previous))
            writeLog("距离上次检查 \(gap) 秒，现已恢复检查")
            gate.offSamples = 0
            gate.connectedSince = nil
            dnsRecovery = DNSRecoveryGate()
        }
        lastCheck = now
        completedChecks += 1
        dnsRecovery.observe(generation: tunnel.state == .connected ? tunnel.generation : nil, now: uptime)
        let stale = tunnel.state == .disconnected && snapshot.state != .disconnected
        let connecting = tunnel.state == .connected && snapshot.state == .disconnected
        let message: String
        if stale {
            message = "飞连隧道已断开，等待界面更新"
        } else if connecting {
            message = "飞连隧道仍存在，等待界面状态确认"
        } else if snapshot.state == .connected {
            let health = dnsRecovery.recentResult(now: uptime)
            message = "VPN 隧道已连接" + (health.map { " · " + $0.message } ?? "")
        } else {
            message = snapshot.message
        }
        statusLine.title = message
        stateText.stringValue = message
        let mode = dryRun ? "[只读] " : ""
        log(mode + message + " [界面=\(snapshot.state.rawValue), 隧道=\(tunnel.state.rawValue)]")
        if lastHeartbeat.map({ now.timeIntervalSince($0) >= 60 }) ?? true {
            writeLog("后台检查心跳 #\(completedChecks)：\(mode)\(message) [界面=\(snapshot.state.rawValue), 隧道=\(tunnel.state.rawValue)]")
            lastHeartbeat = now
        }

        let effectiveState = stale || connecting ? .unknown : snapshot.state
        let eligible = gate.observe(effectiveState, now: uptime)
        let needsRefresh = refreshGate.shouldRefresh(ui: snapshot.state, tunnel: tunnel.state, now: uptime)
        if !dryRun, needsRefresh, refreshFeilian(now: uptime, revision: revision) { return }
        if !dryRun, effectiveState == .connected, tunnel.state == .connected, dnsRecoveryAllowed(now: uptime) {
            prepareSwitch(expected: .connected, generation: tunnel.generation, revision: revision)
            return
        }
        if let interface = tunnel.interface,
           dnsRecovery.shouldProbe(timeouts: tunnel.dnsTimeouts, incidentAttempted: incidentAttempted, now: uptime) {
            startHealthProbe(interface: interface, generation: tunnel.generation, revision: revision)
        }
        if !dryRun, eligible {
            prepareSwitch(expected: .disconnected, generation: nil, revision: revision)
        } else {
            busy = false
        }
    }

    private var incidentAttempted: Bool {
        UserDefaults.standard.bool(forKey: "dnsRecoveryAttempted")
    }

    private func dnsRecoveryAllowed(now: TimeInterval) -> Bool {
        let last = UserDefaults.standard.double(forKey: "dnsRecoveryLastAttempt")
        return dnsRecovery.shouldRecover(incidentAttempted: incidentAttempted,
                                         secondsSinceLastRepair: Date().timeIntervalSince1970 - last, now: now)
    }

    private func startHealthProbe(interface: String, generation: Int, revision: Int) {
        guard !probeInFlight else { return }
        probeInFlight = true
        healthQueue.async {
            let result = checkNetworkHealth(interface: interface)
            DispatchQueue.main.async {
                self.probeInFlight = false
                guard !self.paused, self.monitorRevision == revision, self.dnsRecovery.generation == generation else { return }
                self.dnsRecovery.record(result, now: ProcessInfo.processInfo.systemUptime,
                                        incidentAttempted: self.incidentAttempted)
                if result == .responding {
                    UserDefaults.standard.set(false, forKey: "dnsRecoveryAttempted")
                }
                self.writeLog("网络健康检查：\(result.message)")
                self.tick()
            }
        }
    }

    private func prepareSwitch(expected: VPNState, generation: Int?, revision: Int) {
        queue.async {
            let latest = inspectVPN()
            let currentTunnel = self.tunnelReader.read()
            var actions: CFArray?
            let tunnelMatches = expected == .connected
                ? currentTunnel.state == .connected && currentTunnel.generation == generation
                : currentTunnel.state != .connected
            let control = latest.state == expected && tunnelMatches ? latest.control : nil
            let canPress = control.map {
                AXUIElementCopyActionNames($0, &actions) == .success &&
                    (actions as? [String] ?? []).contains(kAXPressAction as String)
            } ?? false
            DispatchQueue.main.async {
                self.operateSwitch(control, canPress: canPress, expected: expected, revision: revision)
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

    private func operateSwitch(_ control: AXUIElement?, canPress: Bool, expected: VPNState, revision: Int) {
        busy = false
        guard !paused, !dryRun, revision == monitorRevision else {
            tick()
            return
        }
        guard let control else {
            log("操作前复核状态已变化，取消本次重连")
            return
        }
        guard canPress else {
            log("开关不支持正常点击，等待下一轮检查")
            return
        }
        // Check the switch immediately before pressing it. A mode change invalidates the scan.
        let inspection = AXInspection(timeout: .seconds(1))
        guard switchEvidence(control, using: inspection).state == expected, inspection.isComplete else {
            log("操作前复核状态已变化，取消本次重连")
            return
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        if expected == .connected {
            guard dnsRecoveryAllowed(now: uptime) else { return }
            UserDefaults.standard.set(true, forKey: "dnsRecoveryAttempted")
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "dnsRecoveryLastAttempt")
            gate = RetryGate()
            let result = AXUIElementPerformAction(control, kAXPressAction as CFString)
            log("连续两轮确认 DNS 故障，发起一次重连。断开操作返回 \(result.rawValue)，等待断开确认")
            return
        }
        gate.attempted(now: uptime)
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
