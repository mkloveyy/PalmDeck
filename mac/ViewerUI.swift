import SwiftUI
import AppKit
import Combine

private let accent = Color(red: 0.47, green: 0.96, blue: 0.81)

final class ViewerController: NSObject, ObservableObject, NSWindowDelegate {
    let link = ViewerLink()
    private var window: NSWindow?
    private var previewWindow: NSWindow?
    private var previewState: AnyCancellable?
    private var state: AnyCancellable?
    private var busy: AnyCancellable?
    override init() {
        super.init()
        previewState = link.$previewSource.receive(on:DispatchQueue.main).sink { [weak self] _ in
            self?.showPreview()
        }
        busy = link.$busy.sink { [weak self] _ in self?.objectWillChange.send() }
        state = link.$live.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] live in
            guard let self else { return }
            if live && self.link.live { self.show() }
            else if !live { self.window?.close() }
            self.objectWillChange.send()
        }
    }
    func show() {
        guard link.live else { return }
        NSApp.activate()
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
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
    private func showPreview() {
        guard let source = link.previewSource else { previewWindow?.close(); return }
        let panel = previewWindow ?? NSWindow(contentRect:NSRect(x:0,y:0,width:740,height:460),
            styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        panel.title = source.title + " · 只读预览"
        if previewWindow == nil {
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: DisplayPreview(link:link))
            panel.center()
            previewWindow = panel
        }
        panel.orderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === previewWindow {
            previewWindow = nil
            if link.previewSource != nil { link.preview(nil) }
            return
        }
        window = nil
        if link.busy { link.close() }
    }
}

private struct DisplayPreview: View {
    @ObservedObject var link: ViewerLink
    var body: some View {
        ZStack {
            Color.black
            if let image = link.previewImage {
                Image(decorative:image,scale:1).resizable().scaledToFit()
            } else { Text("等待副屏画面…").foregroundStyle(.white) }
        }.frame(minWidth:320,minHeight:200)
    }
}

private struct PerformanceView: View {
    @ObservedObject var link: ViewerLink

    private func chart(_ title: String, _ unit: String, _ tint: Color,
                       value: @escaping (ViewerSample) -> Double?) -> some View {
        let points = link.history
        let peak = points.compactMap(value).max() ?? 0
        let latest = points.last.flatMap(value)
        return VStack(spacing: 5) {
            HStack(alignment:.firstTextBaseline) {
                Text(title).font(.callout)
                Text(latest.map { String(format:"%.1f ",$0) + unit } ?? "—")
                    .font(.headline).foregroundStyle(tint)
                Spacer()
                Text(String(format:"峰值 %.1f",peak)).font(.caption).foregroundStyle(.secondary)
            }
            Canvas { context, size in
                guard let end = points.last?.time else { return }
                var path = Path()
                var last = -Double.infinity
                for sample in points {
                    guard let v = value(sample) else { last = -.infinity; continue }
                    let x = size.width * (1 - (end - sample.time) / 60)
                    let y = 3 + (size.height - 6) * (1 - v / max(1,peak))
                    let point = CGPoint(x:x,y:y)
                    if sample.time - last > 2 { path.move(to:point) } else { path.addLine(to:point) }
                    last = sample.time
                    context.fill(Path(ellipseIn:CGRect(x:x-1.5,y:y-1.5,width:3,height:3)),with:.color(tint))
                }
                context.stroke(path,with:.color(tint),lineWidth:1.6)
            }.frame(height:40).padding(.horizontal,4)
                .background(Color.white.opacity(0.055),in:RoundedRectangle(cornerRadius:6))
        }
    }

    var body: some View {
        let displayed = link.history.last?.displayed
        let gaps = link.history.reduce(0) { $0 + $1.gaps }
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("最近 60 秒").font(.headline)
                Text(link.indicator).font(.caption).foregroundStyle(accent)
                Spacer()
                Text("长间隔 \(gaps) 次").foregroundStyle(gaps > 0 ? Color.orange : accent)
            }
            chart(displayed == true ? "显示帧率" : "解码帧率", "fps", accent) {
                $0.displayed == displayed ? $0.fps : nil
            }
            chart("接收速率","Mbps",.cyan) { $0.mbps }
            chart("往返延迟","ms",.orange) { $0.rtt }
            Divider()
            Text(link.diagnostics).font(.caption).fixedSize(horizontal:false,vertical:true)
            if !link.recoveryNote.isEmpty { Text(link.recoveryNote).foregroundStyle(.orange) }
            Text("静止时低帧率正常。长间隔统计显示间隔超过 80 ms 的次数，排除无操作的长时间静止。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.monospacedDigit().padding(18).frame(width:386)
            .background(Color(red:0.035,green:0.082,blue:0.098)).preferredColorScheme(.dark)
    }
}

