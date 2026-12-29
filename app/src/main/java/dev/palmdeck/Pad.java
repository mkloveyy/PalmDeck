package dev.palmdeck;

import android.graphics.*;
import android.os.SystemClock;
import android.text.*;
import android.view.*;
import android.view.inputmethod.*;
import android.widget.Toast;

final class Pad extends View implements Gesture.Sink {
    private final MainActivity host;
    private final Link link;
    private final Gesture gesture = new Gesture(this);
    private final Runnable hold = () -> gesture.hold(SystemClock.uptimeMillis());
    private final Runnable coast = new Runnable() {
        @Override public void run() {
            if (gesture.coast(SystemClock.uptimeMillis())) postOnAnimation(this);
        }
    };
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
    private final RectF screen = new RectF();
    private final float dp;
    private final float[] px = new float[32], py = new float[32];
    private Bitmap frame;
    private int frameWidth, frameHeight;
    VideoDecoder decoder;
    private float x, y, height = 900;
    private int buttons, fingers, leftEdge, edge, tool, modifiers;
    private boolean pip, keyboard, extended, inputOnly;
    private float caretX = -1, caretY;
    private ViewState beforeTyping;
    private String metrics = "";
    private static final String[] SHORTCUTS = {"Cmd","Opt","Ctrl","Shift","Esc","Tab","←","↑","↓","→"};
    private static final int[] KEYS = {53,48,123,126,125,124};
    private static final int[] ANSI = {
        0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6,
        29,18,19,20,21,23,22,26,28,25,49
    };
    private void resumeAutoRotation() {
        if (tool == 4) {
            tool = -1;
            haptic();
            host.rotate(true);
        }
    }
    private final Runnable autoRotate = this::resumeAutoRotation;
    private boolean pure, canFocusWindow, pinching, revealing, adaptive, zoomFromPad;
    private int quality = -1;
    private float zoom = 1, centerX = .5f, centerY = .5f, anchorX, anchorY;
    private String zoomLabel = "";
    private long start, pulse;
    private static final int MINT = 0xff78f4ce;

    Pad(MainActivity context, Link link, float x, float y) {
        super(context);
        this.host = context;
        this.link = link;
        this.x = x;
        this.y = y;
        dp = getResources().getDisplayMetrics().density;
        setFocusableInTouchMode(true);
        setContentDescription("Mac 触控板，双指捏合缩放，上方可打开更多工具、放大窗口、打开键盘或切换画面");
        start = SystemClock.uptimeMillis();
    }
    boolean pure() { return pure; }
    boolean displayingAvc() { return !pure && frameWidth > 0 && frame == null; }
    void safeEdges(int left, int right) { leftEdge = left; edge = right; invalidate(); }
    void stats(String value) { metrics = value; invalidate(); }
    void extended(boolean enabled) { extended = enabled; modifiers = 0; invalidate(); }
    void inputOnly(boolean only) {
        inputOnly = only;
        if (only) {
            cancel();
            pure = true;
            clearFrame();
        }
        invalidate();
    }
    void inPip(boolean enabled) {
        cancel();
        pip = enabled;
        if (enabled) keyboardVisible(false);
    }
    void sourceChanged(float x, float y) {
        cancel();
        clearFrame();
        this.x = x;
        this.y = y;
        setZoom(1);
        centerX = centerY = .5f;
        beforeTyping = null;
        caretX = -1;
    }

