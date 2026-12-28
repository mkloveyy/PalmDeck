import CoreGraphics
import Foundation
import IOKit.pwr_mgt

// 让 Desktop 看到模拟显示器，测试不会点亮、关闭或采集真实屏幕。
private var active: Set<CGDirectDisplayID> = []
private var asleep = true
private var requests = 0
private var releases = 0
func CGMainDisplayID() -> CGDirectDisplayID { 7 }
func CGDisplayIsAsleep(_ id: CGDirectDisplayID) -> boolean_t { asleep ? 1 : 0 }
func CGDisplayIsActive(_ id: CGDirectDisplayID) -> boolean_t { active.contains(id) ? 1 : 0 }
func IOPMAssertionDeclareUserActivity(_ reason: CFString, _ type: IOPMUserActiveType,
                                      _ id: UnsafeMutablePointer<IOPMAssertionID>) -> IOReturn {
    precondition(type == kIOPMUserActiveRemote)
    requests += 1
    id.pointee = 42
    return kIOReturnSuccess
}
func IOPMAssertionRelease(_ id: IOPMAssertionID) -> IOReturn {
    precondition(id == 42)
    releases += 1
    return kIOReturnSuccess
}

@main
enum DisplayWakeTest {
    static func main() {
        let desktop = Desktop()
        var results: [Bool] = []
        func record(_ ok: Bool) { results.append(ok) }
        func tick() { RunLoop.main.run(until: Date().addingTimeInterval(0.24)) }
        desktop.start(waitForSource: true, onFrame: { _ in fatalError() }, onError: { _ in fatalError() })
        precondition(requests == 0, "未选择恢复来源时不应点亮主屏")
        desktop.waitForDisplay(.main, completion: record)
        precondition(requests == 1 && results.isEmpty)
        active.insert(7)
        tick()
        precondition(results.isEmpty, "仍在熄屏时不能开始采集")
        asleep = false
        tick()
        precondition(results == [true] && requests == 1)
        desktop.waitForDisplay(.main, completion: record)
        precondition(results == [true, true] && requests == 1, "亮屏连接无需唤醒或等待")
        desktop.stop()
        precondition(releases == 1)

        desktop.waitForDisplay(.display(9), completion: record)
        tick()
        precondition(results.count == 2, "副屏不能借用主屏的就绪状态")
        desktop.stop()
        active.insert(9)
        tick()
        precondition(results == [true, true, false] && releases == 2, "断开后不应继续采集")

        active.removeAll()
        desktop.waitForDisplay(.main, retries: 1, completion: record)
        tick()
        precondition(results == [true, true, false, false] && requests == 3, "超时仅失败一次")
        desktop.stop()
        precondition(releases == 3)
        print("熄屏唤醒、亮屏直连、等待副屏、取消、超时和断开释放测试通过")
    }
}
