import Foundation

// 只链接 Host 与模拟服务。权限查询返回测试值，不触碰系统授权或真实桌面。
func CGPreflightScreenCaptureAccess() -> Bool { true }
func AXIsProcessTrusted() -> Bool { true }

final class Server {
    var trusted = false
    var running = false
    var status: ((String, String?, Bool) -> Void)?
    init(defaults: UserDefaults) {}
    func start(local: String? = nil, peer: String? = nil) { running = true }
    func stop(_ message: String = "") {
        running = false
        status?(message, nil, false)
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
        precondition(host.active)
        let nextLaunch = Host(defaults: defaults)
        precondition(nextLaunch.macIP == host.macIP && nextLaunch.phoneIP == host.phoneIP)
        server.status?("等待配对", nil, false)
        precondition(!host.keepAwake, "未记住设备不应阻止睡眠")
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
        print("首次设置、重启保留地址和防睡眠状态测试通过")
    }
}
