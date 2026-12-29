import ApplicationServices
import Foundation

// 只用本进程和系统 AX 引用作身份标记。所有属性都来自模拟数据，不查询桌面。
@main
enum EditorHitTest {
    static func main() {
        let label = AXUIElementCreateSystemWide()
        let control = AXUIElementCreateApplication(getpid())
        func hit(_ role: String, subrole: String = "", names: [String] = []) -> EditorHit? {
            EditorHit.identify(label) { element, keys in
                if keys == [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute] {
                    if CFEqual(element, label) { return [kAXStaticTextRole, "", control] }
                    return [role, subrole, NSNull()]
                }
                precondition(role == kAXButtonRole && CFEqual(element, control))
                precondition(keys == [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute])
                return names
            }
        }
        for role in [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole] {
            let field = hit(role)
            precondition(field?.action(focus: control) == 2)
            precondition(field?.action(focus: label) == 0)
            precondition(field?.action(focus: nil) == 0)
        }
        precondition(hit(kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole)?.action(focus: control) == 0)
        for names in [["发送"], ["", "发送消息"], ["", "", "send-button"], ["Send message"], ["傳送"]] {
            precondition(hit(kAXButtonRole, names: names)?.action(focus: control) == 3)
        }
        for name in ["取消发送", "发送记录", "resend", "Send later", ""] {
            precondition(hit(kAXButtonRole, names: [name])?.action(focus: control) == 0)
        }
        precondition(hit(kAXWindowRole)?.action(focus: control) == 0)
        precondition(EditorHit.identify(label) { _, _ in nil } == nil)
        var calls = 0
        let cycle = EditorHit.identify(label) { _, _ in
            calls += 1
            return [kAXGroupRole, "", label]
        }
        precondition(cycle?.action(focus: control) == 0 && calls == 5)
        print("编辑控件命中、焦点匹配、发送按钮、密码框与异常层级检查通过")
    }
}
