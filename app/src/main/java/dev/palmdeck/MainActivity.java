package dev.palmdeck;

import android.app.Activity;
import android.content.SharedPreferences;
import android.content.pm.ActivityInfo;
import android.content.res.Configuration;
import android.graphics.*;
import android.graphics.drawable.*;
import android.net.*;
import android.os.*;
import android.text.*;
import android.view.*;
import android.view.inputmethod.*;
import android.widget.*;
import static android.view.ViewGroup.LayoutParams.*;

public final class MainActivity extends Activity {
    private static final int INK = 0xff091519, MINT = 0xff78f4ce, WHITE = 0xfff1f9f8, MUTED = 0xff9db2b4;
    private FrameLayout root;
    private LinearLayout pairing, addresses;
    private Cover cover;
    private ScrollView form;
    private EditText pin, mac, phone;
    private TextView title, edit, feedback, connect, hint, useCode;
    private SharedPreferences prefs;
    private String macIP, phoneIP;
    private CheckBox remember;
    private boolean trusted, byCode;
    private InputMethodManager ime;
    private Session session;
    private Pad pad;
    private int left, right;
    private boolean keyboard;

    private int dp(float v) { return Math.round(v * getResources().getDisplayMetrics().density); }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        ime = getSystemService(InputMethodManager.class);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        root = new FrameLayout(this);
        root.setBackgroundColor(INK);
        root.setFocusableInTouchMode(true);
        root.setOnApplyWindowInsetsListener((view, insets) -> {
            DisplayCutout cutout = insets.getDisplayCutout();
            left = cutout == null ? 0 : cutout.getSafeInsetLeft();
            right = cutout == null ? 0 : cutout.getSafeInsetRight();
            int bottom;
            if (Build.VERSION.SDK_INT >= 30) {
                bottom = insets.getInsets(WindowInsets.Type.ime()).bottom;
                keyboard = insets.isVisible(WindowInsets.Type.ime());
            } else {
                bottom = insets.getSystemWindowInsetBottom();
                keyboard = bottom > dp(80);
            }
            int top = cutout == null ? 0 : cutout.getSafeInsetTop();
            root.setPadding(0, top, 0, Math.max(bottom,cutout == null ? 0 : cutout.getSafeInsetBottom()));
            pairing.setPadding(left, 0, right, 0);
            cover.setVisibility(isPortrait() && keyboard ? View.GONE : View.VISIBLE);
            if (pad != null) pad.safeEdge(right);
            return insets;
        });
        prefs = getPreferences(MODE_PRIVATE);
        macIP = prefs.getString("macIP", "");
        phoneIP = prefs.getString("phoneIP", "");
        pairing = pairingScreen();
        arrangePairing();
        loadAddresses();
        root.addView(pairing);
        setContentView(root);
        if (Build.VERSION.SDK_INT >= 30) getWindow().setDecorFitsSystemWindows(false);
        immersive();
    }

    @Override protected void onResume() {
        super.onResume();
        // 从 Tailscale 切回来时只补空白字段，不覆盖手动输入。
        if (addresses.getVisibility() == View.VISIBLE && phone.length() == 0)
            phone.setText(vpnAddress());
    }

    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (focused) immersive();
        else if (pad != null) pad.cancel();
    }

    private void immersive() {
        if (Build.VERSION.SDK_INT >= 30) {
            WindowInsetsController controller = getWindow().getInsetsController();
            if (controller == null) return;
            controller.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
            controller.hide(WindowInsets.Type.systemBars());
        } else {
            getWindow().getDecorView().setSystemUiVisibility(5894);
        }
    }

    private TextView label(String text, float size, int color, boolean bold) {
        TextView t = new TextView(this);
        t.setText(text);
        t.setTextSize(size);
        t.setTextColor(color);
        if (bold) t.setTypeface(Typeface.DEFAULT_BOLD);
        t.setIncludeFontPadding(false);
        return t;
    }

    private GradientDrawable rounded(int fill, int border) {
        GradientDrawable d = new GradientDrawable();
        d.setCornerRadius(dp(14));
        d.setColor(fill);
        if (border != 0) d.setStroke(dp(1), border);
        return d;
    }

    boolean isPortrait() {
        return getResources().getConfiguration().orientation == Configuration.ORIENTATION_PORTRAIT;
    }
    void rotate(boolean auto) {
        int target = auto ? ActivityInfo.SCREEN_ORIENTATION_FULL_USER :
                isPortrait() ? ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE : ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT;
        setRequestedOrientation(target);
        Toast.makeText(this, auto ? "已恢复跟随系统旋转" : "长按横竖屏按钮可恢复跟随系统", Toast.LENGTH_SHORT).show();
    }
    @Override public void onConfigurationChanged(Configuration next) {
        super.onConfigurationChanged(next);
        if (pad != null) pad.cancel();
        arrangePairing();
        root.requestApplyInsets();
        immersive();
    }
    private void arrangePairing() {
        boolean vertical = isPortrait();
        pairing.setOrientation(vertical ? LinearLayout.VERTICAL : LinearLayout.HORIZONTAL);
        cover.setLayoutParams(vertical ? new LinearLayout.LayoutParams(MATCH_PARENT,0,.83f)
                : new LinearLayout.LayoutParams(0,MATCH_PARENT,1.12f));
        form.setLayoutParams(vertical ? new LinearLayout.LayoutParams(MATCH_PARENT,0,1)
                : new LinearLayout.LayoutParams(0,MATCH_PARENT,1));
        cover.setVisibility(vertical && keyboard ? View.GONE : View.VISIBLE);
        cover.invalidate();
    }

    private LinearLayout pairingScreen() {
        LinearLayout layout = new LinearLayout(this);
        layout.setBackgroundColor(INK);
        cover = new Cover();
        layout.addView(cover);
        form = new ScrollView(this);
        form.setFillViewport(true);
        form.setVerticalScrollBarEnabled(false);
        layout.addView(form);
        LinearLayout box = new LinearLayout(this);
        box.setGravity(Gravity.CENTER_VERTICAL);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(dp(26), dp(16), dp(32), dp(16));
        form.addView(box, MATCH_PARENT, WRAP_CONTENT);
        LinearLayout header = new LinearLayout(this);
        header.setGravity(Gravity.CENTER_VERTICAL);
        title = label("", 21, WHITE, true);
        header.addView(title, new LinearLayout.LayoutParams(0, WRAP_CONTENT, 1));
        edit = label("修改地址", 13, MINT, false);
        edit.setGravity(Gravity.CENTER_VERTICAL);
        edit.setOnClickListener(v -> { if (session == null) showAddresses(); });
        header.addView(edit, WRAP_CONTENT, dp(40));
        box.addView(header, MATCH_PARENT, WRAP_CONTENT);
        hint = label("", 13, MUTED, false);
        hint.setPadding(0, dp(7), 0, dp(14));
        box.addView(hint);
        addresses = new LinearLayout(this);
        addresses.setOrientation(LinearLayout.VERTICAL);
        mac = addressField("Mac", "Mac 的 IPv4");
        phone = addressField("此手机", "手机的 IPv4");
        mac.setImeOptions(EditorInfo.IME_ACTION_NEXT | EditorInfo.IME_FLAG_NO_EXTRACT_UI);
        phone.setImeOptions(EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_EXTRACT_UI);
        phone.setOnEditorActionListener((v, action, key) -> { saveAddresses(); return true; });
        box.addView(addresses);
        pin = new EditText(this);
        pin.setContentDescription("8 位配对码");
        pin.setHint("8 位配对码");
        pin.setTextColor(WHITE);
        pin.setHintTextColor(0xff819b9e);
        pin.setTextSize(19);
        pin.setGravity(Gravity.CENTER);
        pin.setSingleLine(true);
        pin.setInputType(InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_VARIATION_PASSWORD);
        pin.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        pin.setFilters(new InputFilter[]{new InputFilter.LengthFilter(8)});
        pin.setImeOptions(EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        pin.setBackground(rounded(0xff132529, 0xff345052));
        pin.setOnEditorActionListener((v, action, key) -> { connect(); return true; });
        box.addView(pin, MATCH_PARENT, dp(50));
        remember = new CheckBox(this);
        remember.setTextColor(WHITE);
        remember.setTextSize(13);
        remember.setPadding(dp(4),0,0,0);
        remember.setButtonTintList(android.content.res.ColorStateList.valueOf(MINT));
        box.addView(remember, MATCH_PARENT, dp(44));
        connect = label("连接 Mac", 16, INK, true);
        connect.setGravity(Gravity.CENTER);
        connect.setBackground(new RippleDrawable(android.content.res.ColorStateList.valueOf(0x3f003b37), rounded(MINT, 0), null));
        connect.setOnClickListener(v -> {
            if (addresses.isShown()) saveAddresses();
            else connect();
        });
        connect.setFocusable(true);
        connect.setAccessibilityDelegate(new View.AccessibilityDelegate() {
            @Override public void onInitializeAccessibilityNodeInfo(View host, android.view.accessibility.AccessibilityNodeInfo info) {
                super.onInitializeAccessibilityNodeInfo(host, info);
                info.setClassName(Button.class.getName());
            }
        });
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(MATCH_PARENT, dp(50));
        lp.topMargin = dp(4);
        box.addView(connect, lp);
        useCode = label("改用配对码", 13, MINT, false);
        useCode.setGravity(Gravity.CENTER);
        useCode.setOnClickListener(v -> { if (session == null) showPairing(!byCode); });
        box.addView(useCode, MATCH_PARENT, dp(42));
        feedback = label("请保持两台设备的 Tailscale 已开启", 12, MUTED, false);
        feedback.setPadding(0, dp(9), 0, 0);
        feedback.setMinLines(2);
        feedback.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        box.addView(feedback);
        return layout;
    }

    private EditText addressField(String name, String description) {
        LinearLayout row = new LinearLayout(this);
        row.setBackground(rounded(0xff132529, 0xff345052));
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(dp(14), 0, dp(10), 0);
        row.addView(label(name, 14, MINT, true), dp(62), WRAP_CONTENT);
        EditText input = new EditText(this);
        input.setContentDescription(description);
        input.setHint("100.x.x.x");
        input.setHintTextColor(0xff819b9e);
        input.setTextColor(WHITE);
        input.setTextSize(16);
        input.setSingleLine(true);
        // 保留多个小数点，交给地址校验统一处理粘贴和键入。
        input.setRawInputType(InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_FLAG_DECIMAL);
        input.setBackground(null);
        row.addView(input, MATCH_PARENT, MATCH_PARENT);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(MATCH_PARENT, dp(48));
        lp.bottomMargin = dp(10);
        addresses.addView(row, lp);
        return input;
    }

    private String vpnAddress() {
        ConnectivityManager cm = getSystemService(ConnectivityManager.class);
        Network network = cm.getActiveNetwork();
        if (network == null) return "";
        NetworkCapabilities caps = cm.getNetworkCapabilities(network);
        if (caps == null || !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return "";
        LinkProperties properties = cm.getLinkProperties(network);
        if (properties == null) return "";
        String found = "";
        for (LinkAddress address : properties.getLinkAddresses()) {
            String ip = address.getAddress().getHostAddress();
            if (!Link.validAddress(ip)) continue;
            if (!found.isEmpty()) return "";
            found = ip;
        }
        return found;
    }

    private void showAddresses() {
        pin.setText("");
        pin.setVisibility(View.GONE);
        remember.setChecked(false);
        remember.setVisibility(View.GONE);
        edit.setVisibility(View.GONE);
        useCode.setVisibility(View.GONE);
        title.setText("设置 Tailscale 地址");
        hint.setText(trusted && macIP.isEmpty() ? "已保留配对，填写原 Mac 地址即可免码连接" :
                "在 Tailscale 中查看两台设备的 IPv4 地址");
        mac.setText(macIP);
        phone.setText(phoneIP);
        addresses.setVisibility(View.VISIBLE);
        connect.setText("保存地址");
        feedback.setTextColor(MUTED);
        feedback.setText("请核对手机地址与 Mac 上允许的设备一致");
        root.requestFocus();
    }

    private void loadAddresses() {
        // 旧版仅保存 paired，第一次免码连接成功后才绑定目标地址。
        trusted = prefs.getBoolean("paired", false) && macIP.equals(prefs.getString("pairedMac", macIP));
        if (Link.validAddress(macIP) && Link.validAddress(phoneIP) && !macIP.equals(phoneIP)) {
            showPairing(!trusted);
            feedback.setTextColor(MUTED);
            feedback.setText("请保持两台设备的 Tailscale 已开启");
        } else showAddresses();
    }

    private void saveAddresses() {
        String target = mac.getText().toString().trim(), source = phone.getText().toString().trim();
        boolean macValid = Link.validAddress(target);
        if (!macValid || !Link.validAddress(source) || source.equals(target)) {
            feedback.setTextColor(0xffffb38c);
            feedback.setText(macValid && source.equals(target) ? "手机与 Mac 的地址不能相同" :
                    "请填写" + (macValid ? "手机" : " Mac ") + "的 Tailscale IPv4 地址");
            (macValid ? phone : mac).requestFocus();
            return;
        }
        hideKeyboard();
        macIP = target;
        phoneIP = source;
        prefs.edit().putString("macIP", target).putString("phoneIP", source).apply();
        loadAddresses();
    }

    private void showPairing(boolean enterCode) {
        byCode = enterCode;
        addresses.setVisibility(View.GONE);
        edit.setVisibility(View.VISIBLE);
        title.setText(byCode ? "配对 Mac" : "已配对");
        connect.setText("连接 Mac");
        hint.setText(byCode ? macIP + "  ·  输入 Mac 上的配对码" : macIP + "  ·  可直接免码连接");
        pin.setVisibility(byCode ? View.VISIBLE : View.GONE);
        remember.setText(trusted ? "重新记住这台手机" : "记住这台手机，下次免码连接");
        remember.setVisibility(byCode ? View.VISIBLE : View.GONE);
        useCode.setVisibility(trusted ? View.VISIBLE : View.GONE);
        useCode.setText(byCode ? "改用免码连接" : "改用配对码");
        if (!byCode) pin.setText("");
        root.requestFocus();
    }

    private void rememberMac() {
        trusted = true;
        prefs.edit().putBoolean("paired", true).putString("pairedMac", macIP).apply();
        remember.setChecked(false);
    }

    private final class Cover extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        Cover() { super(MainActivity.this); }
        @Override protected void onDraw(Canvas c) {
            float width = getWidth(), height = getHeight();
            if (width <= 0 || height <= 0) return;
            float scale = Math.min(width/360f, height/310f);
            c.translate(width/2, height/2);
            c.scale(scale,scale);
            paint.setStyle(Paint.Style.FILL);
            paint.setShader(new RadialGradient(0,0,180,0xff194343,INK,Shader.TileMode.CLAMP));
            c.drawCircle(0,0,180,paint);
            paint.setShader(null);
            paint.setColor(0x4c68c5b2);
            for (int x = -154; x < 155; x += 14)
                for (int y = -98; y <= 98; y += 14) c.drawCircle(x,y,.82f,paint);
            paint.setColor(MINT);
            paint.setTypeface(Typeface.DEFAULT_BOLD);
            paint.setTextSize(19);
            paint.setTextAlign(Paint.Align.CENTER);
            c.drawText("PalmDeck",0,-116,paint);
            c.save();
            c.translate(0,-7);
            c.rotate(-8);
            RectF pad = new RectF(-103,-60,103,60);
            paint.setShader(new LinearGradient(-102,-60,90,60,0xff29605c,0xff10262b,Shader.TileMode.CLAMP));
            c.drawRoundRect(pad,18,18,paint);
            paint.setShader(null);
            paint.setStyle(Paint.Style.STROKE); paint.setStrokeWidth(1.5f);
            paint.setColor(0xff83d5c0); c.drawRoundRect(pad,18,18,paint);
            paint.setColor(0x546edfc6); c.drawCircle(10,0,37,paint);
            paint.setColor(0x2478f4ce); c.drawCircle(10,0,49,paint);
            paint.setColor(MINT); paint.setStyle(Paint.Style.FILL);
            c.drawCircle(10,0,20,paint);
            c.translate(11,0); c.rotate(10); c.scale(1.9f,1.9f);
            Pad.arrow(c,paint);
            c.restore();
            paint.setStyle(Paint.Style.FILL); paint.setColor(WHITE); paint.setTextSize(17);
            c.drawText("远程触控板",0,102,paint);
            paint.setColor(MUTED); paint.setTextSize(12); paint.setTypeface(Typeface.DEFAULT);
            c.drawText("单指移动   ·   双指滚动   ·   长按拖动",0,127,paint);
        }
    }

    private void connect() {
        if (session != null) return;
        String code = byCode ? pin.getText().toString() : "";
        if (byCode && !code.matches("[0-9]{8}")) {
            feedback.setText("请输入 Mac 上显示的 8 位数字");
            feedback.setTextColor(0xffffb38c);
            pin.requestFocus();
            return;
        }
        hideKeyboard();
        root.requestFocus();
        feedback.setTextColor(MUTED);
        feedback.setText("正在通过 Tailscale 连接…");
        connect.setEnabled(false);
        connect.setText("正在连接…");
        session = new Session();
        session.register = byCode && remember.isChecked();
        session.link.connect(code, !byCode || session.register ? new DeviceKey() : null);
    }

    private final class Session implements Link.Listener {
        final Link link = new Link(this, macIP, phoneIP);
        boolean register, modern, rejected;
        @Override public void capabilities() {
            runOnUiThread(() -> {
                if (session != this || pad == null) return;
                modern = true;
                pad.capabilities();
            });
        }
        @Override public void quality(boolean hd) {
            runOnUiThread(() -> { if (session == this && pad != null) pad.quality(hd); });
        }
        @Override public void window(float left, float top, float width, float height) {
            runOnUiThread(() -> {
                if (session == this && pad != null) pad.focusWindow(left,top,width,height);
            });
        }
        @Override public void remembered(boolean success) {
            runOnUiThread(() -> {
                if (session != this) return;
                if (success) rememberMac();
                Toast.makeText(MainActivity.this, success ? "Mac 已记住这台手机，下次可免码连接" :
                        "本次未能保存配对，请在 Mac 上检查授权", Toast.LENGTH_LONG).show();
            });
        }
        @Override public void untrusted() {
            runOnUiThread(() -> { if (session == this) rejected = true; });
        }
        @Override public void connected(float x,float y) {
            runOnUiThread(() -> {
                if (session != this) return;
                if (!byCode && !prefs.contains("pairedMac")) rememberMac();
                pin.setText("");
                pairing.setVisibility(View.GONE);
                pad = new Pad(MainActivity.this, link, x, y);
                pad.safeEdge(right);
                root.addView(pad);
                pad.requestFocus();
                if (register) pad.postDelayed(() -> {
                    if (session == this && !modern)
                        Toast.makeText(MainActivity.this,"请将 Mac 端升级到 0.2，才能记住这台手机",Toast.LENGTH_LONG).show();
                },3500);
                getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                immersive();
            });
        }
        @Override public void frame(byte[] jpeg) {
            Bitmap bitmap = BitmapFactory.decodeByteArray(jpeg,0,jpeg.length);
            if (bitmap == null) return;
            runOnUiThread(() -> { if (session == this && pad != null) pad.frame(bitmap); });
        }
        @Override public void focus(boolean editable) {
            runOnUiThread(() -> {
                if (session != this || pad == null || pad.pure()) return;
                if (editable && !keyboard) showKeyboard();
                else if (!editable && keyboard) hideKeyboard();
            });
        }
        @Override public void closed(String reason) {
            runOnUiThread(() -> { if (session == this) disconnect(reason); });
        }
    }

    void toggleKeyboard() { if (keyboard) hideKeyboard(); else showKeyboard(); }
    private void showKeyboard() {
        if (pad == null) return;
        pad.requestFocus();
        ime.restartInput(pad);
        ime.showSoftInput(pad, InputMethodManager.SHOW_IMPLICIT);
    }
    void hideKeyboard() { ime.hideSoftInputFromWindow(root.getWindowToken(), 0); }

    private void disconnect(String reason) {
        if (session == null) return;
        hideKeyboard();
        if (pad != null) {
            pad.cancel();
            root.removeView(pad);
            pad = null;
        }
        boolean rejected = session.rejected;
        session.link.close();
        session = null;
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        pairing.setVisibility(View.VISIBLE);
        showPairing(!trusted || rejected);
        connect.setEnabled(true);
        feedback.setText(reason);
        feedback.setTextColor(MUTED);
        root.requestFocus();
    }
    @Override public void onBackPressed() {
        if (session != null) disconnect(trusted ? "已断开，可直接重新连接" : "已断开，请用 Mac 显示的新配对码重连");
        else if (addresses.isShown() && !macIP.isEmpty()) loadAddresses();
        else super.onBackPressed();
    }
    @Override protected void onStop() {
        disconnect(trusted ? "已暂停共享，可直接重新连接" : "已暂停共享，请用新的配对码连接");
        super.onStop();
    }
}