    // 只记住本地阅读位置，重连不重放输入，也不沿用旧来源的鼠标坐标。
    static final class ViewState {
        final float zoom, centerX, centerY;
        final boolean pure;
        ViewState(Pad pad) {
            zoom = pad.zoom;
            centerX = pad.centerX;
            centerY = pad.centerY;
            pure = pad.pure;
        }
    }
    ViewState saveView() { return beforeTyping != null ? beforeTyping : new ViewState(this); }
    void restoreView(ViewState saved) {
        if (saved == null) return;
        restorePosition(saved);
        if (!inputOnly && pure != saved.pure) {
            pure = saved.pure;
            clearFrame();
            link.video(!pure);
        }
    }
    private void restorePosition(ViewState saved) {
        setZoom(saved.zoom);
        centerX = saved.centerX;
        centerY = saved.centerY;
        invalidate();
    }
    void keyboardVisible(boolean visible) {
        visible &= !pip;
        if (keyboard == visible) return;
        keyboard = visible;
        if (keyboard) followCaret();
        else {
            modifiers = 0;
            caretX = -1;
            if (beforeTyping != null) restorePosition(beforeTyping);
            beforeTyping = null;
        }
        invalidate();
    }
    void caret(float x, float y) {
        // 连续收到同一插入点时，保留用户手动平移或捏合后的画面。
        if (fingers != 0 || (beforeTyping != null && caretX == x && caretY == y)) return;
        caretX = x >= 0 && x <= 1 && y >= 0 && y <= 1 ? x : -1;
        caretY = y;
        followCaret();
    }
    @Override protected void onSizeChanged(int w,int h,int oldW,int oldH) {
        // IME 的可见状态可能先于窗口尺寸变化到达。
        if (keyboard && beforeTyping != null && caretX >= 0) {
            restorePosition(beforeTyping);
            beforeTyping = null;
        }
        followCaret();
    }
    private void followCaret() {
        if (!keyboard || pure || frameWidth == 0 || caretX < 0 || getWidth() == 0 || getHeight() == 0 || pinching) return;
        if (beforeTyping == null) {
            beforeTyping = new ViewState(this);
            // 横屏键盘只留下很窄的预览区，优先让文字填满手机宽度。
            setZoom(Math.max(Math.max(2,zoom),getWidth()/(fitScale()*frameWidth)));
            centerX = caretX;
            centerY = caretY;
        } else {
            // 在可读区内逐字输入不移动画面，越过边缘时才跟随。
            layoutScreen();
            float mx = getWidth()*.25f/screen.width(), my = previewHeight()*.2f/screen.height();
            centerX = clamp(centerX,caretX-mx,caretX+mx);
            centerY = clamp(centerY,caretY-my,caretY+my);
        }
        invalidate();
    }
    boolean holdFrame(TextureView video) {
        if (pure || frameWidth == 0 || (video != null) != displayingAvc()) return false;
        layoutScreen();
        return host.holdFrame(this,video,frame,screen,previewTop(),previewBottom());
    }
    private void clearFrame() {
        if (decoder != null) decoder.reset();
        frame = null;
        frameWidth = frameHeight = 0;
        invalidate();
    }
    void frame(Bitmap bitmap) {
        if (pure) return;
        if (decoder != null) decoder.reset();
        frame = bitmap;
        setFrameSize(bitmap.getWidth(),bitmap.getHeight());
    }
    void videoFrame(int width, int height) {
        // 换分辨率时会短暂无画面，此时抬手不会进入下方的手势处理。
        if (width == 0) cancelGesture();
        frame = null;
        setFrameSize(width,height);
    }
    private void setFrameSize(int width, int height) {
        boolean first = frameWidth == 0;
        frameWidth = width;
        frameHeight = height;
        if (width != 0) {
            this.height = 1440f * height / width;
            if (first) followCaret();
        }
        invalidate();
    }

