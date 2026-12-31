import AppKit
import Metal
import ScreenCaptureKit
import VideoToolbox

// bash tests/integration/mac-viewer.sh --orientation
// 仅采样本进程的合成窗口。离屏纹理的首行不能代表 CAMetalLayer 最终显示的顶部。
@main enum ViewerOrientation {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let w = 320, h = 180
        var src: CVPixelBuffer?
        let props = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        precondition(CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_32BGRA,props,&src) == noErr)
        let pixels = src!
        CVPixelBufferLockBaseAddress(pixels,[])
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for row in 0..<h {
            let p = CVPixelBufferGetBaseAddress(pixels)!.advanced(by:row*stride).assumingMemoryBound(to:UInt32.self)
            for i in 0..<w { p[i] = row < h/2 ? 0xffff0000 : 0xff0000ff }
        }
        CVPixelBufferUnlockBaseAddress(pixels,[])
        let profile = VideoProfile(hd:true,h264:true,mac:.office)
        let encoder = VideoEncoder(width:w,height:h,profile:profile)
            ?? VideoEncoder(width:w,height:h,profile:profile,lowDelay:false)!
        let packet = encoder.encode(pixels)!
        let decoded = MacDecoder().decodePixels(packet.data,width:w,height:h,limit:2560)!
        let panel = NSPanel(contentRect:NSRect(x:80,y:80,width:w,height:h),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let canvas = RemoteCanvas(frame:panel.contentView!.bounds)
        panel.contentView!.addSubview(canvas)
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        canvas.show(ViewerFrame(decoded))
        let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        let own = content.windows.first { $0.windowID == panel.windowNumber && $0.owningApplication?.processID == getpid() }!
        let filter = SCContentFilter(desktopIndependentWindow:own)
        let config = SCStreamConfiguration()
        config.width = w
        config.height = h
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds:50_000_000)
            let image = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
            let bitmap = NSBitmapImageRep(cgImage:image)
            let top = bitmap.colorAt(x:w/2,y:h/4)!.usingColorSpace(.sRGB)!
            let bottom = bitmap.colorAt(x:w/2,y:3*h/4)!.usingColorSpace(.sRGB)!
            guard top.redComponent > 0.8 && bottom.blueComponent > 0.8 &&
                  top.blueComponent < 0.2 && bottom.redComponent < 0.2 else { continue }
            precondition(canvas.layer?.sublayers?.first?.sublayers?.contains { $0 is CAMetalLayer && !$0.isHidden } == true)
            print("PASS H.264 → Metal 窗口上红下蓝")
            return
        }
        print("FAIL H.264 → Metal 最终画面未显示上红下蓝")
        exit(1)
    }
}
