import AppKit
import Carbon.HIToolbox

// 遮罩单独运行，不接管输入，不保存状态。收到主机的许可后才把预备小窗扩到整屏。
enum CurtainPanel {
    static let argument = "--privacy-curtain"
    static func run(frames: [CGRect]) -> Never {
        let app = NSApplication.shared
        // 从 .app 启动时 .prohibited 会隐藏预备窗口，采集端无法按进程找到它。
        guard app.setActivationPolicy(.accessory) else { exit(1) }
        let panels = frames.map { frame -> NSPanel in
            let seed = CGRect(x: frame.midX, y: frame.midY, width: 4, height: 4)
            let panel = NSPanel(contentRect: seed, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.backgroundColor = .black
            panel.isOpaque = true
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            return panel
        }
        guard !panels.isEmpty else { exit(1) }
        DispatchQueue.main.async {
            panels.forEach { $0.orderFrontRegardless() }
            print("ready")
            fflush(stdout)
            DispatchQueue.global(qos: .userInitiated).async {
                var shown = false
                while true {
                    var fd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                    var command: UInt8 = 0
                    // 主机退出、主线程停顿或管道关闭，独立结束遮罩。队列不依赖 AppKit。
                    guard poll(&fd, 1, 2500) > 0, read(STDIN_FILENO, &command, 1) == 1,
                          command == 1 || command == 2 else { _exit(0) }
                    let expand = command == 2 && !shown
                    let pulse = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async {
                        if expand {
                            for (panel, frame) in zip(panels, frames) {
                                panel.setFrame(frame, display: true)
                                guard panel.isVisible && panel.frame == frame else { _exit(1) }
                            }
                            print("shown")
                            fflush(stdout)
                        }
                        pulse.signal()
                    }
                    guard pulse.wait(timeout: .now() + 2) == .success else { _exit(1) }
                    if expand { shown = true }
                }
            }
        }
        app.run()
        exit(0)
    }
}

final class PrivacyCurtain {
    enum Phase { case off, preparing, visible, locking }
    private(set) var phase = Phase.off
    var changed: ((String?) -> Void)?
    var prepare: ((pid_t, @escaping (Bool) -> Void) -> Void)?
    var cleared: (() -> Void)?
    var localExit: (() -> Void)?
    private var child: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var timer: Timer?
    private var deadline = 0.0
    private var monitors: [Any] = []
    private var armed = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    static var locked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    func begin() {
        guard phase == .off, let executable = Bundle.main.executableURL else { return }
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !Self.locked else {
            changed?("请先解锁 Mac 并允许 PalmDeck 使用辅助功能。")
            return
        }
        let task = Process(), commands = Pipe(), replies = Pipe()
        task.executableURL = executable
        task.arguments = [CurtainPanel.argument]
        task.standardInput = commands
        task.standardOutput = replies
        let writer = commands.fileHandleForWriting, reader = replies.fileHandleForReading
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0,
              fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else {
            changed?("无法建立黑屏控制通道。"); return
        }
        do { try task.run() } catch { changed?("无法启动黑屏窗口。"); return }
        child = task
        input = writer
        output = reader
        phase = .preparing
        deadline = now + 6
        changed?(nil)
        let loop = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        timer = loop
        RunLoop.main.add(loop, forMode: .common)
        tick()
    }

    private func tick() {
        guard let child, let input, let output else { return }
        if Self.locked { finish(nil); return }
        if phase == .locking && now >= deadline {
            finish("未确认系统锁屏。为避免本机无法使用，已撤下遮罩，请立即检查 Mac。")
            return
        }
        if !child.isRunning || (phase == .preparing && now >= deadline) {
            fail()
            return
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let count = read(output.fileDescriptor, &bytes, bytes.count)
        if count > 0 && phase == .preparing {
            let reply = String(decoding: bytes.prefix(count), as: UTF8.self)
            if reply == "ready\n" {
                prepare?(child.processIdentifier) { [weak self, weak child] ok in
                    guard let self, let child, self.child === child, self.phase == .preparing else { return }
                    guard ok else { self.finish("未能从远程画面中排除黑屏窗口，请等画面稳定后重试。"); return }
                    guard self.watchEscape() else { self.finish("无法监听本机 Esc，未开启黑屏。请检查辅助功能权限。"); return }
                    self.armed = true
                }
            } else if reply == "shown\n" && armed {
                phase = .visible
                changed?(nil)
            } else { fail(); return }
        }
        guard self.child === child else { return }
        var command: UInt8 = armed ? 2 : 1
        if write(input.fileDescriptor, &command, 1) != 1 { fail() }
    }

    // 只观察 Esc，不吞掉本机按键。远程发出的 Esc 留给目标应用。
    static func localEscape(_ event: NSEvent) -> Bool {
        guard event.keyCode == kVK_Escape, let cg = event.cgEvent else { return false }
        return cg.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid())
    }

    private func watchEscape() -> Bool {
        let check: (NSEvent) -> Void = { [weak self] event in
            guard Self.localEscape(event) else { return }
            self?.end()
            self?.localExit?()
        }
        guard let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: check) else { return false }
        monitors.append(global)
        guard let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { check($0); return $0 }) else { return false }
        monitors.append(local)
        return true
    }

    func end() {
        guard phase == .visible || phase == .preparing else { return }
        guard armed, !Self.locked else { finish(nil); return }
        phase = .locking
        deadline = now + 3
        changed?(nil)
        Self.requestLock()
    }

    private static func requestLock() {
        guard CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: false) else { return }
        for event in [down, up] {
            event.flags = [.maskControl, .maskCommand]
            event.post(tap: .cghidEventTap)
        }
    }

    private func fail() {
        if armed && phase != .locking { Self.requestLock() }
        finish(armed ? "黑屏意外结束，请确认 Mac 已锁屏。" : "黑屏窗口未能启动或未及时响应，请重试。")
    }

    private func finish(_ reason: String?) {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        try? input?.close()
        try? output?.close()
        if let child, child.isRunning { child.terminate() }
        child = nil
        input = nil
        output = nil
        armed = false
        phase = .off
        cleared?()
        changed?(reason)
    }
}
