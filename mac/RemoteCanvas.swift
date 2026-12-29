import AppKit
import SwiftUI

struct CanvasView: NSViewRepresentable {
    @ObservedObject var link: ViewerLink
    func makeNSView(context: Context) -> RemoteCanvas {
        let view = RemoteCanvas()
        view.output = { [weak link] in link?.input($0) }
        view.remoteInput = link.remoteInput
        view.configureSwitching(link)
        link.frame = { [weak view] in view?.show($0) }
        if let image = link.lastImage { view.show(image) }
        return view
    }
    func updateNSView(_ nsView: RemoteCanvas, context: Context) {
        nsView.remoteInput = link.remoteInput
        nsView.configureSwitching(link)
    }
    static func dismantleNSView(_ view: RemoteCanvas, coordinator: ()) { view.stopRouting() }
}

final class RemoteCanvas: NSView, NSTextInputClient {
    var output: (([UInt8]) -> Void)?
    var remoteInput = true { didSet { if oldValue != remoteInput { releaseInput(); startRouting() } } }
    // 全键盘模式要求显式点击画面。普通文字仍走所选输入法。
    var switchEnabled = false
    private(set) var mode = ViewerLink.KeyboardMode.local
    private var engaged = false
    private var acceptsKeys: Bool { mode != .full || engaged }
    private var routedKeys = Set<UInt16>()
    private var switchModifier: NSEvent.ModifierFlags?
    private var keyboardTap: CFMachPort?
    private var unavailable: (() -> Void)?
    private weak var session: ViewerLink?

    func configureSwitching(_ link: ViewerLink) {
        session = link
        guard switchEnabled != link.canSwitchApps || mode != link.keyboardMode else { return }
        stopRouting()
        switchEnabled = link.canSwitchApps
        mode = link.keyboardMode
        unavailable = { [weak link, mode] in
            DispatchQueue.main.async {
                guard let link, link.keyboardMode == mode else { return }
                link.keyboardUnavailable()
            }
        }
        startRouting()
    }

