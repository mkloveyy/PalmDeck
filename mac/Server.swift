import Foundation
import CoreGraphics
import Network
import CryptoKit
import Security
import OSLog
import ImageIO

private func bytes(_ n: Int) -> [UInt8] {
    let v = UInt16(clamping: n)
    return [UInt8(v >> 8), UInt8(v & 255)]
}

// 各会话在主队列独立计数。只保留数字，不保存画面或输入内容。
struct StreamMeter {
    var start = ProcessInfo.processInfo.systemUptime
    var encoded = 0, sent = 0, confirmed = 0, bytes = 0
    var encodingTime = 0.0, confirmationTime = 0.0
    var captured = 0
    var captureTime = 0.0
    var peakQueue = 0
    var dimensions = "—"

    struct Sample {
        let device: String, codec: String, dimensions: String
        let encodedFPS: Double, sentFPS: Double, confirmedFPS: Double, mbps: Double
        let captureMS: Double?
        let encodeMS: Double?, ackMS: Double?
        let outstanding: Int, limit: Int, queued: Int?, peakQueue: Int
    }

    mutating func take(device: String, codec: String, outstanding: Int, limit: Int, queued: Int?,
                       now: Double = ProcessInfo.processInfo.systemUptime) -> Sample {
        let elapsed = max(0.001, now - start)
        let sample = Sample(device: device, codec: codec, dimensions: dimensions,
                            encodedFPS: Double(encoded)/elapsed, sentFPS: Double(sent)/elapsed,
                            confirmedFPS: Double(confirmed)/elapsed, mbps: Double(bytes)*8e-6/elapsed,
                            captureMS: captured == 0 ? nil : captureTime * 1000 / Double(captured),
                            encodeMS: encoded == 0 ? nil : encodingTime*1000/Double(encoded),
                            ackMS: confirmed == 0 ? nil : confirmationTime*1000/Double(confirmed),
                            outstanding: outstanding, limit: limit, queued: queued, peakQueue: max(queued ?? 0, peakQueue))
        self = StreamMeter(start: now, peakQueue: queued ?? 0, dimensions: dimensions)
        return sample
    }
}

final class Server {
    private var listener: NWListener?
    private let local: String, peer: String
    private let port: UInt16
    private var phoneAddress: IPv4Address?
    private var viewerAddress: IPv4Address?
    private let phone: PeerSession
    private let viewer: PeerSession
    private var pin = ""
    var status: ((String, String?, Bool) -> Void)?
    var running: Bool { listener != nil }
    var phoneConnected: Bool { phone.active }
    var macExchange: MacExchange { viewer.exchange }
    var macAccess: UInt8 {
        get { viewer.access }
        set { viewer.access = newValue; viewer.saveClipboardAccess() }
    }
    var macConnected: Bool { viewer.active }
    var curtainAvailable: Bool {
        let sessions = [phone, viewer].filter { $0.active }
        return !sessions.isEmpty && sessions.allSatisfy { $0.canUseCurtain }
    }
    var desktops: [Desktop] { [phone.desktop, viewer.desktop] + [viewer.preview].compactMap { $0 } }
    func takeStreamStats() -> [StreamMeter.Sample] {
        [viewer, phone].compactMap { $0.takeStreamStats() }
    }
    var macPeer: String {
        get { viewer.macPeer }
        set { viewer.macPeer = newValue }
    }
    var trusted: Bool { phone.trusted }
    var macTrusted: Bool { viewer.macTrusted }
    var preferenceDevice: Data? { phone.preferenceDevice }
    var inputOnly = false { didSet { phone.inputOnly = inputOnly; viewer.inputOnly = inputOnly } }
    var allowSystemSound = false { didSet { phone.allowSystemSound = allowSystemSound } }
    var allowClipboard = false { didSet { phone.allowClipboard = allowClipboard } }

