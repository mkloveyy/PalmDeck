import CoreVideo
import CoreGraphics
import CoreImage
import ImageIO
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
        // 选窗后没有先移动鼠标。真实指针仍在窗外，滚动目标应与手机显示的指针一致。
        let outside = CGPoint(x: 800, y: 120)
        precondition(!window.contains(outside))
        precondition(Desktop.relativeCursor(outside, in: window, window: false) == CGPoint(x: 1, y: 0))
        let cursor = Desktop.relativeCursor(outside, in: window, window: true)
        precondition(cursor == CGPoint(x: 0.5, y: 0.5))
        let center = Desktop.point(x: cursor.x, y: cursor.y, in: window)!
        precondition(center == CGPoint(x: -200.5, y: 599.5))
        let wheel = Desktop.scrollEvent(dx: 0, dy: -20, at: center)!
        precondition(wheel.location == center)
        precondition(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -20)
        precondition(VideoSource.hitsWindow(5, owner: 100, bounds: window, point: wheel.location, rows: [target]))
        precondition(!VideoSource.hitsWindow(5, owner: 100, bounds: window, point: wheel.location,
                                            rows: [row(9, 101, window), target]))
        let inside = Desktop.relativeCursor(point, in: window, window: true)
        let moved = window.offsetBy(dx: 12, dy: -47)
        let mapped = Desktop.point(x: inside.x, y: inside.y, in: moved)!
        precondition(abs(mapped.x - (point.x + 12)) < 0.001 && abs(mapped.y - (point.y - 47)) < 0.001)
        precondition(hit([target]))
        precondition(!hit([]))
        precondition(!hit([[:], target]))
        precondition(hit([[kCGWindowAlpha: 0.0], target]))
        precondition(!hit([row(8, 101, window), target]))
        VideoSource.curtainPID = 101
        precondition(hit([row(8, 101, window), target]))
        precondition(!hit([row(8, 101, window), row(9, 102, window), target]))
        VideoSource.curtainPID = nil
        precondition(!hit([row(8, 101, window), target]))
        precondition(!hit([row(6, 100, window), target]))
        precondition(!hit([row(5, 101, window)]))
        precondition(!hit([row(5, 100, window.offsetBy(dx: 1, dy: 0))]))
        precondition(hit([row(6, 100, CGRect(x: 30, y: 200, width: 40, height: 120)), target]))

        let capture = Desktop.configuration(size: window.size, pixelScale: 2, profile: VideoProfile(hd: true, h264: false))
        precondition(capture.width == 2400 && capture.height == 1800 && capture.ignoreShadowsSingleWindow)
        precondition(capture.ignoreGlobalClipSingleWindow && !capture.preservesAspectRatio)
        let config = Desktop.configuration(size: secondary.size, pixelScale: 2, profile: VideoProfile(hd: false, h264: false))
        precondition(config.width == 1600 && config.height == 900)
        precondition(capture.minimumFrameInterval.timescale == 15 && config.minimumFrameInterval.timescale == 20)
        let video = Desktop.configuration(size: CGSize(width: 2689, height: 1341), pixelScale: 2,
                                          profile: VideoProfile(hd: true, h264: true))
        precondition(video.width == 2560 && video.height.isMultiple(of: 2) && video.minimumFrameInterval.timescale == 30)
        let retina = VideoProfile(hd:false,h264:true,mac:.native)
        let native = Desktop.configuration(size:CGSize(width:1728,height:1117),pixelScale:2,profile:retina)
        precondition(native.width == 3456 && native.height == 2234 && native.minimumFrameInterval.timescale == 30)
        let hevc = Desktop.configuration(size:CGSize(width:1728,height:1117),pixelScale:2,
            profile:VideoProfile(hd:true,h264:true,mac:MacStream(12,60,3456),hevc:true))
        precondition(hevc.width == 3456 && hevc.height == 2234 && hevc.minimumFrameInterval.timescale == 60)
        precondition(hevc.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        precondition(native.pixelFormat == kCVPixelFormatType_32BGRA)
        let square = Desktop.configuration(size:CGSize(width:2000,height:2000),pixelScale:2,profile:retina)
        precondition(square.width == 2560 && square.height == 2560)
        let unscaled = Desktop.configuration(size:CGSize(width:1440,height:900),pixelScale:1,profile:retina)
        precondition(unscaled.width == 1440 && unscaled.height == 900)
        for type: CGEventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let click = Desktop.mouseEvent(type, center, right: false, count: 1, modifiers: 9)!
            precondition(click.type == type && click.flags == [.maskCommand,.maskShift])
            precondition(click.getIntegerValueField(.mouseEventClickState) == 1)
        }
        precondition(Desktop.mouseEvent(.rightMouseDown, center, right: true, count: 1, modifiers: 4)?.flags == .maskControl)
        precondition(Desktop.mouseEvent(.leftMouseDown, center, right: false, count: 1, modifiers: 0)?.flags == [])
        precondition(Desktop.shortcutFlags(key: 8, flags: 1) == .maskCommand)
        precondition(Desktop.shortcutFlags(key: 123, flags: 14) == [.maskAlternate, .maskControl, .maskShift])
        precondition(Desktop.shortcutFlags(key: 31, flags: 16) == nil)
        precondition(Desktop.shortcutFlags(key: 255, flags: 1) == nil)
        let desktop = Desktop()
        let image = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(
            to: CGRect(x: 0, y: 0, width: 1600, height: 1000))
        let saver = VideoProfile(hd: false, h264: false, saver: true)
        let pair = desktop.jpeg(image, profile: saver)!
        func width(_ data: Data) -> Int {
            let source = CGImageSourceCreateWithData(data as CFData, nil)!
            return CGImageSourceCreateImageAtIndex(source, 0, nil)!.width
        }
        precondition(width(pair.preview) == 1152 && width(pair.detail!) == 1600)
        precondition(pair.preview.count < pair.detail!.count)
        let hd = VideoProfile(hd: true, h264: false)
        precondition(desktop.jpeg(image, profile: hd)?.detail == nil)
        let wide = image.transformed(by: CGAffineTransform(scaleX: 1.2, y: 1.2))
        let widePair = desktop.jpeg(wide, profile: hd)!
        precondition(width(widePair.preview) == 1600 && width(widePair.detail!) == 1920)
        let small = image.cropped(to: CGRect(x: 0, y: 0, width: 160, height: 100))
        precondition(desktop.jpeg(small, profile: saver)?.detail == nil)
        print("JPEG 运动预览与静止清晰图通过", pair.preview.count, pair.detail!.count)
        for (kind, id) in [(UInt8(0), UInt32(0)), (0, 1), (1, 0), (2, 5), (3, 1)] {
            var accepted: Bool?
            desktop.chooseSource(kind: kind, id: id) { accepted = $0 }
            precondition(accepted == false)
        }
        print("显示器与窗口坐标、遮挡和失效目标拦截、采集比例与组合键测试通过")
    }
}
