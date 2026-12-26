package dev.palmdeck;

import android.graphics.*;
import android.os.SystemClock;
import android.text.*;
import android.view.*;
import android.view.inputmethod.*;

final class Pad extends View implements Gesture.Sink {
    private final MainActivity host;
    private final Link link;
    private final Gesture gesture = new Gesture(this);
    private final Runnable hold = () -> gesture.hold(SystemClock.uptimeMillis());
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
    private final RectF screen = new RectF();
    private final float dp;
    private final float[] px = new float[32], py = new float[32];
    private Bitmap frame;
    private float x, y, height = 900;
    private int buttons, fingers, edge, tool;
    private void resumeAutoRotation() {
        if (tool == 4) {
            tool = -1;
            haptic();
            host.rotate(true);
        }
    }
    private final Runnable autoRotate = this::resumeAutoRotation;
    private boolean pure, canFocusWindow, pinching, revealing, canSetQuality, hd, zoomFromPad;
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
        setContentDescription("Mac 触控板，双指捏合缩放，右上角放大窗口、打开键盘或切换画面");
        start = SystemClock.uptimeMillis();
    }
    boolean pure() { return pure; }
    void safeEdge(int right) { edge = right; invalidate(); }
    void frame(Bitmap bitmap) {
        if (pure) return;
        frame = bitmap;
        height = 1440f * bitmap.getHeight() / bitmap.getWidth();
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
    private float toolbarX() { return getWidth()-edge-108*dp; }
    private float rotationLeft() { return !pure && frame != null ? -158 : -52; }
    private boolean showQuality() { return canSetQuality && !pure && frame != null; }
    private float previewTop() { return host.isPortrait() && getHeight() > 164*dp ? 58*dp : 0; }
    private float previewHeight() { return getHeight()-previewTop(); }
    void quality(boolean high) {
        canSetQuality = true;
        hd = high;
        invalidate();
    }

    private static float clamp(float value, float min, float max) {
        return Math.max(min, Math.min(value,max));
    }
    private float fitScale() {
        return Math.min((float)getWidth()/frame.getWidth(), previewHeight()/frame.getHeight());
    }
    private void layoutScreen() {
        float scale = fitScale()*zoom;
        float w = frame.getWidth()*scale, h = frame.getHeight()*scale;
        float mx = Math.min(.5f,getWidth()/(2*w)), my = Math.min(.5f,previewHeight()/(2*h));
        // 屏幕旋转时只限制当前要绘制的范围，保留上一次缩放的中心。
        float l = getWidth()/2f-clamp(centerX,mx,1-mx)*w;
        float t = previewTop() + previewHeight()/2f - clamp(centerY,my,1-my)*h;
        if (host.isPortrait() && h < previewHeight()) t = previewTop();
        screen.set(l,t,l+w,t+h);
    }
    private void setZoom(float value) {
        zoom = clamp(value,1,4);
        if (zoom < 1.005f) zoom = 1;
        zoomLabel = Math.round(zoom*100) + "%  还原";
    }
    @Override public void pinch(float fromX,float fromY,float toX,float toY,float factor) {
        if (pure || frame == null || getWidth() == 0 || getHeight() == 0) return;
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
        centerX = zoomFromPad ? anchorX : anchorX + (getWidth()/2f-toX*dp)/(frame.getWidth()*scale);
        centerY = zoomFromPad ? anchorY : anchorY + (previewTop()+previewHeight()/2f-toY*dp)/(frame.getHeight()*scale);
        layoutScreen();
        invalidate();
    }
    void capabilities() { canFocusWindow = true; invalidate(); }
    void focusWindow(float left,float top,float width,float height) {
        if (pure || frame == null || pinching || getWidth()==0 || getHeight()==0) return;
        float fit = fitScale();
        float fw = frame.getWidth()*fit, fh = frame.getHeight()*fit;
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
        float w = getWidth(), h = getHeight();
        if (w < 1 || h < 1) return;
        long now = SystemClock.uptimeMillis();
        c.drawColor(pure || host.isPortrait() ? 0xff0c1c21 : 0xff030607);
        paint.setStyle(Paint.Style.FILL);
        if (!pure && frame != null) {
            layoutScreen();
            if (host.isPortrait() && screen.bottom < h) drawTouchArea(c,screen.bottom,w,h,false);
            c.save();
            c.clipRect(0,previewTop(),w,h);
            paint.setColor(Color.WHITE);
            c.drawBitmap(frame,null,screen,paint);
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
            c.drawText("正在获取 Mac 画面…",w/2,h/2,paint);
        }
        for (int i=0; i<32; i++) if ((fingers & 1<<i) != 0) {
            paint.setColor(pure ? 0x4478f4ce : 0x2278f4ce);
            c.drawCircle(px[i],py[i],20*dp,paint);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(dp); paint.setColor(0x9978f4ce);
            c.drawCircle(px[i],py[i],20*dp,paint);
            paint.setStyle(Paint.Style.FILL);
        }
        c.save();
        c.translate(toolbarX(), 8*dp);
        c.scale(dp,dp);
        float rotateX = rotationLeft();
        toolbarLabel(c,rotateX,46,host.isPortrait() ? "横屏" : "竖屏",false);
        if (showQuality()) toolbarLabel(c,rotateX-52,46,hd ? "高清" : "流畅",hd);
        paint.setColor(0xd516282d);
        if (!pure && frame != null) {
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
        paint.setStyle(Paint.Style.STROKE); paint.setColor(MINT);
        c.drawRoundRect(63,13,84,pure ? 26 : 29,2,2,paint);
        if (pure) {
            c.drawLine(73.5f,26,73.5f,30,paint); c.drawLine(68,30,79,30,paint);
        } else {
            c.drawLine(63,23,84,23,paint); c.drawLine(73.5f,23,73.5f,29,paint);
        }
        c.restore();
        if (now-start < 3600 && h > 100*dp) {
            paint.setStyle(Paint.Style.FILL); paint.setColor(0xe01a3033);
            paint.setTextSize(12*dp); paint.setTextAlign(Paint.Align.CENTER);
            String hint = pure ? "已暂停画面传输  ·  右上角恢复桌面" : "双指捏合缩放  ·  同向滚动  ·  返回键断开";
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
        c.drawText(onlyPad ? "纯触控板" : "触控板",w/2,(top+bottom)/2+4*dp,paint);
    }

    private void toolbarLabel(Canvas c,float start,float width,String text,boolean selected) {
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(selected ? 0xff1a4847 : 0xd516282d);
        c.drawRoundRect(start,0,start+width,42,21,21,paint);
        paint.setTextAlign(Paint.Align.CENTER);
        paint.setTextSize(13);
        paint.setColor(selected ? MINT : 0xfff1f9f8);
        c.drawText(text,start+width/2,25.5f,paint);
    }

    private int hit(float x, float y) {
        float dx = (x - toolbarX())/dp;
        if (y > 54*dp) return 0;
        float rotate = rotationLeft();
        if (dx >= rotate && dx <= rotate+46) return 4;
        if (showQuality() && dx >= rotate-52 && dx <= rotate-6) return 5;
        if (!pure && frame != null && dx >= -106 && dx <= -6) return 3;
        if (dx < 0 || dx > 98) return 0;
        return dx < 49 ? 1 : 2;
    }

    @Override public boolean onTouchEvent(MotionEvent e) {
        int action = e.getActionMasked(), i = e.getActionIndex(), id = e.getPointerId(i);
        float a = e.getX(i), b = e.getY(i);
        long t = e.getEventTime();
        if (action == MotionEvent.ACTION_CANCEL) { cancel(); return true; }
        if (action == MotionEvent.ACTION_DOWN) {
            cancel();
            tool = hit(a,b);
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
                if (button == hit(a,b)) {
                    haptic();
                    if (button == 4) host.rotate(false);
                    else if (button == 5) link.quality(!hd);
                    else if (button == 3) {
                        if (zoom > 1) {
                            setZoom(1);
                            centerX = centerY = .5f;
                            invalidate();
                        } else if (canFocusWindow) link.requestWindow();
                        else focusWindow(0,0,0,0);
                    } else if (button == 1) host.toggleKeyboard();
                    else {
                        host.hideKeyboard();
                        pure = !pure;
                        frame = null;
                        link.video(!pure);
                        start = t;
                        invalidate();
                    }
                }
            }
            return true;
        }
        if (e.getPointerCount()==2 &&
                (action == MotionEvent.ACTION_MOVE || action == MotionEvent.ACTION_POINTER_UP)) {
            gesture.pair(e.getPointerId(0), e.getX(0)/dp, e.getY(0)/dp, e.getX(1)/dp, e.getY(1)/dp);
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
            pinching = false;
        }
        invalidate();
        return true;
    }

    void cancel() {
        removeCallbacks(hold);
        removeCallbacks(autoRotate);
        gesture.cancel();
        tool = fingers = 0;
        pinching = revealing = false;
        invalidate();
    }
    @Override public void move(float dx, float dy) {
        float factor = pure ? 1 : zoom;
        x = clamp(x+dx/(1440f*factor),0,1);
        y = clamp(y+dy/(height*factor),0,1);
        if (!pure && zoom > 1 && frame != null) followPointer();
        link.pointer(x,y,buttons);
    }
    @Override public void buttons(int mask) {
        if (revealing) {
            if (mask == 0) revealing = false;
            return;
        }
        if (mask != 0 && !pure && zoom > 1 && frame != null) {
            layoutScreen();
            float tx = screen.left+screen.width()*x, ty = screen.top+screen.height()*y;
            if (tx < 0 || ty < previewTop() || tx > getWidth() || ty > getHeight()) {
                // 不盲点屏幕外的内容。首次轻点只找回指针。
                revealing = true;
                followPointer();
                invalidate();
                return;
            }
        }
        buttons = mask;
        link.pointer(x,y,mask);
        pulse = SystemClock.uptimeMillis();
        invalidate();
    }
    @Override public void haptic() { performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP); }
    @Override public void scroll(int dx, int dy) { link.scroll(dx,dy); }

    @Override public boolean onCheckIsTextEditor() { return true; }
    @Override public InputConnection onCreateInputConnection(EditorInfo info) {
        info.inputType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;
        info.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_FLAG_NO_FULLSCREEN
                | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING | EditorInfo.IME_ACTION_SEND;
        info.initialSelStart = info.initialSelEnd = 0;
        return new BaseInputConnection(this,true) {
            // 拼音候选阶段仅更新本地 composing 区，选定后才发往 Mac。
            @Override public boolean commitText(CharSequence text, int pos) {
                getEditable().clear();
                if (text.length()>0) link.text(text.toString());
                return true;
            }
            @Override public boolean finishComposingText() {
                Editable edit = getEditable();
                if (edit.length() > 0 && getComposingSpanStart(edit) >= 0) link.text(edit.toString());
                edit.clear();
                return super.finishComposingText();
            }
            @Override public boolean deleteSurroundingText(int before, int after) {
                if (getEditable().length() > 0) return super.deleteSurroundingText(before,after);
                for (int i=0; i<Math.min(before,32); i++) link.key(51);
                return true;
            }
            @Override public boolean deleteSurroundingTextInCodePoints(int before,int after) {
                return deleteSurroundingText(before,after);
            }
            @Override public boolean performEditorAction(int action) { link.key(36); return true; }
        };
    }
    @Override public boolean onKeyDown(int keyCode, KeyEvent event) {
        switch (keyCode) {
            case KeyEvent.KEYCODE_DEL: link.key(51); return true;
            case KeyEvent.KEYCODE_ENTER: link.key(36); return true;
            case KeyEvent.KEYCODE_TAB: link.key(48); return true;
            case KeyEvent.KEYCODE_ESCAPE: link.key(53); return true;
            case KeyEvent.KEYCODE_DPAD_LEFT: link.key(123); return true;
            case KeyEvent.KEYCODE_DPAD_RIGHT: link.key(124); return true;
            case KeyEvent.KEYCODE_DPAD_DOWN: link.key(125); return true;
            case KeyEvent.KEYCODE_DPAD_UP: link.key(126); return true;
            default:
                int unicode = event.getUnicodeChar();
                if (unicode > 0 && Character.isValidCodePoint(unicode)) {
                    link.text(new String(Character.toChars(unicode)));
                    return true;
                }
                return super.onKeyDown(keyCode,event);
        }
    }
}