    private static final Path cursor = new Path();
    static {
        cursor.moveTo(0,0); cursor.lineTo(1,20); cursor.lineTo(6,15);
        cursor.lineTo(10,23); cursor.lineTo(14,21); cursor.lineTo(10,13);
        cursor.lineTo(17,13); cursor.close();
    }
    static void arrow(Canvas c, Paint p) {
        p.setStrokeJoin(Paint.Join.ROUND);
        p.setStyle(Paint.Style.FILL_AND_STROKE);
        p.setColor(0xff071319); p.setStrokeWidth(2.6f); c.drawPath(cursor,p);
        p.setStyle(Paint.Style.FILL); p.setColor(Color.WHITE); c.drawPath(cursor,p);
    }
    private float availableWidth() { return Math.max(1,getWidth()-leftEdge-edge); }
    private float toolbarScale() { return Math.min(dp,availableWidth()/(114-moreLeft())); }
    private float toolbarX() { return getWidth()-edge-108*toolbarScale(); }
    private float rotationLeft() { return !pure && frameWidth != 0 ? -158 : -52; }
    private boolean showQuality() { return quality >= 0 && !pure && frameWidth != 0; }
    private float moreLeft() { return rotationLeft()-(showQuality() ? 104 : 52); }
    private boolean toolbarShown() { return !pip && (!keyboard || getHeight() > 164*dp); }
    private float previewTop() { return toolbarShown() && (host.isPortrait() || keyboard) && getHeight() > 164*dp ? 58*dp : 0; }
    private float keyBarHeight() { return keyboard && extended ? Math.min(46*dp,getHeight()*.4f) : 0; }
    private float statsHeight() { return !pip && !keyboard && !metrics.isEmpty() ? 24*dp : 0; }
    private float previewBottom() { return getHeight()-keyBarHeight()-statsHeight(); }
    private float previewHeight() { return Math.max(1,previewBottom()-previewTop()); }
    void quality(boolean high) {
        if (adaptive) return;
        quality = high ? 1 : 0;
        invalidate();
    }
    void quality(int mode) {
        adaptive = true;
        quality = mode;
        invalidate();
    }

    private static float clamp(float value, float min, float max) {
        return Math.max(min, Math.min(value,max));
    }
    private float fitScale() {
        return Math.min((float)getWidth()/frameWidth, previewHeight()/frameHeight);
    }
    private void layoutScreen() {
        float scale = fitScale()*(pip ? 1 : zoom);
        float w = frameWidth*scale, h = frameHeight*scale;
        float mx = Math.min(.5f,getWidth()/(2*w)), my = Math.min(.5f,previewHeight()/(2*h));
        // 屏幕旋转时只限制当前要绘制的范围，保留上一次缩放的中心。
        float l = getWidth()/2f-clamp(centerX,mx,1-mx)*w;
        float t = previewTop() + previewHeight()/2f - clamp(centerY,my,1-my)*h;
        if (!pip && host.isPortrait() && h < previewHeight()) t = previewTop();
        screen.set(l,t,l+w,t+h);
    }
    private void setZoom(float value) {
        zoom = clamp(value,1,4);
        if (zoom < 1.005f) zoom = 1;
        zoomLabel = Math.round(zoom*100) + "%  还原";
    }
    @Override public void pinch(float fromX,float fromY,float toX,float toY,float factor) {
        if (pure || frameWidth == 0 || getWidth() == 0 || getHeight() == 0) return;
        if (!pinching) {
            layoutScreen();
            // 固定第一次捏合的桌面坐标，越过两侧留黑区域时也不会累积漂移。
            zoomFromPad = host.isPortrait() && fromY*dp > screen.bottom;
            anchorX = zoomFromPad ? x : clamp((fromX*dp-screen.left)/screen.width(),0,1);
            anchorY = zoomFromPad ? y : clamp((fromY*dp-screen.top)/screen.height(),0,1);
            pinching = true;
        }
        setZoom(zoom*factor);
        float scale = fitScale()*zoom;
        centerX = zoomFromPad ? anchorX : anchorX + (getWidth()/2f-toX*dp)/(frameWidth*scale);
        centerY = zoomFromPad ? anchorY : anchorY + (previewTop()+previewHeight()/2f-toY*dp)/(frameHeight*scale);
        layoutScreen();
        invalidate();
    }
    void capabilities() { canFocusWindow = true; invalidate(); }
    void focusWindow(float left,float top,float width,float height) {
        if (pure || frameWidth == 0 || pinching || getWidth()==0 || getHeight()==0) return;
        float fit = fitScale();
        float fw = frameWidth*fit, fh = frameHeight*fit;
        float multiplier = width>0 && height>0 ?
                Math.min(getWidth()/(fw*width),previewHeight()/(fh*height)) : 1;
        if (multiplier < 1.08f) {
            // 窗口原本就接近全屏，优先填满手机宽度，并显示光标所在区域。
            centerX = x;
            centerY = y;
            setZoom(Math.max(1.3f,getWidth()/fw));
        } else {
            centerX = left+width/2;
            centerY = top+height/2;
            setZoom(multiplier);
        }
        layoutScreen();
        invalidate();
    }
    private void followPointer() {
        layoutScreen();
        float mx = Math.max(0,getWidth()/2f-26*dp)/screen.width();
        float my = Math.max(0,previewHeight()/2f-26*dp)/screen.height();
        centerX = clamp(centerX,x-mx,x+mx);
        centerY = clamp(centerY,y-my,y+my);
        layoutScreen();
    }

