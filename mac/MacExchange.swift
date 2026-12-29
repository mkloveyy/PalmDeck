import AppKit
import ImageIO

// 每个会话最多一个传输。只传文件名，保存位置由接收者选择，逐块确认，断线即清除临时文件。
final class MacExchange: ObservableObject {
    private enum Op: UInt8 { case pull = 1, text, png, file, ready, chunk, done, cancel, sync, autoText, autoPNG }
    private let host: Bool
    var board: () -> NSPasteboard
    private var panel: NSSavePanel?
    private var id = Data()
    private var kind: Op?
    private var sending = false
    private var content = Data()
    private var handle: FileHandle?
    private var temporary: URL?
    private var destination: URL?
    private var size = 0, offset = 0
    private var expiry: DispatchWorkItem?
    var output: ((Data) -> Void)?
    var chooseDestination: ((String, @escaping (URL?) -> Void) -> Void)?
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published var permissions: UInt8 = 0 {
        didSet {
            if permissions & 8 == 0 { setSync(false) }
            if busy && !automatic && (oldValue & ~permissions) & (kind == .file ? 2 : 1) != 0 { cancel() }
        }
    }

    @Published private(set) var syncing = false
    private var automatic = false
    private var revision = 0
    private var timer: Timer?
    private var pendingPaste: (() -> Void)?

    func cancelPaste() { pendingPaste = nil }

    // 快速复制后立即粘贴，等远端确认本次写入。焦点变更、其他操作或传输失败均取消。
    func paste(_ send: @escaping () -> Void) {
        guard syncing else { send(); return }
        let current = board().changeCount
        let changed = current != revision
        pollClipboard()
        guard current == revision else { return }
        guard automatic && sending else {
            if !changed { send() }
            return
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        pendingPaste = { [weak self] in
            guard let self, syncing, board().changeCount == current,
                  ProcessInfo.processInfo.systemUptime < deadline else { return }
            send()
        }
    }

    // 两端都同意才开始观察。起点只记版本，不读取连接前的内容。
    func setSync(_ enabled: Bool) {
        let on = enabled && permissions & 8 != 0 && output != nil
        guard on != syncing else { return }
        if automatic { cancel("同步已暂停") }
        timer?.invalidate()
        timer = nil
        syncing = on
        if on {
            revision = board().changeCount
            let poll = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.pollClipboard() }
            timer = poll
            RunLoop.main.add(poll, forMode: .common)
        }
        if !host && permissions & 8 != 0 { emit(.sync, Data([on ? 1 : 0]), token: Data(count: 4)) }
    }

    deinit { timer?.invalidate() }

    func pollClipboard() {
        guard syncing, !busy, output != nil else { return }
        let current = board().changeCount
        guard current != revision else { return }
        revision = current
        automatic = true
        start()
        offerClipboard()
    }

    init(host: Bool, board: @escaping () -> NSPasteboard = { .general }) {
        self.host = host
        self.board = board
    }

    private func emit(_ op: Op, _ body: Data = Data(), token: Data? = nil) {
        let n = body.count + 5
        let packet = Data([host ? 26 : 23, UInt8(n >> 8), UInt8(n & 255), op.rawValue])
        output?(packet + (token ?? id) + body)
    }

