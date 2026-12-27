package dev.palmdeck;

public final class EditorFocusTest {
    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }

    public static void main(String[] args) {
        EditorFocus editor = new EditorFocus();
        check(editor.update(1), "旧 Mac 首次进入编辑状态");
        editor.tap();
        check(!editor.update(1), "旧 Mac 保持焦点不重弹");
        check(!editor.update(0) && editor.update(1), "离开后重新进入");
        editor.reset();
        editor.tap();
        check(editor.update(2) && !editor.update(2), "只响应一次输入框点击");
        editor.dismiss();
        editor.tap();
        check(editor.update(2), "重新点击同一输入框");
        editor.tap();
        check(!editor.update(3) && !editor.update(1) && !editor.update(2), "远程发送后保留焦点不重弹");
        editor.tap();
        editor.dismiss();
        check(!editor.update(2), "手动收起或手机发送后忽略延迟点击回报");
        editor.tap();
        check(editor.update(2), "新点击仍可重新输入");
        editor.tap();
        editor.hidden();
        check(!editor.update(2), "系统收起键盘后忽略迟到的点击回报");
        editor.tap();
        editor.reset();
        check(!editor.update(2), "切换来源后忽略上次点击");
        System.out.println("EditorFocus 旧版焦点、明确点击、发送、收起及延迟回报检查通过");
    }
}
