import AppKit
import ApplicationServices
import ScreenCaptureKit

// 窗口 ID 只在拥有它的进程中有效。切换时按最新的共享列表再次核对。
enum VideoSource: Equatable {
    case main
    case display(CGDirectDisplayID)
    case window(CGWindowID, pid_t)

    // 仅忽略本次启动的遮罩进程，其他应用的置顶窗口仍须参与命中检查。
    static var curtainPID: pid_t?

    static func windows(_ content: SCShareableContent) -> [SCWindow] {
        content.windows.filter {
            $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width >= 40 && $0.frame.height >= 40 &&
            $0.owningApplication != nil && $0.owningApplication?.processID != getpid()
        }
    }

    func filter(in content: SCShareableContent) -> SCContentFilter? {
        switch self {
        case let .window(id, owner):
            guard let window = Self.windows(content).first(where: {
                $0.windowID == id && $0.owningApplication?.processID == owner
            }) else { return nil }
            return SCContentFilter(desktopIndependentWindow: window)
        default:
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
            let excluded = Self.curtainPID.map { pid in
                content.windows.filter { $0.owningApplication?.processID == pid }
            } ?? []
            if Self.curtainPID != nil && excluded.isEmpty { return nil }
            return SCContentFilter(display: display, excludingWindows: excluded)
        }
    }

    var displayID: CGDirectDisplayID {
        if case let .display(id) = self { return id }
        return CGMainDisplayID()
    }

    // 屏幕、窗口和鼠标均使用以主屏左上为原点的全局逻辑点，支持负坐标。
    var bounds: CGRect? {
        if case let .window(id, owner) = self {
            guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[CFString: Any]],
                  let row = info.first, row[kCGWindowNumber] as? UInt32 == id,
                  row[kCGWindowOwnerPID] as? pid_t == owner,
                  row[kCGWindowIsOnscreen] as? Bool == true,
                  let rect = Self.rect(row), !rect.isEmpty else { return nil }
            return rect
        }
        let id = displayID
        guard id != kCGNullDirectDisplay, CGDisplayIsActive(id) != 0 else { return nil }
        let rect = CGDisplayBounds(id)
        return rect.isEmpty ? nil : rect
    }

    private static func rect(_ row: [CFString: Any]) -> CGRect? {
        guard let dictionary = row[kCGWindowBounds] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dictionary)
    }

    // 单窗口采集也能显示被遮住的区域，CGEvent 却会点到实际处于最上方的窗口。
    func accepts(_ point: CGPoint, in bounds: CGRect) -> Bool {
        guard bounds.contains(point) else { return false }
        guard case let .window(id, owner) = self else { return true }
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 0, nil, &count) == .success, count > 0,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[CFString: Any]] else { return false }
        return Self.hitsWindow(id, owner: owner, bounds: bounds, point: point, rows: rows)
    }

    static func hitsWindow(_ id: CGWindowID, owner: pid_t, bounds: CGRect,
                           point: CGPoint, rows: [[CFString: Any]]) -> Bool {
        for row in rows {
            if let curtainPID, row[kCGWindowOwnerPID] as? pid_t == curtainPID { continue }
            guard (row[kCGWindowAlpha] as? Double ?? 1) > 0 else { continue }
            guard let frame = rect(row) else { return false }
            guard frame.contains(point) else { continue }
            return row[kCGWindowNumber] as? UInt32 == id && row[kCGWindowOwnerPID] as? pid_t == owner && frame == bounds
        }
        return false
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func windowRect(_ window: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        AXUIElementSetMessagingTimeout(window, 0.08)
        guard attribute(window, kAXMinimizedAttribute) as? Bool != true,
              let p = attribute(window, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(window, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func raiseWindow() {
        guard case let .window(_, owner) = self, let frame = bounds else { return }
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let list = Self.attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return }
        let matches = list.filter { Self.windowRect($0) == frame }
        guard matches.count == 1, let window = matches.first else { return }
        NSRunningApplication(processIdentifier: owner)?.activate(options: [])
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    func frontWindow() -> CGRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        if case let .window(_, owner) = self, pid != owner { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let ref = Self.attribute(app, kAXFocusedWindowAttribute) ?? Self.attribute(app, kAXMainWindowAttribute),
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return Self.windowRect(ref as! AXUIElement)
    }

    // 全局键盘事件只发给正在查看的前台窗口，避免焦点切到看不到的应用后仍继续输入。
    func acceptsKeys(in frame: CGRect) -> Bool {
        switch self {
        case .main: return true
        case .display: return frontWindow()?.intersects(frame) == true
        case let .window(id, owner):
            guard frontWindow() == frame,
                  let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[CFString: Any]] else { return false }
            return rows.first(where: {
                $0[kCGWindowOwnerPID] as? pid_t == owner && $0[kCGWindowLayer] as? Int == 0
            })?[kCGWindowNumber] as? UInt32 == id
        }
    }
}
