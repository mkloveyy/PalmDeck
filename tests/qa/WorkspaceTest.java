package dev.palmdeck;

import android.content.pm.ActivityInfo;
import android.content.pm.PackageManager;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.graphics.*;
import android.os.Handler;
import android.os.SystemClock;
import android.view.MotionEvent;
import android.view.TextureView;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.Switch;
import android.widget.TextView;
import java.io.ByteArrayOutputStream;
import java.io.FileOutputStream;
import java.lang.reflect.Field;
import java.util.Deque;
import java.util.concurrent.TimeUnit;
import org.junit.*;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;
import org.robolectric.shadow.api.Shadow;
import org.robolectric.shadows.ShadowLooper;
import org.robolectric.shadows.ShadowPackageManager;
import org.robolectric.shadows.ShadowViewRootImpl;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, qualifiers = "w820dp-h390dp-land-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class WorkspaceTest {
    private ActivityController<MainActivity> controller;
    private MainActivity activity;
    private View root;
    private Pad pad;
    private Link link;
    private Link.Listener callbacks;
    private Deque<byte[]> packets;
    private Handler main;
    private Runnable reconnect;
    private byte[] jpeg;

    private static Field field(Class<?> type, String name) throws Exception {
        Field f = type.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    @Before public void setup() throws Exception {
        RuntimeEnvironment.getApplication().getSharedPreferences("MainActivity",0).edit()
                .putString("macIP","100.100.10.1").putString("phoneIP","100.100.10.2")
                .putBoolean("paired",true).putString("pairedMac","100.100.10.1").commit();
        controller = Robolectric.buildActivity(MainActivity.class).setup();
        activity = controller.get();
        root = activity.getWindow().getDecorView();
        main = (Handler)field(MainActivity.class,"main").get(activity);
        reconnect = (Runnable)field(MainActivity.class,"reconnect").get(activity);
        Bitmap frame = Bitmap.createBitmap(1200,750,Bitmap.Config.ARGB_8888);
        frame.eraseColor(0xff245565);
        Canvas canvas = new Canvas(frame);
        Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        paint.setColor(0xfff3fbfa);
        canvas.drawRoundRect(300,210,900,540,22,22,paint);
        paint.setColor(0xff247065);
        paint.setTextSize(24);
        canvas.drawText("备忘录    /    模拟画面",350,288,paint);
        paint.setColor(0xff132c35);
        paint.setTextSize(36);
        canvas.drawText("周末徒步",350,358,paint);
        paint.setTextSize(26);
        canvas.drawText("周六早上 9 点，公园南门集合",350,440,paint);
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        assertTrue(frame.compress(Bitmap.CompressFormat.JPEG,90,out));
        jpeg = out.toByteArray();
        connect();
    }

    // 只模拟接收回调。没有启动 Link 的网络线程，发出的指令全部留在队列中。
    private void connect() throws Exception { connect(true); }

    private void connect(boolean extended) throws Exception {
        handshake(extended);
        callbacks.frame(jpeg);
        ShadowLooper.idleMainLooper(50,TimeUnit.MILLISECONDS);
    }

    @SuppressWarnings("unchecked") private void handshake(boolean extended) throws Exception {
        Field session = field(MainActivity.class,"session");
        var constructor = session.getType().getDeclaredConstructor(MainActivity.class);
        constructor.setAccessible(true);
        callbacks = (Link.Listener)constructor.newInstance(activity);
        session.set(activity,callbacks);
        link = (Link)field(session.getType(),"link").get(callbacks);
        packets = (Deque<byte[]>)field(Link.class,"queue").get(link);
        callbacks.connected(.72f,.58f);
        callbacks.capabilities();
        callbacks.quality(true);
        if (extended) acknowledgeExtension();
        pad = (Pad)field(MainActivity.class,"pad").get(activity);
    }

    private void acknowledgeExtension() throws Exception {
        field(Link.class,"extended").setBoolean(link,true);
        callbacks.extended();
    }

    @After public void tearDown() { controller.close(); }

    private TextView find(View v, String text) {
        if (!v.isShown()) return null;
        if (v instanceof TextView && text.contentEquals(((TextView)v).getText())) return (TextView)v;
        if (v instanceof ViewGroup) {
            ViewGroup group = (ViewGroup)v;
            for (int i = 0; i < group.getChildCount(); i++) {
                TextView result = find(group.getChildAt(i),text);
                if (result != null) return result;
            }
        }
        return null;
    }

    private void click(String text) {
        ShadowLooper.idleMainLooper(32,TimeUnit.MILLISECONDS);
        View button = find(root,text);
        assertNotNull(text,button);
        if (!button.isClickable()) button = (View)button.getParent();
        button.requestRectangleOnScreen(new Rect(0,0,button.getWidth(),button.getHeight()),true);
        Rect visible = new Rect();
        assertTrue(text,button.getLocalVisibleRect(visible));
        assertEquals(text,button.getHeight(),visible.height());
        assertTrue(text,button.isEnabled());
        if (button instanceof Switch) {
            Switch toggle = (Switch)button;
            boolean before = toggle.isChecked();
            toggle.performClick();
            assertEquals(text,!before,toggle.isChecked());
        } else assertTrue(text,button.performClick());
    }

    private void capture(String name) throws Exception {
        ShadowLooper.idleMainLooper(50,TimeUnit.MILLISECONDS);
        Bitmap image = Bitmap.createBitmap(root.getWidth(),root.getHeight(),Bitmap.Config.ARGB_8888);
        root.draw(new Canvas(image));
        try (FileOutputStream out = new FileOutputStream("workspace-" + name + ".png")) {
            assertTrue(image.compress(Bitmap.CompressFormat.PNG,100,out));
        }
    }

    private void listSources(String window) {
        assertArrayEquals(new byte[]{11},packets.removeFirst());
        callbacks.sources(new int[]{0,1,2},new long[]{0,101,808},new String[]{"主显示器","副屏",window});
    }

    private void scheduleRetry(boolean deferVideo) throws Exception {
        callbacks.interrupted("网络切换");
        assertTrue(main.hasCallbacks(reconnect));
        main.removeCallbacks(reconnect);
        assertEquals(deferVideo,field(MainActivity.class,"deferVideo").getBoolean(activity));
    }

    private void simulateRecovery() throws Exception {
        scheduleRetry(true);
        connect();
        assertFalse(activity.holdingFrame());
        assertNull("恢复窗口前不显示整屏",field(Pad.class,"frame").get(pad));
    }

    private void tapToolbar(int fromRight) {
        float dp = pad.getResources().getDisplayMetrics().density;
        long now = SystemClock.uptimeMillis();
        for (int action : new int[]{MotionEvent.ACTION_DOWN,MotionEvent.ACTION_UP}) {
            MotionEvent e = MotionEvent.obtain(now,now,action,pad.getWidth()-fromRight*dp,29*dp,0);
            assertTrue(pad.dispatchTouchEvent(e));
            e.recycle();
        }
    }

    @Test @Config(qualifiers = "w390dp-h820dp-port-xhdpi")
    public void switchWindowAndCheckBeforeRestoring() throws Exception {
        tapToolbar(347);
        capture("tools-portrait");
        click("窗口与显示器");
        listSources("备忘录");
        capture("sources");
        click("备忘录");
        assertArrayEquals(new byte[]{12,2,0,0,3,40},packets.removeFirst());
        callbacks.frame(jpeg);
        callbacks.sourceChanged(true,.3f,.7f);
        callbacks.frame(new byte[0]);
        assertTrue("旧画面与坏帧都不能确认切换",packets.isEmpty());
        callbacks.frame(jpeg);
        assertArrayEquals(new byte[]{17},packets.removeFirst());
        // 单窗口首帧确认后不先移动指针。xhdpi 下每步滑动 20px 即 10dp，应滚动 20 个单位。
        for (int dy : new int[]{-20,20}) {
            ActivityTest.twoFingers(pad,48,48,dy*4);
            for (int i=0; i<4; i++) {
                assertArrayEquals(new byte[]{2,0,0,(byte)(dy>>8),(byte)dy},packets.removeFirst());
            }
            assertTrue("双指滚动和抬手不能附带移鼠或点击",packets.isEmpty());
        }
        callbacks.frame(jpeg);
        assertTrue(packets.isEmpty());
        assertNull(field(MainActivity.class,"panel").get(activity));
        assertEquals(.3f,field(Pad.class,"x").getFloat(pad),.001f);
        assertEquals(.7f,field(Pad.class,"y").getFloat(pad),.001f);

        simulateRecovery();
        listSources("同一编号的其他窗口");
        assertNull(field(MainActivity.class,"session").get(activity));
        assertFalse(main.hasCallbacks(reconnect));
        assertTrue(packets.isEmpty());
    }

    @Test public void matchingSourceRestoresZoomAfterFirstFrame() throws Exception {
        activity.showTools();
        click("窗口与显示器");
        listSources("备忘录");
        click("副屏");
        assertArrayEquals(new byte[]{12,1,0,0,0,101},packets.removeFirst());
        callbacks.sourceChanged(true,.5f,.5f);
        callbacks.frame(jpeg);
        assertArrayEquals(new byte[]{17},packets.removeFirst());
        pad.focusWindow(.25f,.25f,.5f,.5f);
        float zoom = pad.saveView().zoom;
        assertTrue(zoom > 1);
        simulateRecovery();
        listSources("备忘录");
        assertArrayEquals(new byte[]{12,1,0,0,0,101},packets.removeFirst());
        callbacks.sourceChanged(true,.4f,.6f);
        assertTrue(packets.isEmpty());
        callbacks.frame(jpeg);
        assertArrayEquals(new byte[]{17},packets.removeFirst());
        assertEquals(zoom,pad.saveView().zoom,.001f);
        assertTrue(packets.isEmpty());
    }

    @Test public void padOnlyReconnectWaitsForExtensionEvenAfterSecondDrop() throws Exception {
        tapToolbar(34);
        assertArrayEquals(new byte[]{5,0},packets.removeFirst());
        for (int i = 0; i < 2; i++) {
            scheduleRetry(true);
            connect(false);
            assertTrue(packets.isEmpty());
            assertNull(field(Pad.class,"frame").get(pad));
        }
        acknowledgeExtension();
        assertTrue(pad.pure());
        assertArrayEquals(new byte[]{5,2},packets.removeFirst());
        assertArrayEquals(new byte[]{5,0},packets.removeFirst());
        assertTrue(packets.isEmpty());
        tapToolbar(34);
        assertArrayEquals(new byte[]{5,1},packets.removeFirst());
    }

    @Test public void legacyPadOnlyReconnectKeepsOriginalProtocol() throws Exception {
        activity.onBackPressed();
        connect(false);
        tapToolbar(34);
        assertArrayEquals(new byte[]{5,0},packets.removeFirst());
        scheduleRetry(false);
        connect(false);
        assertTrue(pad.pure());
        assertArrayEquals(new byte[]{5,0},packets.removeFirst());
        assertTrue(packets.isEmpty());
    }

    @Test public void neverSwitchToMainDisplayWhenPermissionsChange() throws Exception {
        activity.showTools();
        click("窗口与显示器");
        listSources("备忘录");
        click("备忘录");
        assertEquals(12,packets.removeFirst()[0]);
        simulateRecovery();
        assertArrayEquals(new byte[]{11},packets.removeFirst());
        callbacks.inputOnly(true);
        assertNull(field(MainActivity.class,"session").get(activity));
        assertFalse(main.hasCallbacks(reconnect));
        assertTrue(packets.isEmpty());
    }

    private void checkScreenshots(boolean allowed, boolean connected) {
        Switch toggle = (Switch)find(root,"允许截屏");
        assertNotNull(toggle);
        assertEquals(allowed,toggle.isChecked());
        assertEquals(allowed,activity.getPreferences(0).getBoolean("allowScreenshots",false));
        int flags = activity.getWindow().getAttributes().flags;
        assertEquals(!allowed,(flags & WindowManager.LayoutParams.FLAG_SECURE) != 0);
        assertEquals(connected,(flags & WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) != 0);
    }

    private void reopen() {
        controller.close();
        controller = Robolectric.buildActivity(MainActivity.class).setup();
        activity = controller.get();
        root = activity.getWindow().getDecorView();
    }

    @Test public void rememberScreenshotChoiceAcrossSessions() throws Exception {
        activity.showTools();
        checkScreenshots(false,true);
        click("允许截屏");
        checkScreenshots(true,true);
        assertTrue("截屏设置只在本机生效",packets.isEmpty());
        capture("screenshots-on");
        click("断开连接");
        checkScreenshots(true,false);
        reopen();
        checkScreenshots(true,false);
        click("允许截屏");
        checkScreenshots(false,false);
        reopen();
        checkScreenshots(false,false);
    }

    @Test public void videoFailureRetriesAfterJpegWithBackoff() throws Exception {
        field(Link.class,"features").setBoolean(link,true);
        callbacks.features();
        packets.clear();
        // 模拟切画质时先收到了没有关键帧的预测帧。
        callbacks.avc(new byte[]{1},1920,1200,false,() -> {});
        ShadowLooper.idleMainLooper();
        assertArrayEquals(new byte[]{18,0},packets.removeFirst());
        assertTrue(packets.isEmpty());
        callbacks.frame(jpeg);
        assertArrayEquals(new byte[]{18,1},packets.removeFirst());
        callbacks.avc(new byte[]{1},1920,1200,false,() -> {});
        ShadowLooper.idleMainLooper();
        assertArrayEquals(new byte[]{18,0},packets.removeFirst());
        callbacks.frame(jpeg);
        assertTrue(packets.isEmpty());
        assertFalse(pad.displayingAvc());
        activity.showTools();
        assertNotNull(find(root,"上次解码中断 · 缺少新画面的关键帧"));
        activity.onBackPressed();
        callbacks.frame(jpeg);
        ShadowLooper.idleMainLooper(4,TimeUnit.SECONDS);
        assertTrue(java.util.Arrays.toString(packets.peekFirst()), packets.isEmpty());
        ShadowLooper.idleMainLooper(1,TimeUnit.SECONDS);
        assertArrayEquals(new byte[]{18,1},packets.removeFirst());
        assertFalse(field(VideoDecoder.class,"retry").getBoolean(field(callbacks.getClass(),"decoder").get(callbacks)));
        callbacks.avc(new byte[]{1},1920,1200,false,() -> {});
        ShadowLooper.idleMainLooper();
        assertArrayEquals(new byte[]{18,0},packets.removeFirst());
        ShadowLooper.idleMainLooper(20,TimeUnit.SECONDS);
        assertTrue("等待 JPEG 分隔旧帧",packets.isEmpty());
        callbacks.frame(jpeg);
        ShadowLooper.idleMainLooper(14,TimeUnit.SECONDS);
        assertTrue(packets.isEmpty());
        ShadowLooper.idleMainLooper(1,TimeUnit.SECONDS);
        assertArrayEquals(new byte[]{18,1},packets.removeFirst());
        assertTrue(packets.isEmpty());
        for (int delay : new int[]{30,60,60}) {
            callbacks.avc(new byte[]{1},1920,1200,false,() -> {});
            ShadowLooper.idleMainLooper();
            assertArrayEquals(new byte[]{18,0},packets.removeFirst());
            callbacks.frame(jpeg);
            ShadowLooper.idleMainLooper(delay-1,TimeUnit.SECONDS);
            assertTrue(packets.isEmpty());
            callbacks.frame(jpeg);
            ShadowLooper.idleMainLooper(1,TimeUnit.SECONDS);
            assertArrayEquals(new byte[]{18,1},packets.removeFirst());
            assertTrue(packets.isEmpty());
        }
        callbacks.avc(new byte[]{1},1920,1200,false,() -> {});
        ShadowLooper.idleMainLooper();
        callbacks.frame(jpeg);
        Runnable retry = (Runnable)field(callbacks.getClass(),"resumeAvc").get(callbacks);
        assertTrue(main.hasCallbacks(retry));
        activity.onBackPressed();
        assertFalse(main.hasCallbacks(retry));
    }

    @Test public void saverRequiresConfirmationAndPersists() throws Exception {
        field(Link.class,"features").setBoolean(link,true);
        callbacks.features();
        packets.clear();
        callbacks.quality(2);
        activity.showTools();
        assertNull(find(root,"省流模式"));
        activity.onBackPressed();
        callbacks.saverAvailable();
        field(Link.class,"supportsSaver").setBoolean(link,true);
        activity.showTools();
        click("省流模式");
        assertArrayEquals(new byte[]{10,3},packets.removeFirst());
        assertFalse(activity.getPreferences(0).getBoolean("saveData",false));
        callbacks.quality(3);
        callbacks.stats("6 fps · 1.60 Mbps · 累计 215.3 MB · 31 ms");
        assertTrue(activity.getPreferences(0).getBoolean("saveData",false));
        capture("data-saver");
        activity.showTools();
        capture("saver-tools");
        assertNotNull(find(root,"已开启"));
        click("断开连接");
        reopen();
        connect();
        field(Link.class,"features").setBoolean(link,true);
        field(Link.class,"supportsSaver").setBoolean(link,true);
        callbacks.features();
        packets.clear();
        callbacks.quality(2);
        callbacks.saverAvailable();
        assertArrayEquals(new byte[]{10,3},packets.removeFirst());
        callbacks.quality(3);
        activity.showTools();
        click("省流模式");
        assertArrayEquals(new byte[]{10,2},packets.removeFirst());
        callbacks.quality(2);
        assertFalse(activity.getPreferences(0).getBoolean("saveData",true));
    }

    @Test public void toggleStatsAndSound() throws Exception {
        activity.showTools();
        capture("tools-landscape");
        String stats = "6 fps · 1.60 Mbps · 累计 215.3 MB · 31 ms";
        activity.onBackPressed();
        callbacks.stats(stats);
        assertEquals(stats,field(Pad.class,"metrics").get(pad));
        capture("stats");
        activity.showTools();
        click("系统声音");
        assertArrayEquals(new byte[]{14,1},packets.removeFirst());
        callbacks.soundState(true);
        activity.showTools();
        click("系统声音");
        assertArrayEquals(new byte[]{14,0},packets.removeFirst());
        callbacks.soundState(false);
        activity.showTools();
        click("实时流量与性能");
        callbacks.stats(stats);
        assertEquals("",field(Pad.class,"metrics").get(pad));
        assertTrue(packets.isEmpty());
    }

    @Test public void clipboardIsExplicitAndSessionBound() throws Exception {
        ClipboardManager local = activity.getSystemService(ClipboardManager.class);
        local.setPrimaryClip(ClipData.newPlainText("Test","手机中文"));
        field(Link.class,"features").setBoolean(link,true);
        callbacks.features();
        callbacks.quality(2);
        assertEquals(18,packets.removeFirst()[0]);
        callbacks.clipboard("未经请求");
        assertEquals("手机中文",local.getPrimaryClip().getItemAt(0).getText());
        activity.showTools();
        click("剪贴板");
        assertNull(find(root,"从手机复制到 Mac"));
        assertTrue(packets.isEmpty());
        field(callbacks.getClass(),"pairedSession").setBoolean(callbacks,true);
        capture("tools-050");
        click("剪贴板");
        capture("clipboard");
        click("从手机复制到 Mac");
        byte[] data = packets.removeFirst();
        assertEquals(19,data[0]);
        assertEquals("手机中文",new String(data,3,data.length-3,java.nio.charset.StandardCharsets.UTF_8));
        activity.showTools();
        click("剪贴板");
        click("从 Mac 复制到手机");
        assertArrayEquals(new byte[]{19,0,0},packets.removeFirst());
        callbacks.clipboard("Mac 文字");
        callbacks.clipboard("重复响应");
        assertEquals("Mac 文字",local.getPrimaryClip().getItemAt(0).getText());
        activity.showTools();
        click("剪贴板");
        click("从手机复制到 Mac");
        assertTrue("敏感内容不再回传",packets.isEmpty());
    }

    @Test public void rotateMenuAndIgnoreLateSourceList() throws Exception {
        activity.showTools();
        RuntimeEnvironment.setQualifiers("w390dp-h820dp-port-xhdpi");
        var resources = activity.getApplication().getResources();
        controller.configurationChange(resources.getConfiguration(),resources.getDisplayMetrics(),
                ActivityInfo.CONFIG_ORIENTATION | ActivityInfo.CONFIG_SCREEN_SIZE);
        ShadowViewRootImpl window = Shadow.extract(root.getParent());
        window.callDispatchResized();
        ShadowLooper.idleMainLooper(100,TimeUnit.MILLISECONDS);
        assertEquals(780,root.getWidth());
        View sheet = ((ViewGroup)field(MainActivity.class,"panel").get(activity)).getChildAt(0);
        assertTrue(sheet.getWidth() > 0 && sheet.getWidth() < root.getWidth());
        click("窗口与显示器");
        activity.onBackPressed();
        listSources("已关闭的列表");
        assertNull(field(MainActivity.class,"panel").get(activity));
        assertSame(callbacks,field(MainActivity.class,"session").get(activity));
        assertTrue(packets.isEmpty());
    }

    @Test public void timeoutOnlyAppliesToItsOwnSwitch() throws Exception {
        activity.showTools();
        click("窗口与显示器");
        listSources("备忘录");
        click("备忘录");
        assertEquals(12,packets.removeFirst()[0]);
        callbacks.sourceChanged(false,0,0);
        ShadowLooper.idleMainLooper(8,TimeUnit.SECONDS);
        activity.showTools();
        click("窗口与显示器");
        listSources("备忘录");
        click("副屏");
        assertEquals(12,packets.removeFirst()[0]);
        ShadowLooper.idleMainLooper(5,TimeUnit.SECONDS);
        assertSame(callbacks,field(MainActivity.class,"session").get(activity));
        ShadowLooper.idleMainLooper(8,TimeUnit.SECONDS);
        assertNull(field(MainActivity.class,"session").get(activity));
        assertFalse(main.hasCallbacks(reconnect));
    }

    @Test public void viewOnlyAndInputOnly() throws Exception {
        var config = activity.getResources().getConfiguration();
        ShadowPackageManager pm = Shadow.extract(activity.getPackageManager());
        pm.setSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE,true);
        activity.showTools();
        click("画中画");
        assertTrue(activity.isInPictureInPictureMode());
        assertNull("系统模式回调到来前就应停止控制",pad.onCreateInputConnection(new EditorInfo()));
        activity.onPictureInPictureModeChanged(true,config);
        assertNull(pad.onCreateInputConnection(new EditorInfo()));
        activity.showTools();
        assertNull(field(MainActivity.class,"panel").get(activity));
        activity.onPictureInPictureModeChanged(false,config);
        assertNotNull(pad.onCreateInputConnection(new EditorInfo()));
        callbacks.inputOnly(true);
        callbacks.frame(jpeg);
        assertTrue(pad.pure());
        assertNull(field(Pad.class,"frame").get(pad));
        activity.showTools();
        assertNull(find(root,"窗口与显示器"));
        assertNull(find(root,"系统声音"));
        assertNull(find(root,"画中画"));
        click("关闭");
        assertTrue(packets.isEmpty());
    }

    @Test public void retryHoldsOnlyUntilNewFrameOrTimeout() throws Exception {
        scheduleRetry(false);
        assertNotNull(find(root,"网络重连中  ·  1 / 4"));
        assertNull(find(root,"连接 Mac"));
        Link.Listener old = callbacks;
        handshake(true);
        old.frame(jpeg);
        assertNotNull(find(root,"正在恢复画面…"));
        pad.onKeyDown(android.view.KeyEvent.KEYCODE_ENTER,null);
        assertTrue("旧画面上不能向新连接发送回车",packets.isEmpty());
        callbacks.frame(jpeg);
        ShadowLooper.idleMainLooper(50,TimeUnit.MILLISECONDS);
        pad.onKeyDown(android.view.KeyEvent.KEYCODE_ENTER,null);
        assertFalse("首帧显示后恢复操作",packets.isEmpty());
        assertNull(find(root,"网络重连中  ·  1 / 4"));
        assertNull(find(root,"正在恢复画面…"));
        scheduleRetry(false);
        assertNotNull(find(root,"网络重连中  ·  2 / 4"));
        ShadowLooper.idleMainLooper(6,TimeUnit.SECONDS);
        assertNull(find(root,"网络重连中  ·  2 / 4"));
        click("取消重连");
    }

    private TextureView renderVideo() throws Exception {
        VideoDecoder decoder = (VideoDecoder)field(callbacks.getClass(),"decoder").get(callbacks);
        Object stream = field(VideoDecoder.class,"stream").get(decoder);
        TextureView texture = (TextureView)field(stream.getClass(),"texture").get(stream);
        field(stream.getClass(),"rendered").setBoolean(stream,true);
        texture.getSurfaceTextureListener().onSurfaceTextureUpdated(null);
        ShadowLooper.idleMainLooper();
        assertTrue(pad.displayingAvc());
        return texture;
    }

    private TextureView resizeVideo() throws Exception {
        callbacks.avc(new byte[]{1},1440,900,true,() -> {});
        ShadowLooper.idleMainLooper();
        TextureView texture = renderVideo();
        callbacks.avc(new byte[]{2},1280,800,true,() -> {});
        ShadowLooper.idleMainLooper();
        assertNull(texture.getSurfaceTextureListener());
        assertNotNull("旧画面应留到新画面可见",texture.getParent());
        assertNotNull(find(root,"正在恢复画面…"));
        assertFalse(pad.displayingAvc());
        return texture;
    }

    @Test public void resizeKeepsRetiredTextureUntilJpeg() throws Exception {
        TextureView texture = resizeVideo();
        callbacks.frame(jpeg);
        assertNull(texture.getParent());
        assertNull(find(root,"正在恢复画面…"));
    }

    @Test public void resizeReleasesOldVideoOnFirstRenderedFrame() throws Exception {
        TextureView old = resizeVideo();
        TextureView current = renderVideo();
        assertNull(old.getParent());
        assertNotNull(current.getParent());
        assertFalse(activity.holdingFrame());
        scheduleRetry(false);
        assertNotNull(current.getParent());
        assertNotNull(find(root,"网络重连中  ·  1 / 4"));
        controller.pause();
        assertNull(current.getParent());
    }

    @Test public void inputOnlyDiscardsFrozenVideo() throws Exception {
        TextureView old = resizeVideo();
        callbacks.inputOnly(true);
        assertNull(old.getParent());
        assertFalse(activity.holdingFrame());
    }

    @Test public void cancelRetry() throws Exception {
        callbacks.interrupted("网络切换");
        assertTrue(main.hasCallbacks(reconnect));
        capture("reconnect");
        assertNotNull(find(root,"网络重连中  ·  1 / 4"));
        click("取消重连");
        assertFalse(main.hasCallbacks(reconnect));
        assertNotNull(find(root,"连接 Mac"));
        assertTrue(activity.getPreferences(0).getBoolean("paired",false));
    }

    @Test public void pauseCancelsPendingRetry() throws Exception {
        callbacks.interrupted("网络切换");
        assertTrue(main.hasCallbacks(reconnect));
        controller.pause();
        assertNull(find(root,"网络重连中  ·  1 / 4"));
        assertFalse(main.hasCallbacks(reconnect));
        controller.resume();
        assertNull(field(MainActivity.class,"session").get(activity));
        assertNotNull(find(root,"连接 Mac"));
    }

    @Test public void pipStopsSoundWhenNoLongerVisible() throws Exception {
        activity.showTools();
        click("系统声音");
        callbacks.soundState(true);
        Field sound = field(callbacks.getClass(),"sound");
        assertNotNull(sound.get(callbacks));
        activity.onPictureInPictureModeChanged(true,activity.getResources().getConfiguration());
        controller.pause();
        assertSame(callbacks,field(MainActivity.class,"session").get(activity));
        controller.stop();
        assertNull(sound.get(callbacks));
        assertNull(field(MainActivity.class,"session").get(activity));
        assertFalse(main.hasCallbacks(reconnect));
    }

    @Test public void neverRetryInPipOrAfterDenial() throws Exception {
        var config = activity.getResources().getConfiguration();
        activity.onPictureInPictureModeChanged(true,config);
        callbacks.interrupted("网络中断");
        assertFalse(main.hasCallbacks(reconnect));
        activity.onPictureInPictureModeChanged(false,config);
        connect();
        callbacks.untrusted();
        callbacks.interrupted("拒绝授权");
        assertFalse(main.hasCallbacks(reconnect));
        assertNotNull(find(root,"改用免码连接"));
    }

    @Test public void repeatedShortConnectionsExhaustRetryBudget() throws Exception {
        for (int i = 1; i <= 4; i++) {
            scheduleRetry(false);
            connect();
        }
        callbacks.interrupted("连接中断");
        assertFalse(main.hasCallbacks(reconnect));
        assertNotNull(find(root,"连接 Mac"));
        assertNull(field(MainActivity.class,"session").get(activity));
    }

    @Test public void codeOnlySessionDoesNotReuseRememberedIdentity() throws Exception {
        activity.onBackPressed();
        click("改用配对码");
        connect();
        callbacks.interrupted("网络中断");
        assertFalse(main.hasCallbacks(reconnect));
        assertNotNull(find(root,"连接 Mac"));
    }

    @Test @Config(qualifiers = "w640dp-h320dp-land-xhdpi")
    public void manualDisconnectIgnoresLateFailure() throws Exception {
        activity.showTools();
        click("断开连接");
        callbacks.interrupted("旧连接关闭");
        assertFalse(main.hasCallbacks(reconnect));
        assertNull(field(MainActivity.class,"session").get(activity));
        assertNotNull(find(root,"连接 Mac"));
        assertTrue(activity.getPreferences(0).getBoolean("paired",false));
    }
}