    private func renew() {
        expiry?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.cancel("传输超时") }
        expiry = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: task)
    }

    private func start(_ token: Data? = nil) {
        id = token ?? Data((0..<4).map { _ in UInt8.random(in: 0...255) })
        busy = true
        status = "等待对方确认…"
        renew()
    }

    private func finish(_ message: String) {
        pendingPaste = nil
        expiry?.cancel()
        expiry = nil
        id = Data()
        panel?.cancel(nil)
        panel = nil
        try? handle?.close()
        handle = nil
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
        destination = nil
        content = Data()
        kind = nil
        automatic = false
        offset = 0
        size = 0
        sending = false
        busy = false
        status = message
    }

    func cancel(_ message: String = "已取消传输") {
        if busy && (!automatic || kind != nil) { emit(.cancel) }
        finish(message)
    }

    func disconnect() {
        output = nil
        setSync(false)
        finish("")
        permissions = 0
    }

    func pull() {
        guard !host, !busy, permissions & 1 != 0 else { return }
        start()
        emit(.pull)
    }

    private static func image(_ data: Data, pngOnly: Bool) -> Data? {
        guard data.count <= 32 << 20, let src = CGImageSourceCreateWithData(data as CFData, nil),
              !pngOnly || CGImageSourceGetType(src) as String? == "public.png",
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(w), (1...8192).contains(h), w*h <= 16_777_216,
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    func push() {
        guard !host, !busy, permissions & 1 != 0 else { return }
        start()
        offerClipboard()
    }

    private func offerClipboard() {
        let pb = board(), revision = pb.changeCount
        let privateTypes = ["org.nspasteboard.ConcealedType","org.nspasteboard.TransientType","org.nspasteboard.AutoGeneratedType",
                            "com.agilebits.onepassword","com.apple.pasteboard.promised-file-url","NSFilenamesPboardType"]
        guard !automatic || revision == self.revision,
              let types = pb.types, !types.contains(.fileURL), !types.contains(where: { privateTypes.contains($0.rawValue) })
        else { cancel("剪贴板为空、含文件或已标为私密"); return }
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff), let png = Self.image(data, pngOnly: false) {
            content = png
            kind = .png
        } else if let text = pb.string(forType: .string) {
            if automatic && (text.contains("PRIVATE KEY-----") || text.hasPrefix("Bearer ")) {
                cancel("已跳过疑似密钥"); return
            }
            content = Data(text.utf8)
            kind = .text
        }
        guard pb.changeCount == revision, (1...8 << 20).contains(content.count), let kind else {
            cancel("请复制文字或图片，最大 8 MB"); return
        }
        offer(kind, bytes: content.count)
    }

    private func offer(_ type: Op, bytes: Int, name: String = "") {
        kind = type
        sending = true
        size = bytes
        var count = UInt32(bytes).bigEndian
        let op: Op = automatic ? (type == .text ? .autoText : .autoPNG) : type
        emit(op, withUnsafeBytes(of: &count) { Data($0) } + Data(name.utf8))
    }

    private static func valid(_ name: String) -> Bool {
        (1...255).contains(name.utf8.count) && !name.hasPrefix(".") && !name.contains("/") && !name.contains(":")
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    func sendFile(_ url: URL) {
        guard !busy, permissions & 2 != 0 else { return }
        guard url.isFileURL, Self.valid(url.lastPathComponent),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true,
              let n = info.fileSize, (1...512 << 20).contains(n), let file = try? FileHandle(forReadingFrom: url)
        else { status = "请选择单个非空普通文件，最大 512 MB"; return }
        start()
        handle = file
        offer(.file, bytes: n, name: url.lastPathComponent)
    }

    private func acceptFile(_ name: String) {
        status = "请选择保存位置"
        let accept: (URL?) -> Void = { [weak self, token = id] url in
            guard let self, self.id == token else { return }
            self.panel = nil
            guard let url, url.isFileURL, !FileManager.default.fileExists(atPath: url.path) else {
                self.cancel("未接收文件，不能覆盖已有文件"); return
            }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try Data().write(to: tmp, options: .withoutOverwriting)
                self.temporary = tmp
                self.handle = try FileHandle(forWritingTo: tmp)
                self.destination = url
                self.emit(.ready)
            } catch { self.cancel("无法准备接收文件") }
        }
        if let chooseDestination { chooseDestination(name, accept); return }
        let dialog = NSSavePanel()
        panel = dialog
        dialog.nameFieldStringValue = name
        dialog.message = "PalmDeck 收到文件 · \(name)（\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))）\n请仅接收信任的文件，并选择新文件名。"
        dialog.begin { [weak dialog] result in accept(result == .OK ? dialog?.url : nil) }
    }

    func receive(_ packet: Data) {
        guard (5...32773).contains(packet.count), let op = Op(rawValue: packet.first!) else { return }
        let token = Data(packet.dropFirst().prefix(4)), body = Data(packet.dropFirst(5))
        if op == .sync {
            guard host, permissions & 8 != 0, body == Data([0]) || body == Data([1]) else { return }
            setSync(body.first == 1)
            return
        }
        if op == .pull {
            guard host, !busy, permissions & 1 != 0 else { emit(.cancel, token: token); return }
            start(token)
            offerClipboard()
            return
        }
        let auto = op == .autoText || op == .autoPNG
        if auto || op == .file || op == .text || op == .png {
            let file = op == .file
            let requested = !host && busy && id == token && kind == nil
            let allowed: Bool
            if auto { allowed = syncing && !busy && board().changeCount == revision }
            else if file { allowed = !busy && permissions & 2 != 0 }
            else { allowed = permissions & 1 != 0 && ((host && !busy) || requested) }
            guard allowed, body.count >= 4 else { emit(.cancel, token: token); return }
            start(token)
            automatic = auto
            kind = auto ? (op == .autoText ? .text : .png) : op
            size = body.prefix(4).reduce(0) { $0 * 256 + Int($1) }
            guard size > 0, size <= (file ? 512 : 8) << 20 else { cancel("内容过大"); return }
            if file {
                guard let name = String(data: body.dropFirst(4), encoding: .utf8), Self.valid(name)
                else { cancel("无效文件名"); return }
                acceptFile(name)
            } else { emit(.ready) }
            return
        }
        guard busy, token == id else { return }
        if op == .cancel { finish("对方取消或内容不可用"); return }
        guard let kind else { cancel(); return }
        renew()
        do {
            if sending {
                if op == .done && offset == size {
                    let paste = pendingPaste
                    finish(kind == .file ? "文件已送达" : "已发送到远程剪贴板")
                    paste?()
                    return
                }
                guard op == .ready, offset < size else { cancel(); return }
                let n = min(32768, size - offset)
                let data = try handle?.read(upToCount: n) ?? content.dropFirst(offset).prefix(n)
                guard data.count == n else { cancel("文件已变化"); return }
                offset += n
                status = "正在发送 \(offset * 100 / size)%"
                emit(.chunk, data)
                return
            }
            guard op == .chunk, !body.isEmpty, body.count <= size-offset else { cancel(); return }
            if kind == .file {
                guard let handle else { cancel(); return }
                try handle.write(contentsOf: body)
            } else { content.append(body) }
            offset += body.count
            status = "正在接收 \(offset * 100 / size)%"
            if offset < size { emit(.ready); return }
            if kind == .file {
                guard let temporary, let destination else { cancel(); return }
                try handle?.close()
                handle = nil
                try FileManager.default.moveItem(at: temporary, to: destination)
                self.temporary = nil
            } else {
                let pb = board()
                guard !automatic || (syncing && revision == pb.changeCount) else {
                    cancel("已保留较新的本机剪贴板"); return
                }
                if kind == .text, let text = String(data: content, encoding: .utf8) {
                    pb.clearContents()
                    guard pb.setString(text, forType: .string) else { cancel(); return }
                } else if kind == .png, let png = Self.image(content, pngOnly: true) {
                    pb.clearContents()
                    guard pb.setData(png, forType: .png) else { cancel(); return }
                } else { cancel("剪贴板格式错误"); return }
                if syncing { revision = pb.changeCount }
            }
            emit(.done)
            finish(kind == .file ? "已保存文件" : "已写入本机剪贴板")
        } catch { cancel("文件读写失败，未完成传输") }
    }
}
