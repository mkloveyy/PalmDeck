package dev.palmdeck;

/** 输入坐标为 dp，时间为 Android 的 uptime 毫秒。 */
final class Gesture {
    interface Sink {
        void move(float dx, float dy);
        void buttons(int mask);
        void scroll(int dx, int dy);
        void haptic();
        void pinch(float fromX, float fromY, float toX, float toY, float factor);
    }

    private static final int HOLD_MS = 330;
    private static final float SLOP = 3.5f;
    private enum Mode { PRESS, MOVE, DRAG, TWO, SCROLL, FLING, PINCH, WAIT_UP, IGNORE }

    private final Sink sink;
    private Mode mode = Mode.IGNORE;
    private int active, first;
    private long started, last;
    private boolean canRightClick, braking;
    private float x1, y1, x2, y2, speed, remainderX, remainderY, vx, vy;

    Gesture(Sink sink) {
        this.sink = sink;
    }

    void down(int id, float x, float y, long time) {
        // Android 的 pointer ID 在 0..31 之间，数组下标会在抬手后改变。
        if (active == 0) {
            braking = flinging();
            first = id;
            x1 = x;
            y1 = y;
            started = last = time;
            speed = 0;
            mode = Mode.PRESS;
        } else if (mode == Mode.PRESS || mode == Mode.MOVE) {
            x2 = x;
            y2 = y;
            last = time;
            vx = vy = remainderX = remainderY = 0;
            canRightClick = mode == Mode.PRESS;
            mode = Mode.TWO;
        } else {
            if (mode == Mode.DRAG) sink.buttons(0);
            mode = Mode.IGNORE;
        }
        active |= 1 << id;
    }

    // 同时读取这一帧的两根手指，避免把先处理的那根手指误认成滚动。
    void pair(int id, float ax, float ay, float bx, float by, long time) {
        if (mode != Mode.TWO && mode != Mode.SCROLL && mode != Mode.PINCH) return;
        float cx = (x1+x2)/2, cy = (y1+y2)/2;
        float nextX = (ax+bx)/2, nextY = (ay+by)/2;
        float span = (float)Math.hypot(x1-x2, y1-y2);
        float nextSpan = (float)Math.hypot(ax-bx, ay-by);
        if (mode == Mode.TWO) {
            float change = Math.abs(nextSpan-span);
            double shift = Math.hypot(nextX-cx, nextY-cy);
            // 按指针 ID 和落指位置比较。两指同向但起步快慢不一时，优先滚动。
            float dx1 = (id == first ? ax : bx)-x1, dy1 = (id == first ? ay : by)-y1;
            float dx2 = (id == first ? bx : ax)-x2, dy2 = (id == first ? by : ay)-y2;
            double shorter = Math.min(Math.hypot(dx1,dy1),Math.hypot(dx2,dy2));
            float dot = dx1*dx2 + dy1*dy2;
            if (shift >= 4 && (shift >= change*.8f || shorter >= 2 && dot > 0)) mode = Mode.SCROLL;
            // 一指先动时多留一点距离等第二指，明确反向捏合则尽早响应。
            else if (change >= (shorter >= 2 && dot < 0 ? 10 : 24)) mode = Mode.PINCH;
            else {
                if (shift >= SLOP || change >= SLOP) canRightClick = false;
                return;
            }
        }
        if (mode == Mode.PINCH) {
            sink.pinch(cx,cy,nextX,nextY,Math.max(12,nextSpan)/Math.max(12,span));
        } else if (nextX != cx || nextY != cy) {
            float dx = (nextX-cx)*2, dy = (nextY-cy)*2;
            scroll(dx,dy);
            // 用两指中心的实际位移估计速度。抬指时坐标常与上一帧相同，不能刷新末次滚动时间。
            long elapsed = Math.max(4,time-last);
            float weight = Math.min(1,elapsed/24f);
            vx += (dx/elapsed-vx)*weight;
            vy += (dy/elapsed-vy)*weight;
            last = time;
        }
        x1 = id == first ? ax : bx;
        y1 = id == first ? ay : by;
        x2 = id == first ? bx : ax;
        y2 = id == first ? by : ay;
    }

