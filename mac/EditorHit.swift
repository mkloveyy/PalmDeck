import ApplicationServices
import Foundation

// 鼠标松开后，发送按钮可能消失，聊天框也可能继续保持焦点。先记录点击对象，
// 再用焦点验证编辑权限。控件引用和按钮名称只在 Mac 本地使用。
enum EditorHit {
    case field(AXUIElement), send, other

    static func identify(_ element: AXUIElement, read: (AXUIElement, [String]) -> [Any]?) -> EditorHit? {
        var current = element
        // 图标和文字可能是按钮或文本框的子节点，只检查有限层级。
        for _ in 0..<5 {
            guard let attrs = read(current, [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute]),
                  let role = attrs[0] as? String else { return nil }
            if attrs[1] as? String == kAXSecureTextFieldSubrole { return .other }
            switch role {
            case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
                return .field(current)
            case kAXButtonRole:
                guard let names = read(current, [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute]) else {
                    return .other
                }
                let send = names.compactMap { $0 as? String }.contains { name in
                    let label = name.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
                    return ["发送", "发送消息", "发送信息", "发送按钮", "傳送", "傳送訊息", "send", "sendmessage",
                            "sendbutton", "发送(enter)", "发送（enter）", "send(enter)"].contains(label)
                }
                return send ? .send : .other
            case kAXWindowRole, kAXApplicationRole: return .other
            default:
                guard CFGetTypeID(attrs[2] as CFTypeRef) == AXUIElementGetTypeID() else { return .other }
                current = attrs[2] as! AXUIElement
            }
        }
        return .other
    }

    func action(focus: @autoclosure () -> AXUIElement?) -> UInt8 {
        switch self {
        case .send: return 3
        case .other: return 0
        case .field(let hit):
            guard let field = focus(), CFEqual(field, hit) else { return 0 }
            return 2
        }
    }
}

extension Desktop {
    func editorHit() -> EditorHit? {
        guard let point = editorHitPoint else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.06)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return nil }
        return EditorHit.identify(hit) { element, keys in
            AXUIElementSetMessagingTimeout(element, 0.02)
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result) == .success,
                  let values = result as? [Any], values.count == keys.count else { return nil }
            return values
        }
    }

    func editorAction(_ hit: EditorHit?) -> UInt8? {
        hit?.action(focus: editor())
    }
}
