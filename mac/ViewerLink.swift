import Foundation
import Combine
import CoreGraphics
import QuartzCore
import Network
import CryptoKit
import Security

private enum ViewerKey {
    static func load(_ host: String, create: Bool) -> P256.Signing.PrivateKey? {
        var query: [String:Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.palmdeck.home.viewer", kSecAttrAccount as String: host]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String:true]) { _,v in v } as CFDictionary, &item)
        if status == errSecSuccess, let bytes = item as? Data {
            return try? P256.Signing.PrivateKey(rawRepresentation: bytes)
        }
        guard create, status == errSecItemNotFound else { return nil }
        let key = P256.Signing.PrivateKey()
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = key.rawRepresentation
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess ? key : nil
    }
}

struct ViewerSource: Hashable {
    let kind: UInt8
    let id: UInt32
    let title: String
    static let main = ViewerSource(kind: 0, id: 0, title: "主显示器")
}

final class ViewerLink: ObservableObject {
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    @Published private(set) var live = false
    @Published private(set) var stats = "等待首帧"
    @Published private(set) var paired = false
    @Published private(set) var applied: MacStream?
    enum KeyboardMode: String { case local, commandTab, full }
    @Published var keyboardMode = KeyboardMode.local
    @Published var keyboardEngaged = false
    @Published private(set) var supportsAppSwitch = false
    private(set) var supportsPointerModifiers = false
    var canSwitchApps: Bool { ready && source.kind != 2 && supportsAppSwitch && pendingSource == nil }
    @Published var remoteInput = true
    @Published private(set) var modern = false
    @Published private(set) var automatic = true
    @Published private(set) var sound = false
    @Published private(set) var permissions: UInt8 = 0
    @Published private(set) var sources = [ViewerSource]()
    @Published private(set) var source = ViewerSource.main
    @Published private(set) var ready = false
    @Published private(set) var retrying = false
    let exchange = MacExchange(host: false)
    @Published private(set) var syncClipboard = false
    @Published var pauseClipboard = false
    private let defaults: UserDefaults
    private var preferenceKey: String?

    func chooseClipboard(_ on: Bool) {
        guard let preferenceKey, !on || permissions & 8 != 0 else { return }
        pauseClipboard = false
        syncClipboard = on
        defaults.set(on, forKey: preferenceKey + ".clipboard")
        exchange.setSync(on)
    }
    func chooseKeyboard(_ mode: KeyboardMode) {
        keyboardMode = mode
        if let preferenceKey { defaults.set(mode.rawValue, forKey: preferenceKey + ".keyboard") }
    }
    func chooseInput(_ remote: Bool) {
        remoteInput = remote
        if let preferenceKey { defaults.set(remote, forKey: preferenceKey + ".remoteInput") }
    }
    private func restorePreferences() {
        guard let preferenceKey else { return }
        remoteInput = defaults.object(forKey: preferenceKey + ".remoteInput") as? Bool ?? true
        if supportsAppSwitch && source.kind != 2 {
            keyboardMode = KeyboardMode(rawValue: defaults.string(forKey: preferenceKey + ".keyboard") ?? "") ?? .local
        }
        // 未选择过才使用默认值。临时暂停持续到主动断开，网络重试不能解除。
        syncClipboard = !pauseClipboard && (defaults.object(forKey: preferenceKey + ".clipboard") as? Bool ?? true)
    }
    private var player: ViewerSound?
    private var requestedSound = false
    private var pendingSource: ViewerSource?
    private var confirmFrame = false
    private var restoreSource = false
    private var address: (host: String, local: String, port: UInt16)?
    private var retry: DispatchWorkItem?
    private var attempts = 0
    @Published private(set) var quality = MacStream.office
    private var fixed: MacStream?
    @Published private(set) var supportsClarity = false
    @Published private(set) var ceiling = MacStream.standard
    var expandedRates: Bool { !live || supportsAppSwitch }
    func keyboardUnavailable() {
        keyboardMode = .local
        let hint = "未能接管快捷键，请检查控制端的辅助功能权限。仍可用 ⌥Tab 切换远程应用。"
        message = hint
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.message == hint { self?.message = "" }
        }
    }
    func changeMode(automatic: Bool) {
        if automatic != self.automatic { setQuality(automatic ? nil : (fixed ?? applied ?? quality)) }
    }
    enum DisplayMode: String, CaseIterable { case smart = "智能匹配", fit = "适应窗口", pixel = "原始像素 1:1" }
    @Published var displayMode = DisplayMode.smart {
        didSet { if displayMode != oldValue { refreshTarget() } }
    }
    @Published private(set) var wideRate = false
    @Published private(set) var diagnostics = "等待显示统计"
    private(set) var lastImage: ViewerFrame?
    var frame: ((ViewerFrame) -> Void)?
    private var displayWidth: Int?
    private var resize: DispatchWorkItem?
    private var lastPresented = 0.0
    private var intervals = [Double]()
    private var decodeTime = 0.0, renderTime = 0.0
    private var shown = 0, stalls = 0
    private var hasPresentation = false

