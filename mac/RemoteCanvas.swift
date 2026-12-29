import AppKit
import SwiftUI

struct CanvasView: NSViewRepresentable {
    let link: ViewerLink
    func makeNSView(context: Context) -> RemoteCanvas {
        let view = RemoteCanvas()
        view.output = { [weak link] in link?.send($0) }
        link.frame = { [weak view] in view?.show($0) }
        if let image = link.lastImage { view.show(image) }
        return view
    }
    func updateNSView(_ nsView: RemoteCanvas, context: Context) {}
}

final class RemoteCanvas: NSView, NSTextInputClient {
    var output: (([UInt8]) -> Void)?
    private let picture = CALayer()
    private var area: NSTrackingArea?
    private var marked = ""
    private var image: CGImage?
    private var button: UInt8 = 0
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
        NotificationCenter.default.removeObserver(self)
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(releaseInput),
                name: NSWindow.didResignKeyNotification, object: window)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow,.mouseMoved,.inVisibleRect], owner: self)
        area = tracking
        addTrackingArea(tracking)
    }
    private func sendPointer(_ value: UInt8) {
        let rect = picture.frame
        guard rect.width > 0 && rect.height > 0 else { return }
        let x = Int((min(1,max(0,(point.x - rect.minX)/rect.width)) * 65535).rounded())
        let y = Int((min(1,max(0,(point.y - rect.minY)/rect.height)) * 65535).rounded())
        button = value
        output?([1, UInt8(x >> 8), UInt8(x & 255), UInt8(y >> 8), UInt8(y & 255), value])
    }
    @objc private func releaseInput() {
        if button != 0 { sendPointer(0) }
        inputContext?.discardMarkedText()
        unmarkText()
    }
    override func resignFirstResponder() -> Bool { releaseInput(); return true }
    private func pointer(_ event: NSEvent, _ value: UInt8) {
        let p = convert(event.locationInWindow, from: nil)
        guard button != 0 || picture.frame.contains(p) else { return }
        point = p
        sendPointer(value)
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pointer(event, event.modifierFlags.contains(.control) ? 2 : 1)
    }
    override func rightMouseDown(with event: NSEvent) { window?.makeFirstResponder(self); pointer(event,2) }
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
    private func shortcut(_ event: NSEvent) {
        let m = event.modifierFlags
        let flags: UInt8 = (m.contains(.command) ? 1 : 0) | (m.contains(.option) ? 2 : 0)
            | (m.contains(.control) ? 4 : 0) | (m.contains(.shift) ? 8 : 0)
        if event.keyCode < 128 { output?([13,UInt8(event.keyCode),flags]) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText(), event.type == .keyDown,
              event.modifierFlags.contains(.command), ![12,13,46,4].contains(event.keyCode),
              !(event.keyCode == 3 && event.modifierFlags.contains(.control)) else { return false }
        shortcut(event)
        return true
    }
    override func keyDown(with event: NSEvent) {
        guard picture.contents != nil else { return }
        if !hasMarkedText() && (!event.modifierFlags.intersection([.command,.control]).isEmpty ||
            [36,48,51,53,76,115,116,117,119,121,123,124,125,126].contains(event.keyCode)) {
            shortcut(event)
        } else { interpretKeyEvents([event]) }
    }
    override func doCommand(by selector: Selector) {
        if let event = NSApp.currentEvent, event.type == .keyDown { shortcut(event) }
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
        unmarkText()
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