    @Override protected void onDraw(Canvas c) {
        float w = getWidth(), h = previewBottom();
        if (w < 1 || h < 1) return;
        long now = SystemClock.uptimeMillis();
        boolean visible = !pure && frameWidth != 0;
        if (visible) layoutScreen();
        c.save();
        if (visible && frame == null) {
            // 硬解层在触控板下方。只露出预览区，缩放及光标与 JPEG 使用相同坐标。
            decoder.place(screen);
            c.clipOutRect(screen.left,Math.max(screen.top,previewTop()),screen.right,Math.min(screen.bottom,h));
        }
        c.drawColor(pure || host.isPortrait() ? 0xff0c1c21 : 0xff030607);
        c.restore();
        paint.setStyle(Paint.Style.FILL);
        if (visible) {
            if (!pip && host.isPortrait() && screen.bottom < h) drawTouchArea(c,screen.bottom,w,h,false);
            c.save();
            c.clipRect(0,previewTop(),w,h);
            paint.setColor(Color.WHITE);
            if (frame != null) c.drawBitmap(frame,null,screen,paint);
            if (pip) { c.restore(); return; }
            c.save();
            c.translate(screen.left+screen.width()*x,screen.top+screen.height()*y);
            c.scale(dp*.86f,dp*.86f);
            if (now-pulse < 290 || buttons != 0) {
                paint.setColor(0x8078f4ce);
                c.drawCircle(0,0,15,paint);
                if (buttons == 0) postInvalidateOnAnimation();
            }
            arrow(c,paint);
            c.restore();
            c.restore();
        } else if (pure) {
            drawTouchArea(c,0,w,h,true);
        } else {
            paint.setTextAlign(Paint.Align.CENTER); paint.setTextSize(14*dp); paint.setColor(0xffa6c6c5);
            c.drawText("已连接，正在等待 Mac 画面…",w/2,h/2,paint);
        }
        if (pip) return;
        if (keyBarHeight() > 0) drawShortcuts(c);
        if (statsHeight() > 0) {
            paint.setColor(0xff0d2629);
            c.drawRect(0,h,w,getHeight(),paint);
            paint.setColor(MINT);
            paint.setTextAlign(Paint.Align.CENTER);
            paint.setTextSize(12*dp);
            // 只有 TextureView 确实渲染出画面后，videoFrame 才会设置尺寸。
            String codec = pure ? "仅键鼠" : frameWidth == 0 ? "等待画面" : displayingAvc() ? decoder.codecLabel() : "JPEG";
            String status = (quality == 3 && !pure ? "省流中 · " : "") + codec + " · " + metrics;
            float width = paint.measureText(status);
            if (width > availableWidth()-12*dp) paint.setTextSize(Math.max(1,12*dp*(availableWidth()-12*dp)/width));
            c.drawText(status,leftEdge+availableWidth()/2,h+16*dp,paint);
        }
        for (int i=0; i<32; i++) if ((fingers & 1<<i) != 0) {
            paint.setColor(pure ? 0x4478f4ce : 0x2278f4ce);
            c.drawCircle(px[i],py[i],20*dp,paint);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(dp); paint.setColor(0x9978f4ce);
            c.drawCircle(px[i],py[i],20*dp,paint);
            paint.setStyle(Paint.Style.FILL);
        }
        if (!toolbarShown()) return;
        c.save();
        float scale = toolbarScale();
        c.translate(toolbarX(), 8*scale);
        c.scale(scale,scale);
        toolbarLabel(c,moreLeft(),46,"",false);
        paint.setColor(MINT);
        for (int i=-1; i<=1; i++) c.drawCircle(moreLeft()+23+7*i,21,2.1f,paint);
        float rotateX = rotationLeft();
        toolbarLabel(c,rotateX,46,host.isPortrait() ? "横屏" : "竖屏",false);
        if (showQuality()) toolbarLabel(c,rotateX-52,46,quality == 3 ? "省流" : quality == 2 ? "自动" : quality == 1 ? "高清" : "流畅",quality != 0);
        paint.setColor(0xd516282d);
        if (!pure && frameWidth != 0) {
            c.drawRoundRect(-106,0,-6,42,21,21,paint);
            paint.setTextAlign(Paint.Align.CENTER);
            paint.setTextSize(13);
            paint.setColor(MINT);
            c.drawText(zoom > 1 ? zoomLabel : canFocusWindow ? "放大窗口" : "放大画面",-56,25.5f,paint);
            paint.setColor(0xd516282d);
        }
        c.drawRoundRect(0,0,98,42,21,21,paint);
        paint.setColor(0x4478f4ce); paint.setStrokeWidth(1);
        c.drawLine(49,12,49,30,paint);
        paint.setStyle(Paint.Style.STROKE); paint.setStrokeWidth(1.6f);
        paint.setColor(0xfff0f9f7); c.drawRoundRect(14,14,35,28,2,2,paint);
        paint.setStyle(Paint.Style.FILL);
        for (int row=0;row<2;row++) for (int k=0;k<5;k++) c.drawCircle(17.5f+k*3.5f,17.5f+3.4f*row,.85f,paint);
        c.drawLine(20,24.5f,29,24.5f,paint);
        paint.setStyle(Paint.Style.STROKE); paint.setColor(inputOnly ? 0xff8ba2a1 : MINT);
        c.drawRoundRect(63,13,84,pure ? 26 : 29,2,2,paint);
        if (pure) {
            c.drawLine(73.5f,26,73.5f,30,paint); c.drawLine(68,30,79,30,paint);
        } else {
            c.drawLine(63,23,84,23,paint); c.drawLine(73.5f,23,73.5f,29,paint);
        }
        c.restore();
        if (!keyboard && now-start < 3600 && h > 100*dp) {
            paint.setStyle(Paint.Style.FILL); paint.setColor(0xe01a3033);
            paint.setTextSize(12*dp); paint.setTextAlign(Paint.Align.CENTER);
            String hint = inputOnly ? "Mac 仅允许键鼠操作" : pure ? "已暂停画面传输  ·  右上角恢复桌面" : "双指捏合缩放  ·  同向滚动  ·  返回键断开";
            float half = paint.measureText(hint)/2 + 14*dp;
            c.drawRoundRect(w/2-half,h-47*dp,w/2+half,h-14*dp,18*dp,18*dp,paint);
            paint.setColor(0xffe4f9f7); c.drawText(hint,w/2,h-26*dp,paint);
            postInvalidateDelayed(3650-(now-start));
        }
    }

