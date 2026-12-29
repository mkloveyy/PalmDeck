import Foundation
import Combine
import CoreGraphics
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

final class ViewerLink: ObservableObject {
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    @Published private(set) var live = false
    @Published private(set) var stats = "等待首帧"
    @Published private(set) var paired = false
    @Published private(set) var applied: MacStream?
    @Published var quality = MacStream.office
    private(set) var lastImage: CGImage?
    var frame: ((CGImage) -> Void)?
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

    init(key: @escaping (String,Bool) -> P256.Signing.PrivateKey? = ViewerKey.load) {
        keyForHost = key
    }

    func connect(host: String, local: String, code: String, remember: Bool, port: UInt16 = 48271) {
        guard connection == nil, let remote = IPv4Address(host), let address = IPv4Address(local),
              let service = NWEndpoint.Port(rawValue: port) else { return }
        let saved = code.isEmpty ? keyForHost(host, false) : nil
        guard saved != nil || (code.utf8.count == 8 && code.utf8.allSatisfy({ (48...57).contains($0) })) else {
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
            case .failed, .cancelled: self.close("连接中断，请检查主机和 Tailscale。")
            default: break
            }
        }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak c] in
            if let self, let c, self.connection === c, !self.live { self.close("连接超时，请确认主机已允许这台 Mac。") }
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
                    accepted(host, resumed: true, remember: false)
                }
            } else if response.first == 1 && key == nil {
                begin(host, resumed: false, remember: remember)
            } else { close("配对未通过，请检查主机上的配对码或重新配对。") }
        }
    }

    private func accepted(_ host: String, resumed: Bool, remember: Bool) {
        read(1) { [self] data in
            guard data.first == 1 else { close("授权无效，请重新输入配对码。"); return }
            begin(host, resumed: resumed, remember: remember)
        }
    }

    private func begin(_ host: String, resumed: Bool, remember: Bool) {
        read(4) { [self] _ in
            paired = resumed
            message = ""
            if remember {
                if let der = keyForHost(host, true)?.publicKey.derRepresentation {
                    send([9,0,UInt8(der.count)] + der)
                } else { message = "无法保存钥匙串，本次为临时连接。" }
            }
            send(quality.packet)
            lastTick = now
            let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            timer = ticker
            RunLoop.main.add(ticker, forMode: .common)
            next()
        }
    }

    private func tick() {
        let t = now
        if t - lastRx > 16 { close("主机响应超时。"); return }
        let elapsed = max(0.01, t - lastTick)
        stats = String(format: "%@   ·   %.1f Mbps   ·   %.0f fps   ·   RTT %@ ms   ·   %.1f MB",
                       codec, Double(received - previous) * 8e-6 / elapsed, Double(frames) / elapsed,
                       latency, Double(received) / 1e6)
        previous = received
        frames = 0
        lastTick = t
        ping = UInt32(truncatingIfNeeded: Int64(t * 1000))
        var value = ping.bigEndian
        send([15] + withUnsafeBytes(of: &value) { Array($0) })
    }

    func close(_ reason: String = "已断开，主机上的应用继续运行。") {
        timer?.invalidate()
        timer = nil
        connection?.cancel()
        connection = nil
        busy = false
        live = false
        paired = false
        applied = nil
        lastImage = nil
        frame = nil
        message = reason
    }

    func send(_ bytes: [UInt8]) {
        guard let c = connection else { return }
        guard pending < 512 else { close("输入队列拥塞，已停止控制。"); return }
        pending += 1
        c.send(content: Data(bytes), completion: .contentProcessed { [weak self, weak c] error in
            guard let self, let c, self.connection === c else { return }
            self.pending -= 1
            if error != nil { self.close("发送失败，请重新连接。") }
        })
    }

    private func read(_ n: Int, then: @escaping (Data) -> Void) {
        guard let c = connection else { return }
        c.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self, weak c] bytes,_,_,err in
            guard let self, let c, self.connection === c else { return }
            guard err == nil, let bytes, bytes.count == n else {
                self.close(self.live ? "主机已断开连接。" : "未能连接，请检查地址、版本和主机是否已有会话。"); return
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
                    read(n) { [self] text in close(String(decoding: text, as: UTF8.self)) }
                }
            case 7:
                read(1) { [self] data in
                    paired = data.first == 1
                    if !paired { message = "未保存配对，下次需要重新输入。" }
                    next()
                }
            case 14:
                read(4) { [self] data in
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
                    applied = cfg
                    live = true
                    next()
                }
            default: close("协议不兼容，请确认两端均已升级到 0.6.0。")
            }
        }
    }

    private func decode(_ data: Data, _ avc: Bool, _ w: Int, _ h: Int) {
        let decoder = self.decoder
        decoding.async { [weak self, weak c = connection] in
            let image = avc ? decoder.decode(data, width: w, height: h) : MacDecoder.jpeg(data)
            let label = avc ? (decoder.hardware ? "H.264 硬解" : "H.264 软解") : "JPEG"
            DispatchQueue.main.async {
                guard let self, let c, self.connection === c else { return }
                if let image {
                    self.codec = "\(label)  \(image.width)×\(image.height)"
                    self.frames += 1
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
