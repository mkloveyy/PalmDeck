import Foundation
import CoreGraphics
import Network
import CryptoKit
import Security
import OSLog

private func bytes(_ n: Int) -> [UInt8] {
    let v = UInt16(clamping: n)
    return [UInt8(v >> 8), UInt8(v & 255)]
}

final class Server {
    private let desktop = Desktop()
    private var listener: NWListener?
    private var client: NWConnection?
    private var active = false
    private var pin = ""
    private var attempts = 0
    private let defaults: UserDefaults
    private let trustKey = "trustedXiaomiPublicKey"
    private var phoneKey: P256.Signing.PublicKey?
    private var canRegister = false
    var trusted: Bool { phoneKey != nil }
    // 临时配对码不能继承另一台手机的偏好。重新登记同一公钥也要等免码验证通过。
    private var temporarySession = false
    var preferenceDevice: Data? { temporarySession ? nil : phoneKey?.derRepresentation }
    private var lastReceived = Date()
    private var heartbeat: Timer?
    private var sentFrames: [TimeInterval] = []
    private var latest: Data?
    private var video = false
    private var hd: Bool? // nil 表示客户端没有协商画质控制
    private var lastButton = 0
    private var focusCheck: DispatchWorkItem?
    private var lastFocus = false
    private let local: String, peer: String
    private let port: UInt16
    var status: ((String, String?, Bool) -> Void)?
    var running: Bool { listener != nil }
    var inputOnly = false
    var allowSystemSound = false {
        didSet { if !allowSystemSound && sound != nil { setSound(false) } }
    }
    private var sound: SystemSound?
    private var soundPackets = 0
    private var extended = false
    private var features = false
    private var pairedSession = false
    private var h264 = false
    private var automatic = false
    private var supportsSaver = false
    private var saver = false
    private var sentCodec: String?
    private let videoLog = Logger(subsystem: "dev.palmdeck.home", category: "Video")
    var allowClipboard = false
    private var listing = false
    private var switching = false
    private var waitingForSource = false
    private enum FrameGate { case open, waitingForFrame, waitingForAck }
    private var frameGate = FrameGate.open
    private var sourceLost = false
    private var canInput: Bool { !waitingForSource && !switching && frameGate == .open && !sourceLost }

    init(local: String = "", peer: String = "", port: UInt16 = 48271,
         defaults: UserDefaults = .standard) {
        self.local = local
        self.peer = peer
        self.port = port
        self.defaults = defaults
        if let der = defaults.data(forKey: trustKey) {
            phoneKey = try? P256.Signing.PublicKey(derRepresentation: der)
        }
    }

    func forget() {
        defaults.removeObject(forKey: trustKey)
        phoneKey = nil
        stop("手机免码授权已取消，共享已停止。", phoneReason: "Mac 已撤销免码授权，下次连接请使用配对码。")
    }