    private void drawTouchArea(Canvas c,float top,float w,float bottom,boolean onlyPad) {
        paint.setColor(0x39478e8d);
        float step = 17*dp;
        for (float i = w/2%step; i < w; i += step)
            for (float j = top+step/2; j < bottom; j += step) c.drawCircle(i,j,.85f*dp,paint);
        if (bottom-top < 115*dp) return;
        paint.setTextAlign(Paint.Align.CENTER);
        paint.setColor(0xff729896);
        paint.setTextSize(14*dp);
        c.drawText(inputOnly ? "纯触控板 · 仅键鼠" : onlyPad ? "纯触控板" : "触控板",w/2,(top+bottom)/2+4*dp,paint);
    }

    private float keyWidth() { return Math.min(64*dp,availableWidth()/SHORTCUTS.length); }
    private float keyStart() { return leftEdge+(availableWidth()-keyWidth()*SHORTCUTS.length)/2; }
    private void drawShortcuts(Canvas c) {
        float w = keyWidth(), h = keyBarHeight(), top = getHeight()-h;
        paint.setColor(0xff0d2024);
        c.drawRect(0,top,getWidth(),getHeight(),paint);
        paint.setTextAlign(Paint.Align.CENTER);
        for (int i=0; i<SHORTCUTS.length; i++) {
            float l = keyStart()+i*w;
            boolean selected = i<4 && (modifiers & 1<<i) != 0;
            paint.setColor(selected ? MINT : 0xff1e383d);
            c.drawRoundRect(l+1.5f*dp,top+4*dp,l+w-1.5f*dp,getHeight()-4*dp,8*dp,8*dp,paint);
            paint.setColor(selected ? 0xff0c2927 : i<4 ? MINT : Color.WHITE);
            float size = i<6 ? Math.min(13*dp,w*.34f) : Math.min(19*dp,w*.55f);
            paint.setTextSize(Math.min(size,h*.5f));
            c.drawText(SHORTCUTS[i],l+w/2,top+(h-paint.ascent()-paint.descent())/2,paint);
        }
    }

