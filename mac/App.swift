import AppKit
import Network
import SwiftUI

private let mint = Color(red: 0.47, green: 0.96, blue: 0.81)
private let ink = Color(red: 0.035, green: 0.082, blue: 0.098)

final class Host: ObservableObject {
    let server: Server
    private let defaults: UserDefaults
    @Published var macIP: String
    @Published var phoneIP: String
    @Published var capture = false
    @Published var control = false
    @Published var message = "允许以下两项权限后，就能开启连接。"
    @Published var code: String?
    @Published var active = false
    @Published var connected = false
    @Published var trusted = false
    @Published var keepAwake = false {
        didSet {
            if keepAwake && active && activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                        reason: "等待已配对的手机远程连接")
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
        macIP = defaults.string(forKey: "macIP") ?? Self.localAddress()
        phoneIP = defaults.string(forKey: "phoneIP") ?? ""
        trusted = server.trusted
        server.status = { [weak self] message, code, connected in
            guard let self else { return }
            self.message = message
            self.code = code
            self.connected = connected
            self.updateSharingState()
        }
    }

    static func validAddress(_ ip: String) -> Bool {
        guard let bytes = IPv4Address(ip)?.rawValue else { return false }
        return bytes[0] == 100 && (64...127).contains(bytes[1]) &&
            bytes.map(String.init).joined(separator: ".") == ip
    }

    private static func localAddress() -> String {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return "" }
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
        return candidates.count == 1 ? candidates.first ?? "" : ""
    }

    var addressIssue: String? {
        if macIP.isEmpty || phoneIP.isEmpty { return "请填写两台设备在 Tailscale 中显示的 IPv4 地址。" }
        if !Self.validAddress(macIP) { return "请检查 Mac 的 Tailscale IPv4 地址。" }
        if !Self.validAddress(phoneIP) { return "请检查手机的 Tailscale IPv4 地址。" }
        return macIP == phoneIP ? "Mac 和手机的地址不能相同。" : nil
    }

    var canStart: Bool { capture && control && addressIssue == nil }

    private func updateSharingState() {
        let wasAvailable = active && trusted
        active = server.running
        trusted = server.trusted
        let available = active && trusted
        if available != wasAvailable { keepAwake = available }
    }

    func refresh() {
        capture = CGPreflightScreenCaptureAccess()
        control = AXIsProcessTrusted()
        if active && (!capture || !control) { server.stop("权限已关闭，共享已停止。") }
        if !active && capture && control && message.hasPrefix("允许") {
            message = trusted ? "开启后，已授权的手机可直接连接。" : "开启后，在手机上输入本次配对码。"
        }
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
        if !control || !capture { message = "在系统设置里允许 PalmDeck。如未更新，请退出重开。" }
    }

    func toggle() {
        if active { server.stop(); return }
        refresh()
        guard canStart else { return }
        defaults.set(macIP, forKey: "macIP")
        defaults.set(phoneIP, forKey: "phoneIP")
        message = "正在连接 Tailscale 网络…"
        server.start(local: macIP, peer: phoneIP)
        updateSharingState()
    }
}

struct HostView: View {
    @ObservedObject var host: Host
    private let refresh = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private func address(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            Group {
                if host.active {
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
                Text(screen ? "将主屏幕传到手机，不采集声音" : "操作鼠标和键盘，识别可编辑输入框").font(.system(size: 12)).foregroundStyle(.secondary)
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
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 11) {
                Image(systemName: "cursorarrow.motionlines").font(.system(size: 24)).foregroundStyle(mint)
                Text("PalmDeck").font(.system(size: 24, weight: .bold, design: .rounded))
                Spacer()
                Circle().fill(host.active ? mint : .secondary).frame(width: 7, height: 7)
                Text(host.connected ? "已连接" : host.active ? "等待连接" : "未共享").foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                address("Mac · Tailscale IPv4", $host.macIP)
                address("手机 · Tailscale IPv4", $host.phoneIP)
            }
            Group {
                if host.active {
                    VStack(spacing: 12) {
                        if let pin = host.code {
                            Text("一次性配对码").foregroundStyle(.secondary)
                            Text(String(pin.prefix(4)) + " " + String(pin.suffix(4)))
                                .font(.system(size: 36, weight: .semibold, design: .monospaced))
                                .foregroundStyle(mint)
                        } else {
                            Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                                .font(.system(size: 34)).foregroundStyle(mint)
                            Text(host.connected ? "手机可以控制此 Mac" : "正在准备连接…")
                        }
                    }
                } else {
                    VStack(spacing: 7) {
                        permission(true, host.capture)
                        Divider()
                        permission(false, host.control)
                    }
                }
            }.padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 145)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
            if host.trusted {
                HStack {
                    Label("已记住手机，可免码连接", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(mint)
                    Spacer()
                    Button(host.active ? "取消授权并停止" : "取消授权") { host.server.forget() }
                }
            }
            if host.active && host.trusted {
                Toggle("等待远程连接时防止 Mac 自动睡眠", isOn: $host.keepAwake)
                    .toggleStyle(.checkbox)
                    .help("每次开启共享时默认勾选，停止共享后失效，不影响锁屏。会增加耗电，建议接电并保持开盖。")
            }
            Text(host.addressIssue ?? host.message).font(.system(size: 13)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(height: 33, alignment: .leading)
            Button(action: host.toggle) {
                Text(host.active ? "停止共享" : "开启连接")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(host.active || host.canStart ? ink : Color.white.opacity(0.8))
                    .background(host.active ? Color(red: 1, green: 0.66, blue: 0.59) :
                                    (host.canStart ? mint : Color.white.opacity(0.12)), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(!host.active && !host.canStart)
        }
        .padding(26).frame(width: 448).background(ink).preferredColorScheme(.dark)
        .onAppear { host.refresh(); NSApplication.shared.activate(ignoringOtherApps: true) }
        .onReceive(refresh) { _ in host.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in host.server.stop() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in host.server.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in host.server.stop() }
        .onDisappear { host.server.stop() }
    }
}

@main
struct PalmDeckApp: App {
    @StateObject var host = Host()
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    var body: some Scene {
        Window("PalmDeck \(version)", id: "palmdeck") {
            HostView(host: host)
        }.windowResizability(.contentSize)
    }
}
