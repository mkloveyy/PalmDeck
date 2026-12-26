import AppKit
import ApplicationServices
import CoreImage
import ScreenCaptureKit

final class Desktop: NSObject, SCStreamOutput, SCStreamDelegate {
    private let frames = DispatchQueue(label: "PalmDeck.frames", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let frameLock = NSLock()
    private var pending: (SCStream, SCStreamConfiguration, Data)?
    private var active: SCStream?
    private var filter: SCContentFilter?
    private var ready = false
    private var requestedHD = false
    private var qualityReply: ((Bool) -> Void)?
    // 每次更新生成新配置，丢弃仍在编码的上一档画面。
    private var encoding: (config: SCStreamConfiguration, hd: Bool)?
    private var lastFrame: SCStreamConfiguration?
    private var generation = 0
    private var onFrame: ((Data) -> Void)?
    private var onError: ((String) -> Void)?

    func start(onFrame: @escaping (Data) -> Void, onError: @escaping (String) -> Void) {
        stop()
        self.onFrame = onFrame
        self.onError = onError
        let session = generation
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                guard let display = content?.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                    self.fail(error?.localizedDescription ?? "找不到 Mac 主屏幕")
                    return
                }
                self.capture(display)
            }
        }
    }

    static func configuration(size: CGSize, pixelScale: CGFloat, hd: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = min(pixelScale, (hd ? 2560 : 1600) / max(size.width, size.height))
        config.width = max(2, Int((size.width * scale / 2).rounded()) * 2)
        config.height = max(2, Int((size.height * scale / 2).rounded()) * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: hd ? 15 : 20)
        config.queueDepth = 3
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return config
    }

    private func capture(_ display: SCDisplay) {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        self.filter = filter
        let config = Self.configuration(size: display.frame.size, pixelScale: CGFloat(filter.pointPixelScale), hd: false)
        frameLock.withLock { encoding = (config, false) }
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frames)
            active = stream
            stream.startCapture { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.active === stream else {
                        stream.stopCapture(completionHandler: nil)
                        return
                    }
                    if let error { self.fail(error.localizedDescription); return }
                    self.ready = true
                    self.applyQuality()
                }
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    func setHD(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        requestedHD = enabled
        qualityReply = completion
        applyQuality()
    }

    // 启动中或上次更新尚未完成时只保留最后一次请求。无需重开流或松开鼠标。
    private func applyQuality() {
        guard ready, let stream = active, let filter, let reply = qualityReply,
              let current = frameLock.withLock({ encoding }) else { return }
        let hd = requestedHD
        guard hd != current.hd else {
            qualityReply = nil
            reply(hd)
            return
        }
        let config = Self.configuration(size: filter.contentRect.size, pixelScale: CGFloat(filter.pointPixelScale), hd: hd)
        ready = false
        stream.updateConfiguration(config) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.active === stream else { return }
                self.ready = true
                if error == nil {
                    self.frameLock.withLock { self.encoding = (config, hd) }
                    self.refreshIfIdle(stream, filter, config)
                } else {
                    // 更新失败仍使用上一次成功的配置。
                    self.requestedHD = current.hd
                }
                self.applyQuality()
            }
        }
    }

    // 静止桌面可能只有 idle 帧。切换后若没有收到对应画面，单次补帧。
    private func refreshIfIdle(_ stream: SCStream, _ filter: SCContentFilter, _ config: SCStreamConfiguration) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.active === stream, self.lastFrame !== config,
                  self.frameLock.withLock({ self.encoding?.config === config }) else { return }
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { [weak self] image, _ in
                guard let image else { return }
                DispatchQueue.main.async {
                    guard let self, self.active === stream, self.lastFrame !== config,
                          let current = self.frameLock.withLock({ self.encoding }), current.config === config else { return }
                    self.frames.async {
                        guard let data = self.jpeg(CIImage(cgImage: image), hd: current.hd) else { return }
                        DispatchQueue.main.async {
                            guard self.active === stream, self.lastFrame !== config,
                                  self.frameLock.withLock({ self.encoding?.config === config }) else { return }
                            self.onFrame?(data)
                        }
                    }
                }
            }
        }
    }

    func stop() {
        generation &+= 1
        let previous = active
        active = nil
        filter = nil
        ready = false
        requestedHD = false
        qualityReply = nil
        lastFrame = nil
        frameLock.withLock { encoding = nil }
        onFrame = nil
        onError = nil
        previous?.stopCapture(completionHandler: nil)
        if held != 0 { mouseUp(at: lastPointer) }
        lastClickTime = 0
    }

    private func fail(_ reason: String) {
        let report = onError
        stop()
        report?(reason)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active === stream else { return }
            self.fail(error.localizedDescription)
        }
    }

    private func jpeg(_ image: CIImage, hd: Bool) -> Data? {
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [quality: hd ? 0.83 : 0.60])
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = info.first?[.status] as? Int,
              rawStatus == SCFrameStatus.complete.rawValue || rawStatus == SCFrameStatus.started.rawValue,
              let pixels = sample.imageBuffer, let current = frameLock.withLock({ encoding }),
              CVPixelBufferGetWidth(pixels) == current.config.width,
              CVPixelBufferGetHeight(pixels) == current.config.height,
              let data = jpeg(CIImage(cvPixelBuffer: pixels), hd: current.hd) else { return }

        // 主线程忙碌时只留最新画面，空闲后也能送达最后一帧。
        let shouldNotify = frameLock.withLock {
            let empty = pending == nil
            pending = (stream, current.config, data)
            return empty
        }
        if shouldNotify {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let next = self.frameLock.withLock {
                    defer { self.pending = nil }
                    return self.pending
                }
                if let (source, config, frame) = next, self.active === source,
                   self.frameLock.withLock({ self.encoding?.config === config }) {
                    self.lastFrame = config
                    self.onFrame?(frame)
                }
            }
        }
    }

    private var held = 0
    private var lastPointer = CGPoint.zero
    private var lastClickPoint = CGPoint.zero
    private var lastClickTime: TimeInterval = 0
    private var lastClickButton = 0
    private var clickCount: Int64 = 0

    private func unit(_ value: Double) -> Double { min(1, max(0, value)) }

    func cursor() -> (Double, Double) {
        let screen = CGDisplayBounds(CGMainDisplayID())
        guard let p = CGEvent(source: nil)?.location else { return (0.5, 0.5) }
        return (unit((p.x - screen.minX) / max(1, screen.width - 1)),
                unit((p.y - screen.minY) / max(1, screen.height - 1)))
    }

    func pointer(x: Double, y: Double, buttons: Int) {
        guard x.isFinite, y.isFinite, (0...2).contains(buttons) else { return }
        let screen = CGDisplayBounds(CGMainDisplayID())
        let point = CGPoint(x: screen.minX + unit(x) * (screen.width - 1),
                            y: screen.minY + unit(y) * (screen.height - 1))
        lastPointer = point
        if held != 0 && held != buttons {
            mouseUp(at: point)
            if buttons == 0 { return }
        }
        if buttons == 0 {
            mouse(.mouseMoved, point)
        } else if held == buttons {
            mouse(held == 1 ? .leftMouseDragged : .rightMouseDragged, point)
        } else {
            let now = ProcessInfo.processInfo.systemUptime
            let repeatClick = now - lastClickTime <= NSEvent.doubleClickInterval &&
                lastClickButton == buttons && hypot(point.x - lastClickPoint.x, point.y - lastClickPoint.y) <= 5
            clickCount = repeatClick ? min(3, clickCount + 1) : 1
            lastClickButton = buttons
            lastClickTime = now
            lastClickPoint = point
            held = buttons
            mouse(held == 1 ? .leftMouseDown : .rightMouseDown, point)
        }
    }

    private func mouseUp(at point: CGPoint) {
        mouse(held == 1 ? .leftMouseUp : .rightMouseUp, point)
        held = 0
    }

    private func mouse(_ type: CGEventType, _ point: CGPoint) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                            mouseButton: held == 2 ? .right : .left)
        if held != 0 { event?.setIntegerValueField(.mouseEventClickState, value: clickCount) }
        event?.post(tap: .cghidEventTap)
    }

    func scroll(dx: Int, dy: Int) {
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(clamping: dy),
                wheel2: Int32(clamping: dx), wheel3: 0)?.post(tap: .cghidEventTap)
    }

    func text(_ value: String) {
        // 以 Unicode 标量为边界分批，避免截断 UTF-16 代理对。
        var chunk: [UniChar] = []
        for scalar in value.unicodeScalars {
            if chunk.count + scalar.utf16.count > 16 {
                sendKey(0, text: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
            chunk.append(contentsOf: scalar.utf16)
        }
        if !chunk.isEmpty { sendKey(0, text: chunk) }
    }

    func key(_ code: Int) {
        guard (0...127).contains(code) else { return }
        sendKey(CGKeyCode(code), text: [])
    }

    private func sendKey(_ code: CGKeyCode, text: [UniChar]) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = []
            if !text.isEmpty { event?.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            event?.post(tap: .cghidEventTap)
        }
    }

    func frontWindow() -> CGRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }
        guard let ref = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute),
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let window = ref as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.08)
        var origin = CGPoint.zero, size = CGSize.zero
        guard attribute(window, kAXMinimizedAttribute) as? Bool != true,
              let p = attribute(window, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(window, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return Self.visibleArea(CGRect(origin: origin, size: size), in: CGDisplayBounds(CGMainDisplayID()))
    }

    // AX 和 CGDisplayBounds 均以主屏左上角为原点，使用逻辑点，不乘 Retina 缩放系数。
    static func visibleArea(_ window: CGRect, in screen: CGRect) -> CGRect? {
        guard window.origin.x.isFinite, window.origin.y.isFinite, window.size.width.isFinite,
              window.size.height.isFinite, !window.isEmpty, !screen.isEmpty else { return nil }
        let visible = window.intersection(screen)
        guard !visible.isEmpty else { return nil }
        return CGRect(x: (visible.minX - screen.minX) / screen.width,
                      y: (visible.minY - screen.minY) / screen.height,
                      width: visible.width / screen.width, height: visible.height / screen.height)
    }

    func focusedEditor() -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.06)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let field = focused as! AXUIElement
        func attribute(_ name: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(field, name as CFString, &value) == .success else { return nil }
            return value as? String
        }
        guard let role = attribute(kAXRoleAttribute),
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              attribute(kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { return false }
        return [kAXValueAttribute, kAXSelectedTextAttribute].contains { name in
            var writable: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(field, name as CFString, &writable) == .success &&
                writable.boolValue
        }
    }
}
