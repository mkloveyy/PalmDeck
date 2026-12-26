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
    private var encoding: (stream: SCStream, config: SCStreamConfiguration, hd: Bool)?
    private var lastFrame: SCStreamConfiguration?
    private var generation = 0
    private var onFrame: ((Data) -> Void)?
    private var onError: ((String) -> Void)?

    private var source = VideoSource.main
    private var windowOwners: [CGWindowID: pid_t] = [:]
    private var choosing: ((Bool) -> Void)?
    private var opening = false
    private var sizeWatch: Timer?
    private var capturedSize: CGSize = .zero
    private var capturedMain: CGDirectDisplayID = 0

    // 仅在手机主动打开选择器时请求窗口列表。不缓存窗口标题。
    func videoSources(completion: @escaping ([(UInt8, UInt32, String)]) -> Void) {
        let session = generation
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, _ in
            DispatchQueue.main.async {
                guard let self, self.generation == session, let content else { completion([]); return }
                var entries: [(UInt8, UInt32, String)] = []
                for display in content.displays where display.displayID != CGMainDisplayID() {
                    let name = NSScreen.screens.first {
                        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == display.displayID
                    }?.localizedName ?? "显示器"
                    entries.append((1, display.displayID, "\(name) · \(display.width)×\(display.height)"))
                }
                self.windowOwners.removeAll()
                for window in VideoSource.windows(content) {
                    guard let app = window.owningApplication else { continue }
                    let title = (window.title ?? "").components(separatedBy: .newlines).joined(separator: " ")
                    let name = title.isEmpty ? app.applicationName : "\(app.applicationName) · \(title)"
                    self.windowOwners[window.windowID] = app.processID
                    entries.append((2, window.windowID, String(name.prefix(72))))
                }
                completion(entries)
            }
        }
    }

    func chooseSource(kind: UInt8, id: UInt32, completion: @escaping (Bool) -> Void) {
        let choice: VideoSource
        switch kind {
        case 0 where id == 0: choice = .main
        case 1 where id != 0: choice = .display(id)
        case 2:
            guard let owner = windowOwners[id] else { completion(false); return }
            choice = .window(id, owner)
        default: completion(false); return
        }
        guard onFrame != nil, choosing == nil, !opening else { completion(false); return }
        choosing = completion
        releasePointer()
        resolve(choice)
    }

    func resetSource() {
        source = .main
        windowCursor = nil
        ignoreUntilRelease = false
        windowOwners.removeAll()
    }

    func start(waitForSource: Bool = false, onFrame: @escaping (Data) -> Void, onError: @escaping (String) -> Void) {
        stop()
        self.onFrame = onFrame
        self.onError = onError
        // 恢复窗口或副屏时只安装回调，首条采集流由 chooseSource 创建。
        guard !waitForSource else { return }
        opening = true
        resolve(source)
    }

    private func resolve(_ choice: VideoSource) {
        let session = generation
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                guard let content, let filter = choice.filter(in: content), let bounds = choice.bounds else {
                    self.captureFailed(error?.localizedDescription ?? "该显示器或窗口已不可用，请重新选择")
                    return
                }
                self.capture(choice, filter: filter, size: bounds.size)
            }
        }
    }

    private func finishChoice(_ success: Bool) {
        let reply = choosing
        choosing = nil
        opening = false
        reply?(success)
        applyQuality()
    }

    private func captureFailed(_ reason: String) {
        if choosing != nil { finishChoice(false) }
        else { fail(reason) }
    }

    static func configuration(size: CGSize, pixelScale: CGFloat, hd: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = min(pixelScale, (hd ? 2560 : 1600) / max(size.width, size.height))
        config.width = max(2, Int((size.width * scale / 2).rounded()) * 2)
        config.height = max(2, Int((size.height * scale / 2).rounded()) * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: hd ? 15 : 20)
        config.queueDepth = 3
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.scalesToFit = true
        config.preservesAspectRatio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        return config
    }

    // 新流成功后再原子替换上一条流。选择已经关闭的窗口不会中断原会话。
    private func capture(_ choice: VideoSource, filter: SCContentFilter, size: CGSize) {
        let session = generation
        let hd = requestedHD
        let mainID = CGMainDisplayID()
        let config = Self.configuration(size: size, pixelScale: CGFloat(filter.pointPixelScale), hd: hd)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frames)
            stream.startCapture { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.generation == session else {
                        stream.stopCapture(completionHandler: nil)
                        return
                    }
                    if let error { self.captureFailed(error.localizedDescription); return }
                    guard let bounds = choice.bounds, choice != .main || CGMainDisplayID() == mainID else {
                        stream.stopCapture(completionHandler: nil)
                        self.captureFailed("该显示器或窗口已不可用，请重新选择")
                        return
                    }
                    let previous = self.active
                    self.source = choice
                    self.filter = filter
                    self.active = stream
                    self.lastFrame = nil
                    self.capturedSize = size
                    self.capturedMain = mainID
                    self.frameLock.withLock { self.encoding = (stream, config, hd) }
                    self.ready = true
                    previous?.stopCapture(completionHandler: nil)
                    if self.choosing != nil {
                        choice.raiseWindow()
                        self.windowCursor = nil
                        if case .window = choice {
                            self.windowCursor = Self.relativeCursor(CGEvent(source: nil)?.location, in: bounds, window: true)
                        }
                    }
                    self.watchSize()
                    self.refreshIfIdle(stream, filter, config)
                    self.finishChoice(true)
                }
            }
        } catch {
            captureFailed(error.localizedDescription)
        }
    }

    private func watchSize() {
        sizeWatch?.invalidate()
        sizeWatch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.choosing == nil else { return }
            guard let size = self.source.bounds?.size,
                  self.source != .main || self.capturedMain == CGMainDisplayID() else {
                self.fail("窗口已隐藏或显示器发生变化")
                return
            }
            if size != self.capturedSize { self.applyQuality() }
        }
    }

    func setHD(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        requestedHD = enabled
        qualityReply = completion
        applyQuality()
    }

    // 启动中或上次更新尚未完成时只保留最后一次请求。无需重开流或松开鼠标。
    private func applyQuality() {
        guard ready, choosing == nil, let stream = active, let filter, let size = source.bounds?.size,
              let current = frameLock.withLock({ encoding }) else { return }
        let hd = requestedHD
        guard hd != current.hd || size != capturedSize else {
            let reply = qualityReply
            qualityReply = nil
            reply?(hd)
            return
        }
        let config = Self.configuration(size: size, pixelScale: CGFloat(filter.pointPixelScale), hd: hd)
        ready = false
        stream.updateConfiguration(config) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.active === stream else { return }
                self.ready = true
                if error == nil {
                    if self.capturedSize != size { self.lastFrame = nil }
                    self.capturedSize = size
                    self.frameLock.withLock { self.encoding = (stream, config, hd) }
                    self.refreshIfIdle(stream, filter, config)
                } else {
                    // 更新失败仍使用上一次成功的配置。
                    self.requestedHD = current.hd
                    let reply = self.qualityReply
                    self.qualityReply = nil
                    reply?(current.hd)
                    return
                }
                self.applyQuality()
            }
        }
    }

    // 静止桌面可能只有 idle 帧。切换后若没有收到对应画面，单次补帧。
    private func refreshIfIdle(_ stream: SCStream, _ filter: SCContentFilter, _ config: SCStreamConfiguration) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak stream] in
            guard let self, let stream, self.active === stream, self.lastFrame == nil,
                  self.frameLock.withLock({ self.encoding?.config === config }) else { return }
            self.fail("未收到所选画面的首帧")
        }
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
                            self.lastFrame = config
                            self.onFrame?(data)
                        }
                    }
                }
            }
        }
    }

    func stop() {
        generation &+= 1
        sizeWatch?.invalidate()
        sizeWatch = nil
        opening = false
        let cancel = choosing
        choosing = nil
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
        releasePointer()
        cancel?(false)
    }

    private func fail(_ reason: String) {
        // 窗口消失时保留本次会话回调，禁止主动切至其他来源，等待手机重新选择。
        let report = onError, deliver = onFrame, hd = requestedHD
        stop()
        requestedHD = hd
        onFrame = deliver
        onError = report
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
              let pixels = sample.imageBuffer, let current = frameLock.withLock({ encoding }), current.stream === stream,
              CVPixelBufferGetWidth(pixels) == current.config.width,
              CVPixelBufferGetHeight(pixels) == current.config.height,
              let data = jpeg(CIImage(cvPixelBuffer: pixels), hd: current.hd) else { return }

        // 主线程忙碌时只留最新画面，空闲后也能送达最后一帧。
        let shouldNotify = frameLock.withLock {
            guard encoding?.config === current.config else { return false }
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

    private var inputBounds: CGRect? {
        guard choosing == nil, let bounds = source.bounds else { return nil }
        if onFrame != nil {
            guard active != nil, lastFrame != nil, bounds.size == capturedSize,
                  source != .main || capturedMain == CGMainDisplayID() else { return nil }
        }
        return bounds
    }

    private var canType: Bool {
        guard let bounds = inputBounds else { return false }
        return source.acceptsKeys(in: bounds)
    }

    private var held = 0
    private var pressedBounds = CGRect.zero
    private var ignoreUntilRelease = false
    private var lastPointer = CGPoint.zero
    // 滚动包只有位移。单窗口下保留手机显示的相对位置，窗口移动后仍指向同一处。
    private var windowCursor: CGPoint?
    private var lastClickPoint = CGPoint.zero
    private var lastClickTime: TimeInterval = 0
    private var lastClickButton = 0
    private var clickCount: Int64 = 0

    static func relativeCursor(_ point: CGPoint?, in bounds: CGRect, window: Bool) -> CGPoint {
        guard let point, !window || bounds.contains(point) else { return CGPoint(x: 0.5, y: 0.5) }
        func unit(_ value: Double) -> Double { min(1, max(0, value)) }
        return CGPoint(x: unit((point.x - bounds.minX) / max(1, bounds.width - 1)),
                       y: unit((point.y - bounds.minY) / max(1, bounds.height - 1)))
    }

    func cursor() -> (Double, Double) {
        if let p = windowCursor { return (p.x, p.y) }
        guard let screen = source.bounds else { return (0.5, 0.5) }
        let p = Self.relativeCursor(CGEvent(source: nil)?.location, in: screen, window: false)
        return (p.x, p.y)
    }

    static func point(x: Double, y: Double, in bounds: CGRect) -> CGPoint? {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y),
              bounds.width >= 1, bounds.height >= 1 else { return nil }
        return CGPoint(x: bounds.minX + x * (bounds.width - 1), y: bounds.minY + y * (bounds.height - 1))
    }

    private func releasePointer() {
        if held != 0 { mouseUp(at: lastPointer) }
        lastClickTime = 0
    }

    func pointer(x: Double, y: Double, buttons: Int) {
        guard (0...2).contains(buttons) else { return }
        if buttons == 0 { ignoreUntilRelease = false }
        guard !ignoreUntilRelease, let screen = inputBounds, let point = Self.point(x: x, y: y, in: screen),
              held == 0 || pressedBounds == screen,
              (buttons == 0 && held == 0) || source.accepts(point, in: screen) else {
            ignoreUntilRelease = buttons != 0
            releasePointer()
            return
        }
        lastPointer = point
        if case .window = source { windowCursor = CGPoint(x: x, y: y) }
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
            pressedBounds = screen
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
        guard let screen = inputBounds else { return }
        let target: CGPoint?
        if let p = windowCursor {
            target = Self.point(x: p.x, y: p.y, in: screen)
        } else {
            target = CGEvent(source: nil)?.location
        }
        guard let point = target, source.accepts(point, in: screen) else { return }
        Self.scrollEvent(dx: dx, dy: dy, at: point)?.post(tap: .cghidEventTap)
    }

    static func scrollEvent(dx: Int, dy: Int, at point: CGPoint) -> CGEvent? {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(clamping: dy),
                            wheel2: Int32(clamping: dx), wheel3: 0)
        event?.location = point
        return event
    }

    func text(_ value: String) {
        guard canType else { return }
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
        guard (0...127).contains(code), canType else { return }
        sendKey(CGKeyCode(code), text: [])
    }

    static func shortcutFlags(key: UInt8, flags: UInt8) -> CGEventFlags? {
        // ANSI 字母、数字、空格及既有功能键。修饰键只作用于本次按下和松开。
        guard flags <= 15, (0...9).contains(key) || (11...23).contains(key) ||
              [25, 26, 28, 29, 31, 32, 34, 35, 36, 37, 38, 40, 45, 46, 48, 49, 51, 53, 123, 124, 125, 126].contains(key)
        else { return nil }
        var result = CGEventFlags()
        if flags & 1 != 0 { result.insert(.maskCommand) }
        if flags & 2 != 0 { result.insert(.maskAlternate) }
        if flags & 4 != 0 { result.insert(.maskControl) }
        if flags & 8 != 0 { result.insert(.maskShift) }
        return result
    }

    func shortcut(key: UInt8, flags: UInt8) {
        guard let modifiers = Self.shortcutFlags(key: key, flags: flags), canType else { return }
        sendKey(CGKeyCode(key), text: [], flags: modifiers)
    }

    private func sendKey(_ code: CGKeyCode, text: [UniChar], flags: CGEventFlags = []) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            if !text.isEmpty { event?.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            event?.post(tap: .cghidEventTap)
        }
    }

    func frontWindow() -> CGRect? {
        guard let bounds = inputBounds, let rect = source.frontWindow() else { return nil }
        return Self.visibleArea(rect, in: bounds)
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

    func focusedEditor() -> Bool { editor() != nil }

    func focusPoint() -> CGPoint? {
        guard let field = editor(), let screen = inputBounds else { return nil }
        // 只取选区末端的位置，不请求内容、候选词或选中文字。
        var value: CFTypeRef?, range = CFRange()
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let selected = value, CFGetTypeID(selected) == AXValueGetTypeID(),
              AXValueGetValue(selected as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0, range.location <= Int.max - range.length else { return nil }
        range = CFRange(location: range.location + range.length, length: 0)
        var caret = CGRect.zero
        guard let param = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         param, &value) == .success,
              let bounds = value, CFGetTypeID(bounds) == AXValueGetTypeID(),
              AXValueGetValue(bounds as! AXValue, .cgRect, &caret), caret.height > 0,
              screen.contains(CGPoint(x: caret.midX, y: caret.midY)) else { return nil }
        return CGPoint(x: (caret.midX - screen.minX) / screen.width, y: (caret.midY - screen.minY) / screen.height)
    }

    private func editor() -> AXUIElement? {
        guard canType else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.06)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.06)
        func attribute(_ name: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(field, name as CFString, &value) == .success else { return nil }
            return value as? String
        }
        guard let role = attribute(kAXRoleAttribute),
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              attribute(kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { return nil }
        let editable = [kAXValueAttribute, kAXSelectedTextAttribute].contains { name in
            var writable: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(field, name as CFString, &writable) == .success &&
                writable.boolValue
        }
        return editable ? field : nil
    }
}
