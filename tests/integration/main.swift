import Foundation
import CoreGraphics

// 只记录协议层收到的事件，不链接真实桌面实现。
var events: [String] = []
final class Desktop {
    func start(onFrame: @escaping (Data) -> Void, onError: @escaping (String) -> Void) {
        events.append("start")
        let picture = try! Data(contentsOf: URL(fileURLWithPath: "picture.jpg"))
        onFrame(picture)
        onFrame(picture)
    }
    func setHD(_ enabled: Bool, completion: @escaping (Bool) -> Void) { completion(enabled) }
    func stop() { events.append("stop") }
    func cursor() -> (Double, Double) { (0.33, 0.67) }
    func focusedEditor() -> Bool { events.append("focus"); return true }
    func frontWindow() -> CGRect? { CGRect(x: 0.12, y: 0.21, width: 0.43, height: 0.56) }
    func pointer(x: Double, y: Double, buttons: Int) {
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
server.status = { message, pin, active in
    if restarting { return }
    if active { paired = true; return }
    guard let pin else { finish(message) }
    if paired {
        paired = false
        sessions += 1
        let expected = sessions == 1
            ? ["start", "pointer 21 80 1", "pointer 21 80 0", "focus",
               "scroll -23 74", "text 你好，Mac 👋", "key 36", "stop",
               "pointer 52 34 2", "pointer 52 34 0", "start", "stop"]
            : ["start", "stop"]
        guard events == expected else { finish("第 \(sessions) 次连接事件不符，实际为 \(events)") }
        events.removeAll()
        if sessions == 1 {
            // 旧版和新版共用这个偏好键。换一个服务实例读取，避免只验证内存状态。
            guard defaults.data(forKey: "trustedXiaomiPublicKey") != nil,
                  Server(defaults: defaults).trusted else { finish("重启后没有读到原配对") }
        }
        if sessions == 2 {
            // 已完成一次免码连接，模拟在 Mac 上撤销授权后重新开启连接。
            restarting = true
            DispatchQueue.main.async {
                server.forget()
                guard !server.running else { finish("取消授权后仍在监听") }
                guard !Server(defaults: defaults).trusted else { finish("重启后仍保留已撤销配对") }
                // NWListener.cancel() 异步释放端口，模拟用户重新点击开启。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    restarting = false
                    server.start()
                }
            }
            return
        }
        if sessions == 3 { finish() }
    }
    FileHandle.standardOutput.write(Data((pin + "\n").utf8))
}
DispatchQueue.main.asyncAfter(deadline: .now() + 22) { finish("等待集成测试超时") }
server.start()
RunLoop.main.run()
