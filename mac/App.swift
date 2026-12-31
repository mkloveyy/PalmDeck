import AppKit
import Combine
import Network
import ServiceManagement
import SwiftUI

private let mint = Color(red: 0.47, green: 0.96, blue: 0.81)
private let ink = Color(red: 0.035, green: 0.082, blue: 0.098)

final class Host: ObservableObject {
    let server: Server
    let curtain = PrivacyCurtain()
    @Published private(set) var curtainPhase = PrivacyCurtain.Phase.off

    func toggleCurtain() {
        if curtainPhase != .off { curtain.end() }
        else if connected && !inputOnly && server.curtainAvailable { curtain.begin() }
    }

    private let defaults: UserDefaults
    @Published var macIP: String
    @Published var phoneIP: String
    @Published var viewerIP: String {
        didSet {
            guard !active && !pendingWake else { return }
            server.macPeer = viewerIP
            viewerTrusted = server.macTrusted
        }
    }
    @Published var macAccess: UInt8 = 0 {
        didSet { if server.macAccess != macAccess { server.macAccess = macAccess } }
    }
    @Published var viewerTrusted = false
    func forgetViewer() {
        server.forgetMac()
        viewerTrusted = false
        updateSharingState()
    }
    @Published var capture = false
    @Published var control = false
    @Published var message = ""
    @Published var code: String?
    @Published var active = false
    @Published var connected = false
    private var phoneConnected = false
    @Published var trusted = false
    private var preferenceDevice: Data?
    @Published var inputOnly = false {
        didSet { server.allowSystemSound = active && allowSystemSound && !inputOnly }
    }
    @Published var allowSystemSound = false {
        didSet { server.allowSystemSound = active && allowSystemSound && !inputOnly }
    }
    @Published var allowClipboard = false {
        didSet { server.allowClipboard = active && canRemember && allowClipboard }
    }
    @Published var resumeOnWake = false
    @Published private(set) var pendingWake = false
    private var wakeDeadline: Date?
    private var wakeKeepAwake = false
    private var observations = Set<AnyCancellable>()
    @Published var keepAwake = false {
        didSet {
            if keepAwake && active && activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                        reason: "等待已配对的设备远程连接")
            } else if !keepAwake, let activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
        }
    }
    private var activity: NSObjectProtocol?
    private var askedCapture = false
    private var askedControl = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        server = Server(defaults: defaults)
        let addresses = Self.localAddresses()
        macIP = defaults.string(forKey: "macIP") ?? (addresses.count == 1 ? addresses.first ?? "" : "")
        phoneIP = defaults.string(forKey: "phoneIP") ?? ""
        viewerIP = defaults.string(forKey: "viewerIP") ?? ""
        server.macPeer = viewerIP
        viewerTrusted = server.macTrusted
        trusted = server.trusted
        loadPreferences()
        curtain.prepare = { [weak self] pid, done in
            guard let self, self.server.curtainAvailable else { done(false); return }
            Desktop.prepareCurtain(pid, desktops: self.server.desktops, completion: done)
        }
        curtain.localExit = { [weak self] in self?.stop("已从本机退出黑屏并停止共享。") }
        curtain.cleared = { VideoSource.curtainPID = nil }
        curtain.changed = { [weak self] error in
            guard let self else { return }
            self.curtainPhase = self.curtain.phase
            if let error { self.message = error }
        }
        server.status = { [weak self] message, code, connected in
            guard let self else { return }
            self.message = message
            self.code = code
            let phone = self.viewerIP.isEmpty ? connected : self.server.phoneConnected
            if self.phoneConnected && !phone && !self.canRemember { self.allowSystemSound = false }
            self.phoneConnected = phone
            if !connected { self.curtain.end() }
            self.connected = connected
            self.updateSharingState()
        }
    }

    private func loadPreferences() {
        preferenceDevice = server.preferenceDevice
        let saved = defaults.dictionary(forKey: "phonePreferences")
        let matches = preferenceDevice != nil && saved?["device"] as? Data == preferenceDevice
        if !server.trusted || (preferenceDevice != nil && !matches) {
            defaults.removeObject(forKey: "phonePreferences")
        }
        allowSystemSound = matches && saved?["sound"] as? Bool == true
        allowClipboard = matches && saved?["clipboard"] as? Bool == true
        resumeOnWake = matches && saved?["wake"] as? Bool == true
    }

    // 只保存本机手动勾选的偏好，不保存共享、播放或待唤醒状态。
    func savePreferences() {
        guard let preferenceDevice else { return }
        defaults.set(["device": preferenceDevice, "sound": allowSystemSound, "wake": resumeOnWake,
                      "clipboard": allowClipboard],
                     forKey: "phonePreferences")
    }

    var canRemember: Bool { preferenceDevice != nil }

    static func validAddress(_ ip: String) -> Bool {
        guard let bytes = IPv4Address(ip)?.rawValue else { return false }
        return bytes[0] == 100 && (64...127).contains(bytes[1]) &&
            bytes.map(String.init).joined(separator: ".") == ip
    }

    private static func localAddresses() -> Set<String> {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        var candidates = Set<String>()
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let addr = item.pointee.ifa_addr, addr.pointee.sa_family == AF_INET,
                  String(cString: item.pointee.ifa_name).hasPrefix("utun") else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: buffer)
            if validAddress(ip) { candidates.insert(ip) }
        }
        return candidates
    }

    var addressIssue: String? {
        if macIP.isEmpty || (phoneIP.isEmpty && viewerIP.isEmpty) { return "请填写本机及至少一台控制设备的 Tailscale IPv4 地址。" }
        if inputOnly && phoneIP.isEmpty { return "仅控制键鼠需要手机。连接另一台 Mac 时请开启画面共享。" }
        if !Self.validAddress(macIP) { return "请检查 Mac 的 Tailscale IPv4 地址。" }
        if !viewerIP.isEmpty && (!Self.validAddress(viewerIP) || viewerIP == macIP || viewerIP == phoneIP) {
            return "请填写另一台 Mac 的 Tailscale IPv4，三台设备的地址不能相同。"
        }
        if !phoneIP.isEmpty && !Self.validAddress(phoneIP) { return "请检查手机的 Tailscale IPv4 地址。" }
        return macIP == phoneIP ? "Mac 和手机的地址不能相同。" : nil
    }

    var canStart: Bool { (inputOnly || capture) && control && addressIssue == nil }
    var hasLocalAddress: Bool { Self.localAddresses().contains(macIP) }
    var listening: Bool { active && (connected || code?.isEmpty == false) }
    var preventingSleep: Bool { activity != nil }
    var stateLabel: String {
        if pendingWake { return "等待恢复" }
        if server.macConnected && server.phoneConnected { return "两端已连接" }
        if connected { return server.macConnected ? "Mac 已连接" : "手机已连接" }
        if listening { return "等待连接" }
        return active ? "正在开启" : "未共享"
    }
    var statusText: String {
        switch curtainPhase {
        case .preparing: return "正在准备黑屏，确认画面过滤成功后才会遮住本机。"
        case .visible: return "本机黑屏中。本机 Esc 停止共享并请求锁屏。最后一台设备断开时也会请求锁屏。"
        case .locking: return "正在请求 macOS 锁屏…"
        case .off: break
        }
        if let addressIssue { return addressIssue }
        if !message.isEmpty { return message }
        if !canStart { return "在系统设置中允许所需权限。如未更新，请退出重开。" }
        if !viewerIP.isEmpty { return "手机和另一台 Mac 可同时连接，共用鼠标和键盘。" }
        return trusted ? "开启后，已授权的手机可直接连接。" : "开启后，在手机上输入本次配对码。"
    }

    private func updateSharingState() {
        let wasAvailable = active && (trusted || viewerTrusted)
        active = server.running
        trusted = server.trusted
        viewerTrusted = server.macTrusted
        if macAccess != server.macAccess { macAccess = server.macAccess }
        let available = active && (trusted || viewerTrusted)
        if available != wasAvailable { keepAwake = available }
        if preferenceDevice != server.preferenceDevice || !active { loadPreferences() }
    }

    func refresh() {
        let screen = !inputOnly && CGPreflightScreenCaptureAccess()
        let input = AXIsProcessTrusted()
        if capture != screen { capture = screen }
        if control != input { control = input }
        if active && (!input || (!inputOnly && !screen)) {
            stop("权限已关闭，共享已停止。")
        }
    }

    // 窗口关闭后菜单栏仍在运行，监听和权限检查必须跟随 Host 的生命周期。
    func observeLifecycle() {
        guard observations.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.curtain.end() }.store(in: &observations)
        workspace.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.willSleep() }.store(in: &observations)
        workspace.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.didWake() }.store(in: &observations)
        workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification)
            .sink { [weak self] _ in self?.stop("已切换用户，共享已停止。") }.store(in: &observations)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.stop() }.store(in: &observations)
        Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()
            .sink { [weak self] now in
                guard let self else { return }
                self.refresh()
                guard self.wakeDeadline != nil else { return }
                let session = CGSessionCopyCurrentDictionary() as? [String: Any]
                let ready = session?[kCGSessionOnConsoleKey] as? Bool == true &&
                    session?[kCGSessionLoginDoneKey] as? Bool == true &&
                    session?["CGSSessionScreenIsLocked"] as? Bool != true
                self.resumeIfReady(now: now, sessionReady: ready, addressReady: self.hasLocalAddress)
            }.store(in: &observations)
    }

    func willSleep() {
        guard active else { return }
        let resume = resumeOnWake && canRemember && listening
        wakeKeepAwake = keepAwake
        stop(resume ? "唤醒后将在本机已解锁且网络就绪时恢复等待。" : "Mac 已睡眠，共享已停止。")
        pendingWake = resume
    }

    func didWake() {
        if pendingWake { wakeDeadline = Date().addingTimeInterval(60) }
    }

    func resumeIfReady(now: Date, sessionReady: Bool, addressReady: Bool) {
        guard pendingWake, let deadline = wakeDeadline else { return }
        guard now < deadline, server.trusted, canStart else {
            stop("未能恢复等待。请检查网络和权限后手动开启。")
            return
        }
        guard sessionReady && addressReady else { return }
        pendingWake = false
        wakeDeadline = nil
        start()
        if active {
            resumeOnWake = true
            keepAwake = wakeKeepAwake
        }
    }

    func stop(_ reason: String = "已停止共享") {
        pendingWake = false
        wakeDeadline = nil
        server.stop(reason)
    }

    func forget() {
        pendingWake = false
        wakeDeadline = nil
        server.forget()
    }

    func allow(_ screen: Bool) {
        if screen && !askedCapture {
            askedCapture = true
            _ = CGRequestScreenCaptureAccess()
        } else if !screen && !askedControl {
            askedControl = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        } else {
            let pane = screen ? "Privacy_ScreenCapture" : "Privacy_Accessibility"
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        }
        refresh()
        message = ""
    }

    func toggle() {
        if active || pendingWake { stop(); return }
        refresh()
        guard canStart else { return }
        defaults.set(macIP, forKey: "macIP")
        defaults.set(phoneIP, forKey: "phoneIP")
        defaults.set(viewerIP, forKey: "viewerIP")
        start()
    }

    private func start() {
        message = "正在连接 Tailscale 网络…"
        server.macPeer = viewerIP
        server.inputOnly = inputOnly
        server.allowSystemSound = allowSystemSound && !inputOnly
        server.allowClipboard = canRemember && allowClipboard
        server.start(local: macIP, peer: phoneIP)
        updateSharingState()
    }
}