    private void scroll(float dx, float dy) {
        remainderX += dx;
        remainderY += dy;
        int sx = Math.round(remainderX), sy = Math.round(remainderY);
        remainderX -= sx;
        remainderY -= sy;
        if (sx != 0 || sy != 0) sink.scroll(sx,sy);
    }

    boolean flinging() { return mode == Mode.FLING; }

    boolean coast(long time) {
        if (!flinging()) return false;
        long elapsed = time-last;
        if (elapsed <= 0) return true;
        // 按时间积分，60/120 Hz 的滑行距离一致。卡顿后停止，避免补发大幅滚动。
        if (elapsed > 96) { mode = Mode.IGNORE; return false; }
        last = time;
        float decay = (float)Math.exp(-elapsed/150f);
        float distance = 150*(1-decay);
        scroll(vx*distance,vy*distance);
        vx *= decay;
        vy *= decay;
        if (Math.hypot(vx,vy) < .04) mode = Mode.IGNORE;
        return flinging();
    }

    void move(int id, float x, float y, long time) {
        if ((active & (1 << id)) == 0 || mode == Mode.IGNORE) return;
        float dx = x - (id == first ? x1 : x2);
        float dy = y - (id == first ? y1 : y2);
        float dist = (float) Math.hypot(dx, dy);
        if (dist == 0) return;
        if (mode == Mode.WAIT_UP) {
            if (dist >= SLOP) mode = Mode.IGNORE;
            return;
        }
        if (mode == Mode.TWO || mode == Mode.SCROLL || mode == Mode.PINCH) return;
        if (mode == Mode.PRESS && dist < SLOP) return;
        if (id == first) {
            x1 = x;
            y1 = y;
        } else {
            x2 = x;
            y2 = y;
        }
        if (mode == Mode.PRESS) mode = Mode.MOVE;
        float sample = dist / Math.max(4, time - last);
        last = time;
        speed = speed == 0 ? sample : .45f * speed + .55f * sample;
        float t = Math.max(0, Math.min(1, (speed - .15f) / 1.55f));
        float gain = .85f + 5.75f * t * t * (3 - 2 * t);
        sink.move(dx * gain, dy * gain);
    }

    void hold(long time) {
        if (mode != Mode.PRESS || time - started < HOLD_MS) return;
        mode = Mode.DRAG;
        last = time;
        sink.buttons(1);
        sink.haptic();
    }

    void up(int id, float x, float y, long time) {
        if ((active & (1 << id)) == 0) return;
        move(id, x, y, time);
        active &= ~(1 << id);
        if (mode == Mode.TWO) {
            mode = canRightClick ? Mode.WAIT_UP : Mode.IGNORE;
            return;
        }
        if (mode == Mode.SCROLL) {
            if (active != 0) return;
            double speed = Math.hypot(vx,vy);
            if (time-last <= 60 && speed >= .5) {
                float scale = (float)Math.min(1,4/speed);
                vx *= scale;
                vy *= scale;
                last = time;
                mode = Mode.FLING;
                return;
            }
        }
        if (mode == Mode.DRAG) {
            sink.buttons(0);
        } else if ((mode == Mode.PRESS && !braking || mode == Mode.WAIT_UP) && time - started < HOLD_MS) {
            sink.buttons(mode == Mode.PRESS ? 1 : 2);
            sink.buttons(0);
            sink.haptic();
        }
        // 滚动结束后，剩余的手指必须先抬起，避免误移和误点。
        mode = Mode.IGNORE;
    }

    void cancel() {
        if (mode == Mode.DRAG) sink.buttons(0);
        mode = Mode.IGNORE;
        active = 0;
    }
}