    @objc private func startRouting() {
        guard keyboardTap == nil, switchEnabled, mode != .local, engaged, window?.isKeyWindow == true,
              window?.firstResponder === self, NSApp.isActive else { return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        guard AXIsProcessTrusted(), let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
              place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
              callback: { _,type,event,context in
                let pass = Unmanaged.passUnretained(event)
                guard let context else { return pass }
                let view = Unmanaged<RemoteCanvas>.fromOpaque(context).takeUnretainedValue()
                guard type == .keyDown || type == .keyUp else {
                    view.stopRouting()
                    view.unavailable?()
                    return pass
                }
                guard view.window?.isKeyWindow == true, view.window?.firstResponder === view, NSApp.isActive,
                      view.switchEnabled, view.acceptsKeys, view.session?.canSwitchApps == true,
                      view.session?.keyboardMode == view.mode, let key = NSEvent(cgEvent: event) else { return pass }
                if type == .keyUp {
                    return view.routedKeys.remove(key.keyCode) != nil ? nil : pass
                }
                guard view.routeSystemShortcut(key) else { return pass }
                view.routedKeys.insert(key.keyCode)
                return nil
              }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        else { unavailable?(); return }
        keyboardTap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else { stopRouting(); unavailable?(); return }
        if mode == .full { session?.keyboardEngaged = true }
    }

    @objc func stopRouting() {
        session?.exchange.cancelPaste()
        if let tap = keyboardTap {
            CFMachPortInvalidate(tap)
            keyboardTap = nil
            if mode == .full {
                DispatchQueue.main.async { [weak self, weak session] in
                    if self?.keyboardTap == nil || self?.mode != .full { session?.keyboardEngaged = false }
                }
            }
        }
        routedKeys.removeAll()
        engaged = false
        endSwitch(cancel: true)
    }
    deinit { if let tap = keyboardTap { CFMachPortInvalidate(tap) } }

    private func step(_ modifier: NSEvent.ModifierFlags, reverse: Bool) {
        switchModifier = modifier
        output?([13,55,reverse ? 9 : 1])
    }
    private func endSwitch(cancel: Bool) {
        guard switchModifier != nil else { return }
        switchModifier = nil
        output?([13,55,cancel ? 8 : 0])
    }
    override func flagsChanged(with event: NSEvent) {
        if let modifier = switchModifier, !event.modifierFlags.contains(modifier) { endSwitch(cancel: false) }
        super.flagsChanged(with: event)
    }
    // 只在系统分发前接管已支持的组合键。锁屏、截图、强制退出和普通输入留给系统分发。
    func routeSystemShortcut(_ event: NSEvent) -> Bool {
        guard switchEnabled, mode != .local, engaged, event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
        if event.keyCode == 48 && flags.subtracting(.shift) == .command {
            step(.command, reverse: flags.contains(.shift))
            return true
        }
        guard mode == .full else { return false }
        switch (event.keyCode, flags) {
        case (49, .command), (49, .control),
             (50, .command), (50, [.command,.shift]), (3, [.control,.command]),
             (123...126, .control), (12, .command), (13, .command), (46, .command), (4, .command):
            // 避免按住 ⌘W 或 ⌘Q 连续关闭多个远程窗口或应用。
            if !event.isARepeat || ![12,13].contains(event.keyCode) { shortcut(event) }
            return true
        default: return false
        }
    }

    private func handleSwitcher(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, switchModifier != nil { endSwitch(cancel: true); return true }
        let flags = event.modifierFlags.intersection([.option,.command,.control])
        guard switchEnabled, event.keyCode == 48, flags == .option || (mode != .local && engaged && flags == .command)
        else { return false }
        step(flags, reverse: event.modifierFlags.contains(.shift))
        return true
    }

    private let picture = CALayer()
    private var area: NSTrackingArea?
    private var marked = ""
    private var image: CGImage?
    private var button: UInt8 = 0
    private var commandClick: NSPoint?
    private var point = NSPoint.zero
    private var wheel = CGPoint.zero
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        picture.contentsGravity = .resizeAspect
        layer?.addSublayer(picture)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.image = image
        picture.contents = image
        picture.frame = Self.fit(CGSize(width: image.width, height: image.height), in: bounds)
        CATransaction.commit()
    }
    static func fit(_ image: CGSize, in bounds: CGRect) -> CGRect {
        let scale = min(bounds.width / image.width, bounds.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: bounds.midX - size.width/2, y: bounds.midY - size.height/2, width: size.width, height: size.height)
    }
    override func layout() {
        super.layout()
        if let image { show(image) }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopRouting()
        NotificationCenter.default.removeObserver(self)
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(startRouting),
                name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(startRouting),
                name: NSApplication.didBecomeActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(stopRouting),
                name: NSApplication.willResignActiveNotification, object: nil)
            startRouting()
            NotificationCenter.default.addObserver(self, selector: #selector(releaseInput),
                name: NSWindow.didResignKeyNotification, object: window)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow,.mouseMoved,.mouseEnteredAndExited,.inVisibleRect], owner: self)
        area = tracking
        addTrackingArea(tracking)
    }
    private func sendPointer(_ value: UInt8, modifiers: NSEvent.ModifierFlags = []) {
        let rect = picture.frame
        guard rect.width > 0 && rect.height > 0 else { return }
        let x = Int((min(1,max(0,(point.x - rect.minX)/rect.width)) * 65535).rounded())
        let y = Int((min(1,max(0,(point.y - rect.minY)/rect.height)) * 65535).rounded())
        // 低两位是按钮，其余四位与键盘修饰键一致。老主机只接受 0、1、2。
        let flags: UInt8 = (button != 0 || value != 0) && session?.supportsPointerModifiers == true
            ? Self.modifiers(modifiers) : 0
        if value == 0 { commandClick = nil }
        button = value
        output?([1, UInt8(x >> 8), UInt8(x & 255), UInt8(y >> 8), UInt8(y & 255), value | (flags << 2)])
    }
    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.startRouting() }
        return true
    }
    @objc private func releaseInput() {
        stopRouting()
        if button != 0 { sendPointer(0) }
        inputContext?.discardMarkedText()
        unmarkText()
    }
    override func resignFirstResponder() -> Bool { releaseInput(); return true }
    private func pointer(_ event: NSEvent, _ value: UInt8) {
        let p = convert(event.locationInWindow, from: nil)
        guard button != 0 || picture.frame.contains(p) else { return }
        var flags = event.modifierFlags
        // 网页可能按 mouseUp 判断是否打开新标签。仅保留原地左键点击的 ⌘，拖动仍跟随当前按键。
        if event.type == .leftMouseDown {
            commandClick = value == 1 && flags.contains(.command) ? p : nil
        } else if let start = commandClick {
            if hypot(p.x - start.x, p.y - start.y) > 3 { commandClick = nil }
            else if event.type == .leftMouseUp && button == 1 { flags.insert(.command) }
        }
        point = p
        sendPointer(value, modifiers: flags)
    }
    override func mouseExited(with event: NSEvent) {
        if mode == .full { stopRouting(); inputContext?.discardMarkedText(); unmarkText() }
    }
    private func focusCanvas(_ event: NSEvent) {
        guard picture.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        window?.makeFirstResponder(self)
        if mode != .local {
            engaged = true
            startRouting()
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseDown, session?.ready == true else { return false }
        return picture.frame.contains(convert(event.locationInWindow, from: nil))
    }
    override func mouseDown(with event: NSEvent) {
        focusCanvas(event)
        pointer(event, event.modifierFlags.contains(.control) ? 2 : 1)
    }
    override func rightMouseDown(with event: NSEvent) { focusCanvas(event); pointer(event,2) }
    override func mouseUp(with event: NSEvent) { pointer(event,0) }
    override func rightMouseUp(with event: NSEvent) { pointer(event,0) }
    override func mouseMoved(with event: NSEvent) { pointer(event,0) }
    override func mouseDragged(with event: NSEvent) { if button != 0 { pointer(event,button) } }
    override func rightMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func scrollWheel(with event: NSEvent) {
        guard picture.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        pointer(event,button)
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 14
        wheel.x += event.scrollingDeltaX * scale
        wheel.y += event.scrollingDeltaY * scale
        let dx = Int16(clamping: Int(wheel.x)), dy = Int16(clamping: Int(wheel.y))
        wheel.x -= CGFloat(dx)
        wheel.y -= CGFloat(dy)
        if dx != 0 || dy != 0 {
            output?([2,UInt8(truncatingIfNeeded: dx >> 8),UInt8(truncatingIfNeeded: dx),
                      UInt8(truncatingIfNeeded: dy >> 8),UInt8(truncatingIfNeeded: dy)])
        }
    }
    private static func modifiers(_ m: NSEvent.ModifierFlags) -> UInt8 {
        return (m.contains(.command) ? 1 : 0) | (m.contains(.option) ? 2 : 0)
            | (m.contains(.control) ? 4 : 0) | (m.contains(.shift) ? 8 : 0)
    }
    private func shortcut(_ event: NSEvent) {
        if event.keyCode < 128 { output?([13,UInt8(event.keyCode),Self.modifiers(event.modifierFlags)]) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard acceptsKeys, window?.firstResponder === self, event.type == .keyDown else { return false }
        if handleSwitcher(event) { return true }
        guard !hasMarkedText(),
              event.modifierFlags.contains(.command), ![12,13,46,4].contains(event.keyCode),
              !(event.keyCode == 3 && event.modifierFlags.contains(.control)) else { return false }
        shortcut(event)
        return true
    }
    override func keyDown(with event: NSEvent) {
        guard acceptsKeys, picture.contents != nil, !handleSwitcher(event) else { return }
        if remoteInput || (!hasMarkedText() && (!event.modifierFlags.intersection([.command,.control]).isEmpty ||
            [36,48,51,53,76,115,116,117,119,121,123,124,125,126,96,97,98,99,100,101,103,109,111,118,120,122].contains(event.keyCode))) {
            shortcut(event)
        } else { interpretKeyEvents([event]) }
    }
    override func doCommand(by selector: Selector) {
        if acceptsKeys, let event = NSApp.currentEvent, event.type == .keyDown { shortcut(event) }
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
        unmarkText()
        guard acceptsKeys else { return }
        let text = (string as? NSAttributedString)?.string ?? (string as? String ?? "")
        var bytes = [UInt8]()
        func flush() {
            if !bytes.isEmpty { output?([3,UInt8(bytes.count >> 8),UInt8(bytes.count & 255)] + bytes) }
            bytes.removeAll(keepingCapacity: true)
        }
        for scalar in text.unicodeScalars {
            if bytes.count + scalar.utf8.count > 8192 { flush() }
            bytes.append(contentsOf: scalar.utf8)
        }
        flush()
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String ?? "")
    }
    func unmarkText() { marked = "" }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { NSRange(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { NSRange(location: marked.utf16.count, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard hasMarkedText(), range.location <= marked.utf16.count, range.length <= marked.utf16.count - range.location else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string: marked).attributedSubstring(from: range)
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = NSRect(x: point.x, y: point.y, width: 1, height: 18)
        return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
    }
}
