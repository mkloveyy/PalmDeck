package dev.palmdeck;

import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.RectF;
import android.media.MediaFormat;
import android.os.SystemClock;
import android.view.MotionEvent;
import android.view.TextureView;
import android.widget.FrameLayout;
import java.lang.reflect.Field;
import java.util.Deque;
import java.util.concurrent.TimeUnit;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;
import org.robolectric.shadows.ShadowLooper;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class VideoDecoderTest {
    // 仅检查 Annex-B 边界，模拟解码器回调；不依赖电脑上的硬件解码器。
    private static final byte[] IDR = {0,0,0,1,0x67,10,20,0,0,0,1,0x68,30,0,0,0,1,0x65,40};
    private ActivityController<MainActivity> activity;
    private VideoDecoder decoder;
    private FrameLayout root;
    private Pad pad;
    private int ready, fallback;

    @Before public void setup() {
        activity = Robolectric.buildActivity(MainActivity.class).setup();
        root = new FrameLayout(activity.get());
        pad = new Pad(activity.get(),new Link(null,"100.100.10.1","100.100.10.2"),.5f,.5f);
        root.addView(pad);
        pad.layout(0,0,1200,800);
        decoder = new VideoDecoder();
        decoder.attach(root,pad,() -> ready++,() -> fallback++);
    }

    @After public void close() {
        decoder.close();
        activity.close();
    }

    private static Object get(Object object, String name) throws Exception {
        Field field = object.getClass().getDeclaredField(name);
        field.setAccessible(true);
        return field.get(object);
    }

    @Test public void laterOutputRetiresSkippedFrames() {
        var pending = new java.util.ArrayDeque<Long>();
        pending.add(20L);
        pending.add(40L);
        pending.add(60L);
        assertEquals(2,VideoDecoder.retire(pending,40L));
        assertEquals(0,VideoDecoder.retire(pending,40L));
        assertEquals(1,VideoDecoder.retire(pending,60L));
        assertTrue(pending.isEmpty());
    }

    @Test public void parameterSets() {
        MediaFormat format = new MediaFormat();
        assertEquals(13,VideoDecoder.configure(format,IDR));
        assertEquals(7,format.getByteBuffer("csd-0").remaining());
        assertEquals(0x67,format.getByteBuffer("csd-0").get(4));
        assertEquals(6,format.getByteBuffer("csd-1").remaining());
        assertEquals(0x68,format.getByteBuffer("csd-1").get(4));
        for (byte[] invalid : new byte[][] {new byte[0],{0,0,0,1,0x65,1},{0,0,0,1,0x67,1,0,0,0,1,0x68}}) {
            try { VideoDecoder.configure(format,invalid); fail(); }
            catch (IllegalArgumentException expected) { }
        }
    }

    @Test public void ignoreOldSessionAndRejectPredictionWithoutKey() {
        decoder.post(IDR,1440,900,true,() -> false,() -> {});
        ShadowLooper.idleMainLooper();
        assertEquals(1,root.getChildCount());
        decoder.post(IDR,1440,900,false,() -> true,() -> {});
        decoder.post(IDR,1440,900,true,() -> true,() -> {});
        ShadowLooper.idleMainLooper();
        assertEquals(1,fallback);
        assertEquals(0,ready);
        assertEquals(1,root.getChildCount());
    }

    @Test public void surfaceTimeoutAndOldCallbacks() {
        decoder.post(IDR,1440,900,true,() -> true,() -> {});
        ShadowLooper.idleMainLooper();
        TextureView texture = (TextureView)root.getChildAt(0);
        TextureView.SurfaceTextureListener old = texture.getSurfaceTextureListener();
        pad.sourceChanged(.6f,.6f);
        assertEquals(1,root.getChildCount());
        assertNull(texture.getSurfaceTextureListener());
        old.onSurfaceTextureDestroyed(null);
        old.onSurfaceTextureUpdated(null);
        ShadowLooper.idleMainLooper(3,TimeUnit.SECONDS);
        assertEquals(0,fallback);
        assertEquals(0,ready);
        decoder.post(IDR,1280,720,true,() -> true,() -> {});
        ShadowLooper.idleMainLooper(3,TimeUnit.SECONDS);
        assertEquals(1,fallback);
        assertEquals(1,root.getChildCount());
    }

    @Test public void ackAfterInputWithoutWaitingForOutput() throws Exception {
        int[] acks = {0};
        Runnable ack = () -> acks[0]++;
        for (int i = 0; i < 2; i++) decoder.post(IDR,1440,900,true,() -> true,ack);
        ShadowLooper.idleMainLooper();
        assertEquals(0,acks[0]);
        Object stream = get(decoder,"stream");
        var accepted = stream.getClass().getDeclaredMethod("acceptedInput");
        accepted.setAccessible(true);
        // 模拟启动需要超过 7 帧。尚未输出第一帧时也能持续供给，最多两帧在途。
        for (int i = 1; i <= 16; i++) {
            accepted.invoke(stream);
            assertEquals(i,acks[0]);
            decoder.post(IDR,1440,900,false,() -> true,ack);
            ShadowLooper.idleMainLooper();
        }
        assertEquals(0,fallback);
        assertEquals("H.264 硬解",decoder.codecLabel());
        Field software = stream.getClass().getDeclaredField("software");
        software.setAccessible(true);
        software.setBoolean(stream,true);
        assertEquals("H.264 软解",decoder.codecLabel());
        decoder.reset();
        assertEquals(18,acks[0]);
        accepted.invoke(stream);
        assertEquals(18,acks[0]);
        decoder.post(IDR,1440,900,true,() -> false,ack);
        ShadowLooper.idleMainLooper();
        assertEquals(19,acks[0]);
        decoder.close();
        decoder.post(IDR,1440,900,true,() -> true,ack);
        assertEquals(20,acks[0]);
    }

    @Test public void overloadFallsBackOnce() {
        for (int i = 0; i < 40; i++) decoder.post(IDR,1440,900,true,() -> true,() -> {});
        ShadowLooper.idleMainLooper(3,TimeUnit.SECONDS);
        assertEquals(1,fallback);
        assertEquals(0,ready);
        assertEquals(1,root.getChildCount());
    }

    private void touch(int action) {
        long t = SystemClock.uptimeMillis();
        MotionEvent event = MotionEvent.obtain(t,t,action,150,400,0);
        assertTrue(pad.dispatchTouchEvent(event));
        event.recycle();
    }

    @SuppressWarnings("unchecked")
    private Deque<byte[]> startPress() throws Exception {
        activity.get().setContentView(root);
        pad.videoFrame(1440,900);
        touch(MotionEvent.ACTION_DOWN);
        return (Deque<byte[]>)get(get(pad,"link"),"queue");
    }

    @Test public void resizingSuppressesPendingLongPress() throws Exception {
        Deque<byte[]> packets = startPress();
        pad.videoFrame(0,0);
        touch(MotionEvent.ACTION_UP);
        ShadowLooper.idleMainLooper(400,TimeUnit.MILLISECONDS);
        assertTrue("清帧后不得补发长按",packets.isEmpty());
        assertEquals(0,get(pad,"fingers"));
    }

    @Test public void resizingReleasesCurrentDragOnce() throws Exception {
        Deque<byte[]> packets = startPress();
        ShadowLooper.idleMainLooper(400,TimeUnit.MILLISECONDS);
        assertEquals(1,packets.removeFirst()[5]);
        pad.videoFrame(0,0);
        assertEquals(0,packets.removeFirst()[5]);
        pad.videoFrame(1280,720);
        touch(MotionEvent.ACTION_UP);
        assertTrue(packets.isEmpty());
    }

    @Test public void videoAndJpegShareZoomGeometry() throws Exception {
        decoder.post(IDR,1440,900,true,() -> true,() -> {});
        ShadowLooper.idleMainLooper();
        TextureView texture = (TextureView)root.getChildAt(0);
        texture.layout(0,0,1200,800);
        TextureView.SurfaceTextureListener listener = texture.getSurfaceTextureListener();
        listener.onSurfaceTextureUpdated(null);
        assertEquals(0,ready);
        Object stream = get(decoder,"stream");
        Field rendered = stream.getClass().getDeclaredField("rendered");
        rendered.setAccessible(true);
        rendered.setBoolean(stream,true);
        listener.onSurfaceTextureUpdated(null);
        listener.onSurfaceTextureUpdated(null);
        ShadowLooper.idleMainLooper();
        assertEquals(1,ready);
        assertTrue(pad.displayingAvc());
        Canvas canvas = new Canvas(Bitmap.createBitmap(1200,800,Bitmap.Config.ARGB_8888));
        pad.pinch(200,140,240,160,1.8f);
        pad.draw(canvas);
        RectF video = new RectF((RectF)get(pad,"screen"));
        assertTrue(video.width() > 1200);
        RectF transformed = new RectF(0,0,1200,800);
        texture.getTransform(null).mapRect(transformed);
        assertEquals(video.left,transformed.left,.001f);
        assertEquals(video.width(),transformed.width(),.001f);
        pad.frame(Bitmap.createBitmap(1440,900,Bitmap.Config.ARGB_8888));
        pad.draw(canvas);
        assertEquals(1,root.getChildCount());
        assertFalse(pad.displayingAvc());
        assertEquals(video,get(pad,"screen"));
        assertEquals(0,fallback);
    }
}