struct HostView: View {
    @ObservedObject var host: Host
    @ObservedObject var updates: MacUpdates
    @State private var inspecting = false
    @State private var macOptions = false
    @State private var showingStats = false
    @State private var viewerMode = false
    @ObservedObject var viewer: ViewerController
    @State private var showingUpdates = false

    private func address(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            Group {
                if host.active || host.pendingWake {
                    Text(value.wrappedValue).textSelection(.enabled)
                } else {
                    TextField("100.x.x.x", text: value).textFieldStyle(.plain).accessibilityLabel(title)
                }
            }
            .font(.system(size: 15, design: .monospaced))
            .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func permission(_ screen: Bool, _ ready: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: screen ? "display" : "cursorarrow.rays").frame(width: 23)
                .font(.system(size: 17)).foregroundStyle(mint)
            VStack(alignment: .leading, spacing: 3) {
                Text(screen ? "屏幕与系统录音" : "辅助功能").font(.system(size: 14, weight: .medium))
                Text(screen ? "共享屏幕或窗口，声音默认关闭" : "操作鼠标和键盘，识别可编辑输入框").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if ready {
                Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(mint)
            } else {
                Button("去允许") { host.allow(screen) }.controlSize(.large)
            }
        }.frame(height: 53)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("角色", selection: $viewerMode) {
                Text("共享此 Mac").tag(false)
                Text("连接另一台 Mac").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
                .disabled(host.active || host.pendingWake || viewer.link.busy)
            if viewerMode {
                HStack {
                    Text("PalmDeck " + updates.version).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(updates.available == nil ? "检查更新" : "有新版") { showingUpdates = true }
                        .popover(isPresented:$showingUpdates) { UpdateView(host:host,updates:updates,viewer:viewer) }
                }
                ViewerSetup(host: host, controller: viewer, link: viewer.link)
                    .disabled(updates.installing)
            } else {
                hostControls
            }
        }
        .padding(20).frame(width: 500).background(ink).preferredColorScheme(.dark)
        .dropDestination(for: URL.self) { urls, _ in
            guard host.active, host.server.macConnected, !viewerMode, urls.count == 1,
                  host.server.macExchange.permissions & 2 != 0, !host.server.macExchange.busy else { return false }
            host.server.macExchange.sendFile(urls[0])
            macOptions = true
            return true
        }
        .onAppear { if viewer.link.busy { viewerMode = true }; host.observeLifecycle(); host.refresh() }
    }

