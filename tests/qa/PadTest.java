package dev.palmdeck;

import android.graphics.*;
import android.os.SystemClock;
import android.view.MotionEvent;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import java.io.FileOutputStream;
import java.lang.reflect.Field;
import java.nio.charset.StandardCharsets;
import java.util.Deque;
import java.util.concurrent.TimeUnit;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;
import org.robolectric.shadows.ShadowChoreographer;
import org.robolectric.shadows.ShadowLooper;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, qualifiers = "w390dp-h820dp-port-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class PadTest {
    private ActivityController<MainActivity> activity;
    private Pad pad;
    private Link link;
    private Deque<byte[]> packets;

    private static Field field(Class<?> type, String name) throws Exception {
        Field f = type.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    @Before @SuppressWarnings("unchecked") public void setup() throws Exception {
        activity = Robolectric.buildActivity(MainActivity.class).setup();
        link = new Link(null, "100.100.10.1", "100.100.10.2");
        field(Link.class,"extended").setBoolean(link,true);
        packets = (Deque<byte[]>)field(Link.class,"queue").get(link);
        pad = new Pad(activity.get(),link,.36f,.42f);
        pad.extended(true);
        pad.capabilities();
        pad.quality(true);
        pad.layout(0,0,780,930);
        Bitmap bitmap = Bitmap.createBitmap(1440,900,Bitmap.Config.ARGB_8888);
        bitmap.eraseColor(0xff245565);
        Canvas desktop = new Canvas(bitmap);
        Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        paint.setColor(0xfff3fbfa);
        desktop.drawRoundRect(510,234,1074,666,22,22,paint);
        paint.setColor(0xff247065);
        paint.setTextSize(22);
        desktop.drawText("备忘录    /    模拟画面",574,304,paint);
        paint.setColor(0xff132c35);
        paint.setTextSize(40);
        desktop.drawText("周末徒步",574,382,paint);
        paint.setTextSize(32);
        String text = "明天 10 点集合";
        desktop.drawText(text,788-paint.measureText(text),461,paint);
        paint.setColor(0xff218c74);
        desktop.drawRect(791,430,794,470,paint);
        pad.frame(bitmap);
    }
    @After public void tearDown() { link.close(); activity.close(); }

    private void tap(float x, float y) {
        long t = SystemClock.uptimeMillis();
        for (int action : new int[]{MotionEvent.ACTION_DOWN,MotionEvent.ACTION_UP}) {
            MotionEvent event = MotionEvent.obtain(t,t,action,x,y,0);
            assertTrue(pad.dispatchTouchEvent(event));
            event.recycle();
        }
    }
    private void tapKey(int index) {
        tap((index+.5f)*pad.getWidth()/10,pad.getHeight()-44);
    }
    private void capture(String name) throws Exception {
        Bitmap image = Bitmap.createBitmap(pad.getWidth(),pad.getHeight(),Bitmap.Config.ARGB_8888);
        pad.draw(new Canvas(image));
        try (FileOutputStream out = new FileOutputStream(name+".png")) {
            assertTrue(image.compress(Bitmap.CompressFormat.PNG,100,out));
        }
    }

    @Test public void qualityCycleUsesNegotiatedModes() throws Exception {
        tap(190,58);
        assertArrayEquals(new byte[]{10,0},packets.removeFirst());
        pad.quality(false);
        tap(190,58);
        assertArrayEquals(new byte[]{10,1},packets.removeFirst());
        field(Link.class,"features").setBoolean(link,true);
        pad.quality(2);
        pad.quality(false); // 延迟的旧版画质确认不覆盖自动模式。
        capture("quality-auto");
        for (int next : new int[]{1,0,2}) {
            tap(190,58);
            assertArrayEquals(new byte[]{10,(byte)next},packets.removeFirst());
            pad.quality(next);
        }
        assertTrue(packets.isEmpty());
    }

    @Test public void momentumStopsOnTouchAndSourceChange() {
        ShadowChoreographer.setPaused(true);
        activity.get().setContentView(pad);
        ShadowLooper.idleMainLooper(32,TimeUnit.MILLISECONDS);
        for (int attempt = 0; attempt < 2; attempt++) {
            ActivityTest.twoFingers(pad,48,48,-160);
            packets.clear();
            for (int i = 0; i < 12 && packets.isEmpty(); i++)
                ShadowLooper.idleMainLooper(16,TimeUnit.MILLISECONDS);
            assertFalse("双指离开后继续滚动",packets.isEmpty());
            for (byte[] packet : packets) {
                assertEquals(2,packet[0]);
                assertEquals(-1,packet[3]);
            }
            packets.clear();
            if (attempt == 0) tap(360,410);
            else pad.sourceChanged(.5f,.5f);
            ShadowLooper.idleMainLooper(300,TimeUnit.MILLISECONDS);
            assertTrue("停止惯性后不能补滚或误点",packets.isEmpty());
        }
    }

    @Test public void oneShotModifiersAndComposingText() throws Exception {
        pad.keyboardVisible(true);
        pad.caret(.55f,.5f);
        InputConnection ime = pad.onCreateInputConnection(new EditorInfo());
        tapKey(0); // Cmd
        tapKey(3); // Shift
        capture("keyboard-shortcuts");
        assertTrue(packets.isEmpty());
        ime.commitText("Z",1);
        assertArrayEquals(new byte[]{13,6,9},packets.removeFirst());
        ime.commitText("z",1);
        assertArrayEquals(new byte[]{3,0,1,'z'},packets.removeFirst());
        tapKey(1); tapKey(2); tapKey(6); // Option + Ctrl + ←
        assertArrayEquals(new byte[]{13,123,6},packets.removeFirst());
        tapKey(5);
        assertArrayEquals(new byte[]{4,48},packets.removeFirst());
        tapKey(0);
        ime.setComposingText("nihao",1);
        assertTrue(packets.isEmpty());
        ime.commitText("你好",1);
        ime.finishComposingText();
        byte[] message = packets.removeFirst();
        assertEquals("你好",new String(message,3,message.length-3,StandardCharsets.UTF_8));
        ime.commitText("c",1);
        assertArrayEquals(new byte[]{3,0,1,'c'},packets.removeFirst());
        tapKey(0);
        pad.keyboardVisible(false);
        ime.commitText("g",1);
        assertArrayEquals(new byte[]{3,0,1,'g'},packets.removeFirst());
        assertTrue(packets.isEmpty());
    }

    @Test public void caretAndReadingPosition() throws Exception {
        pad.focusWindow(.1f,.1f,.4f,.4f);
        Pad.ViewState before = pad.saveView();
        pad.caret(.55f,.5f);
        pad.keyboardVisible(true);
        capture("keyboard-follow");
        pad.caret(.96f,.94f);
        pad.draw(new Canvas());
        RectF frame = (RectF)field(Pad.class,"screen").get(pad);
        assertTrue(frame.left+.96f*frame.width() < pad.getWidth());
        assertTrue(frame.top+.94f*frame.height() < pad.getHeight()-92);
        pad.focusWindow(.1f,.1f,.4f,.4f);
        pad.caret(.96f,.94f);
        pad.draw(new Canvas());
        assertTrue(frame.left+.96f*frame.width() > pad.getWidth());
        assertEquals(before.centerX,pad.saveView().centerX,0);
        pad.keyboardVisible(false);
        assertEquals(before.centerY,pad.saveView().centerY,0);
        pad.sourceChanged(.1f,.9f);
        assertEquals(1,pad.saveView().zoom,0);
        pad.restoreView(before);
        assertEquals(before.zoom,pad.saveView().zoom,0);
        assertEquals(before.centerX,pad.saveView().centerX,0);
        assertTrue(packets.isEmpty());
    }

    @Test @Config(qualifiers = "w820dp-h390dp-land-xhdpi")
    public void compactLandscapeKeyboard() throws Exception {
        pad.layout(0,0,1640,780);
        pad.safeEdges(80,0);
        pad.keyboardVisible(true);
        pad.caret(.55f,.5f);
        pad.layout(0,0,1640,300);
        tap(284,256); // 64 dp key width, centered between safe edges.
        capture("landscape-shortcuts");
        assertTrue(((RectF)field(Pad.class,"screen").get(pad)).width() > 1300);
        tap(796,256);
        assertArrayEquals(new byte[]{13,53,1},packets.removeFirst());
        tap(50,256);
        assertTrue(packets.isEmpty());
        pad.extended(false);
        tap(284,256);
        assertEquals(1,packets.removeFirst()[5]);
        assertEquals(0,packets.removeFirst()[5]);
    }

    @Test public void pipAndInputOnly() throws Exception {
        InputConnection old = pad.onCreateInputConnection(new EditorInfo());
        pad.inPip(true);
        tap(320,300);
        old.commitText("NO",1);
        old.performEditorAction(EditorInfo.IME_ACTION_SEND);
        assertNull(pad.onCreateInputConnection(new EditorInfo()));
        pad.layout(0,0,480,300);
        capture("pip-view-only");
        assertTrue(packets.isEmpty());
        pad.inPip(false);
        pad.layout(0,0,780,930);
        pad.inputOnly(true);
        tap(pad.getWidth()-68,58);
        assertTrue(pad.pure());
        assertTrue(packets.isEmpty());
        tap(312,420);
        assertEquals(1,packets.removeFirst()[5]);
        assertEquals(0,packets.removeFirst()[5]);
        pad.stats("15 fps  ·  32 ms  ·  2.4 Mbps");
        capture("input-only-stats");
        tap(360,pad.getHeight()-15);
        assertTrue(packets.isEmpty());
    }
}
