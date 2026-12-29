package dev.palmdeck;

// 每个连接独立保存。旧 Mac 只报告焦点，新 Mac 还会确认这一次实际点到了哪里。
final class EditorFocus {
    private boolean focused, tapped;

    void tap() { tapped = true; }
    void hidden() { tapped = false; }
    void reset() { focused = tapped = false; }
    void dismiss() {
        focused = true;
        tapped = false;
    }

    boolean update(int action) {
        // 手动收起或发送后，迟到的点击回报不能重新打开键盘。
        boolean show = (action == 1 && !focused) || (action == 2 && tapped);
        focused = action != 0;
        tapped = false;
        return show;
    }
}
