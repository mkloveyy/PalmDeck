import Foundation
import CoreGraphics
import Network
import CryptoKit
import Security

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
    private var lastReceived = Date()
    private var heartbeat: Timer?
    private var frames = 0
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
        stop("手机免码授权已取消，共享已停止。")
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
                    self.stop("请检查 Tailscale 连接和端口。\(err.localizedDescription)")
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
        if hello == Array("PDR100000000".utf8) {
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
                    self.accept(pairedByCode: false)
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

    private func accept(pairedByCode: Bool) {
        active = true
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
        setVideo(true)
        next()
    }

    private func register(_ der: [UInt8]) {
        guard canRegister, let key = try? P256.Signing.PublicKey(derRepresentation: der) else {
            send(Data([7, 0]))
            return
        }
        canRegister = false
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
            let sizes = [0, 5, 4, 2, 1, 1, 0, 0, 0, 2, 1]
            let kind = Int(tag[0])
            guard sizes.indices.contains(kind), kind != 0 else { self.disconnect(); return }
            if sizes[kind] == 0 {
                if kind == 7 {
                    self.frames = max(0, self.frames - 1)
                    self.flushFrame()
                }
                if kind == 8 { self.sendWindow() }
                self.next()
                return
            }
            self.read(sizes[kind]) { body in
                func number(_ i: Int) -> Int { Int(body[i]) * 256 + Int(body[i+1]) }
                switch kind {
                case 1:
                    let mask = Int(body[4])
                    guard mask <= 2 else { self.disconnect(); return }
                    self.desktop.pointer(x: Double(number(0))/65535, y: Double(number(2))/65535, buttons: mask)
                    if self.lastButton == 1 && mask == 0 { self.checkFocus() }
                    self.lastButton = mask
                case 2:
                    self.desktop.scroll(dx: Int(Int16(truncatingIfNeeded: number(0))), dy: Int(Int16(truncatingIfNeeded: number(2))))
                case 3:
                    let size = number(0)
                    guard (1...8192).contains(size) else { self.disconnect(); return }
                    self.read(size) { value in
                        if let text = String(bytes: value, encoding: .utf8) { self.desktop.text(text) }
                        self.next()
                    }
                    return
                case 4:
                    if body[0] == 255 { self.send(Data([5, 1])) }
                    else if body[0] == 254 { self.setHD(true) }
                    else if [36,48,51,53,123,124,125,126].contains(body[0]) { self.desktop.key(Int(body[0])) }
                case 5: self.setVideo(body[0] == 1)
                case 10:
                    if self.hd != nil { self.setHD(body[0] == 1) }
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

    private func checkFocus() {
        focusCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.active else { return }
            let focus = self.desktop.focusedEditor()
            if focus || self.lastFocus { self.send(Data([2, focus ? 1 : 0])) }
            self.lastFocus = focus
        }
        focusCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: check)
    }

    private func flushFrame() {
        guard frames < 2, let jpg = latest else { return }
        latest = nil
        frames += 1
        var packet = Data([1] + bytes(jpg.count >> 16) + bytes(jpg.count & 65535))
        packet.append(jpg)
        send(packet)
    }

    private func setHD(_ enabled: Bool, report: Bool = true) {
        hd = enabled
        guard video else { send(Data([8, enabled ? 1 : 0])); return }
        desktop.setHD(enabled) { [weak self, weak c = client] applied in
            guard let self, let c, self.client === c, self.video, self.hd == enabled else { return }
            self.hd = applied
            if report || enabled != applied { self.send(Data([8, applied ? 1 : 0])) }
        }
    }

    private func setVideo(_ enabled: Bool) {
        guard video != enabled else { return }
        video = enabled
        if !enabled {
            latest = nil
            desktop.stop()
            lastButton = 0
            status?("手机已连接，纯触控板模式", nil, true)
            return
        }
        status?("手机已连接，正在共享主屏幕", nil, true)
        desktop.start(onFrame: { [weak self, weak c = client] jpg in
            guard let self, let c, self.client === c, self.video,
                  !jpg.isEmpty, jpg.count <= 6 * 1024 * 1024 else { return }
            self.latest = jpg
            self.flushFrame()
        }, onError: { [weak self, weak c = client] message in
            guard let self, let c, self.client === c, self.video else { return }
            let error = Array(message.utf8.prefix(1024))
            self.send(Data([4] + bytes(error.count) + error)) { self.stop(message) }
        })
        if hd == true { setHD(true, report: false) }
    }

    private func disconnect() {
        let wasPaired = active
        let old = client
        client = nil
        old?.cancel()
        heartbeat?.invalidate()
        heartbeat = nil
        focusCheck?.cancel()
        focusCheck = nil
        lastFocus = false
        active = false
        canRegister = false
        video = false
        hd = nil
        lastButton = 0
        frames = 0
        latest = nil
        if wasPaired {
            desktop.stop()
            if running { waitForPhone() }
        } else if running && attempts >= 5 {
            stop("验证失败 5 次，请重新开启连接。")
        }
    }

    func stop(_ message: String = "已停止共享") {
        listener?.cancel()
        listener = nil
        disconnect()
        pin = ""
        status?(message, nil, false)
    }
}
