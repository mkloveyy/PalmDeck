import Foundation
import CoreGraphics

// 只记录协议层收到的事件，不链接真实桌面实现。
var events: [String] = []
enum ClipboardBridge {
    private static var value = "来自 Mac 📎"
    static func read() -> String? {
        events.append("read")
        return value
    }
    static func write(_ text: String) -> Bool {
        events.append("write")
        value = text
        return true
    }
}

struct EditorHit { let action: UInt8 }

final class SystemSound {
    private var active = false
    private static var starts = 0
    func start(onPacket: @escaping (Data) -> Void, onError: @escaping (String) -> Void) {
        events.append("audio on")
        active = true
        onPacket(Data([0x11, 0x22, 0x33, 0x44]))
        // 第三次播放时模拟 Mac 用户在会话中撤销声音授权。
        Self.starts += 1
        if Self.starts == 3 { server.allowSystemSound = false }
    }
    func stop() {
        if active { events.append("audio off") }
        active = false
    }
}

final class Desktop {
    static var testAVC: Data?
    var preferHEVC = false
    var macStream: MacStream?
    var previewOnly = false
    var prepareLimit: (() -> Int)?
    var idleViewer: (() -> Bool)?
    func resumeInteraction() {}
    func drain() {}
    var onCapture: ((Double,Double,Bool) -> Void)?
    var onEncoded: ((TimeInterval) -> Void)?
    private var frame: ((Data) -> Void)?
    private var avc: ((Data, Int, Int, Bool, Bool) -> Bool)?
    private var pending = false
    private var waitingForSource = false
    private var pressed: EditorHit?
    private let key = Data([0,0,0,1,0x65])
    private let delta = Data([0,0,0,1,0x41])
    private let picture = try! Data(contentsOf: URL(fileURLWithPath: "picture.jpg"))
    func start(waitForSource: Bool, onFrame: @escaping (Data) -> Void, onError: @escaping (String) -> Void) {
        frame = onFrame
        waitingForSource = waitForSource
        if waitForSource { events.append("prepare"); return }
        events.append("start")
        if macStream != nil && Self.testAVC != nil { return }
        onFrame(picture)
        onFrame(picture)
    }
    func setHD(_ enabled: Bool, completion: @escaping (Bool) -> Void) { completion(enabled) }
    func configureVideo(h264: Bool, adaptive: Bool, saver: Bool, onVideo: @escaping (Data, Int, Int, Bool, Bool) -> Bool) {
        if macStream != nil {
            if !h264 { avc = nil; frame?(picture + Data(count: max(0,250000 - picture.count))) }
            else if let packet = Self.testAVC, avc == nil {
                avc = onVideo
                if !waitingForSource {
                    onEncoded?(0.012)
                    precondition(onVideo(packet,640,360,true,false))
                }
            }
            return
        }
        if h264 && avc == nil {
            // 两个未确认帧占满发送窗口，第三个帧等 ACK 才重试。
            guard adaptive, onVideo(key,1920,1080,true,false), onVideo(delta,1920,1080,false,false),
                  !onVideo(delta,1920,1080,false,false) else { finish("自动画质或视频帧限流异常") }
            avc = onVideo
            pending = true
        } else if !h264 && avc != nil {
            avc = nil
            frame?(picture)
        }
    }
    func corruptFrame() -> Bool { avc?(Data([0,0,1]),640,360,false,preferHEVC) ?? false }
    func sendKey(_ packet: Data) -> Bool { avc?(packet,640,360,true,preferHEVC) ?? false }
    func acknowledgeFrame(elapsed: TimeInterval) {
        if pending {
            guard elapsed >= 0, avc?(delta,1920,1080,false,false) == true else { finish("未能根据 ACK 恢复传输") }
            pending = false
        }
    }
    func stop() {
        if frame != nil { events.append("stop") }
        frame = nil
        avc = nil
        pending = false
    }
    func videoSources(completion: @escaping ([(UInt8, UInt32, String)]) -> Void) {
        completion([(1, 101, "副屏"), (2, 0xf1234567, "备忘录 📝")])
    }
    func chooseSource(kind: UInt8, id: UInt32, completion: @escaping (Bool) -> Void) {
        let valid = (kind, id) == (1, 101) || (kind, id) == (2, 0xf1234567) || (kind, id) == (0, 0)
        if valid { events.append("source \(kind)") }
        completion(valid)
        if valid {
            if macStream != nil, let packet = Self.testAVC, let avc {
                precondition(avc(packet,640,360,true,false))
            } else if let avc {
                guard avc(key,1920,1080,true,false) else { finish("新来源首帧未送达") }
            } else { frame?(picture) }
        }
    }
    func resetSource() {}
    var switchingApps = false
    func switchApplication(_ action: UInt8) {
        if action & 1 != 0 || switchingApps { events.append("switch " + String(action)) }
        switchingApps = action & 1 != 0
    }
    func shortcut(key: UInt8, flags: UInt8) { events.append("shortcut \(key) \(flags)") }
    func focusPoint() -> CGPoint? { CGPoint(x: 0.27, y: 0.76) }
    func cursor() -> (Double, Double) { (0.33, 0.67) }
    func focusedEditor() -> Bool { events.append("focus"); return true }
    func editorHit() -> EditorHit? { pressed }
    func editorAction(_ hit: EditorHit?) -> UInt8? { hit?.action }
    func frontWindow() -> CGRect? { CGRect(x: 0.12, y: 0.21, width: 0.43, height: 0.56) }
    func pointer(x: Double, y: Double, buttons: Int, modifiers: UInt8) {
        if modifiers != 0 { events.append("modified \(buttons) \(modifiers)") }
        pressed = buttons == 1 ? EditorHit(action: x < 0.5 ? 2 : 3) : nil
        events.append("pointer \(Int((x*100).rounded())) \(Int((y*100).rounded())) \(buttons)")
    }
    func scroll(dx: Int, dy: Int) { events.append("scroll \(dx) \(dy)") }
    func text(_ value: String) { events.append("text \(value)") }
    func key(_ code: Int) { events.append("key \(code)") }
}