private struct StreamChooser: View {
    @ObservedObject var link: ViewerLink
    var details = false
    private var autoLimit: Bool { link.automatic && link.supportsClarity }
    private var stream: MacStream { autoLimit ? link.ceiling : link.quality }
    private var maxRate: Int { link.wideRate ? 30 : (link.supportsClarity ? 15 : (link.expandedRates ? 12 : 10)) }
    private var presets: [(String,MacStream)] {
        var options: [(String,MacStream)] = [("省流",MacStream(2,15,1920)!),("开发",MacStream(4,20,2560)!),
                                            ("办公",.office),("高清",MacStream.standard.legacy)]
        if link.expandedRates { options.append(("高帧",.standard)) }
        if link.supportsClarity { options.append(("原生",.native)) }
        return options
    }
    private func apply(_ config: MacStream) {
        if autoLimit { link.setCeiling(config) } else { link.setQuality(config) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("自动画质", isOn: Binding(get: { link.automatic }, set: { link.changeMode(automatic: $0) }))
                    .toggleStyle(.switch).disabled(link.live && !link.modern)
                Spacer()
                if autoLimit {
                    Text("上限 \(stream.mbps) Mbps · \(stream.fps) fps").foregroundStyle(.secondary)
                } else {
                    Text(link.automatic ? (link.expandedRates ? "自动协商 · 最高 60 fps" : "2–10 Mbps · 最高 45 fps") : "固定上限").foregroundStyle(.secondary)
                }
            }
            HStack {
                ForEach(presets, id: \.0) { label, preset in
                    let selected = (autoLimit || !link.automatic) && stream == preset
                    Button { apply(preset) } label: {
                        VStack(spacing: 4) {
                            Text(label).bold()
                            Text("\(preset.mbps) Mbps").font(.caption)
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                          .background(selected ? accent : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                          .foregroundStyle(selected ? Color.black : .white)
                    }.buttonStyle(.plain)
                }
            }
            if autoLimit || !link.automatic {
                HStack {
                    Picker("画面长边", selection: Binding(get: { stream.width }, set: { apply(MacStream(stream.mbps,stream.fps,$0)!) })) {
                        ForEach(MacStream.widths.filter { link.supportsClarity || $0 <= 2560 },id: \.self) { Text(String($0)+" px").tag($0) }
                    }
                    Picker("帧率", selection: Binding(get: { stream.fps }, set: { apply(MacStream(stream.mbps,$0,stream.width)!) })) {
                        ForEach(link.expandedRates ? [15,20,24,30,45,60] : [15,20,24,30,45],id: \.self) { Text("\($0) fps").tag($0) }
                    }
                }
                Stepper("发送上限  \(stream.mbps) Mbps", value: Binding(get: { stream.mbps },
                    set: { apply(MacStream($0,stream.fps,stream.width)!) }), in: 1...maxRate)
            }
            if link.videoOptions {
                HStack {
                    Toggle("优先 HEVC", isOn: Binding(get: { link.preferHEVC }, set: {
                        link.setVideoOptions(hevc: $0, native: link.nativeFirst)
                    })).disabled(!MacDecoder.canDecodeHEVC)
                    if autoLimit {
                        Toggle("保持所选分辨率", isOn: Binding(get: { link.nativeFirst }, set: {
                            link.setVideoOptions(hevc: link.preferHEVC, native: $0)
                        })).help("按所选长边采集，最高为来源原始尺寸。拥塞时只降低码率和帧率。")
                    }
                }
                if link.failedHEVC { Text("HEVC 解码失败，本次连接改用 H.264").font(.caption) }
            }
            if link.wideRate {
                HStack {
                    Text("速率").foregroundStyle(.secondary)
                    ForEach([12,15,20,25,30],id: \.self) { rate in
                        Button("\(rate) Mbps") { apply(MacStream(rate,stream.fps,stream.width)!) }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(stream.mbps == rate ? accent : .primary)
                            .padding(.horizontal,6).padding(.vertical,5).background(Color.white.opacity(0.08),in:RoundedRectangle(cornerRadius:6))
                    }
                }
            }
            if details {
                Divider()
                Picker("显示",selection:Binding(get:{ link.displayMode },set:link.chooseDisplay)) {
                    ForEach(ViewerLink.DisplayMode.allCases,id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.pickerStyle(.segmented)
                if link.displayMode == .pixel {
                    Text("按住 ⌥⌘ 拖动可在本地平移画面。").font(.caption)
                } else if autoLimit && link.videoOptions && link.nativeFirst {
                    Text("按所选长边采集，最高为原始尺寸。自动调节码率和帧率。").font(.caption)
                } else if link.displayMode == .smart {
                    Text(autoLimit ? "按窗口实际像素匹配，当前长边上限 \(link.effectiveCeiling.width) px。" : "智能匹配在新版主机的自动档生效。固定档保持所选分辨率。").font(.caption)
                }
                Text(link.diagnostics).monospacedDigit().font(.caption).foregroundStyle(.secondary)
            }
            Text(autoLimit ? "自动调节不超过所选上限。高带宽档会增加流量。" :
                 (link.automatic ? "根据网络状况降档或恢复。选择任一档位可手动调节。" : "网络封装和重传会增加实际流量。"))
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
            if code.isEmpty && !link.busy {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("本次暂停剪贴板同步", isOn: $link.pauseClipboard)
                    Text("主机授权后，免码连接默认双向同步新复制的文字和图片，包括后台复制的密码。可在「传输」中长期关闭。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            StreamChooser(link: link)
            if code.isEmpty && !link.busy {
                Text("免码连接会恢复这台主机的画质和显示方式。本次手动选择画质优先。")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
            Text("控制端无需录屏。接管系统快捷键需要辅助功能权限。").font(.caption).foregroundStyle(.secondary)
        }.padding(.top, 8)
    }
}

private struct FileTools: View {
    @ObservedObject var exchange: MacExchange

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = false
                panel.canChooseDirectories = false
                panel.begin { result in
                    if result == .OK, let url = panel.url { exchange.sendFile(url) }
                }
            } label: {
                Label("拖入文件或点此选择", systemImage: "doc.badge.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 45)
                    .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).foregroundStyle(accent)
                .disabled(exchange.busy || exchange.permissions & 2 == 0)
                .dropDestination(for: URL.self) { urls, _ in
                    guard urls.count == 1, !exchange.busy, exchange.permissions & 2 != 0 else { return false }
                    exchange.sendFile(urls[0])
                    return true
                }
            Text("单个普通文件，最大 512 MB。对方确认后开始。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(exchange.status).lineLimit(2)
                Spacer()
                if exchange.busy { Button("取消") { exchange.cancel() } }
            }
        }
    }
}

struct MacOptions: View {
    @ObservedObject var host: Host
    private func flag(_ bit: UInt8) -> Binding<Bool> {
        Binding(get: { host.macAccess & bit != 0 }, set: { enabled in
            if enabled { host.macAccess |= bit } else { host.macAccess &= ~bit }
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("允许已配对的 Mac", systemImage: "desktopcomputer").font(.headline).foregroundStyle(accent)
            Text(host.viewerIP).monospacedDigit()
            Toggle("允许自动双向同步剪贴板", isOn: flag(8))
            Toggle("允许手动发送和取回剪贴板", isOn: flag(1))
            Text("记住这台 Mac 的剪贴板许可。两端开启后会互相覆盖新复制的文字和图片，包括其他应用的内容。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("双向传输文件", isOn: flag(2))
            Toggle("请求整台 Mac 的系统声音", isOn: flag(4))
            Text("声音含其他应用和通知。以上权限只在免码连接时生效。文件和声音许可停止共享后关闭。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if host.macAccess & 2 != 0 {
                Divider()
                FileTools(exchange: host.server.macExchange)
            }
        }.padding(18).frame(width: 315, alignment: .leading).background(Color(red: 0.035,green: 0.082,blue: 0.098)).preferredColorScheme(.dark)
    }
}

private struct ExchangeTools: View {
    @ObservedObject var link: ViewerLink
    @ObservedObject var exchange: MacExchange
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("剪贴板与文件").font(.headline).foregroundStyle(accent)
            Toggle("自动双向同步剪贴板", isOn: Binding(get: { link.syncClipboard }, set: link.chooseClipboard))
                .disabled(!link.syncClipboard && exchange.permissions & 8 == 0)
            if exchange.permissions & 8 == 0 {
                Text("当前未同步。需要免码连接，且主机 0.7.3 或更高版本允许自动同步。")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("记住此选择。连接期间会互相覆盖新复制的文字和图片，切到其他应用时也会同步。私密标记和文件会跳过，普通文字里的密码可能同步。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("发送本机剪贴板") { exchange.push() }
                Button("取回远程剪贴板") { exchange.pull() }
            }.disabled(exchange.permissions & 1 == 0 || exchange.busy)
            Text("手动发送或取回文字和图片，最大 8 MB。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            FileTools(exchange: exchange)
            if exchange.permissions & 3 != 3 {
                Text("灰色项目需在主机「Mac 权限与文件」中允许，并使用免码连接。")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(18).frame(width: 325).background(Color(red: 0.035,green: 0.082,blue: 0.098)).preferredColorScheme(.dark)
    }
}

private struct SourceChooser: View {
    @ObservedObject var link: ViewerLink
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("屏幕与窗口").font(.headline)
                Spacer()
                Button("刷新") { link.listSources() }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(link.sources, id: \.self) { item in
                        HStack {
                            Button {
                                link.select(item)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: item.kind == 2 ? "macwindow" : "display")
                                    Text(item.title).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if item == link.source && link.ready { Image(systemName: "checkmark").foregroundStyle(accent) }
                                }.padding(6).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(item.title)
                            if item.kind == 1 && link.supportsPreview && link.source.kind == 0 && link.ready {
                                Button(link.previewSource == item ? "关闭预览" : "独立预览") {
                                    link.preview(link.previewSource == item ? nil : item)
                                    dismiss()
                                }.help("同时查看一个副屏，最多 3 fps。要操作副屏，请点显示器名称切换。")
                            }
                        }
                    }
                }
            }
        }.padding(16).frame(width: 355, height: 310).preferredColorScheme(.dark)
            .onAppear { link.listSources() }
    }
}

private struct ViewerSession: View {
    @ObservedObject var link: ViewerLink
    @State private var performance = false
    @State private var adjusting = false
    @State private var selecting = false
    @State private var sharing = false

    private func shortcut(_ title: String, _ key: UInt8, _ flags: UInt8 = 1) -> some View {
        Button(title) { link.input([13,key,flags]) }
    }
    private func routing(_ mode: ViewerLink.KeyboardMode) -> Binding<Bool> {
        Binding(get: { link.keyboardMode == mode }, set: { link.chooseKeyboard($0 ? mode : .local) })
    }
    private var tools: some View {
        HStack(spacing: 9) {
            Button { selecting.toggle() } label: {
                Label(link.source.title, systemImage: "display").lineLimit(1).truncationMode(.middle)
            }.disabled(!link.modern).popover(isPresented: $selecting) { SourceChooser(link: link) }
            Spacer(minLength: 0)
            Picker("输入法", selection: Binding(get: { link.remoteInput }, set: link.chooseInput)) {
                Text("本机输入法").tag(false)
                Text("远程输入法").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 184)
                .help("本机输入法在这台 Mac 上选词，远程输入法在远程 Mac 上选词。切换后点一下远程画面。")
            Menu(link.keyboardMode == .full ? (link.keyboardEngaged ? "快捷键 · 接管中" : "快捷键 · 待点击") : "快捷键") {
                if link.canSwitchApps {
                    Section("免码连接记住选择，点击画面生效") {
                        Toggle("全键盘接管", isOn: routing(.full))
                        if link.keyboardMode == .full {
                            Text("点画面接管，鼠标移出即暂停")
                            Text("含 ⌘Tab、⌘Q 和 ⌘W，输入法单独选择")
                        } else {
                            Toggle("仅接管 ⌘Tab", isOn: routing(.commandTab))
                            Text("也可按 ⌥Tab，无需勾选")
                        }
                    }
                }
                Section("立即发送到远程 Mac") {
                    shortcut("⌃ 空格　切换输入法", 49, 4)
                    shortcut("⌘ Tab　切换一次应用", 48).disabled(link.source.kind == 2)
                    shortcut("⌘ \u{0060}　切换窗口", 50)
                    shortcut("⌘ 空格　聚焦搜索", 49)
                }
                Menu("桌面与窗口") {
                    shortcut("⌃ ↑　调度中心", 126, 4)
                    shortcut("⌃ ←　上一个桌面", 123, 4)
                    shortcut("⌃ →　下一个桌面", 124, 4)
                    shortcut("⌃ ⌘ F　全屏", 3, 5)
                    shortcut("⌘ M　最小化", 46)
                    shortcut("⌘ W　关闭窗口", 13)
                }
                Menu("应用操作") {
                    shortcut("⌘ H　隐藏", 4)
                    shortcut("⌘ Q　退出应用", 12)
                    shortcut("⌥ ⌘ Esc　强制退出窗口", 53, 3)
                }
            }.fixedSize().disabled(!link.ready)
            Button(link.syncClipboard && link.permissions & 8 != 0 ? "传输 · 同步中" : "传输") { sharing.toggle() }
                .popover(isPresented: $sharing) { ExchangeTools(link: link, exchange: link.exchange) }
                .disabled(!link.modern)
            Button { link.toggleSound() } label: {
                Image(systemName: link.sound ? "speaker.wave.2.fill" : "speaker.slash")
                    .foregroundStyle(link.sound ? accent : .secondary)
            }.help(link.permissions & 4 == 0 ? "免码连接后，在主机的 Mac 权限与文件中允许声音" : "播放整台主机的声音，含通知")
                .disabled(!link.ready || link.permissions & 4 == 0)
        }.padding(.horizontal, 14).frame(height: 42)
    }

    var body: some View {
        VStack(spacing: 0) {
            tools
            ZStack {
                if link.ready { CanvasView(link: link) }
                if !link.ready || !link.message.isEmpty {
                    Text(link.message.isEmpty ? "等待首帧…" : link.message)
                        .padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .frame(maxHeight: .infinity, alignment: link.ready ? .top : .center).padding(10)
                        .allowsHitTesting(false)
                }
            }.frame(maxWidth: .infinity,maxHeight: .infinity).background(.black)
                .dropDestination(for: URL.self) { urls, _ in
                    guard link.ready, urls.count == 1 else { return false }
                    sharing = true
                    guard link.permissions & 2 != 0, !link.exchange.busy else { return false }
                    link.exchange.sendFile(urls[0])
                    return true
                }
            HStack(spacing: 12) {
                Image(systemName: link.paired ? "checkmark.shield.fill" : "lock.fill").foregroundStyle(accent)
                Button { performance.toggle() } label: {
                    HStack(spacing:5) {
                        Image(systemName:"chart.xyaxis.line").foregroundStyle(link.recoveryNote.isEmpty ? accent : Color.orange)
                        Text(link.stats).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("查看最近 60 秒的帧率、接收速率和往返延迟")
                    .popover(isPresented:$performance) { PerformanceView(link:link) }
                Spacer()
                Picker("画质", selection: Binding(get: { link.automatic }, set: { link.changeMode(automatic: $0) })) {
                    Text("自动").tag(true)
                    Text("固定").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 110).disabled(!link.modern)
                Button("\(link.applied?.mbps ?? 10) Mbps · \(link.applied?.fps ?? 45) fps ▾") { adjusting.toggle() }
                    .help("发送和帧率上限。左侧区分显示和解码帧率。点击查看详细耗时。")
                    .popover(isPresented: $adjusting) { StreamChooser(link: link, details: true).padding(18).frame(width: 418).preferredColorScheme(.dark) }
                Button("断开") { link.close() }
            }.padding(.horizontal,14).frame(height: 42)
        }.background(Color(red: 0.035,green: 0.082,blue: 0.098)).preferredColorScheme(.dark)
    }
}