    func start(local: String? = nil, peer: String? = nil) {
        guard !running else { return }
        guard let address = IPv4Address(local ?? self.local),
              let phone = IPv4Address(peer ?? self.peer) else {
            stop("请检查两台设备的 Tailscale IPv4 地址。")
            return
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: .init(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params)
            listener = l
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self, let l, self.listener === l else { return }
                switch state {
                case .ready: self.waitForPhone()
                case .failed(let err), .waiting(let err):
                    self.stop("请检查 Tailscale 连接和端口。\(err.localizedDescription)", phoneReason: nil)
                default: break
                }
            }
            l.newConnectionHandler = { [weak self, weak l] c in
                guard let self, let l, self.listener === l,
                      self.client == nil,
                      case let .hostPort(.ipv4(address), _) = c.endpoint,
                      address.rawValue == phone.rawValue else {
                    c.cancel()
                    return
                }
                self.connect(c)
            }
            l.start(queue: .main)
        } catch { stop("无法启动，请检查 Tailscale 是否在线。") }
    }

    private func waitForPhone() {
        attempts = 0
        pin = String(format: "%08d", Int.random(in: 0...99999999))
        status?(trusted ? "在已授权的手机上直接连接，或使用配对码。" : "在手机上输入配对码。", pin, false)
    }

    private func connect(_ c: NWConnection) {
        client = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.client === c else { return }
            switch state {
            case .ready: self.read(12) { self.authenticate($0) }
            case .failed, .cancelled: self.disconnect()
            default: break
            }
        }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak c] in
            if let self, let c, self.client === c, !self.active { self.disconnect() }
        }
    }

    private func authenticate(_ hello: [UInt8]) {
        let waitForSource = hello == Array("PDR200000000".utf8)
        if waitForSource || hello == Array("PDR100000000".utf8) {
            guard let key = phoneKey else { reject(countFailure: false); return }
            var challenge = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, 32, &challenge) == errSecSuccess else {
                disconnect()
                return
            }
            send(Data([2] + challenge))
            read(2) { prefix in
                let size = Int(prefix[0]) * 256 + Int(prefix[1])
                guard (1...80).contains(size) else { self.reject(); return }
                self.read(size) { signature in
                    guard let proof = try? P256.Signing.ECDSASignature(derRepresentation: signature),
                          key.isValidSignature(proof, for: Data(challenge)) else {
                        self.reject()
                        return
                    }
                    self.accept(pairedByCode: false, waitForSource: waitForSource)
                }
            }
            return
        }
        guard hello == Array(("PD01" + pin).utf8) else { reject(); return }
        accept(pairedByCode: true)
    }

    private func reject(countFailure: Bool = true) {
        if countFailure { attempts += 1 }
        send(Data([0])) { self.disconnect() }
    }

    private func accept(pairedByCode: Bool, waitForSource: Bool = false) {
        active = true
        pairedSession = !pairedByCode
        temporarySession = pairedByCode && trusted
        waitingForSource = waitForSource
        canRegister = pairedByCode
        pin = ""
        lastReceived = Date()
        let (x, y) = desktop.cursor()
        send(Data([1] + bytes(Int(x * 65535)) + bytes(Int(y * 65535))))
        heartbeat = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastReceived) > 15 { self.disconnect() }
            else { self.send(Data([3])) }
        }
        if inputOnly || waitForSource {
            reportSession()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak c = client] in
                guard let self, let c, self.client === c, !self.extended else { return }
                self.endSession("此模式需要手机端 0.4.0 或更高版本")
            }
        } else { setVideo(true) }
        next()
    }

    private func register(_ der: [UInt8]) {
        guard canRegister, let key = try? P256.Signing.PublicKey(derRepresentation: der) else {
            send(Data([7, 0]))
            return
        }
        canRegister = false
        if key.derRepresentation != phoneKey?.derRepresentation { temporarySession = false }
        defaults.set(key.derRepresentation, forKey: trustKey)
        phoneKey = key
        send(Data([7, 1]))
        status?("已记住这台手机，开启共享时可免码重连。", nil, true)
    }

    private func sendWindow() {
        let rect = desktop.frontWindow() ?? CGRect.zero
        var packet = Data([6])
        for value in [rect.minX, rect.minY, rect.width, rect.height] {
            packet.append(contentsOf: bytes(Int((value * 65535).rounded())))
        }
        send(packet)
    }

    private func read(_ size: Int, _ then: @escaping ([UInt8]) -> Void) {
        client?.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self, weak c = client] data, _, _, error in
            guard let self, let c, self.client === c else { return }
            guard error == nil, let data, data.count == size else { self.disconnect(); return }
            self.lastReceived = Date()
            then(Array(data))
        }
    }

    private func send(_ data: Data, done: (() -> Void)? = nil) {
        client?.send(content: data, completion: .contentProcessed { [weak self, weak c = client] error in
            guard let self, let c, self.client === c else { return }
            if error != nil { self.disconnect() }
            else { done?() }
        })
    }

    private func next() {
        read(1) { tag in
            let sizes = [0, 5, 4, 2, 1, 1, 0, 0, 0, 2, 1, 0, 5, 2, 1, 4, 0, 0, 1, 2, 7]
            let kind = Int(tag[0])
            guard sizes.indices.contains(kind), kind != 0, kind <= 10 || self.extended,
                  kind <= 17 || self.features else {
                self.disconnect(); return
            }
            if sizes[kind] == 0 {
                if kind == 7 && !self.sentFrames.isEmpty {
                    let sent = self.sentFrames.removeFirst()
                    if self.features && self.video {
                        self.desktop.acknowledgeFrame(elapsed: ProcessInfo.processInfo.systemUptime - sent)
                    }
                    self.flushFrame()
                }
                if kind == 8 && self.video && self.canInput { self.sendWindow() }
                if kind == 11 { self.listSources() }
                if kind == 16 && self.video && self.canInput { self.sendCaret() }
                if kind == 17 && self.frameGate == .waitingForAck { self.frameGate = .open }
                self.next()
                return
            }
            self.read(sizes[kind]) { body in
                func number(_ i: Int) -> Int { Int(body[i]) * 256 + Int(body[i+1]) }
                switch kind {
                case 1, 20:
                    guard self.canInput else { break }
                    let mask = Int(body[4])
                    guard mask <= 2 else { self.disconnect(); return }
                    let click = self.lastButton == 1 && mask == 0
                    let hit = click && self.features && self.video ? self.desktop.editorHit() : nil
                    self.desktop.pointer(x: Double(number(0))/65535, y: Double(number(2))/65535, buttons: mask)
                    if click { self.checkFocus(hit, click: kind == 20 ? number(5) : 0) }
                    self.lastButton = mask
                case 2:
                    guard self.canInput else { break }
                    self.desktop.scroll(dx: Int(Int16(truncatingIfNeeded: number(0))), dy: Int(Int16(truncatingIfNeeded: number(2))))
                case 3:
                    let size = number(0)
                    guard (1...8192).contains(size) else { self.disconnect(); return }
                    self.read(size) { value in
                        if self.canInput, let text = String(bytes: value, encoding: .utf8) { self.desktop.text(text) }
                        self.next()
                    }
                    return
                case 4:
                    if body[0] == 255 { self.send(Data([5, 1])) }
                    else if body[0] == 254 { self.setHD(true) }
                    else if body[0] == 253 && !self.extended {
                        self.extended = true
                        self.send(Data([9]))
                        if self.inputOnly { self.send(Data([17, 1])) }
                    }
                    else if body[0] == 252 && self.extended && !self.features {
                        self.features = true
                        self.automatic = true
                        self.send(Data([18, 1, 19, 2]))
                    }
                    else if body[0] == 251 && self.features && !self.supportsSaver {
                        self.supportsSaver = true
                        self.send(Data([23]))
                    }
                    else if body[0] == 250 && self.supportsSaver && self.sentCodec == "H.264" {
                        // 普通帧 ACK 只表示已收包，此回执来自手机实际渲染首帧的回调。
                        self.videoLog.notice("Phone displayed H.264")
                    }
                    else if self.canInput && [36,48,51,53,123,124,125,126].contains(body[0]) { self.desktop.key(Int(body[0])) }
                case 5:
                    // 只应答明确请求回执的停流消息，避免握手期间旧消息抵消新回执。
                    let confirmStop = body[0] == 3 && self.features
                    // PDR2 握手后，旧的开关画面消息不能提前解除选源限制。
                    if self.waitingForSource {
                        if body[0] == 2 && self.extended && !self.video && !self.switching {
                            self.waitingForSource = false
                            self.reportSession()
                        }
                    } else if (body[0] <= 1 || confirmStop) && self.frameGate == .open {
                        self.setVideo(body[0] == 1)
                    }
                    if confirmStop { self.send(Data([22])) }
                case 12:
                    let id = body.dropFirst().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                    self.selectSource(kind: body[0], id: id)
                case 13:
                    if self.canInput && body[0] < 128 && body[1] <= 15 {
                        self.desktop.shortcut(key: body[0], flags: body[1])
                    }
                case 14: self.setSound(body[0] == 1)
                case 15: self.send(Data([14] + body))
                case 10:
                    if self.features && body[0] <= (self.supportsSaver ? 3 : 2) {
                        self.saver = body[0] == 3
                        self.automatic = body[0] == 2
                        self.configureVideo()
                        if self.automatic || self.saver { self.send(Data([19, body[0]])) }
                        else { self.setHD(body[0] == 1) }
                    } else if !self.features && self.hd != nil { self.setHD(body[0] == 1) }
                case 18:
                    guard body[0] <= 1 else { self.disconnect(); return }
                    if self.h264 && body[0] == 0 { self.videoLog.notice("Phone requested JPEG fallback") }
                    self.h264 = body[0] == 1
                    self.configureVideo()
                case 19:
                    let size = number(0)
                    guard size <= 32768 else { self.disconnect(); return }
                    if size == 0 { self.clipboard(nil) }
                    else {
                        self.read(size) { value in
                            guard let text = String(bytes: value, encoding: .utf8) else { self.disconnect(); return }
                            self.clipboard(text)
                            self.next()
                        }
                        return
                    }
                case 9:
                    let size = number(0)
                    guard (1...256).contains(size) else {
                        self.send(Data([7, 0])) { self.disconnect() }
                        return
                    }
                    self.read(size) { der in
                        self.register(der)
                        self.next()
                    }
                    return
                default: break
                }
                self.next()
            }
        }
    }

    private func reportSession() {
        let state = waitingForSource ? "等待选择画面" : !video ? "仅键鼠" : sourceLost ? "请重新选择画面" : "正在共享画面" + (sentCodec.map { " · " + $0 } ?? "")
        status?("手机已连接，" + state + (sound == nil ? "" : " · 正在发送系统声音"), nil, true)
    }

    private func notice(_ message: String) {
        let data = Array(message.prefix(200).utf8.prefix(1024))
        send(Data([16] + bytes(data.count) + data))
    }

    // 只允许已验签的免码会话。即使配对码会话刚登记了公钥，也须先重新连接。
    private func clipboard(_ text: String?) {
        guard active, pairedSession, preferenceDevice != nil, allowClipboard, canInput else {
            if text == nil { send(Data([21, 0, 0])) }
            notice("请在 Mac 上允许已配对手机传输剪贴板文字")
            return
        }
        if let text {
            notice(ClipboardBridge.write(text) ? "已复制到 Mac" : "无法写入 Mac 剪贴板")
        } else if let value = ClipboardBridge.read(), (1...32768).contains(value.utf8.count) {
            var packet = Data([21] + bytes(value.utf8.count))
            packet.append(contentsOf: value.utf8)
            send(packet)
        } else {
            send(Data([21, 0, 0]))
            notice("Mac 剪贴板没有可传输的普通文字，最多 32 KB")
        }
    }

    private func endSession(_ message: String) {
        let data = Array(message.prefix(200).utf8.prefix(1024))
        disconnect(finalPacket: Data([4] + bytes(data.count) + data))
    }

    private func listSources() {
        guard !listing, !inputOnly, video || waitingForSource else { return }
        listing = true
        desktop.videoSources { [weak self, weak c = client] entries in
            guard let self, let c, self.client === c else { return }
            self.listing = false
            let sources: [(UInt8, UInt32, String)] = [(0, 0, "主显示器")] + entries.prefix(127)
            var reply = Data([10] + bytes(sources.count))
            for (kind, id, name) in sources {
                reply.append(kind)
                reply.append(contentsOf: bytes(Int(id >> 16)) + bytes(Int(id & 65535)))
                let title = String(name.unicodeScalars.prefix(128))
                reply.append(contentsOf: bytes(title.utf8.count))
                reply.append(contentsOf: title.utf8)
            }
            self.send(reply)
        }
    }

    private func selectSource(kind: UInt8, id: UInt32) {
        guard video || waitingForSource, !inputOnly, !switching, frameGate == .open, kind <= 2 else {
            send(Data([11, 0, 0, 0, 0, 0]))
            return
        }
        if waitingForSource { setVideo(true) }
        // 切换期间不接受旧画面的坐标。只有手机解码新来源的第一帧并确认后才解锁输入。
        switching = true
        latest = nil
        lastButton = 0
        focusCheck?.cancel()
        lastFocus = false
        desktop.chooseSource(kind: kind, id: id) { [weak self, weak c = client] ok in
            guard let self, let c, self.client === c else { return }
            self.switching = false
            if ok {
                self.frameGate = .waitingForFrame
                self.waitingForSource = false
                self.sourceLost = false
            }
            let (x, y) = self.desktop.cursor()
            self.send(Data([11, ok ? 1 : 0] + bytes(Int(x * 65535)) + bytes(Int(y * 65535))))
            self.reportSession()
        }
    }

    private func sendCaret() {
        guard let p = desktop.focusPoint(), p.x.isFinite, p.y.isFinite else { return }
        let x = Int(max(0, min(1, p.x)) * 65535)
        let y = Int(max(0, min(1, p.y)) * 65535)
        send(Data([15] + bytes(x) + bytes(y)))
    }

    private func setSound(_ enabled: Bool) {
        guard active, extended else { return }
        guard enabled && allowSystemSound && video && canInput && !inputOnly else {
            sound?.stop()
            sound = nil
            soundPackets = 0
            send(Data([13, 0]))
            if enabled { notice("请在 Mac 端允许共享系统声音，并开启画面") }
            reportSession()
            return
        }
        guard sound == nil else { return }
        let stream = SystemSound()
        sound = stream
        send(Data([13, 1]))
        reportSession()
        stream.start(onPacket: { [weak self, weak stream] pcm in
            guard let self, let stream, self.sound === stream, self.soundPackets < 4,
                  (4...16384).contains(pcm.count), pcm.count % 4 == 0 else { return }
            self.soundPackets += 1
            self.send(Data([12] + bytes(pcm.count)) + pcm) { [weak self, weak stream] in
                if let self, let stream, self.sound === stream { self.soundPackets -= 1 }
            }
        }, onError: { [weak self, weak stream] error in
            guard let self, let stream, self.sound === stream else { return }
            self.setSound(false)
            self.notice(error)
        })
    }

    private func checkFocus(_ hit: EditorHit?, click: Int) {
        guard video && canInput else { return }
        focusCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.active, self.video, self.canInput else { return }
            if self.features {
                guard let action = self.desktop.editorAction(hit) else { return }
                self.send(Data([2, action] + bytes(click)))
                if action == 2 { self.sendCaret() }
                return
            }
            let focus = self.desktop.focusedEditor()
            if focus || self.lastFocus { self.send(Data([2, focus ? 1 : 0])) }
            if focus && self.extended { self.sendCaret() }
            self.lastFocus = focus
        }
        focusCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: check)
    }

    private func configureVideo() {
        guard features, video else { return }
        latest = nil
        desktop.configureVideo(h264: h264, adaptive: automatic, saver: saver) { [weak self, weak c = client] au, w, h, key in
            guard let self, let c, self.client === c, self.video, self.h264, !self.switching,
                  !self.waitingForSource, !self.sourceLost, self.sentFrames.count < 2,
                  (1...6 * 1024 * 1024).contains(au.count) else { return false }
            self.latest = nil
            self.sendFrame(au, header: [20] + bytes(w) + bytes(h) + [key ? 1 : 0])
            return true
        }
    }

    private func sendFrame(_ data: Data, header: [UInt8]) {
        let codec = header.first == 20 ? "H.264" : "JPEG"
        if sentCodec != codec {
            sentCodec = codec
            videoLog.notice("Sending \(codec, privacy: .public)")
            reportSession()
        }
        sentFrames.append(ProcessInfo.processInfo.systemUptime)
        if frameGate == .waitingForFrame { frameGate = .waitingForAck }
        var packet = Data(header + bytes(data.count >> 16) + bytes(data.count & 65535))
        packet.append(data)
        send(packet)
    }

    private func flushFrame() {
        guard sentFrames.count < 2, let jpg = latest else { return }
        latest = nil
        sendFrame(jpg, header: [1])
    }

    private func setHD(_ enabled: Bool, report: Bool = true) {
        hd = enabled
        guard video else { send(Data([features ? 19 : 8, enabled ? 1 : 0])); return }
        desktop.setHD(enabled) { [weak self, weak c = client] applied in
            guard let self, let c, self.client === c, self.video, self.hd == enabled else { return }
            self.hd = applied
            if !self.automatic && !self.saver && (report || enabled != applied) {
                self.send(Data([self.features ? 19 : 8, applied ? 1 : 0]))
            }
        }
    }

    private func setVideo(_ enabled: Bool) {
        if inputOnly && enabled {
            if extended {
                send(Data([17, 1]))
                notice("Mac 仅允许键鼠操作")
            }
            return
        }
        guard !switching else { return }
        guard video != enabled else { return }
        video = enabled
        sentCodec = nil
        if !enabled {
            focusCheck?.cancel()
            latest = nil
            frameGate = .open
            if sound != nil { setSound(false) }
            desktop.stop()
            lastButton = 0
            reportSession()
            return
        }
        reportSession()
        desktop.start(waitForSource: waitingForSource, onFrame: { [weak self, weak c = client] jpg in
            guard let self, let c, self.client === c, self.video, !self.waitingForSource, !self.switching, !self.sourceLost,
                  !jpg.isEmpty, jpg.count <= 6 * 1024 * 1024 else { return }
            self.latest = jpg
            self.flushFrame()
        }, onError: { [weak self, weak c = client] message in
            guard let self, let c, self.client === c, self.video else { return }
            if !self.extended { self.endSession(message); return }
            self.sourceLost = true
            self.frameGate = .open
            self.latest = nil
            if self.sound != nil { self.setSound(false) }
            self.notice("画面不可用，请重新选择窗口或屏幕。" + message)
            self.reportSession()
        })
        if hd == true { setHD(true, report: false) }
        configureVideo()
    }

    private func disconnect(finalPacket: Data? = nil) {
        let wasPaired = active
        let old = client
        client = nil
        if let old, wasPaired, let finalPacket {
            // 立即解除控制，只有已脱离会话的旧连接负责送出最后一条消息。
            old.send(content: finalPacket, contentContext: .finalMessage,
                     completion: .contentProcessed { _ in old.cancel() })
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak old] in old?.forceCancel() }
        } else { old?.cancel() }
        heartbeat?.invalidate()
        heartbeat = nil
        focusCheck?.cancel()
        focusCheck = nil
        lastFocus = false
        active = false
        sound?.stop()
        sound = nil
        soundPackets = 0
        extended = false
        features = false
        pairedSession = false
        automatic = false
        supportsSaver = false
        saver = false
        sentCodec = nil
        h264 = false
        listing = false
        switching = false
        waitingForSource = false
        frameGate = .open
        sourceLost = false
        canRegister = false
        temporarySession = false
        video = false
        hd = nil
        lastButton = 0
        sentFrames.removeAll()
        latest = nil
        if wasPaired {
            desktop.stop()
            desktop.resetSource()
            if running { waitForPhone() }
        } else if running && attempts >= 5 {
            stop("验证失败 5 次，请重新开启连接。")
        }
    }

    func stop(_ message: String = "已停止共享", phoneReason: String? = "Mac 已停止共享。") {
        listener?.cancel()
        listener = nil
        if active, extended, let phoneReason { endSession(phoneReason) }
        else { disconnect() }
        pin = ""
        status?(message, nil, false)
    }
}
