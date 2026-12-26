package dev.palmdeck;

public final class GestureTest implements Gesture.Sink {
    private final Gesture g = new Gesture(this);
    private float x, y, zoom = 1;
    private int sx, sy, taps;
    private String buttons = "";

    public void move(float dx, float dy) { x += dx; y += dy; }
    public void buttons(int mask) { buttons += mask; }
    public void scroll(int dx, int dy) { sx += dx; sy += dy; }
    public void haptic() { taps++; }
    public void pinch(float fx,float fy,float tx,float ty,float factor) { zoom *= factor; }

    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    private void pointer() {
        g.down(9, 240, 10, 0);
        g.up(9, 242, 11, 70);
        check(buttons.equals("10") && x == 0 && y == 0 && taps == 1, "轻点容错");
        g.down(0, 5, 30, 240);
        g.hold(330);
        g.move(0, 15, 30, 340);
        g.hold(600);
        g.up(0, 15, 30, 610);
        check(x > 8 && x < 10 && y == 0 && buttons.equals("10"), "慢滑与过期长按");
        g.down(31, 600, 100, 700);
        g.up(31, 370, 100, 820);
        check(x < -1440 && y == 0 && buttons.equals("10"), "抬手换位、快速跨屏");
    }

    private void twoFingers() {
        g.down(9, 80, 80, 0);
        g.down(1, 30, 10, 40);
        g.up(9, 79, 79, 70);
        g.up(1, 31, 10, 80);
        check(buttons.equals("20") && taps == 1 && x == 0 && y == 0, "双指右键");
        g.down(3, 20, 25, 150);
        g.down(7, 200, 45, 180);
        g.hold(520);
        for (int i = 1; i <= 20; i++) {
            g.pair(3, 20 + i * .25f, 25 - i, 200 + i * .25f, 45 - i);
        }
        g.up(7, 205, 25, 700);
        g.up(3, 40, 70, 740);
        check(sx == 10 && sy == -40 && x == 0 && y == 0 && buttons.equals("20"), "双向滚动与抬手");
        g.down(0, 5, 10, 800);
        g.down(1, 10, 10, 801);
        g.up(0, 5, 10, 840);
        g.up(1, 60, 10, 880);
        check(buttons.equals("20") && x == 0, "双指先后抬起防误触");
    }

    private void scaling() {
        g.down(8, 100, 120, 0);
        g.down(3, 200, 120, 10);
        g.pair(8, 98, 120, 202, 120);
        g.pair(8, 85, 120, 215, 120);
        g.pair(3, 250, 130, 50, 130);
        check(Math.abs(zoom-2) < .001f && sx == 0 && sy == 0, "持续放大，途中换指针顺序");
        g.pair(8, 100, 180, 200, 180);
        g.up(3, 200, 180, 140);
        g.move(8, 73, 96, 160);
        g.up(8, 73, 96, 180);
        check(Math.abs(zoom-1) < .001f && x == 0 && y == 0 && sx == 0 && sy == 0
                && buttons.isEmpty(), "捏回原始比例，抬手不触发滚动、右键或移动");
        g.down(0, 30, 60, 500);
        g.down(1, 30, 160, 520);
        g.pair(0, 30, 50, 30, 150);
        g.pair(0, 30, 30, 30, 145);
        check(sy == -45 && Math.abs(zoom-1) < .001f, "同向滚动不因指距抖动切到缩放");
        g.cancel();
        g.down(0, 30, 60, 800);
        g.down(1, 30, 160, 820);
        g.pair(0, 30, 60, 30, 210);
        check(Math.abs(zoom-1.5f) < .001f && sy == -45, "单指固定，另一指拉开");
        g.cancel();
    }

    private void drag() {
        g.down(8, 10, 10, 0);
        g.hold(329);
        check(buttons.isEmpty(), "未到长按时间");
        g.hold(330);
        g.hold(360);
        g.move(8, 0, 20, 440);
        check(buttons.equals("1") && x < 0 && y > 0, "按住拖动");
        g.up(8, 0, 20, 500);
        check(buttons.equals("10") && taps == 1, "拖动松手");
        g.down(2, 500, 500, 600);
        g.hold(930);
        g.cancel();
        g.cancel();
        g.up(2, 1, 1, 950);
        check(buttons.equals("1010"), "取消释放且只释放一次");
        g.down(1, 1, 1, 1000);
        g.hold(1330);
        g.down(2, 1, 1, 1340);
        g.down(3, 1, 1, 1345);
        g.up(1, 1, 1, 1350);
        g.up(2, 1, 1, 1351);
        g.up(3, 1, 1, 1352);
        check(buttons.equals("101010"), "拖动中出现多指时释放");
    }

    public static void main(String[] args) {
        new GestureTest().pointer();
        new GestureTest().twoFingers();
        new GestureTest().drag();
        new GestureTest().scaling();
        System.out.println("GestureTest PASS");
    }
}
