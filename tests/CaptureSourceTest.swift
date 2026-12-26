import CoreGraphics
import Foundation

// 只使用模拟窗口元数据和纯坐标转换，不枚举真实窗口、不启动录屏或发送键鼠事件。
@main
enum CaptureSourceTest {
    static func main() {
        let secondary = CGRect(x: -1600, y: -300, width: 1600, height: 900)
        precondition(Desktop.point(x: 0, y: 0, in: secondary) == secondary.origin)
        precondition(Desktop.point(x: 1, y: 1, in: secondary) == CGPoint(x: -1, y: 599))
        precondition(Desktop.point(x: -0.01, y: 0.5, in: secondary) == nil)
        precondition(Desktop.point(x: .nan, y: 0.5, in: secondary) == nil)
        precondition(Desktop.point(x: 0.5, y: 0.5, in: .zero) == nil)
        let window = CGRect(x: -800, y: 150, width: 1200, height: 900)
        let visible = Desktop.visibleArea(window, in: secondary)
        precondition(visible == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        precondition(Desktop.visibleArea(window, in: window) == CGRect(x: 0, y: 0, width: 1, height: 1))
        let point = CGPoint(x: -400, y: 250)
        func row(_ id: UInt32, _ owner: pid_t, _ frame: CGRect) -> [CFString: Any] {
            [kCGWindowNumber: NSNumber(value: id), kCGWindowOwnerPID: NSNumber(value: owner),
             kCGWindowBounds: frame.dictionaryRepresentation]
        }
        func hit(_ rows: [[CFString: Any]]) -> Bool {
            VideoSource.hitsWindow(5, owner: 100, bounds: window, point: point, rows: rows)
        }
        let target = row(5, 100, window)
        precondition(hit([target]))
        precondition(!hit([]))
        precondition(!hit([[:], target]))
        precondition(hit([[kCGWindowAlpha: 0.0], target]))
        precondition(!hit([row(8, 101, window), target]))
        precondition(!hit([row(6, 100, window), target]))
        precondition(!hit([row(5, 101, window)]))
        precondition(!hit([row(5, 100, window.offsetBy(dx: 1, dy: 0))]))
        precondition(hit([row(6, 100, CGRect(x: 30, y: 200, width: 40, height: 120)), target]))

        let capture = Desktop.configuration(size: window.size, pixelScale: 2, hd: true)
        precondition(capture.width == 2400 && capture.height == 1800 && capture.ignoreShadowsSingleWindow)
        precondition(capture.ignoreGlobalClipSingleWindow && !capture.preservesAspectRatio)
        let config = Desktop.configuration(size: secondary.size, pixelScale: 2, hd: false)
        precondition(config.width == 1600 && config.height == 900)
        precondition(Desktop.shortcutFlags(key: 8, flags: 1) == .maskCommand)
        precondition(Desktop.shortcutFlags(key: 123, flags: 14) == [.maskAlternate, .maskControl, .maskShift])
        precondition(Desktop.shortcutFlags(key: 31, flags: 16) == nil)
        precondition(Desktop.shortcutFlags(key: 255, flags: 1) == nil)
        let desktop = Desktop()
        for (kind, id) in [(UInt8(0), UInt32(0)), (0, 1), (1, 0), (2, 5), (3, 1)] {
            var accepted: Bool?
            desktop.chooseSource(kind: kind, id: id) { accepted = $0 }
            precondition(accepted == false)
        }
        print("显示器与窗口坐标、遮挡和失效目标拦截、采集比例与组合键测试通过")
    }
}