    private void toolbarLabel(Canvas c,float start,float width,String text,boolean selected) {
        paint.setStyle(Paint.Style.FILL);
        boolean saving = "省流".equals(text);
        paint.setColor(saving ? MINT : selected ? 0xff1a4847 : 0xd516282d);
        c.drawRoundRect(start,0,start+width,42,21,21,paint);
        paint.setTextAlign(Paint.Align.CENTER);
        paint.setTextSize(13);
        paint.setColor(saving ? 0xff082922 : selected ? MINT : 0xfff1f9f8);
        c.drawText(text,start+width/2,25.5f,paint);
    }

    private int hit(float x, float y) {
        if (y >= previewBottom()) {
            if (keyBarHeight() == 0 || x < keyStart()) return -1;
            int index = (int)((x-keyStart())/keyWidth());
            return index < SHORTCUTS.length ? 10+index : -1;
        }
        if (!toolbarShown() || y > 54*toolbarScale()) return 0;
        float dx = (x - toolbarX())/toolbarScale();
        float rotate = rotationLeft();
        if (dx >= moreLeft() && dx <= moreLeft()+46) return 6;
        if (dx >= rotate && dx <= rotate+46) return 4;
        if (showQuality() && dx >= rotate-52 && dx <= rotate-6) return 5;
        if (!pure && frameWidth != 0 && dx >= -106 && dx <= -6) return 3;
        if (dx < 0 || dx > 98) return 0;
        return dx < 49 ? 1 : 2;
    }