    init(local: String = "", peer: String = "", port: UInt16 = 48271, defaults: UserDefaults = .standard) {
        self.local = local
        self.peer = peer
        self.port = port
        phone = PeerSession(defaults: defaults, fromMac: false)
        viewer = PeerSession(defaults: defaults, fromMac: true)
        phone.other = viewer
        viewer.other = phone
        for session in [phone, viewer] {
            session.changed = { [weak self] rotate in
                guard let self, self.running else { return }
                if rotate { self.rotateCode() }
                self.report()
            }
        }
    }

    func start(local: String? = nil, peer: String? = nil) {
        guard !running else { return }
        phoneAddress = IPv4Address(peer ?? self.peer)
        viewerAddress = IPv4Address(macPeer)
        viewer.restoreClipboardAccess()
        guard let address = IPv4Address(local ?? self.local),
              phoneAddress != nil || viewerAddress != nil, phoneAddress != viewerAddress else {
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
                case .ready: self.rotateCode(); self.report()
                case .failed(let err), .waiting(let err):
                    self.stop("请检查 Tailscale 连接和端口。\(err.localizedDescription)", phoneReason: nil)
                default: break
                }
            }
            l.newConnectionHandler = { [weak self, weak l] c in
                guard let self, let l, self.listener === l,
                      case let .hostPort(.ipv4(address), _) = c.endpoint else {
                    c.cancel()
                    return
                }
                self.accept(c, from: address)
            }
            l.start(queue: .main)
        } catch { stop("无法启动，请检查 Tailscale 是否在线。") }
    }

    // 共用原监听地址。按来源分配独立的认证、采集、发送和输入状态。
    func accept(_ connection: NWConnection, from address: IPv4Address) {
        guard running, !pin.isEmpty else { connection.cancel(); return }
        if address == phoneAddress { phone.connect(connection) }
        else if address == viewerAddress { viewer.connect(connection) }
        else { connection.cancel() }
    }

    private func rotateCode() {
        pin = String(format: "%08d", Int.random(in: 0...99999999))
        phone.pin = pin
        viewer.pin = pin
    }

    private func report() {
        let sessions = [phone,viewer].filter { $0.active }
        let waiting = (phoneAddress != nil && !phone.active && !phone.blocked) ||
                      (viewerAddress != nil && !viewer.active && !viewer.blocked)
        if sessions.isEmpty && !waiting { stop("验证失败 5 次，请重新开启连接。"); return }
        let message: String
        if phone.blocked || viewer.blocked {
            message = (phone.blocked ? "手机" : "Mac") + "验证失败 5 次，需重新开启共享才能重试。"
        } else if sessions.isEmpty {
            message = "在允许的设备上输入配对码。已配对设备可免码重连。"
        } else {
            message = sessions.map { $0.summary }.joined(separator: "  ·  ")
        }
        status?(message, waiting ? pin : nil, !sessions.isEmpty)
    }

    func forgetMac() {
        macAccess = 0
        viewer.forgetMac()
        if running { rotateCode(); report() }
    }

    func forget() {
        phone.forget()
        if running && viewerAddress != nil { rotateCode(); report() }
        else { stop("手机免码授权已取消，共享已停止。") }
    }

    func stop(_ message: String = "已停止共享", phoneReason: String? = "Mac 已停止共享。") {
        listener?.cancel()
        listener = nil
        phone.stop(phoneReason)
        viewer.stop(nil)
        viewer.access = 0
        pin = ""
        status?(message, nil, false)
    }
}

private final class PeerSession {
    weak var other: PeerSession?
    private var lastInput = -Double.infinity

    private func interacted() {
        lastInput = ProcessInfo.processInfo.systemUptime
        desktop.resumeInteraction()
    }
    var changed: ((Bool) -> Void)?
    var blocked: Bool { attempts >= 5 }
    let desktop = Desktop()
    private(set) var preview: Desktop?
    private var supportsPreview = false
    private var videoOptions = false
    private var nativeFirst = false
    private var listedDisplays = Set<UInt32>()
    private var pendingPreview: Data?
    private var previewBusy = false
    private var previewID: UInt32 = 0
    private var previewRetry: DispatchWorkItem?
    private var mainSource = true