let suite = "dev.palmdeck.tests." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
let server = Server(local: "127.0.0.1", peer: "127.0.0.1",
                    port: UInt16(CommandLine.arguments[1])!, defaults: defaults)
var paired = false
var sessions = 0
var restarting = false
func finish(_ error: String? = nil) -> Never {
    defaults.removePersistentDomain(forName: suite)
    if let error { FileHandle.standardError.write(Data((error + "\n").utf8)) }
    exit(error == nil ? 0 : 1)
}
// 测试进程的独立控制管道模拟 Mac 上的按钮，手机协议没有停止监听或撤销授权的命令。
FileHandle.standardInput.readabilityHandler = { pipe in
    guard let command = pipe.availableData.first else { pipe.readabilityHandler = nil; return }
    DispatchQueue.main.async {
        restarting = true
        if command == 1 { server.forget() } else { server.stop() }
        guard !server.running, events.isEmpty || events.last == "stop" else { finish("停止后仍在共享") }
        guard Server(defaults: defaults).trusted == (command != 1) else { finish("停止或撤销后的配对状态不符") }
        // NWListener.cancel() 异步释放端口，模拟用户重新点击开启。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            restarting = false
            server.start()
        }
    }
}
server.status = { message, pin, active in
    if restarting { return }
    if active {
        if sessions == 1 && server.preferenceDevice == nil { finish("免码连接未识别配对偏好") }
        if sessions == 6 && server.preferenceDevice != nil { finish("临时配对码连接继承了保存的偏好") }
        paired = true
        return
    }
    guard let pin else { finish(message) }
    if paired {
        paired = false
        sessions += 1
        let expected: [String]
        switch sessions {
        case 1:
            expected = ["start", "pointer 21 80 1", "pointer 21 80 0", "pointer 72 80 1", "pointer 72 80 0",
                        "scroll -23 74", "text 你好，Mac 👋", "key 36", "stop",
                        "pointer 52 34 2", "pointer 52 34 0", "start", "stop"]
        case 2:
            expected = ["prepare", "source 2", "key 36", "stop"]
        case 3:
            expected = ["prepare", "source 1", "key 36", "stop"]
        case 4:
            expected = ["key 36", "start", "stop"]
        case 5:
            expected = ["start", "read", "write", "read", "audio on", "audio off", "audio on", "audio off", "stop",
                        "start", "audio on", "audio off", "source 1", "source 2",
                        "scroll 0 -20", "shortcut 8 1", "source 0", "stop"]
        case 8:
            expected = ["start", "pointer 21 80 1", "pointer 21 80 0", "focus", "stop"]
        case 9:
            expected = ["shortcut 8 1"]
        default:
            expected = ["start", "stop"]
        }
        guard events == expected else { finish("第 \(sessions) 次连接事件不符，实际为 \(events)") }
        events.removeAll()
        if sessions == 1 {
            // 旧版和新版共用这个偏好键。换一个服务实例读取，避免只验证内存状态。
            guard defaults.data(forKey: "trustedXiaomiPublicKey") != nil,
                  Server(defaults: defaults).trusted else { finish("重启后没有读到原配对") }
            server.allowSystemSound = true
        }
        if sessions == 4 || sessions == 5 { server.allowClipboard = true }
        if sessions == 5 { server.allowSystemSound = false }
        if sessions == 8 {
            server.inputOnly = true
            server.allowSystemSound = true // 仅键鼠模式优先，仍不允许录制声音。
        }
        if sessions == 9 { finish() }
    }
    FileHandle.standardOutput.write(Data((pin + "\n").utf8))
}
DispatchQueue.main.asyncAfter(deadline: .now() + 22) { finish("等待集成测试超时") }
server.start()
RunLoop.main.run()