    @Override public boolean onTouchEvent(MotionEvent e) {
        if (pip || host.holdingFrame()) return true;
        int action = e.getActionMasked(), i = e.getActionIndex(), id = e.getPointerId(i);
        float a = e.getX(i), b = e.getY(i);
        long t = e.getEventTime();
        if (action == MotionEvent.ACTION_CANCEL) { cancel(); return true; }
        if (action == MotionEvent.ACTION_DOWN) {
            int target = hit(a,b);
            // 轻点触控区只停下惯性，工具栏按钮仍然立即生效。
            if (target == 0 && gesture.flinging()) removeCallbacks(coast);
            else cancelGesture();
            tool = target;
            if (tool == 4) postDelayed(autoRotate,ViewConfiguration.getLongPressTimeout());
        }
        if (tool != 0) {
            if (e.getPointerCount() > 1 || hit(a,b) != tool) {
                removeCallbacks(autoRotate);
                tool = -1;
            }
            if (action == MotionEvent.ACTION_UP) {
                removeCallbacks(autoRotate);
                int button = tool;
                tool = 0;
                if (button > 0 && button == hit(a,b)) {
                    haptic();
                    if (button >= 14) key(KEYS[button-14]);
                    else if (button >= 10) {
                        modifiers ^= 1 << (button-10);
                        invalidate();
                    }
                    else if (button == 6) host.showTools();
                    else if (button == 4) host.rotate(false);
                    else if (button == 5) {
                        if (adaptive) link.quality((quality+2)%3);
                        else link.quality(quality == 0);
                    }
                    else if (button == 3) {
                        if (zoom > 1) {
                            setZoom(1);
                            centerX = centerY = .5f;
                            invalidate();
                        } else if (canFocusWindow) link.requestWindow();
                        else focusWindow(0,0,0,0);
                    } else if (button == 1) host.toggleKeyboard();
                    else if (inputOnly) Toast.makeText(host,"Mac 仅允许键鼠操作，请在 Mac 上开启画面共享",Toast.LENGTH_SHORT).show();
                    else {
                        host.hideKeyboard();
                        pure = !pure;
                        keyboardVisible(false);
                        clearFrame();
                        link.video(!pure);
                        start = t;
                        invalidate();
                    }
                }
            }
            return true;
        }
        if (frameWidth == 0 && !pure) return true;
        if (e.getPointerCount()==2 &&
                (action == MotionEvent.ACTION_MOVE || action == MotionEvent.ACTION_POINTER_UP)) {
            gesture.pair(e.getPointerId(0), e.getX(0)/dp, e.getY(0)/dp, e.getX(1)/dp, e.getY(1)/dp,t);
        }
        if (action == MotionEvent.ACTION_DOWN || action == MotionEvent.ACTION_POINTER_DOWN) {
            fingers |= 1<<id;
            px[id]=a; py[id]=b;
            gesture.down(id,a/dp,b/dp,t);
            if (action == MotionEvent.ACTION_DOWN) postDelayed(hold,330);
            else removeCallbacks(hold);
        } else if (action == MotionEvent.ACTION_MOVE) {
            for (int j=0; j<e.getPointerCount(); j++) {
                int k = e.getPointerId(j);
                px[k]=e.getX(j); py[k]=e.getY(j);
                if (e.getPointerCount()==1) gesture.move(k,px[k]/dp,py[k]/dp,t);
            }
        } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_POINTER_UP) {
            removeCallbacks(hold);
            fingers &= ~(1<<id);
            gesture.up(id,a/dp,b/dp,t);
            if (gesture.flinging()) postOnAnimation(coast);
            pinching = false;
        }
        invalidate();
        return true;
    }

    void cancel() {
        modifiers = 0;
        cancelGesture();
    }
    private void cancelGesture() {
        removeCallbacks(hold);
        removeCallbacks(autoRotate);
        removeCallbacks(coast);
        gesture.cancel();
        tool = fingers = 0;
        pinching = revealing = false;
        invalidate();
    }
    @Override public void move(float dx, float dy) {
        float factor = pure ? 1 : zoom;
        x = clamp(x+dx/(1440f*factor),0,1);
        y = clamp(y+dy/(height*factor),0,1);
        if (!pure && zoom > 1 && frameWidth != 0) followPointer();
        link.pointer(x,y,buttons);
    }
    @Override public void buttons(int mask) {
        if (revealing) {
            if (mask == 0) revealing = false;
            return;
        }
        if (mask != 0 && !pure && zoom > 1 && frameWidth != 0) {
            layoutScreen();
            float tx = screen.left+screen.width()*x, ty = screen.top+screen.height()*y;
            if (tx < 0 || ty < previewTop() || tx > getWidth() || ty > previewBottom()) {
                // 不盲点屏幕外的内容。首次轻点只找回指针。
                revealing = true;
                followPointer();
                invalidate();
                return;
            }
        }
        if (mask == 1) host.editorTap();
        buttons = mask;
        link.pointer(x,y,mask);
        pulse = SystemClock.uptimeMillis();
        invalidate();
    }
    @Override public void haptic() { performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP); }
    @Override public void scroll(int dx, int dy) { link.scroll(dx,dy); }

    private void key(int code) {
        if (pip || host.holdingFrame()) return;
        if (modifiers == 0) link.key(code);
        else {
            link.shortcut(code,modifiers);
            modifiers = 0;
            invalidate();
        }
    }
    private void type(String text) {
        if (pip || host.holdingFrame() || text.isEmpty()) return;
        if (modifiers != 0) {
            int index = text.length() == 1 ? "abcdefghijklmnopqrstuvwxyz0123456789 ".indexOf(Character.toLowerCase(text.charAt(0))) : -1;
            if (index >= 0) {
                key(ANSI[index]);
                return;
            }
            // 不把拼音、候选词或整段粘贴拆成多次组合键。
            modifiers = 0;
            invalidate();
        }
        link.text(text);
    }
    @Override public boolean onCheckIsTextEditor() { return !pip; }
    @Override public InputConnection onCreateInputConnection(EditorInfo info) {
        if (pip) return null;
        info.inputType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;
        info.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_FLAG_NO_FULLSCREEN
                | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING | EditorInfo.IME_ACTION_SEND;
        info.initialSelStart = info.initialSelEnd = 0;
        return new BaseInputConnection(this,true) {
            // 拼音候选阶段仅更新本地 composing 区，选定后才发往 Mac。
            @Override public boolean commitText(CharSequence text, int pos) {
                String committed = text.toString();
                BaseInputConnection.removeComposingSpans(getEditable());
                getEditable().clear();
                type(committed);
                return true;
            }
            @Override public boolean finishComposingText() {
                Editable edit = getEditable();
                if (getComposingSpanStart(edit) >= 0) type(edit.toString());
                edit.clear();
                return super.finishComposingText();
            }
            @Override public boolean deleteSurroundingText(int before, int after) {
                if (getEditable().length() > 0) return super.deleteSurroundingText(before,after);
                for (int i=0; i<Math.min(before,32); i++) key(51);
                return true;
            }
            @Override public boolean deleteSurroundingTextInCodePoints(int before,int after) {
                return deleteSurroundingText(before,after);
            }
            @Override public boolean performEditorAction(int action) {
                key(36);
                if (action == EditorInfo.IME_ACTION_SEND) host.dismissTyping();
                return true;
            }
        };
    }
    @Override public boolean onKeyDown(int keyCode, KeyEvent event) {
        if (pip) return super.onKeyDown(keyCode,event);
        switch (keyCode) {
            case KeyEvent.KEYCODE_DEL: key(51); return true;
            case KeyEvent.KEYCODE_ENTER: key(36); return true;
            case KeyEvent.KEYCODE_TAB: key(48); return true;
            case KeyEvent.KEYCODE_ESCAPE: key(53); return true;
            case KeyEvent.KEYCODE_DPAD_LEFT: key(123); return true;
            case KeyEvent.KEYCODE_DPAD_RIGHT: key(124); return true;
            case KeyEvent.KEYCODE_DPAD_DOWN: key(125); return true;
            case KeyEvent.KEYCODE_DPAD_UP: key(126); return true;
            default:
                int unicode = event.getUnicodeChar();
                if (unicode > 0 && Character.isValidCodePoint(unicode)) {
                    type(new String(Character.toChars(unicode)));
                    return true;
                }
                return super.onKeyDown(keyCode,event);
        }
    }
}