    private func stopPreview(report: Bool = false) {
        let old = preview
        preview = nil
        previewRetry?.cancel()
        previewRetry = nil
        pendingPreview = nil
        previewBusy = false
        previewID = 0
        old?.stop()
        if report { send(Data([29])) }
    }

    private func openPreview(_ id: UInt32) {
        stopPreview()
        guard id != 0 else { return }
        guard pairedSession, macTrusted, video, !inputOnly, mainSource, !sourceLost,
              !waitingForSource, !switching, frameGate == .open, listedDisplays.contains(id) else {
            stopPreview(report:true)
            return
        }
        let stream = Desktop()
        preview = stream
        previewID = id
        stream.previewOnly = true
        stream.start(waitForSource:true, onFrame: { [weak self, weak stream] data in
            guard let self, let stream, self.preview === stream else { return }
            guard (1...512 * 1024).contains(data.count) else { self.stopPreview(report:true); return }
            self.pendingPreview = data
            self.flushPreview()
        }, onError: { [weak self, weak stream] _ in
            guard let self, let stream, self.preview === stream else { return }
            self.stopPreview(report:true)
        })
        stream.chooseSource(kind:1, id:id) { [weak self, weak stream] ok in
            guard let self, let stream, self.preview === stream, !ok else { return }
            self.stopPreview(report:true)
        }
    }

