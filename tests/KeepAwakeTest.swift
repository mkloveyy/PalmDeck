import Foundation

// 只链接 Host 与模拟服务。权限查询返回测试值，不触碰系统授权或真实桌面。
private var screenGranted = true
private var controlGranted = true
private var captureChecks = 0
func CGPreflightScreenCaptureAccess() -> Bool { captureChecks += 1; return screenGranted }
func AXIsProcessTrusted() -> Bool { controlGranted }

final class Server {
    var trusted = false
    var running = false
    var inputOnly = false
    var allowSystemSound = false
    var status: ((String, String?, Bool) -> Void)?
    init(defaults: UserDefaults) {}
    func start(local: String? = nil, peer: String? = nil) { running = true }
    func stop(_ message: String = "") {
        running = false
        status?(message, nil, false)
    }
    func forget() {
        trusted = false
        stop()
    }
}

@main
struct KeepAwakeTest {
    static func main() {
        let suite = "dev.palmdeck.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(defaults.string(forKey: "macIP") == nil && defaults.string(forKey: "phoneIP") == nil)
        let host = Host(defaults: defaults)
        precondition(host.phoneIP.isEmpty)
        host.macIP = "100.100.10.1"
        for ip in ["100.64.0.0", "100.127.255.255"] { precondition(Host.validAddress(ip)) }
        for ip in ["", "100.63.255.255", "100.128.0.0", "127.0.0.1", "0.0.0.0", "100.65.1.256",
                   "100.064.0.1", "100.65.1", "100.65.1.1 ", "100.65.1.1%en0", "::1", "mac.local"] {
            precondition(!Host.validAddress(ip), "无效地址通过检查")
        }
        host.capture = true
        host.control = true
        precondition(!host.canStart)
        host.phoneIP = host.macIP
        precondition(!host.canStart)
        host.toggle()
        precondition(!host.active && defaults.string(forKey: "phoneIP") == nil)
        host.phoneIP = "100.100.10.2"
        precondition(host.canStart)
        let server = host.server
        host.toggle()
        precondition(host.active && !host.listening, "正在绑定端口不代表已经可以连接")
        precondition(!server.inputOnly && !server.allowSystemSound && !host.resumeOnWake)
        let nextLaunch = Host(defaults: defaults)
        precondition(nextLaunch.macIP == host.macIP && nextLaunch.phoneIP == host.phoneIP)
        server.status?("正在准备连接", "", false)
        precondition(!host.listening)
        server.status?("等待配对", "12345678", false)
        precondition(host.listening && !host.connected)
        precondition(!host.keepAwake, "未记住设备不应阻止睡眠")
        host.resumeOnWake = true
        host.willSleep()
        precondition(!host.pendingWake && !host.active, "未记住设备时不可自动恢复")
        host.toggle()
        server.trusted = true
        server.status?("首次配对", nil, true)
        precondition(host.keepAwake, "首次记住设备后应默认勾上")
        host.keepAwake = false
        for connected in [false, true, true] {
            server.status?("", nil, connected)
            precondition(!host.keepAwake, "断线、重连或切换模式应保留手动关闭")
        }
        server.stop()
        server.start()
        server.status?("等待连接", nil, false)
        precondition(host.keepAwake, "再次开启共享应恢复默认值")
        server.status?("已连接", nil, true)
        server.status?("等待连接", nil, false)
        precondition(host.keepAwake, "手机断开后仍应防止睡眠")
        server.stop("共享已停止")
        precondition(!host.keepAwake, "停止共享应解除防睡眠")
        host.allowSystemSound = true
        host.toggle()
        precondition(server.allowSystemSound)
        host.allowSystemSound = false
        precondition(!server.allowSystemSound, "应即时撤销系统声音")
        host.allowSystemSound = true
        server.status?("已连接", nil, true)
        host.willSleep()
        host.didWake()
        host.resumeIfReady(now: Date(), sessionReady: true, addressReady: true)
        precondition(!host.active && !host.pendingWake && !server.allowSystemSound, "未勾选时不可恢复")

        func suspendSharing() {
            host.toggle()
            server.status?("等待配对", "12345678", false)
            host.keepAwake = false
            host.resumeOnWake = true
            host.allowSystemSound = true
            host.willSleep()
            precondition(!host.active && host.pendingWake && !server.allowSystemSound)
            host.didWake()
        }
        suspendSharing()
        host.resumeIfReady(now: Date(), sessionReady: false, addressReady: true)
        host.resumeIfReady(now: Date(), sessionReady: true, addressReady: false)
        precondition(host.pendingWake && !host.active, "需等待当前会话及隧道就绪")
        host.resumeIfReady(now: Date(), sessionReady: true, addressReady: true)
        precondition(host.active && host.resumeOnWake && !host.keepAwake && !server.allowSystemSound)
        host.stop()
        suspendSharing()
        host.toggle()
        host.resumeIfReady(now: Date(), sessionReady: true, addressReady: true)
        precondition(!host.pendingWake && !host.active, "主动取消后不可重启共享")
        suspendSharing()
        host.resumeIfReady(now: .distantFuture, sessionReady: true, addressReady: true)
        precondition(!host.pendingWake && !host.active, "超时后不再恢复")
        suspendSharing()
        screenGranted = false
        host.refresh()
        host.resumeIfReady(now: Date(), sessionReady: true, addressReady: true)
        precondition(!host.pendingWake && !host.active, "权限失效后不恢复")
        screenGranted = true
        suspendSharing()
        host.forget()
        host.resumeIfReady(now: Date(), sessionReady: true, addressReady: true)
        precondition(!host.trusted && !host.active && !host.pendingWake)

        screenGranted = false
        host.refresh()
        precondition(!host.canStart)
        let priorChecks = captureChecks
        host.allowSystemSound = true
        host.inputOnly = true
        host.toggle()
        precondition(host.active && server.inputOnly && !server.allowSystemSound)
        host.refresh()
        precondition(host.active && captureChecks == priorChecks, "仅键鼠不依赖录屏权限")
        controlGranted = false
        host.refresh()
        precondition(!host.active && !host.canStart)
        print("地址与监听、仅键鼠、音频授权、防睡眠、唤醒和取消恢复测试通过")
    }
}
