import SwiftUI
import AppKit
import Combine

private let accent = Color(red: 0.47, green: 0.96, blue: 0.81)

final class ViewerController: NSObject, ObservableObject, NSWindowDelegate {
    let link = ViewerLink()
    private var window: NSWindow?
    private var state: AnyCancellable?
    private var busy: AnyCancellable?
    override init() {
        super.init()
        busy = link.$busy.sink { [weak self] _ in self?.objectWillChange.send() }
        state = link.$live.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] live in
            guard let self else { return }
            if live && self.link.live { self.show() }
            else if !live { self.window?.close() }
            self.objectWillChange.send()
        }
    }
    func show() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(1300,screen.width*0.87),
            height: min(860,screen.height*0.87)), styleMask: [.titled,.resizable,.closable,.miniaturizable],
            backing: .buffered, defer: false)
        self.window = window
        window.isReleasedWhenClosed = false
        window.title = "PalmDeck · 远程桌面"
        window.delegate = self
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = NSHostingView(rootView: ViewerSession(link: link))
        window.contentMinSize = NSSize(width: 660,height: 380)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        window = nil
        if link.busy { link.close() }
    }
}

private struct StreamChooser: View {
    @ObservedObject var link: ViewerLink
    private var stream: MacStream { link.quality }
    private func apply(_ config: MacStream) {
        link.quality = config
        if link.live { link.send(config.packet) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                ForEach([("省流",2,15,1920),("开发",4,20,2560),("办公",7,30,2560),("高清",10,45,2560)], id: \.1) { label, rate, fps, width in
                    let preset = MacStream(rate,fps,width)!
                    Button { apply(preset) } label: {
                        VStack(spacing: 4) {
                            Text(label).bold()
                            Text("\(rate) Mbps").font(.caption)
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                          .background(stream == preset ? accent : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                          .foregroundStyle(stream == preset ? Color.black : .white)
                    }.buttonStyle(.plain)
                }
            }
            HStack {
                Picker("画面长边", selection: Binding(get: { stream.width }, set: { apply(MacStream(stream.mbps,stream.fps,$0)!) })) {
                    ForEach([1280,1600,1920,2560],id: \.self) { Text(String($0)+" px").tag($0) }
                }
                Picker("帧率", selection: Binding(get: { stream.fps }, set: { apply(MacStream(stream.mbps,$0,stream.width)!) })) {
                    ForEach([15,20,24,30,45],id: \.self) { Text("\($0) fps").tag($0) }
                }
            }
            Stepper("发送上限  \(stream.mbps) Mbps", value: Binding(get: { stream.mbps },
                set: { apply(MacStream($0,stream.fps,stream.width)!) }), in: 1...10)
            Text("限制主机发送的会话数据。网络封装和重传会增加实际流量。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ViewerSetup: View {
    @ObservedObject var host: Host
    let controller: ViewerController
    @ObservedObject var link: ViewerLink
    @AppStorage("lastViewerHost") private var remote = ""
    @State private var code = ""
    @State private var remember = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("连接另一台 Mac", systemImage: "desktopcomputer").font(.title2.bold()).foregroundStyle(accent)
            Text("两台 Mac 均需开启 Tailscale。在主机的允许列表里填写此 Mac 的地址，再开启共享。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow { Text("此 Mac"); TextField("本机 Tailscale IPv4", text: $host.macIP) }
                GridRow { Text("远程主机"); TextField("对方 Tailscale IPv4", text: $remote) }
                GridRow { Text("配对码"); SecureField("首次填 8 位，免码重连时留空", text: $code) }
            }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(link.busy)
            Toggle("记住此 Mac，允许免码重连", isOn: $remember).disabled(link.busy)
                .help("首次配对时勾选。密钥存在本机钥匙串，可在主机单独撤销。")
            Divider()
            StreamChooser(link: link)
            if !link.message.isEmpty { Text(link.message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if link.live {
                Button("返回远程桌面") { controller.show() }.buttonStyle(.borderedProminent)
                Button("断开连接") { link.close() }
            } else {
                Button {
                    if link.busy { link.close("已取消。"); return }
                    link.connect(host: remote, local: host.macIP, code: code.filter { !$0.isWhitespace }, remember: remember)
                    code = ""
                } label: {
                    Text(link.busy ? "取消连接" : "连接主机").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                        .background(accent, in: RoundedRectangle(cornerRadius: 12)).foregroundStyle(.black)
                }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
                  .disabled(!link.busy && (!Host.validAddress(host.macIP) || !Host.validAddress(remote) || host.macIP == remote))
            }
            Text("控制端无需打开录屏或辅助功能。关闭远程桌面窗口即断开。").font(.caption).foregroundStyle(.secondary)
        }.padding(.top, 8)
    }
}

private struct ViewerSession: View {
    @ObservedObject var link: ViewerLink
    @State private var adjusting = false
    var body: some View {
        VStack(spacing: 0) {
            CanvasView(link: link).frame(maxWidth: .infinity,maxHeight: .infinity).background(.black)
            HStack(spacing: 12) {
                Image(systemName: link.paired ? "checkmark.shield.fill" : "lock.fill").foregroundStyle(accent)
                Text(link.stats).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                Button("\(link.applied?.mbps ?? link.quality.mbps) Mbps ▾") { adjusting.toggle() }
                    .popover(isPresented: $adjusting) { StreamChooser(link: link).padding(18).frame(width: 385).preferredColorScheme(.dark) }
                Button("断开") { link.close() }
            }.padding(.horizontal,14).frame(height: 42)
        }.background(Color(red: 0.035,green: 0.082,blue: 0.098)).preferredColorScheme(.dark)
    }
}
