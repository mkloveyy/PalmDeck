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
            g.pair(3, 20 + i * .25f, 25 - i, 200 + i * .25f, 45 - i, 180 + i*16);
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
        g.pair(8, 98, 120, 202, 120, 26);
        g.pair(8, 85, 120, 215, 120, 42);
        g.pair(3, 250, 130, 50, 130, 58);
        check(Math.abs(zoom-2) < .001f && sx == 0 && sy == 0, "持续放大，途中换指针顺序");
        g.pair(8, 100, 180, 200, 180, 122);
        g.up(3, 200, 180, 140);
        g.move(8, 73, 96, 160);
        g.up(8, 73, 96, 180);
        check(Math.abs(zoom-1) < .001f && x == 0 && y == 0 && sx == 0 && sy == 0
                && buttons.isEmpty() && !g.flinging(), "捏回原始比例，抬手不触发滚动、右键或移动");
        g.down(0, 30, 60, 500);
        g.down(1, 30, 160, 520);
        g.pair(0, 30, 50, 30, 150, 536);
        g.pair(0, 30, 30, 30, 145, 552);
        check(sy == -45 && Math.abs(zoom-1) < .001f, "同向滚动不因指距抖动切到缩放");
        g.cancel();
        g.down(0, 30, 60, 800);
        g.down(1, 30, 160, 820);
        g.pair(0, 30, 60, 30, 210, 836);
        check(Math.abs(zoom-1.5f) < .001f && sy == -45, "单指固定，另一指拉开");
        g.cancel();
    }

    private void unevenScroll() {
        g.down(8, 80, 100, 0);
        g.down(3, 80, 190, 10);
        g.pair(3, 80, 206, 80, 103, 18);
        g.pair(8, 80, 120, 80, 225, 34);
        check(sy == 55 && zoom == 1, "同向下滑起步不等速，指针顺序变化也不放大");
        g.cancel();
        g.down(0, 80, 100, 100);
        g.down(1, 80, 190, 110);
        g.pair(0, 80, 100, 80, 202, 118);
        check(zoom == 1 && sy == 55, "一指先动时等另一指，暂不放大");
        g.pair(0, 80, 112, 80, 214, 126);
        check(sy == 91 && zoom == 1, "另一指跟上后补齐滚动距离");
        g.cancel();
        g.down(0, 80, 100, 200);
        g.down(1, 180, 100, 210);
        g.pair(0, 76, 96, 184, 96, 218);
        g.pair(0, 75, 80, 185, 80, 226);
        check(sy == 51 && zoom == 1, "上滑起步轻微外张不缩放");
        g.cancel();
        g.down(0, 80, 100, 300);
        g.down(1, 180, 100, 310);
        g.pair(0, 86, 100, 174, 100, 326);
        check(Math.abs(zoom-.88f) < .001f && sy == 51, "明确向内捏合仍能缩小");
    }

    private void flick(int stepMs, int release) {
        g.down(0,20,120,0);
        g.down(1,100,120,4);
        for (int i = 1; i <= 4; i++)
            g.pair(0,20+i*4,120-i*12,100+i*4,120-i*12,4+i*stepMs);
        g.pair(0,36,72,116,72,release-4);
        g.up(1,116,72,release-4);
        check(!g.flinging(), "单指尚未离开");
        g.up(0,36,72,release);
    }

    private int coast(int interval) {
        flick(16,80);
        check(sx == 32 && sy == -96 && g.flinging(), "双指快速滑动后启动惯性");
        int first = 0;
        for (int t = interval; t <= 1000; t += interval) {
            int prev = sy;
            boolean running = g.coast(80+t);
            check(sy <= prev, "滑行保持方向");
            if (t == interval) first = prev-sy;
            if (t >= 160) check(prev-sy < first, "滑行自然减速");
            if (!running) break;
        }
        check(!g.flinging() && sy < -200 && sy > -700 && sx > 64 && buttons.isEmpty(), "滑行自行停止");
        return sy;
    }

    private void stopScroll() {
        flick(16,80);
        g.coast(96);
        int stop = sy;
        g.down(0,20,120,100);
        g.up(0,20,120,140);
        check(!g.coast(144) && sy == stop && buttons.isEmpty(), "轻触刹车不点击");
        g.down(0,20,120,180);
        g.up(0,20,120,200);
        check(buttons.equals("10"), "再次轻触恢复点击");
        flick(16,80);
        g.cancel();
        check(!g.coast(96), "取消手势后不能续滚");
        flick(16,80);
        stop = sy;
        check(!g.coast(280) && sy == stop, "卡顿后不补滚");
        flick(16,240);
        check(!g.flinging(), "按住再抬起不惯性滚动");
        flick(80,340);
        check(!g.flinging(), "慢速滚动时精准停止");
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
        new GestureTest().unevenScroll();
        new GestureTest().stopScroll();
        check(Math.abs(new GestureTest().coast(8)-new GestureTest().coast(16)) <= 1, "滑行距离不依赖刷新率");
        System.out.println("GestureTest PASS");
    }
}
