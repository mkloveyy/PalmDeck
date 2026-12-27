package dev.palmdeck;

import android.content.pm.ActivityInfo;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Rect;
import android.graphics.RectF;
import android.net.*;
import android.os.SystemClock;
import android.view.MotionEvent;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import org.robolectric.shadow.api.Shadow;
import org.robolectric.shadows.ShadowInputMethodManager;
import org.robolectric.shadows.ShadowConnectivityManager;
import org.robolectric.shadows.ShadowNetworkCapabilities;
import java.lang.reflect.Field;
import java.util.Deque;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeUnit;
import android.view.View;
import android.view.ViewGroup;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.TextView;
import java.io.FileOutputStream;
import java.util.ArrayList;
import java.util.List;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.shadows.ShadowLooper;
import org.robolectric.shadows.ShadowViewRootImpl;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, qualifiers = "w820dp-h390dp-land-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityTest {
    private static final String MAC = "100.100.10.1", PHONE = "100.100.10.2";
    private final List<TextView> labels = new ArrayList<>();

    private void collect(View view) {
        if (view instanceof TextView) labels.add((TextView)view);
        if (view instanceof ViewGroup) {
            ViewGroup group = (ViewGroup)view;
            for (int i = 0; i < group.getChildCount(); i++) collect(group.getChildAt(i));
        }
    }
    private TextView label(String contains) {
        return labels.stream().filter(v -> v.getText().toString().contains(contains)).findFirst()
            .orElseThrow(() -> new AssertionError("缺少文字 " + contains));
    }
    private void capture(View root, String name) throws Exception {
        ShadowLooper.idleMainLooper();
        Bitmap bmp = Bitmap.createBitmap(root.getWidth(), root.getHeight(), Bitmap.Config.ARGB_8888);
        root.draw(new Canvas(bmp));
        try (FileOutputStream out = new FileOutputStream(name + ".png")) {
            assertTrue(bmp.compress(Bitmap.CompressFormat.PNG, 100, out));
        }
        System.out.println(name + " " + bmp.getWidth() + " × " + bmp.getHeight());
    }

    @Test public void landscape() throws Exception { pairing("pairing"); }
    @Test @Config(qualifiers = "w640dp-h320dp-land-xhdpi")
    public void compactLandscape() throws Exception { pairing("compact"); }

    @Test @Config(qualifiers = "w390dp-h820dp-port-xhdpi")
    public void portrait() throws Exception { pairing("portrait"); }

    private void pairing(String title) throws Exception {
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            View root = activity.getWindow().getDecorView();
            assertEquals(!title.equals("portrait"), root.getWidth() > root.getHeight());
            assertEquals(ActivityInfo.SCREEN_ORIENTATION_FULL_USER,
                activity.getPackageManager().getActivityInfo(activity.getComponentName(), 0).screenOrientation);
            collect(root);
            capture(root, "addresses-" + title);
            checkVisible();
            assertTrue(label("保存地址").performClick());
            assertTrue(label("请填写 Mac").isShown());
            save(activity, MAC, MAC);
            assertTrue(label("不能相同").isShown());
            save(activity, MAC, "192.168.1.1");
            assertTrue(label("请填写手机").isShown());
            assertFalse(activity.getPreferences(0).contains("macIP"));
            save(activity, MAC, PHONE);
            capture(root, title);
            assertTrue(label("记住这台手机").isShown());
            assertFalse(label("改用免码连接").isShown());
            checkVisible();
            TextView button = label("连接 Mac");
            EditText pin = input(activity, "pin");
            assertTrue(button.performClick());
            assertTrue(label("8 位数字").isShown());
            assertTrue(pin.hasFocus());
            pin.setText("123456789");
            assertEquals(8, pin.length());
            pin.setText("123");
            assertTrue(button.performClick());
            assertTrue(button.isEnabled());
        }
    }

    private void checkVisible() {
        for (TextView view : labels) {
            if (!view.isShown()) continue;
            Rect visible = new Rect();
            assertTrue(view.getText().toString(), view.getLocalVisibleRect(visible));
            assertEquals(view.getText().toString(), view.getHeight(), visible.height());
            assertEquals(view.getText().toString(), view.getWidth(), visible.width());
        }
    }

    private static EditText input(MainActivity activity, String name) throws Exception {
        return (EditText)field(MainActivity.class, name).get(activity);
    }

    private static void save(MainActivity activity, String mac, String phone) throws Exception {
        input(activity, "mac").setText(mac);
        input(activity, "phone").setText(phone);
        assertTrue(((TextView)field(MainActivity.class,"connect").get(activity)).performClick());
    }

    @Test public void vpnAutofillAndSavedAddresses() throws Exception {
        ConnectivityManager cm = RuntimeEnvironment.getApplication().getSystemService(ConnectivityManager.class);
        ShadowConnectivityManager net = Shadow.extract(cm);
        NetworkCapabilities caps = ShadowNetworkCapabilities.newInstance();
        ((ShadowNetworkCapabilities)Shadow.extract(caps)).addTransportType(NetworkCapabilities.TRANSPORT_VPN);
        net.setNetworkCapabilities(cm.getActiveNetwork(), caps);
        LinkProperties props = new LinkProperties();
        var ip = LinkAddress.class.getConstructor(String.class);
        props.setLinkAddresses(List.of(ip.newInstance(PHONE + "/32"), ip.newInstance("100.100.10.3/32")));
        net.setLinkProperties(cm.getActiveNetwork(), props);
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            assertEquals("", input(activity, "phone").getText().toString());
            controller.pause();
            props.setLinkAddresses(List.of(ip.newInstance(PHONE + "/32"), ip.newInstance("fd00::1/128")));
            net.setLinkProperties(cm.getActiveNetwork(), props);
            controller.resume();
            assertEquals(PHONE, input(activity, "phone").getText().toString());
            EditText target = input(activity, "mac");
            assertTrue(target.requestFocus());
            var connection = target.onCreateInputConnection(new EditorInfo());
            for (char c : MAC.toCharArray()) assertTrue(connection.commitText(String.valueOf(c), 1));
            target.onEditorAction(EditorInfo.IME_ACTION_NEXT);
            assertTrue(input(activity, "phone").hasFocus());
            rotate(controller, true);
            assertEquals(MAC, input(activity,"mac").getText().toString());
            input(activity, "phone").onEditorAction(EditorInfo.IME_ACTION_DONE);
            assertEquals(PHONE, activity.getPreferences(0).getString("phoneIP",""));
        }
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            collect(activity.getWindow().getDecorView());
            assertTrue(label("修改地址").performClick());
            assertEquals(MAC, input(activity,"mac").getText().toString());
            input(activity,"mac").setText("100.100.10.3");
            activity.onBackPressed();
            assertEquals(MAC, activity.getPreferences(0).getString("macIP",""));
            assertTrue(label("修改地址").isShown());
        }
    }

    private static Field field(Class<?> type, String name) throws Exception {
        Field f = type.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }
    private static void touch(Pad pad, int action, float x, float y) {
        long now = SystemClock.uptimeMillis();
        MotionEvent event = MotionEvent.obtain(now, now, action, x, y, 0);
        assertTrue(pad.dispatchTouchEvent(event));
        event.recycle();
    }
    private static void tap(Pad pad, float x, float y) {
        touch(pad, MotionEvent.ACTION_DOWN, x, y);
        touch(pad, MotionEvent.ACTION_UP, x, y);
    }

    // Each move carries both coordinates in one Android event, including parallel moves.
    static void twoFingers(Pad pad, float fromSpan, float toSpan, float dy) {
        long start = SystemClock.uptimeMillis();
        var ids = new MotionEvent.PointerProperties[2];
        var points = new MotionEvent.PointerCoords[2];
        for (int i=0; i<2; i++) {
            ids[i] = new MotionEvent.PointerProperties();
            ids[i].id = 3 + i * 5;
            ids[i].toolType = MotionEvent.TOOL_TYPE_FINGER;
            points[i] = new MotionEvent.PointerCoords();
            points[i].pressure = 1;
        }
        int index = 1 << MotionEvent.ACTION_POINTER_INDEX_SHIFT;
        int[] actions = {MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN | index,
                MotionEvent.ACTION_MOVE, MotionEvent.ACTION_MOVE, MotionEvent.ACTION_MOVE,
                MotionEvent.ACTION_MOVE, MotionEvent.ACTION_POINTER_UP | index, MotionEvent.ACTION_UP};
        for (int i=0; i<actions.length; i++) {
            float t = Math.max(0, Math.min(1, (i-1)/4f));
            float span = fromSpan + (toSpan-fromSpan)*t;
            points[0].x = 740 - span/2;
            points[1].x = 740 + span/2;
            points[0].y = points[1].y = 360 + t*dy;
            MotionEvent event = MotionEvent.obtain(start, start + i*16, actions[i],
                    i == 0 || i == actions.length-1 ? 1 : 2, ids, points,
                    0, 0, 1, 1, 0, 0, android.view.InputDevice.SOURCE_TOUCHSCREEN, 0);
            assertTrue(pad.dispatchTouchEvent(event));
            event.recycle();
        }
    }

    private static Bitmap desktop() {
        Bitmap frame = Bitmap.createBitmap(1440, 900, Bitmap.Config.ARGB_8888);
        frame.eraseColor(0xff244b59);
        Canvas canvas = new Canvas(frame);
        Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        paint.setColor(0xfff4faf9);
        canvas.drawRoundRect(425, 260, 1015, 640, 22, 22, paint);
        paint.setColor(0xff267469);
        paint.setTextSize(18);
        canvas.drawText("PalmDeck    /    模拟画面", 465, 309, paint);
        paint.setColor(0xff162f39);
        paint.setTextSize(31);
        canvas.drawText("周末徒步", 465, 365, paint);
        paint.setTextSize(23);
        String[] rows = {"登山杖", "防晒衣", "水和补给"};
        for (int i=0; i<rows.length; i++) {
            paint.setColor(0xff3c9b86);
            canvas.drawCircle(478, 422+i*66, 7, paint);
            paint.setColor(0xff25434e);
            canvas.drawText(rows[i], 505, 430+i*66, paint);
        }
        return frame;
    }

    private static void rotate(ActivityController<MainActivity> controller, boolean portrait) {
        MainActivity activity = controller.get();
        RuntimeEnvironment.setQualifiers(portrait ? "w390dp-h820dp-port-xhdpi" : "w820dp-h390dp-land-xhdpi");
        var resources = activity.getApplication().getResources();
        controller.configurationChange(resources.getConfiguration(), resources.getDisplayMetrics(),
                ActivityInfo.CONFIG_ORIENTATION | ActivityInfo.CONFIG_SCREEN_SIZE);
        assertSame("旋转不应重建 Activity", activity, controller.get());
        View root = activity.getWindow().getDecorView();
        ShadowViewRootImpl window = Shadow.extract(root.getParent());
        window.callDispatchResized();
        ShadowLooper.idleMainLooper(100, TimeUnit.MILLISECONDS);
        assertEquals(portrait ? 780 : 1640, root.getWidth());
        assertEquals(portrait ? 1640 : 780, root.getHeight());
    }

    @Test public void rotateDuringSession() throws Exception {
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            save(activity, MAC, PHONE);
            Field pin = field(MainActivity.class, "pin"), remember = field(MainActivity.class, "remember");
            ((EditText)pin.get(activity)).setText("012");
            ((CheckBox)remember.get(activity)).setChecked(true);
            rotate(controller, true);
            assertEquals("012", ((EditText)pin.get(activity)).getText().toString());
            assertTrue(((CheckBox)remember.get(activity)).isChecked());
            Field session = field(MainActivity.class,"session"), surface = field(MainActivity.class,"pad");
            var constructor = session.getType().getDeclaredConstructor(MainActivity.class);
            constructor.setAccessible(true);
            Link.Listener callbacks = (Link.Listener)constructor.newInstance(activity);
            session.set(activity, callbacks);
            Link link = (Link)field(session.getType(), "link").get(callbacks);
            Deque<?> packets = (Deque<?>)field(Link.class, "queue").get(link);
            callbacks.connected(.41f, .62f);
            callbacks.capabilities();
            callbacks.quality(true);
            Pad pad = (Pad)surface.get(activity);
            float dp = pad.getResources().getDisplayMetrics().density;
            pad.frame(desktop());
            ShadowLooper.idleMainLooper(4,TimeUnit.SECONDS);
            capture(pad,"portrait-pad");
            RectF frame = (RectF)field(Pad.class,"screen").get(pad);
            assertEquals(pad.getWidth(),frame.width(),1);
            assertTrue("完整桌面应在上半屏",frame.top >= 0 && frame.bottom <= pad.getHeight() / 2f);
            assertEquals(1440f/900,frame.width()/frame.height(),.002f);
            tap(pad,pad.getWidth()-295*dp,29*dp);
            assertArrayEquals(new byte[]{10,0},(byte[])packets.removeFirst());
            callbacks.quality(false);
            tap(pad,pad.getWidth()-243*dp,29*dp);
            assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE,activity.getRequestedOrientation());
            rotate(controller, false);
            twoFingers(pad,220,440,0);
            tap(pad,pad.getWidth()-243*dp,29*dp);
            assertEquals(ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT,activity.getRequestedOrientation());
            rotate(controller, true);
            capture(pad,"portrait-zoom");
            assertEquals(2,field(Pad.class,"zoom").getFloat(pad),.001f);
            assertEquals(.41f,field(Pad.class,"x").getFloat(pad),.001f);
            assertEquals(.62f,field(Pad.class,"y").getFloat(pad),.001f);
            assertTrue("转屏和缩放不发送鼠标操作",packets.isEmpty());
            rotate(controller, false);
            tap(pad,pad.getWidth()-34*dp,29*dp);
            assertArrayEquals(new byte[]{5,0},(byte[])packets.removeFirst());
            rotate(controller, true);
            assertTrue(pad.pure());
            float rotateX = pad.getWidth()-137*dp;
            touch(pad, MotionEvent.ACTION_DOWN, rotateX, 29*dp);
            ShadowLooper.idleMainLooper(1,TimeUnit.SECONDS);
            touch(pad, MotionEvent.ACTION_UP, rotateX, 29*dp);
            assertEquals(ActivityInfo.SCREEN_ORIENTATION_FULL_USER,activity.getRequestedOrientation());
            assertTrue(packets.isEmpty());
            touch(pad, MotionEvent.ACTION_DOWN, 350, 860);
            ShadowLooper.idleMainLooper(400,TimeUnit.MILLISECONDS);
            assertEquals(1,((byte[])packets.removeFirst())[5]);
            rotate(controller, false);
            assertEquals("旋转中释放拖动",0,((byte[])packets.removeFirst())[5]);
            assertTrue(packets.isEmpty());
            assertSame(callbacks,session.get(activity));
            assertSame(pad,surface.get(activity));
            assertTrue(pad.pure());
        }
    }

    @Test public void pinchAndScroll() throws Exception {
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            // No socket connection. Every remote action remains visible in the outgoing queue.
            Link link = new Link(null, MAC, PHONE);
            Deque<?> packets = (Deque<?>)field(Link.class, "queue").get(link);
            Pad pad = new Pad(activity, link, .5f, .5f);
            activity.setContentView(pad);
            pad.frame(desktop());
            pad.capabilities();
            ShadowLooper.idleMainLooper(4, TimeUnit.SECONDS);
            capture(pad, "fit");
            RectF screen = (RectF)field(Pad.class, "screen").get(pad);
            RectF fit = new RectF(screen);
            assertTrue(fit.width() > 0);
            twoFingers(pad, 220, 440, 0);
            capture(pad, "zoom");
            assertTrue("双指张开应放大画面", screen.width() > fit.width()*1.5f);
            assertEquals((740-fit.left)/fit.width(), (740-screen.left)/screen.width(), .005f);
            assertEquals((360-fit.top)/fit.height(), (360-screen.top)/screen.height(), .005f);
            assertTrue("放大和抬手不应发出远程动作", packets.isEmpty());
            twoFingers(pad, 100, 700, 0);
            capture(pad, "max-zoom");
            assertEquals("放大上限为 4 倍", fit.width()*4, screen.width(), 1);
            twoFingers(pad, 700, 100, 0);
            capture(pad, "restored");
            assertEquals(fit.width(), screen.width(), 1);
            assertEquals(fit.height(), screen.height(), 1);
            assertTrue("缩小和抬手不应发出远程动作", packets.isEmpty());
            float dp = pad.getResources().getDisplayMetrics().density;
            float buttonX = pad.getWidth()-164*dp;
            tap(pad, buttonX, 29*dp);
            assertArrayEquals(new byte[]{8}, (byte[])packets.removeFirst());
            pad.focusWindow(.25f, .25f, .5f, .5f);
            capture(pad, "window-zoom");
            assertEquals("半屏窗口应放大两倍", fit.width()*2, screen.width(), 1);
            assertEquals(fit.centerX(), screen.centerX(), 1);
            assertEquals(fit.centerY(), screen.centerY(), 1);
            tap(pad, buttonX, 29*dp);
            capture(pad, "window-restored");
            assertEquals(fit, screen);
            assertTrue("还原不应再请求窗口", packets.isEmpty());
            twoFingers(pad, 220, 220, -160);
            assertFalse("同向移动应滚动", packets.isEmpty());
            for (Object packet : packets) assertEquals(2, ((byte[])packet)[0]);
            link.close();
        }
    }

    @Test public void upgradeKeepsPairing() throws Exception {
        // 0.2.0 的 Activity 私有偏好由系统在覆盖安装时保留。
        RuntimeEnvironment.getApplication().getSharedPreferences("MainActivity",0)
                .edit().putBoolean("paired",true).commit();
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            collect(activity.getWindow().getDecorView());
            assertTrue(label("已保留配对").isShown());
            capture(activity.getWindow().getDecorView(),"upgrade");
            save(activity, MAC, PHONE);
            assertTrue(field(MainActivity.class,"trusted").getBoolean(activity));
            assertFalse(field(MainActivity.class,"byCode").getBoolean(activity));
            assertFalse(((EditText)field(MainActivity.class,"pin").get(activity)).isShown());
            rotate(controller,true);
            assertFalse(field(MainActivity.class,"byCode").getBoolean(activity));
            Field session = field(MainActivity.class,"session");
            var constructor = session.getType().getDeclaredConstructor(MainActivity.class);
            constructor.setAccessible(true);
            Link.Listener retry = (Link.Listener)constructor.newInstance(activity);
            session.set(activity, retry);
            retry.untrusted();
            retry.closed("免码连接被拒绝");
            assertTrue(activity.getPreferences(0).getBoolean("paired",false));
            assertFalse(activity.getPreferences(0).contains("pairedMac"));
            assertTrue(label("改用免码连接").performClick());
            Link.Listener first = (Link.Listener)constructor.newInstance(activity);
            session.set(activity, first);
            first.connected(.5f, .5f);
            activity.onBackPressed();
            assertEquals(MAC, activity.getPreferences(0).getString("pairedMac",""));
            assertTrue(label("修改地址").performClick());
            save(activity,"100.100.10.3", PHONE);
            assertTrue(field(MainActivity.class,"byCode").getBoolean(activity));
            assertFalse(label("改用免码连接").isShown());
            assertTrue(label("修改地址").performClick());
            save(activity, MAC, PHONE);
            assertFalse(field(MainActivity.class,"byCode").getBoolean(activity));
        }
    }

    @Test public void rememberedPhone() throws Exception {
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            save(activity, MAC, PHONE);
            Field session = field(MainActivity.class, "session");
            var constructor = session.getType().getDeclaredConstructor(MainActivity.class);
            constructor.setAccessible(true);
            Link.Listener callbacks = (Link.Listener)constructor.newInstance(activity);
            session.set(activity, callbacks);
            callbacks.connected(.5f,.5f);
            callbacks.remembered(true);
            activity.onBackPressed();
            View root = activity.getWindow().getDecorView();
            collect(root);
            capture(root,"trusted");
            assertTrue(label("改用配对码").isShown());
            assertFalse(label("记住这台手机").isShown());
            assertTrue(activity.getPreferences(0).getBoolean("paired",false));
            EditText entry = (EditText)field(MainActivity.class,"pin").get(activity);
            assertFalse(entry.isShown());
            assertEquals("",entry.getText().toString());
            label("改用配对码").performClick();
            assertTrue(entry.isShown());
            assertTrue(label("重新记住这台手机").isShown());
            label("改用免码连接").performClick();
            assertFalse(entry.isShown());
            Link.Listener retry = (Link.Listener)constructor.newInstance(activity);
            session.set(activity,retry);
            retry.untrusted();
            retry.closed("已取消授权");
            assertTrue(activity.getPreferences(0).getBoolean("paired",false));
            assertTrue(entry.isShown());
            assertTrue(label("重新记住这台手机").isShown());
        }
    }

    @Test public void controlWithoutNetwork() throws Exception {
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            save(activity, MAC, PHONE);
            // Invoke the connected callback directly. No network thread is started.
            Field session = field(MainActivity.class, "session");
            var constructor = session.getType().getDeclaredConstructor(MainActivity.class);
            constructor.setAccessible(true);
            Link.Listener callbacks = (Link.Listener)constructor.newInstance(activity);
            session.set(activity, callbacks);
            Link link = (Link)field(session.getType(), "link").get(callbacks);
            @SuppressWarnings("unchecked")
            Deque<byte[]> packets = (Deque<byte[]>)field(Link.class, "queue").get(link);
            callbacks.connected(.5f, .5f);
            ShadowLooper.idleMainLooper(50, TimeUnit.MILLISECONDS);
            Pad pad = (Pad)field(MainActivity.class, "pad").get(activity);
            View root = activity.getWindow().getDecorView();
            assertNotNull(pad);
            assertEquals(root.getWidth(), pad.getWidth());
            assertEquals(root.getHeight(), pad.getHeight());
            Bitmap frame = Bitmap.createBitmap(1440, 900, Bitmap.Config.ARGB_8888);
            frame.eraseColor(0xff25506b);
            pad.frame(frame);
            touch(pad, MotionEvent.ACTION_DOWN, 440, 320);
            touch(pad, MotionEvent.ACTION_MOVE, 490, 320);
            touch(pad, MotionEvent.ACTION_UP, 490, 320);
            byte[] move = packets.removeFirst();
            assertEquals(1, move[0]);
            assertTrue((move[1]&255) > 128);
            float buttonX = pad.getWidth() - 34 * pad.getResources().getDisplayMetrics().density;
            tap(pad, buttonX, 55);
            assertTrue(pad.pure());
            assertArrayEquals(new byte[]{5,0}, packets.removeFirst());
            capture(root, "pad");
            ShadowInputMethodManager keyboard = Shadow.extract(activity.getSystemService(InputMethodManager.class));
            callbacks.focus(true);
            assertFalse(keyboard.isSoftInputVisible());
            tap(pad, 380, 480);
            byte[] down = move.clone();
            down[5] = 1;
            assertArrayEquals(down, packets.removeFirst());
            assertArrayEquals(move, packets.removeFirst());
            tap(pad, buttonX, 55);
            assertFalse(pad.pure());
            assertArrayEquals(new byte[]{5,1}, packets.removeFirst());
            callbacks.focus(true);
            assertTrue(keyboard.isSoftInputVisible());
            activity.hideKeyboard();
            callbacks.focus(true);
            assertFalse("收起键盘后重复的编辑焦点不应重弹", keyboard.isSoftInputVisible());
            callbacks.focus(false);
            callbacks.focus(true);
            assertTrue("离开再进入输入框应自动弹出", keyboard.isSoftInputVisible());
            InputConnection ime = pad.onCreateInputConnection(new EditorInfo());
            assertTrue(ime.setComposingText("nihao", 1));
            assertTrue(packets.isEmpty());
            assertTrue(ime.commitText("你好", 1));
            assertTrue(ime.finishComposingText());
            byte[] message = packets.removeFirst();
            assertEquals(3, message[0]);
            assertEquals("你好", new String(message, 3, message.length - 3, StandardCharsets.UTF_8));
            assertTrue(ime.deleteSurroundingText(1,0));
            assertArrayEquals(new byte[]{4,51}, packets.removeFirst());
            assertTrue(ime.performEditorAction(EditorInfo.IME_ACTION_SEND));
            assertArrayEquals(new byte[]{4,36}, packets.removeFirst());
            assertFalse("发送后应收起输入法", keyboard.isSoftInputVisible());
            callbacks.focus(true);
            callbacks.focus(true);
            assertFalse("点发送后仍保留焦点不能重弹", keyboard.isSoftInputVisible());
            activity.toggleKeyboard();
            assertTrue("工具栏仍可手动打开", keyboard.isSoftInputVisible());
            assertTrue(ime.performEditorAction(EditorInfo.IME_ACTION_UNSPECIFIED));
            assertArrayEquals(new byte[]{4,36}, packets.removeFirst());
            assertTrue("普通回车保留键盘", keyboard.isSoftInputVisible());
            activity.editorTap();
            callbacks.editor(3);
            assertFalse("Mac 发送按钮收起键盘", keyboard.isSoftInputVisible());
            callbacks.editor(2);
            assertFalse("迟到的点击不重弹", keyboard.isSoftInputVisible());
            activity.editorTap();
            callbacks.editor(2);
            assertTrue("重新点同一编辑器也可打开", keyboard.isSoftInputVisible());
            assertTrue(packets.isEmpty());
            activity.onBackPressed();
            assertNull(session.get(activity));
        }
    }
}