    // 同一限速队列，副屏只保留一张待发图。主屏繁忙时让路，ACK 后才发下一张。
    private func flushPreview() {
        guard let data = pendingPreview, !previewBusy, previewRetry == nil else { return }
        if (pacer?.remaining ?? 0) > 0 || sentFrames.count >= frameWindow.limit {
            let work = DispatchWorkItem { [weak self] in
                self?.previewRetry = nil
                self?.flushPreview()
            }
            previewRetry = work
            DispatchQueue.main.asyncAfter(deadline:.now() + 0.12, execute:work)
            return
        }
        previewBusy = true
        pendingPreview = nil
        var packet = Data([30] + bytes(Int(previewID >> 16)) + bytes(Int(previewID & 65535)))
        packet.append(contentsOf: bytes(data.count >> 16) + bytes(data.count & 65535))
        packet.append(data)
        send(packet)
    }
    var canUseCurtain: Bool { pairedSession && video && !sourceLost && !waitingForSource && sentCodec != nil }
    private var client: NWConnection?
    private(set) var active = false
    var pin = ""
    private var attempts = 0
    private let defaults: UserDefaults
    private let trustKey = "trustedXiaomiPublicKey"
    private let macKey = "trustedViewerPublicKey"
    var macPeer = ""
    let fromMac: Bool
    private var pacer: MacPacer?
    private var modern = false
    private var frameWindow = MacFrameWindow()
    private var settling: DispatchWorkItem?
    private var motion = MotionBurst()
    private var lastScroll = -Double.infinity
    private var adaptiveMac: MacAdaptation?
    private func resetMotion() {
        settling?.cancel()
        settling = nil
        motion = MotionBurst()
        lastScroll = -.infinity
    }
    private func observeChange(_ now: Double, _ moving: Bool) {
        guard adaptiveMac != nil, !switching, frameGate == .open, !sourceLost,
              moving || lastButton == 1 || now - lastScroll < 0.12,
              motion.record(now) else { return }
        if let next = adaptiveMac?.motion(true) { apply(next) }
        settling?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.settling = nil
            if let next = self.adaptiveMac?.motion(false) { self.apply(next) }
        }
        settling = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: task)
    }
    let exchange = MacExchange(host: true)
    var access: UInt8 = 0 { didSet { updateAccess() } }

    // 仅记住与已授权控制端公钥、地址绑定的剪贴板选项，文件和声音仍按次授权。
    private let clipboardKey = "macClipboardAccess"
    func saveClipboardAccess() {
        guard let key = viewerKey else { return }
        let mask = Int(access & 9)
        if mask == 0 { defaults.removeObject(forKey: clipboardKey); return }
        defaults.set(["device": key.derRepresentation, "address": macPeer, "mask": mask], forKey: clipboardKey)
    }
    func restoreClipboardAccess() {
        guard let key = viewerKey, let saved = defaults.dictionary(forKey: clipboardKey),
              saved["device"] as? Data == key.derRepresentation, saved["address"] as? String == macPeer,
              let mask = saved["mask"] as? Int else { return }
        access = UInt8(mask & 9)
    }

    private func updateAccess() {
        guard active, modern else { return }
        let mask: UInt8 = pairedSession && macTrusted ? access : 0
        allowSystemSound = mask & 4 != 0
        exchange.permissions = mask
        send(Data([25, mask | 0xf0])) // 0x80 连续切换应用，0x40 鼠标组合键，0x20 原生清晰及自动上限，0x10 支持 30 Mbps
    }

    private func apply(_ settings: MacStream) {
        if pacer == nil, let client {
            pacer = MacPacer(client, mbps: settings.mbps) { [weak self, weak client] in
                if let self, let client, self.client === client { self.disconnect() }
            }
            pacer?.writable = { [weak self] in self?.desktop.drain() }
        }
        frameWindow = MacFrameWindow(native60: settings.width > 2560 && settings.fps == 60)
        pacer?.mbps = settings.mbps
        desktop.macStream = settings
        send(Data([24] + settings.packet.dropFirst()))
        if video { configureVideo() }
        else if !inputOnly { setVideo(true) }
    }
    var macTrusted: Bool { viewerKey != nil }
    private var viewerKey: P256.Signing.PublicKey? {
        guard let der = defaults.data(forKey: macKey), !macPeer.isEmpty,
              defaults.string(forKey: "trustedViewerIP") == macPeer else { return nil }
        return try? P256.Signing.PublicKey(derRepresentation: der)
    }
    func forgetMac() {
        defaults.removeObject(forKey: clipboardKey)
        defaults.removeObject(forKey: macKey)
        defaults.removeObject(forKey: "trustedViewerIP")
        disconnect()
    }
    private var phoneKey: P256.Signing.PublicKey?
    private var canRegister = false
    var trusted: Bool { phoneKey != nil }
    // 临时配对码不能继承另一台手机的偏好。重新登记同一公钥也要等免码验证通过。
    private var temporarySession = false
    var preferenceDevice: Data? { (fromMac || temporarySession) ? nil : phoneKey?.derRepresentation }
    private var lastReceived = Date()
    private var heartbeat: Timer?
    private var sentFrames: [(time: TimeInterval, bytes: Int)] = []
    private var latest: Data?
    private var meter = StreamMeter()
    func takeStreamStats() -> StreamMeter.Sample? {
        guard active, video, !sourceLost, !waitingForSource else { return nil }
        return meter.take(device: fromMac ? "Mac" : "手机", codec: sentCodec ?? "等待首帧",
                          outstanding: sentFrames.count, limit: sentCodec != "JPEG" ? frameWindow.limit : 2,
                          queued: pacer?.remaining)
    }
    private var video = false
    private var hd: Bool? // nil 表示客户端没有协商画质控制
    private var lastButton = 0
    private var focusCheck: DispatchWorkItem?
    private var lastFocus = false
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
    private var canInput: Bool { other?.lastButton == 0 && other?.desktop.switchingApps != true && (!fromMac || (video && sentCodec != nil)) && !waitingForSource && !switching && frameGate == .open && !sourceLost }

    init(defaults: UserDefaults, fromMac: Bool) {
        self.fromMac = fromMac
        self.defaults = defaults
        desktop.prepareLimit = { [weak self] in
            guard let self, let pacer = self.pacer else { return 2 }
            return self.frameWindow.prepareLimit(queued: pacer.remaining, mbps: pacer.mbps)
        }
        desktop.idleViewer = { [weak self] in
            guard let self, let other = self.other, self.sentCodec != nil, other.active,
                  other.video, other.sentCodec != nil, !other.sourceLost, !other.waitingForSource else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            return now - self.lastInput >= 3 && now - other.lastInput < 5
        }
        desktop.onCapture = { [weak self] age, now, moving in
            guard let self else { return }
            self.meter.captured += 1
            self.meter.captureTime += age
            self.observeChange(now,moving)
        }
        desktop.onEncoded = { [weak self] duration in
            guard let self else { return }
            self.meter.encoded += 1
            self.meter.encodingTime += duration
            if self.h264, let cfg = self.desktop.macStream {
                self.frameWindow.encoded(seconds: duration, fps: cfg.fps)
                self.adaptiveMac?.recordEncode(duration)
            }
        }
        if !fromMac, let der = defaults.data(forKey: trustKey) {
            phoneKey = try? P256.Signing.PublicKey(derRepresentation: der)
        }
    }

    func forget() {
        defaults.removeObject(forKey: trustKey)
        phoneKey = nil
        stop("Mac 已撤销免码授权，下次连接请使用配对码。")
    }

    func connect(_ c: NWConnection) {
        guard client == nil, !blocked else { c.cancel(); return }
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
        let resume = fromMac ? hello == Array("PDM200000000".utf8) : (waitForSource || hello == Array("PDR100000000".utf8))
        if resume {
            guard let key = fromMac ? viewerKey : phoneKey else { reject(countFailure: false); return }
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
        guard hello == Array(((fromMac ? "PDM1" : "PD01") + pin).utf8) else { reject(); return }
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
        attempts = 0
        if pairedByCode { changed?(true) }
        lastReceived = Date()
        let (x, y) = desktop.cursor()
        send(Data([1] + bytes(Int(x * 65535)) + bytes(Int(y * 65535))))
        heartbeat = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastReceived) > 15 { self.disconnect() }
            else { self.send(Data([3])) }
        }
        if fromMac {
            extended = true
            features = true
            h264 = true
            if inputOnly { send(Data([17, 1])) { self.disconnect() }; return }
            reportSession()
        } else if inputOnly || waitForSource {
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
        if fromMac {
            access = 0
            defaults.removeObject(forKey: clipboardKey)
            defaults.set(key.derRepresentation, forKey: macKey)
            defaults.set(macPeer, forKey: "trustedViewerIP")
            send(Data([7, 1]))
            reportSession()
            return
        }
        if key.derRepresentation != phoneKey?.derRepresentation { temporarySession = false }
        defaults.set(key.derRepresentation, forKey: trustKey)
        phoneKey = key
        send(Data([7, 1]))
        reportSession()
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
        if let pacer {
            pacer.enqueue(data, done)
            meter.peakQueue = max(meter.peakQueue, pacer.remaining)
            return
        }
        client?.send(content: data, completion: .contentProcessed { [weak self, weak c = client] error in
            guard let self, let c, self.client === c else { return }
            if error != nil { self.disconnect() }
            else { done?() }
        })
    }

    private func next() {
        read(1) { tag in
            let sizes = [0, 5, 4, 2, 1, 1, 0, 0, 0, 2, 1, 0, 5, 2, 1, 4, 0, 0, 1, 2, 7, 4, 1, 2, 4, 4, 4, 1]
            let kind = Int(tag[0])
            guard sizes.indices.contains(kind), kind != 0, kind <= 10 || self.extended,
                  kind <= 17 || self.features,
                  kind < 21 || self.fromMac,
                  !self.fromMac || [1,2,3,4,7,9,13,15,18,21].contains(kind) || (self.modern && [11,12,14,17,22,23,24].contains(kind)) ||
                    (self.supportsPreview && [25,26].contains(kind)) || (self.videoOptions && kind == 27) else {
                self.disconnect(); return
            }
            if sizes[kind] == 0 {
                if kind == 7 && !self.sentFrames.isEmpty {
                    let sent = self.sentFrames.removeFirst()
                    let elapsed = ProcessInfo.processInfo.systemUptime - sent.time
                    self.meter.confirmed += 1
                    self.meter.confirmationTime += elapsed
                    if self.features && self.video {
                        if let cfg = self.desktop.macStream {
                            self.frameWindow.observe(fps: cfg.fps, elapsed: elapsed, queued: self.pacer?.remaining ?? 0, mbps: cfg.mbps)
                        }
                        self.desktop.acknowledgeFrame(elapsed: elapsed)
                        if !self.switching, self.frameGate == .open,
                           let settings = self.adaptiveMac?.sample(elapsed: elapsed, bytes: sent.bytes,
                                                                   queued: self.pacer?.remaining ?? 0,
                                                                   parallelism: self.frameWindow.parallelism) {
                            self.apply(settings)
                        }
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
                case 25, 26:
                    let id = UInt32(number(0)) << 16 | UInt32(number(2))
                    if kind == 25 { self.openPreview(id) }
                    else if self.previewID == id { self.previewBusy = false; self.flushPreview() }
                case 27:
                    guard body[0] < 4 else { self.disconnect(); return }
                    self.desktop.preferHEVC = body[0] & 1 != 0
                    self.nativeFirst = body[0] & 2 != 0
                case 21, 24:
                    guard let settings = MacStream(Int(body[0]), Int(body[1]), number(2)) else {
                        self.disconnect(); return
                    }
                    self.resetMotion()
                    self.adaptiveMac = kind == 24 ? MacAdaptation(ceiling: settings, nativeFirst: self.nativeFirst) : nil
                    self.apply(settings)
                case 22:
                    guard body == [1] else { self.disconnect(); return }
                    self.resetMotion()
                    self.adaptiveMac = MacAdaptation()
                    self.apply(.standard)
                case 23:
                    let n = number(0)
                    guard (5...32773).contains(n) else { self.disconnect(); return }
                    self.read(n) { bytes in
                        self.exchange.receive(Data(bytes))
                        self.next()
                    }
                    return
                case 1, 20:
                    guard self.canInput else { break }
                    let mask = Int(body[4] & 3), modifiers = body[4] >> 2
                    guard mask <= 2, modifiers <= 15, modifiers == 0 || (self.fromMac && self.modern) else { self.disconnect(); return }
                    let click = self.lastButton == 1 && mask == 0
                    let hit = click && !self.fromMac && self.features && self.video ? self.desktop.editorHit() : nil
                    self.interacted()
                    self.desktop.pointer(x: Double(number(0))/65535, y: Double(number(2))/65535, buttons: mask, modifiers: modifiers)
                    if click && !self.fromMac { self.checkFocus(hit, click: kind == 20 ? number(5) : 0) }
                    self.lastButton = mask
                case 2:
                    guard self.canInput else { break }
                    self.interacted()
                    self.lastScroll = ProcessInfo.processInfo.systemUptime
                    self.desktop.scroll(dx: Int(Int16(truncatingIfNeeded: number(0))), dy: Int(Int16(truncatingIfNeeded: number(2))))
                case 3:
                    let size = number(0)
                    guard (1...8192).contains(size) else { self.disconnect(); return }
                    self.read(size) { value in
                        if self.canInput, let text = String(bytes: value, encoding: .utf8) {
                            self.interacted()
                            self.desktop.text(text)
                        }
                        self.next()
                    }
                    return
                case 4:
                    if self.fromMac && body[0] > 127 { self.disconnect(); return }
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
                    else if self.canInput && [36,48,51,53,123,124,125,126].contains(body[0]) {
                        self.interacted()
                        self.desktop.key(Int(body[0]))
                    }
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
                    // Mac 专用的切换动作。松开和取消不依赖当前画面或输入焦点。
                    if self.modern && body[0] == 55 {
                        let action = body[1]
                        if action == 0 || action == 8 || (self.canInput && self.lastButton == 0) {
                            self.interacted()
                            self.desktop.switchApplication(action)
                        }
                    } else if self.canInput && body[0] < 128 && body[1] <= 15 {
                        self.interacted()
                        self.desktop.shortcut(key: body[0], flags: body[1])
                    }
                case 14: self.setSound(body[0] == 1)
                case 15:
                    // 0.6 客户端需要先设置画质。此时的特定 ping 用来协商扩展，旧主机会原样回显。
                    if self.fromMac, !self.modern, !self.video, body.prefix(3) == [80,68,55], body[3] <= 1 {
                        self.modern = true
                        self.waitingForSource = body[3] == 1
                        self.exchange.output = { [weak self] packet in self?.send(packet) }
                        self.updateAccess()
                    } else if self.modern, self.pairedSession, !self.video, body == [80,68,56,1] {
                        self.supportsPreview = true
                        self.send(Data([28]))
                    } else if self.modern, !self.video, body.prefix(3) == [80,68,57], body[3] < 4 {
                        self.videoOptions = true
                        self.desktop.preferHEVC = body[3] & 1 != 0
                        self.nativeFirst = body[3] & 2 != 0
                        self.send(Data([32]))
                    } else { self.send(Data([14] + body)) }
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

    private func reportSession() { changed?(false) }

    var summary: String {
        let state = waitingForSource ? "等待选择画面" : !video ? "仅键鼠" : sourceLost ? "请重新选择画面" : "正在共享画面" + (sentCodec.map { " · " + $0 } ?? "")
        return (fromMac ? "Mac · " : "手机 · ") + state + (sound == nil ? "" : " · 系统声音")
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
            self.listedDisplays = Set(sources.filter { $0.0 == 1 }.map { $0.1 })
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
        stopPreview()
        if waitingForSource { setVideo(true) }
        // 切换期间不接受旧画面的坐标。只有手机解码新来源的第一帧并确认后才解锁输入。
        desktop.switchApplication(8)
        switching = true
        latest = nil
        lastButton = 0
        focusCheck?.cancel()
        lastFocus = false
        desktop.chooseSource(kind: kind, id: id) { [weak self, weak c = client] ok in
            guard let self, let c, self.client === c else { return }
            self.switching = false
            if ok {
                self.mainSource = kind == 0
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
        desktop.configureVideo(h264: h264, adaptive: automatic, saver: saver) { [weak self, weak c = client] au, w, h, key, hevc in
            guard let self, let c, self.client === c, self.video, self.h264, !self.switching,
                  !self.waitingForSource, !self.sourceLost,
                  self.frameWindow.canSend(outstanding: self.sentFrames.count,
                                           queued: self.pacer?.remaining ?? 0, mbps: self.pacer?.mbps ?? 0, bytes: au.count),
                  (1...6 * 1024 * 1024).contains(au.count) else { return false }
            self.latest = nil
            self.sendFrame(au, header: [hevc ? 31 : 20] + bytes(w) + bytes(h) + [key ? 1 : 0], size: "\(w)×\(h)")
            return true
        }
    }

    private func sendFrame(_ data: Data, header: [UInt8], size: String? = nil) {
        let codec = header.first == 31 ? "HEVC" : header.first == 20 ? "H.264" : "JPEG"
        if sentCodec != codec {
            sentCodec = codec
            videoLog.notice("Sending \(codec, privacy: .public)")
            reportSession()
        }
        sentFrames.append((ProcessInfo.processInfo.systemUptime, data.count))
        if frameGate == .waitingForFrame { frameGate = .waitingForAck }
        var packet = Data(header + bytes(data.count >> 16) + bytes(data.count & 65535))
        packet.append(data)
        let dimensions: String
        if let size {
            dimensions = size
        } else if let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                  let w = info[kCGImagePropertyPixelWidth as String] as? Int,
                  let h = info[kCGImagePropertyPixelHeight as String] as? Int {
            dimensions = "\(w)×\(h)"
        } else { dimensions = "—" }
        // 等最后一个分片交给网络栈，避免将还在限速队列的帧算成已发送。
        send(packet) { [weak self, weak c = client, count = data.count] in
            guard let self, let c, self.client === c, self.video else { return }
            self.meter.sent += 1
            self.meter.bytes += count
            self.meter.dimensions = dimensions
        }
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
        if !enabled { other?.desktop.resumeInteraction() }
        meter = StreamMeter()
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
            self.stopPreview()
            self.sourceLost = true
            self.frameGate = .open
            self.latest = nil
            if self.sound != nil { self.setSound(false) }
            if self.modern { self.send(Data([27])) }
            self.notice("画面不可用，请重新选择窗口或屏幕。" + message)
            self.reportSession()
        })
        if hd == true { setHD(true, report: false) }
        configureVideo()
    }

    private func disconnect(finalPacket: Data? = nil) {
        stopPreview()
        supportsPreview = false
        videoOptions = false
        desktop.preferHEVC = false
        nativeFirst = false
        listedDisplays.removeAll()
        mainSource = true
        let wasPaired = active
        let old = client
        modern = false
        resetMotion()
        adaptiveMac = nil
        if fromMac {
            exchange.disconnect()
            allowSystemSound = false
        }
        pacer = nil
        desktop.macStream = nil
        client = nil
        if let old, wasPaired, !fromMac, let finalPacket {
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
        lastInput = -.infinity
        other?.desktop.resumeInteraction()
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
        }
        if wasPaired || blocked { changed?(false) }
    }

    func stop(_ reason: String?) {
        if active, extended, let reason { endSession(reason) }
        else { disconnect() }
        attempts = 0
        pin = ""
    }
}

// A single FIFO for the Mac viewer. Control messages cannot split a video packet.
// A stalled path earns no backlog credit. At most one 10 ms slice is outstanding.
final class MacPacer {
    private let connection: NWConnection
    private let failed: () -> Void
    var writable: (() -> Void)?
    var mbps: Int
    private var pending: [(Data, (() -> Void)?)] = []
    private var offset = 0
    var remaining: Int { max(0, size - offset) }
    private var size = 0
    private var deadline = 0.0

    init(_ connection: NWConnection, mbps: Int, failed: @escaping () -> Void) {
        self.connection = connection
        self.mbps = mbps
        self.failed = failed
    }

    func enqueue(_ data: Data, _ done: (() -> Void)?) {
        guard pending.count < 128, size + data.count < 13 * 1024 * 1024 else { failed(); return }
        pending.append((data,done))
        size += data.count
        if pending.count == 1 { pump() }
    }

    private func pump() {
        guard let (data,done) = pending.first else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if deadline > now {
            DispatchQueue.main.asyncAfter(deadline: .now() + (deadline - now)) { [weak self] in self?.pump() }
            return
        }
        let n = min(data.count - offset, mbps * 1250)
        deadline = max(now - 0.002, deadline) + Double(n) / Double(mbps * 125000)
        let slice = data.subdata(in: offset..<(offset + n))
        let before = remaining
        let threshold = MacFrameWindow.queueThreshold(mbps)
        offset += n
        let resume = (before > 2 * threshold && remaining <= 2 * threshold) ||
                     (before > threshold && remaining <= threshold)
        connection.send(content: slice, completion: .contentProcessed { [weak self] err in
            guard let self else { return }
            if err != nil { self.failed(); return }
            if self.offset == data.count {
                self.size -= data.count
                self.pending.removeFirst()
                self.offset = 0
                done?()
            }
            self.pump()
            // 等分片写完再唤醒，避免为等 ACK 多停一个往返。
            if resume || self.pending.isEmpty { self.writable?() }
        })
    }
}