    func useDecodeCounter() { hasPresentation = false }

    func presented(_ image: ViewerFrame, at time: Double) {
        guard ready, time > lastPresented, time >= image.decodedAt else { return }
        let interval = time - lastPresented
        // 长时间无画面更新可能只是阅读静止内容，单独排除空闲间隔。
        if interval <= 0.5 {
            intervals.append(interval)
            if interval > 0.080 { stalls += 1 }
        }
        lastPresented = time
        hasPresentation = true
        shown += 1
        renderTime += time - image.decodedAt
    }

    func matchDisplay(_ pixels: CGFloat) {
        guard pixels > 0 else { return }
        let target = MacStream.widths.first { CGFloat($0) >= pixels - 1 } ?? 3456
        guard displayWidth != target else { return }
        displayWidth = target
        refreshTarget()
    }

    private func refreshTarget() {
        resize?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.live, self.automatic, self.supportsClarity else { return }
            if self.lastCeiling != self.effectiveCeiling { self.sendQuality() }
        }
        resize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
    }
    private var lastCeiling: MacStream?
    var effectiveCeiling: MacStream {
        guard displayMode == .smart, let displayWidth else { return ceiling }
        return MacStream(ceiling.mbps, ceiling.fps, min(displayWidth,ceiling.width))!
    }
    private var connection: NWConnection?
    private var timer: Timer?
    private let decoding = DispatchQueue(label: "PalmDeck.decode", qos: .userInteractive)
    private var decoder = MacDecoder()
    private var lastRx = 0.0, lastTick = 0.0
    private var received = 0, previous = 0, frames = 0
    private var ping: UInt32 = 0
    private var latency = "—"
    private var codec = "等待首帧"
    private var fellBack = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var pending = 0
    private let keyForHost: (String,Bool) -> P256.Signing.PrivateKey?

    init(defaults: UserDefaults = .standard, key: @escaping (String,Bool) -> P256.Signing.PrivateKey? = ViewerKey.load) {
        self.defaults = defaults
        keyForHost = key
    }

    func connect(host: String, local: String, code: String, remember: Bool, port: UInt16 = 48271) {
        guard connection == nil, let remote = IPv4Address(host), let address = IPv4Address(local),
              let service = NWEndpoint.Port(rawValue: port) else { return }
        self.address = (host, local, port)
        let saved = code.isEmpty ? keyForHost(host, false) : nil
        guard saved != nil || (code.utf8.count == 8 && code.utf8.allSatisfy({ (48...57).contains($0) })) else {
            if retrying { close("请重新验证配对。"); return }
            message = "首次连接请填写主机上的 8 位配对码。"; return
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: .any)
        let c = NWConnection(host: .ipv4(remote), port: service, using: params)
        connection = c
        busy = true
        message = "正在连接…"
        codec = "等待首帧"
        stats = codec
        latency = "—"
        decoder = MacDecoder()
        fellBack = false
        received = 0
        previous = 0
        frames = 0
        pending = 0
        ping = 0
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.connection === c else { return }
            switch state {
            case .ready:
                self.send(Array((saved == nil ? "PDM1" + code : "PDM200000000").utf8))
                self.handshake(host, saved, remember)
            case .failed, .cancelled: self.lost("连接中断，请检查主机和 Tailscale。")
            default: break
            }
        }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak c] in
            if let self, let c, self.connection === c, self.applied == nil { self.lost("连接超时，请确认主机已允许这台 Mac。") }
        }
    }

    private func handshake(_ host: String, _ key: P256.Signing.PrivateKey?, _ remember: Bool) {
        read(1) { [self] response in
            if response.first == 2, let key {
                read(32) { [self] challenge in
                    guard let sig = try? key.signature(for: challenge).derRepresentation else {
                        close("无法使用本机配对密钥。"); return
                    }
                    send([0, UInt8(sig.count)] + sig)
                    let device = key.publicKey.derRepresentation.base64EncodedString()
                    accepted(host, preferences: "viewer.\(host).\(device)")
                }
            } else if response.first == 1 && key == nil {
                begin(host, resumed: false, remember: remember)
            } else { close("配对未通过，请检查主机上的配对码或重新配对。") }
        }
    }

    private func accepted(_ host: String, preferences: String) {
        read(1) { [self] data in
            guard data.first == 1 else { close("授权无效，请重新输入配对码。"); return }
            preferenceKey = preferences
            begin(host, resumed: true, remember: false)
        }
    }

    private func begin(_ host: String, resumed: Bool, remember: Bool) {
        read(4) { [self] _ in
            paired = resumed
            message = ""
            if remember {
                if let der = keyForHost(host, true)?.publicKey.derRepresentation {
                    // 重新配对须重新同意，不复用同一地址的旧许可。
                    for name in ["clipboard","keyboard","remoteInput"] {
                        defaults.removeObject(forKey: "viewer.\(host).\(der.base64EncodedString()).\(name)")
                    }
                    send([9,0,UInt8(der.count)] + der)
                } else { message = "无法保存钥匙串，本次为临时连接。" }
            }
            restoreSource = source.kind != 0
            send([15,80,68,55,restoreSource ? 1 : 0])
            lastTick = now
            let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            timer = ticker
            RunLoop.main.add(ticker, forMode: .common)
            next()
        }
    }

    private func tick() {
        let t = now
        if t - lastRx > 16 { lost("主机响应超时。"); return }
        let elapsed = max(0.01, t - lastTick)
        let useDisplay = hasPresentation && !codec.hasPrefix("JPEG")
        stats = String(format: "%@ · %.1f Mbps · %@ %.0f fps · RTT %@ ms · %.1f MB",
                       codec, Double(received - previous) * 8e-6 / elapsed, useDisplay ? "显示" : "解码",
                       Double(useDisplay ? shown : frames) / elapsed, latency, Double(received) / 1e6)
        func ms(_ time: Double, _ count: Int) -> String {
            count == 0 ? "—" : String(format:"%.1f ms",time * 1000 / Double(count))
        }
        let p95 = intervals.isEmpty ? "—" : ms(intervals.sorted()[Int(ceil(Double(intervals.count)*0.95))-1],1)
        diagnostics = String(format:"解码 %.0f fps · %@", Double(frames) / elapsed, ms(decodeTime,frames))
            + "   解码后到显示 " + ms(renderTime,shown)
            + "\n显示间隔 P95 " + p95 + "   80–500 ms 长间隔 \(stalls) 次"
        decodeTime = 0
        renderTime = 0
        shown = 0
        stalls = 0
        intervals.removeAll(keepingCapacity:true)
        previous = received
        frames = 0
        lastTick = t
        ping = UInt32(truncatingIfNeeded: Int64(t * 1000))
        var value = ping.bigEndian
        send([15] + withUnsafeBytes(of: &value) { Array($0) })
    }

    private func resetTransport() {
        timer?.invalidate()
        timer = nil
        retry?.cancel()
        retry = nil
        connection?.cancel()
        connection = nil
        exchange.disconnect()
        preferenceKey = nil
        syncClipboard = false
        remoteInput = true
        keyboardEngaged = false
        requestedSound = false
        player = nil
        sound = false
        permissions = 0
        modern = false
        keyboardMode = .local
        supportsAppSwitch = false
        supportsPointerModifiers = false
        supportsClarity = false
        wideRate = false
        resize?.cancel()
        displayWidth = nil
        lastCeiling = nil
        shown = 0
        stalls = 0
        hasPresentation = false
        lastPresented = 0
        renderTime = 0
        decodeTime = 0
        intervals.removeAll()
        diagnostics = "等待显示统计"
        ready = false
        applied = nil
        lastImage = nil
        sources = []
        pendingSource = nil
        confirmFrame = false
    }

    private func lost(_ reason: String) {
        guard live, paired, let address, attempts < 8 else { close(reason); return }
        resetTransport()
        retrying = true
        let delay = min(15, 1 << attempts)
        attempts += 1
        message = "连接中断，\(delay) 秒后重试（\(attempts)/8）"
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.retrying, self.connection == nil else { return }
            self.connect(host: address.host, local: address.local, code: "", remember: false, port: address.port)
        }
        retry = task
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: task)
    }

    func close(_ reason: String = "已断开，主机上的应用继续运行。") {
        resetTransport()
        retrying = false
        attempts = 0
        address = nil
        pauseClipboard = false
        fixed = nil
        ceiling = .standard
        quality = quality.capped(at: .standard)
        source = .main
        busy = false
        live = false
        paired = false
        frame = nil
        message = reason
    }

    private func compatible(_ config: MacStream) -> MacStream {
        config.compatible(clarity: supportsClarity, wide: wideRate, expanded: expandedRates)
    }

    private func sendQuality() {
        if automatic && modern {
            lastCeiling = effectiveCeiling
            send(supportsClarity ? [24] + effectiveCeiling.packet.dropFirst() : [22,1])
        } else { send(quality.packet) }
    }

    func setCeiling(_ config: MacStream) {
        guard supportsClarity, automatic else { return }
        ceiling = compatible(config)
        if applied != nil { sendQuality() }
    }

    func setQuality(_ config: MacStream?) {
        automatic = config == nil
        if let config {
            quality = compatible(config)
            fixed = quality
        }
        if applied != nil { sendQuality() }
    }

    func input(_ bytes: [UInt8]) {
        guard ready, pendingSource == nil else { return }
        if bytes == [13,9,1] || bytes == [13,9,9] || bytes == [13,9,11] {
            exchange.paste { [weak self] in
                guard let self, ready, pendingSource == nil else { return }
                send(bytes)
            }
            return
        }
        if bytes.first != 1 || bytes.last != 0 { exchange.cancelPaste() }
        send(bytes)
    }

    func toggleSound() {
        guard ready, permissions & 4 != 0 else { return }
        requestedSound.toggle()
        if !requestedSound { player = nil; sound = false }
        send([14,requestedSound ? 1 : 0])
    }

    func listSources() {
        guard modern, applied != nil else { return }
        sources = []
        send([11])
    }

    func select(_ choice: ViewerSource) {
        guard modern, pendingSource == nil, !confirmFrame, sources.contains(choice) else { return }
        exchange.cancelPaste()
        if canSwitchApps { input([13,55,8]) }
        if keyboardMode == .full { keyboardMode = .local }
        pendingSource = choice
        message = "正在切换画面…"
        var id = choice.id.bigEndian
        send([12,choice.kind] + withUnsafeBytes(of: &id) { Array($0) })
    }

    private func readSources(_ left: Int, _ items: [ViewerSource] = []) {
        guard left > 0 else {
            sources = items
            if restoreSource {
                restoreSource = false
                if items.contains(source) { select(source) }
                else { message = "上次的画面已不可用，请重新选择。" }
            }
            next()
            return
        }
        read(7) { [self] header in
            let n = header.suffix(2).reduce(0) { $0 * 256 + Int($1) }
            let id = header.dropFirst().prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard (1...512).contains(n), let kind = header.first, kind <= 2 else { close("无效的画面来源"); return }
            read(n) { [self] text in
                let item = ViewerSource(kind: kind, id: id, title: String(decoding: text, as: UTF8.self))
                readSources(left - 1, items + [item])
            }
        }
    }

    func send(_ bytes: [UInt8]) {
        guard let c = connection else { return }
        guard pending < 512 else { close("输入队列拥塞，已停止控制。"); return }
        pending += 1
        c.send(content: Data(bytes), completion: .contentProcessed { [weak self, weak c] error in
            guard let self, let c, self.connection === c else { return }
            self.pending -= 1
            if error != nil { self.lost("发送失败，请重新连接。") }
        })
    }

    private func read(_ n: Int, then: @escaping (Data) -> Void) {
        guard let c = connection else { return }
        c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self, weak c] bytes,_,_,err in
            guard let self, let c, self.connection === c else { return }
            guard err == nil, let bytes, bytes.count == n else {
                self.lost(self.live ? "主机已断开连接。" : "未能连接，请检查地址、版本和主机是否已有会话。"); return
            }
            self.lastRx = self.now
            self.received += n
            then(bytes)
        }
    }

    private func next() {
        read(1) { [self] byte in
            switch byte.first {
            case 1, 20:
                let avc = byte.first == 20
                read(avc ? 9 : 4) { [self] data in
                    let header = Array(data)
                    let length = header.suffix(4).reduce(0) { ($0 << 8) | Int($1) }
                    guard (1...6*1024*1024).contains(length) else { close("画面长度异常。"); return }
                    let w = Int(header[0])*256 + Int(header[1])
                    let h = Int(header[2])*256 + Int(header[3])
                    read(length) { [self] data in decode(data, avc, w, h) }
                }
            case 3: next()
            case 4,16:
                read(2) { [self] size in
                    let n = size.reduce(0) { $0*256 + Int($1) }
                    guard (1...1024).contains(n) else { close("主机已停止。"); return }
                    read(n) { [self] text in
                        let value = String(decoding: text, as: UTF8.self)
                        if byte.first == 16 && modern { message = value; next() }
                        else { close(value) }
                    }
                }
            case 7:
                read(1) { [self] data in
                    paired = data.first == 1
                    if !paired { message = "未保存配对，下次需要重新输入。" }
                    next()
                }
            case 10:
                read(2) { [self] data in
                    let n = data.reduce(0) { $0*256 + Int($1) }
                    guard modern, (1...128).contains(n) else { close("无效的画面列表"); return }
                    readSources(n)
                }
            case 11:
                read(5) { [self] data in
                    guard let choice = pendingSource else { close("画面切换异常"); return }
                    pendingSource = nil
                    if data.first == 1 {
                        source = choice
                        ready = false
                        lastImage = nil
                        decoder = MacDecoder()
                        confirmFrame = true
                        message = "等待新画面…"
                    } else { message = "无法切换，请重新选择。" }
                    next()
                }
            case 12,26:
                read(2) { [self] data in
                    let n = data.reduce(0) { $0*256 + Int($1) }
                    let audio = byte.first == 12
                    guard modern, audio ? (4...16384).contains(n) && n%4 == 0 : (5...32773).contains(n)
                    else { close("数据长度异常"); return }
                    read(n) { [self] payload in
                        if audio { player?.play(payload) }
                        else { exchange.receive(payload) }
                        next()
                    }
                }
            case 13:
                read(1) { [self] data in
                    sound = data.first == 1 && requestedSound && permissions & 4 != 0
                    if sound {
                        do { player = try ViewerSound() }
                        catch { toggleSound(); message = "无法打开本机音频输出" }
                    } else { player = nil; requestedSound = false }
                    next()
                }
            case 25:
                read(1) { [self] data in
                    supportsAppSwitch = (data.first ?? 0) & 0x80 != 0
                    supportsPointerModifiers = (data.first ?? 0) & 0x40 != 0
                    supportsClarity = (data.first ?? 0) & 0x20 != 0
                    wideRate = (data.first ?? 0) & 0x10 != 0 && supportsClarity
                    permissions = (data.first ?? 0) & (preferenceKey == nil ? 7 : 15)
                    exchange.permissions = permissions
                    if !modern {
                        modern = true
                        exchange.output = { [weak self] in self?.send(Array($0)) }
                        restorePreferences()
                        // 新版首次协商按原生上限起步，网络重试沿用用户刚才的选择。
                        ceiling = compatible(wideRate && !retrying ? .clarity : ceiling)
                        quality = supportsAppSwitch ? compatible(quality) : quality.legacy
                        sendQuality()
                    }
                    exchange.setSync(syncClipboard)
                    next()
                }
            case 27:
                ready = false
                lastImage = nil
                confirmFrame = false
                next()
            case 14:
                read(4) { [self] data in
                    if applied == nil, data.prefix(3) == Data([80,68,55]) {
                        guard !restoreSource else { close("旧主机无法安全恢复选定画面。"); return }
                        automatic = false
                        quality = quality.legacy
                        send(quality.packet)
                        next()
                        return
                    }
                    let stamp = data.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                    latency = String(UInt32(truncatingIfNeeded: Int64(now * 1000)) &- stamp)
                    next()
                }
            case 17: close("主机只允许键鼠，请在主机开启画面共享。")
            case 24:
                read(4) { [self] data in
                    let b = Array(data)
                    guard let cfg = MacStream(Int(b[0]),Int(b[1]),Int(b[2])*256+Int(b[3])) else {
                        close("主机返回的画质无效。"); return
                    }
                    let first = applied == nil
                    applied = cfg
                    if first {
                        retrying = false
                        attempts = 0
                        live = true
                        if restoreSource { listSources() }
                    }
                    next()
                }
            default: close("协议不兼容，请确认两端均已升级到 0.7.0。")
            }
        }
    }

    private func decode(_ data: Data, _ avc: Bool, _ w: Int, _ h: Int) {
        let decoder = self.decoder
        let limit = supportsClarity ? 3456 : 2560
        decoding.async { [weak self, weak c = connection] in
            let start = CACurrentMediaTime()
            let image = avc ? decoder.decodePixels(data, width: w, height: h, limit: limit).map(ViewerFrame.init)
                            : MacDecoder.jpeg(data, limit: limit).map(ViewerFrame.init)
            let label = avc ? (decoder.hardware ? "H.264 硬解" : "H.264 软解") : "JPEG"
            DispatchQueue.main.async {
                guard let self, let c, self.connection === c else { return }
                if let image {
                    self.codec = "\(label)  \(image.width)×\(image.height)"
                    self.frames += 1
                    self.decodeTime += image.decodedAt - start
                    if self.confirmFrame {
                        self.send([17])
                        self.confirmFrame = false
                        self.message = ""
                    }
                    if !self.ready { self.ready = true }
                    self.lastImage = image
                    self.frame?(image)
                } else if avc {
                    if !self.fellBack {
                        self.fellBack = true
                        self.send([18,0])
                        self.message = "H.264 解码失败，已请求 JPEG。"
                    }
                } else { self.close("画面解码失败。"); return }
                self.send([7])
                self.next()
            }
        }
    }
}