    @ViewBuilder private var hostControls: some View {
        Group {
            HStack(spacing: 7) {
                Image(systemName: "cursorarrow.motionlines").font(.system(size: 24)).foregroundStyle(mint)
                Text("PalmDeck").font(.system(size: 24, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                Circle().fill(host.listening ? mint : .secondary).frame(width: 7, height: 7)
                Text(host.stateLabel).foregroundStyle(.secondary)
                Button(updates.available == nil ? "更新" : "有新版") { showingUpdates = true }
                    .popover(isPresented: $showingUpdates) { UpdateView(host: host, updates: updates, viewer: viewer) }
                Button("出门前检查") { host.refresh(); inspecting = true }
                    .popover(isPresented: $inspecting) { ReadinessView(host: host) }
            }
            HStack(spacing: 12) {
                address("Mac · Tailscale IPv4", $host.macIP)
                address("手机 · 可选", $host.phoneIP)
            }
            HStack(alignment: .bottom) {
                address("另一台 Mac · 可选", $host.viewerIP)
                if host.viewerTrusted {
                    if host.active && !host.inputOnly {
                        Button("Mac 权限与文件") { macOptions.toggle() }.padding(.bottom, 6)
                            .popover(isPresented: $macOptions) { MacOptions(host: host) }
                    }
                    Button("撤销 Mac 授权") { host.forgetViewer() }.padding(.bottom, 6)
                }
            }
            HStack {
                Toggle("仅控制键鼠，不采集屏幕和声音", isOn: $host.inputOnly)
                    .disabled(host.active || host.pendingWake)
                    .onChange(of: host.inputOnly) { host.refresh() }
                Spacer()
                if host.connected && !host.inputOnly {
                    Button(host.curtainPhase == .off ? "本机黑屏" : "退出并锁屏") { host.toggleCurtain() }
                        .disabled(host.curtainPhase == .locking || (host.curtainPhase == .off && !host.server.curtainAvailable))
                        .help("限已配对设备免码连接并出画后使用。仅遮挡本机显示，不阻止键鼠输入。退出时会请求锁屏。")
                    Button("实时统计") { showingStats.toggle() }
                        .popover(isPresented: $showingStats) { StreamStatsView(server: host.server) }
                }
            }
            Group {
                if host.active {
                    VStack(spacing: 12) {
                        if let pin = host.code, !pin.isEmpty {
                            Text(host.connected ? "另一台设备的一次性配对码" : "一次性配对码").foregroundStyle(.secondary)
                            Text(String(pin.prefix(4)) + " " + String(pin.suffix(4)))
                                .font(.system(size: 36, weight: .semibold, design: .monospaced))
                                .foregroundStyle(mint)
                        } else {
                            Image(systemName: host.server.macConnected ? "desktopcomputer" : "iphone.gen3.radiowaves.left.and.right")
                                .font(.system(size: 34)).foregroundStyle(mint)
                            Text(host.connected ? "已连接的设备可以控制此 Mac" : "正在准备连接…")
                        }
                    }
                } else {
                    VStack(spacing: 7) {
                        if !host.inputOnly {
                            permission(true, host.capture)
                            Divider()
                        }
                        permission(false, host.control)
                    }
                }
            }.padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: host.inputOnly && !host.active ? 78 : 136)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
            if host.trusted {
                HStack {
                    Label("已记住手机，可免码连接", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(mint)
                    Spacer()
                    Button((host.active && host.viewerIP.isEmpty) || host.pendingWake ? "取消授权并停止" : "撤销手机授权") { host.forget() }
                }
                Toggle("允许已配对手机手动传输剪贴板文字", isOn: Binding(get: { host.allowClipboard }, set: {
                    host.allowClipboard = $0
                    host.savePreferences()
                })).disabled(!host.canRemember)
                    .help("只在手机主动请求时收发纯文本。剪贴板中可能有密码等敏感信息。")
            }
            if host.active && (host.trusted || host.viewerTrusted) {
                Toggle("等待远程连接时防止 Mac 自动睡眠", isOn: $host.keepAwake)
                    .toggleStyle(.checkbox)
                    .help("每次开启共享时默认勾选，停止共享后失效，不影响锁屏。会增加耗电，建议接电并保持开盖。")
                if host.trusted {
                    Toggle("Mac 唤醒后恢复等待", isOn: Binding(get: { host.resumeOnWake }, set: {
                        host.resumeOnWake = $0
                        host.savePreferences()
                    }))
                        .disabled(!host.canRemember)
                        .help("为已配对手机记住此选项。唤醒后等候解锁和网络恢复，最多 60 秒。停止共享或重启后仍需手动开启。")
                }
            }
            if !host.inputOnly && !host.pendingWake && !host.phoneIP.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("允许手机请求共享整台 Mac 的系统声音", isOn: Binding(get: { host.allowSystemSound }, set: {
                        host.allowSystemSound = $0
                        host.savePreferences()
                    }))
                    Text((host.canRemember ? "为此手机记住许可。" : "仅本次共享。") + "含其他应用和通知，不采集麦克风。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Text(host.statusText).font(.system(size: 13)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(height: 33, alignment: .leading)
            Button(action: host.toggle) {
                Text(host.pendingWake ? "取消恢复" : host.active ? "停止共享" : "开启连接")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(host.active || host.pendingWake || host.canStart ? ink : Color.white.opacity(0.8))
                    .background(host.active || host.pendingWake ? Color(red: 1, green: 0.66, blue: 0.59) :
                                    (host.canStart ? mint : Color.white.opacity(0.12)), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(updates.installing || (!host.active && !host.pendingWake && !host.canStart))
            Text("关闭窗口后仍在菜单栏运行。停止共享或退出才能关闭连接。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}

private struct StreamStatsView: View {
    let server: Server
    @State private var samples: [StreamMeter.Sample] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("实时统计", systemImage: "chart.bar.fill").font(.headline)
                Spacer()
                Text("每秒刷新").font(.caption).foregroundStyle(.secondary)
            }
            if samples.isEmpty { Text("等待画面数据…").foregroundStyle(.secondary) }
            ForEach(samples, id: \.device) { sample in
                StreamCard(sample: sample)
            }
            Text("确认耗时从画面入队算到对端回复，包含排队、传输和对端处理。静止画面的帧率会降低。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 370).background(ink).preferredColorScheme(.dark)
        .onAppear { _ = server.takeStreamStats() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            samples = server.takeStreamStats()
        }
    }
}

private struct StreamCard: View {
    let sample: StreamMeter.Sample

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(sample.device, systemImage: sample.device == "Mac" ? "desktopcomputer" : "iphone")
                    .bold().foregroundStyle(mint)
                Spacer()
                Text("\(sample.codec) · \(sample.dimensions)").monospacedDigit()
            }
            HStack {
                metric("编码", String(format: "%.1f fps", sample.encodedFPS))
                metric("发送", String(format: "%.1f fps", sample.sentFPS))
                metric("对端确认", String(format: "%.1f fps", sample.confirmedFPS))
            }
            HStack {
                if sample.device == "Mac" { metric("采集至送编", sample.captureMS.map { String(format: "%.1f ms", $0) } ?? "—") }
                metric("平均编码", sample.encodeMS.map { String(format: "%.1f ms", $0) } ?? "—")
                metric("平均确认", sample.ackMS.map { String(format: "%.1f ms", $0) } ?? "—")
                metric("画面码率", String(format: "%.2f Mbps", sample.mbps))
            }
            Divider()
            HStack {
                metric("待确认帧 / 上限", "\(sample.outstanding) / \(sample.limit)")
                if let queued = sample.queued {
                    metric("发送队列", String(format: "%.1f KB", Double(queued)/1000))
                    metric("本秒峰值", String(format: "%.1f KB", Double(sample.peakQueue)/1000))
                }
            }
        }.padding(13).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct UpdateView: View {
    @ObservedObject var host: Host
    @ObservedObject var updates: MacUpdates
    @ObservedObject var viewer: ViewerController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("PalmDeck " + updates.version).font(.headline)
                Spacer()
                Button("检查更新") { updates.check() }.disabled(updates.busy)
            }
            Toggle("每天自动检查更新", isOn: $updates.automatic)
            Text("检查时只读取 GitHub 版本信息和校验清单。确认安装后才会下载安装包。").foregroundStyle(.secondary)
            if !updates.status.isEmpty {
                Text(updates.status).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let release = updates.available {
                if let url = URL(string:"https://github.com/mkloveyy/PalmDeck/releases/tag/" + release.tag) {
                    Link("查看 \(release.version) 更新内容",destination:url)
                }
                let sharing = host.active || host.pendingWake || viewer.link.busy
                Text(sharing ? "请先断开远控、停止共享或取消唤醒恢复，再安装更新。" : "保留配对。更新重启后，需手动开启连接。")
                    .foregroundStyle(.secondary)
                Button("下载并安装，重启 PalmDeck") {
                    updates.install { host.active || host.pendingWake || viewer.link.busy }
                }.disabled(sharing || updates.busy)
            }
            Link("在 GitHub 查看发布与手动安装包", destination: MacUpdates.releases)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(19).frame(width: 355, alignment: .leading)
    }
}

private struct ReadinessView: View {
    @ObservedObject var host: Host
    @State private var login = SMAppService.mainApp.status
    @State private var loginError = ""

    private func check(_ ready: Bool, _ detail: String) -> some View {
        Label(detail, systemImage: ready ? "checkmark.circle.fill" : "exclamationmark.circle")
            .foregroundStyle(ready ? mint : .orange)
    }

    private func setLogin(_ enabled: Bool) {
        loginError = ""
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            loginError = "登录项设置未完成。\(error.localizedDescription)"
        }
        login = SMAppService.mainApp.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("出门前检查").font(.headline)
            check(host.addressIssue == nil, host.addressIssue ?? "设备地址格式正确")
            let local = host.hasLocalAddress
            check(local, local ? "Mac 地址已在本机隧道上" : "请确认 Tailscale 已开启且 Mac 地址正确")
            check(host.control, host.control ? "已允许辅助功能" : "需要辅助功能权限")
            if !host.inputOnly {
                check(host.capture, host.capture ? "已允许录屏" : "需要录屏权限")
            }
            if !host.phoneIP.isEmpty { check(host.trusted, host.trusted ? "已记住手机" : "请先在手机上配对并选择记住") }
            if !host.viewerIP.isEmpty { check(host.viewerTrusted, host.viewerTrusted ? "已记住另一台 Mac" : "请先在另一台 Mac 上配对并选择记住") }
            check(host.listening, host.listening ? (host.connected ? "设备已连接" : "Mac 正在等待设备连接") : "Mac 尚未就绪")
            check(host.preventingSleep, host.preventingSleep ? "已阻止闲置睡眠" : "未阻止闲置睡眠")
            Text("本机检查无法确认外网可达。请用控制端在其他网络实际连接。保持接电并开盖，防闲置睡眠不阻止锁屏。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("登录时打开 PalmDeck", isOn: Binding(
                get: { login == .enabled || login == .requiresApproval }, set: setLogin))
            if login == .requiresApproval {
                Button("需要在系统设置中允许登录项…") { SMAppService.openSystemSettingsLoginItems() }
            } else if !loginError.isEmpty {
                Text(loginError).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("登录后仍需手动开启共享。").foregroundStyle(.secondary)
        }
        .padding(19).frame(width: 345, alignment: .leading)
    }
}

private struct HostMenu: View {
    @ObservedObject var viewer: ViewerController
    @ObservedObject var host: Host
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text("PalmDeck · \(host.stateLabel)")
        if viewer.link.live { Button("返回远程桌面") { viewer.show() } }
        Button("显示控制面板") {
            openWindow(id: "palmdeck")
            NSApplication.shared.activate()
        }
        if host.active || host.pendingWake {
            Button(host.pendingWake ? "取消恢复" : "停止共享") { host.stop() }
        }
        Divider()
        Button("退出 PalmDeck") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewer = ViewerController()
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard viewer.link.live else { return true }
        viewer.show()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
enum PalmDeckMain {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == CurtainPanel.argument {
            guard isatty(STDIN_FILENO) == 0 else { return }
            _ = NSApplication.shared
            CurtainPanel.run(frames: NSScreen.screens.map(\.frame))
        }
        PalmDeckApp.main()
    }
}

struct PalmDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject var host = Host()
    @StateObject private var updates = MacUpdates()
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    var body: some Scene {
        Window("PalmDeck \(version)", id: "palmdeck") {
            HostView(host: host, updates: updates, viewer: delegate.viewer)
        }.windowResizability(.contentSize)
        MenuBarExtra("PalmDeck · \(host.stateLabel)", systemImage: updates.available != nil ? "arrow.down.circle.fill" :
                         host.listening ? "display.and.arrow.down" : "display") {
            HostMenu(viewer: delegate.viewer, host: host)
        }
    }
}
