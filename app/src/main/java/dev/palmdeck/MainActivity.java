package dev.palmdeck;

import android.app.Activity;
import android.app.PictureInPictureParams;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.pm.PackageManager;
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
    private static final int MAX_RETRIES = 4;
    private FrameLayout root;
    private LinearLayout pairing, addresses;
    private Cover cover;
    private ScrollView form;
    private EditText pin, mac, phone;
    private TextView title, edit, feedback, connect, hint, useCode;
    private SharedPreferences prefs;
    private MacProfiles profiles;
    private Updates updates;
    private String macIP, phoneIP;
    private CheckBox remember;
    private Switch screenshots;
    private boolean trusted, byCode;
    private InputMethodManager ime;
    private Session session;
    private Pad pad;
    private LinearLayout still;
    private TextureView stillVideo;
    private TextView stillStatus, cancelRetry;
    private final Runnable expireStill = this::clearStill;
    private int left, right;
    private boolean keyboard;
    private boolean pip, resumed, showStats;
    private View panel;
    private final Handler main = new Handler(Looper.getMainLooper());
    private int retry;
    private Pad.ViewState savedView;
    private boolean deferVideo;
    private int savedKind;
    private long savedID;
    private String savedName;
    private final Runnable reconnect = () -> {
        if (resumed && !pip && trusted && !byCode && session == null && retry > 0) startSession("");
    };
    private final Runnable followTyping = new Runnable() {
        @Override public void run() {
            if (session == null || !session.extended || pad == null || pad.pure() ||
                    !keyboard || pip || panel != null || !resumed) return;
            session.link.requestCaret();
            main.postDelayed(this, 350);
        }
    };

    private int dp(float v) { return Math.round(v * getResources().getDisplayMetrics().density); }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        ime = getSystemService(InputMethodManager.class);
        prefs = getPreferences(MODE_PRIVATE);
        showStats = prefs.getBoolean("showStats", true);
        profiles = new MacProfiles(prefs);
        updates = new Updates(this, () -> resumed && !pip && session == null && retry == 0);
        applyScreenshots(prefs.getBoolean("allowScreenshots", false));
        root = new FrameLayout(this);
        root.setBackgroundColor(INK);
        root.setFocusableInTouchMode(true);
        root.setOnApplyWindowInsetsListener((view, insets) -> {
            DisplayCutout cutout = insets.getDisplayCutout();
            left = cutout == null ? 0 : cutout.getSafeInsetLeft();
            right = cutout == null ? 0 : cutout.getSafeInsetRight();
            int bottom;
            boolean wasVisible = keyboard;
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
            if (panel instanceof FrameLayout) layoutSheet(panel);
            cover.setVisibility(isPortrait() && keyboard ? View.GONE : View.VISIBLE);
            if (pad != null) {
                if (wasVisible && !keyboard && session != null) session.editorFocus.hidden();
                pad.safeEdges(left, right);
                pad.keyboardVisible(keyboard);
                main.removeCallbacks(followTyping);
                if (keyboard) main.post(followTyping);
            }
            return insets;
        });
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
        resumed = true;
        if (pad != null && keyboard) {
            main.removeCallbacks(followTyping);
            main.post(followTyping);
        }
        // 从 Tailscale 切回来时只补空白字段，不覆盖手动输入。
        if (addresses.getVisibility() == View.VISIBLE && phone.length() == 0)
            phone.setText(vpnAddress());
        updates.onIdle();
    }

    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (focused) immersive();
        else if (pad != null) pad.cancel();
    }

    private void immersive() {
        if (pip) return;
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

    private void applyScreenshots(boolean allowed) {
        if (allowed) getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
        else getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
    }

    private Switch screenshotSwitch() {
        Switch toggle = new Switch(this);
        toggle.setText("允许截屏");
        toggle.setTextColor(WHITE);
        toggle.setTextSize(14);
        toggle.setSwitchPadding(dp(10));
        toggle.setMinHeight(dp(48));
        toggle.setChecked(prefs.getBoolean("allowScreenshots", false));
        toggle.setOnCheckedChangeListener((button, allowed) -> {
            if (allowed == prefs.getBoolean("allowScreenshots", false)) return;
            prefs.edit().putBoolean("allowScreenshots", allowed).apply();
            applyScreenshots(allowed);
            if (allowed) tip("已允许截屏，录屏和投屏也可能显示远程画面");
        });
        return toggle;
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
        clearStill();
        if (pad != null) pad.cancel();
        arrangePairing();
        if (panel instanceof FrameLayout) layoutSheet(panel);
        root.requestApplyInsets();
        immersive();
    }

    @Override public void onPictureInPictureModeChanged(boolean active, Configuration config) {
        super.onPictureInPictureModeChanged(active, config);
        pip = active;
        if (active) clearStill();
        if (active && pad == null && retry > 0) disconnect("已取消自动重连");
        if (pad != null) pad.inPip(active);
        if (!active) immersive();
    }

    private void pictureInPicture() {
        if (pad == null || pad.pure()) { tip("开启画面后可使用画中画"); return; }
        if (!getPackageManager().hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            tip("此设备不支持画中画"); return;
        }
        hideKeyboard();
        pip = true;
        pad.inPip(true);
        try {
            if (enterPictureInPictureMode(new PictureInPictureParams.Builder().build())) return;
        } catch (IllegalStateException | SecurityException ignored) { }
        pip = false;
        if (pad != null) pad.inPip(false);
        tip("请检查系统是否允许 PalmDeck 使用画中画");
    }
    private void arrangePairing() {
        boolean vertical = isPortrait();
        boolean compact = !vertical && getResources().getConfiguration().screenHeightDp < 360;
        int inset = dp(compact ? 4 : 16);
        form.getChildAt(0).setPadding(dp(26),inset,dp(32),inset);
        feedback.setMinLines(compact ? 1 : 2);
        feedback.setPadding(0,dp(compact ? 3 : 9),0,0);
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
        screenshots = screenshotSwitch();
        box.addView(screenshots, MATCH_PARENT, WRAP_CONTENT);
        connect = label("连接 Mac", 16, INK, true);
        connect.setGravity(Gravity.CENTER);
        connect.setBackground(new RippleDrawable(android.content.res.ColorStateList.valueOf(0x3f003b37), rounded(MINT, 0), null));
        connect.setOnClickListener(v -> {
            if (retry > 0) disconnect("已取消自动重连");
            else if (addresses.isShown()) saveAddresses();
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
        LinearLayout links = new LinearLayout(this);
        TextView devices = label("我的 Mac",13,MINT,false);
        devices.setGravity(Gravity.CENTER);
        devices.setOnClickListener(v -> chooseMac());
        TextView check = label("检查更新",13,MINT,false);
        check.setGravity(Gravity.CENTER);
        check.setOnClickListener(v -> {
            if (session == null && retry == 0) { hideKeyboard(); updates.show(); }
        });
        for (View option : new View[]{devices, useCode, check})
            links.addView(option,new LinearLayout.LayoutParams(0,dp(46),1));
        box.addView(links,MATCH_PARENT,WRAP_CONTENT);
        feedback = label("请保持两台设备的 Tailscale 已开启", 12, MUTED, false);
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
        screenshots.setVisibility(View.GONE);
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

    private void chooseMac() {
        if (session != null || retry != 0) return;
        hideKeyboard();
        profiles.show(this, () -> {
            forgetView();
            pin.setText("");
            remember.setChecked(false);
            macIP = prefs.getString("macIP","");
            phoneIP = prefs.getString("phoneIP","");
            loadAddresses();
        }, () -> {
            showAddresses();
            mac.setText("");
            mac.requestFocus();
        });
    }

    private void loadAddresses() {
        trusted = profiles.trusted(macIP);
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
        if (!macIP.equals(target) || !phoneIP.equals(source)) forgetView();
        macIP = target;
        phoneIP = source;
        profiles.save(target, source);
        loadAddresses();
    }

    private void showPairing(boolean enterCode) {
        byCode = enterCode;
        addresses.setVisibility(View.GONE);
        edit.setVisibility(View.VISIBLE);
        title.setText(byCode ? "配对 Mac" : "已配对");
        connect.setText("连接 Mac");
        hint.setText(profiles.label(macIP) + (byCode ? "  ·  输入 Mac 上的配对码" : "  ·  可直接免码连接"));
        pin.setVisibility(byCode ? View.VISIBLE : View.GONE);
        remember.setText(trusted ? "重新记住这台手机" : "记住这台手机，下次免码连接");
        remember.setVisibility(byCode ? View.VISIBLE : View.GONE);
        screenshots.setVisibility(byCode ? View.GONE : View.VISIBLE);
        screenshots.setChecked(prefs.getBoolean("allowScreenshots", false));
        useCode.setVisibility(trusted ? View.VISIBLE : View.GONE);
        useCode.setText(byCode ? "改用免码连接" : "改用配对码");
        if (!byCode) pin.setText("");
        root.requestFocus();
    }

    private void rememberMac() {
        trusted = true;
        profiles.remember(macIP);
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
        if (session != null || retry > 0 || pip || !resumed) return;
        String code = byCode ? pin.getText().toString() : "";
        if (byCode && !code.matches("[0-9]{8}")) {
            feedback.setText("请输入 Mac 上显示的 8 位数字");
            feedback.setTextColor(0xffffb38c);
            pin.requestFocus();
            return;
        }
        startSession(code);
    }
    private void startSession(String code) {
        hideKeyboard();
        root.requestFocus();
        feedback.setTextColor(MUTED);
        feedback.setText(retry == 0 ? "正在通过 Tailscale 连接…" : "正在重新连接  ·  " + retry + " / " + MAX_RETRIES);
        connect.setEnabled(retry > 0);
        connect.setText(retry == 0 ? "正在连接…" : "取消重连");
        edit.setVisibility(View.INVISIBLE);
        useCode.setVisibility(View.GONE);
        session = new Session();
        session.pairedSession = !byCode;
        session.register = byCode && remember.isChecked();
        session.link.connect(code, !byCode || session.register ? new DeviceKey() : null, deferVideo);
    }

    private final class Session implements Link.Listener {
        final Link link = new Link(this, macIP, phoneIP);
        boolean register, modern, rejected;
        boolean extended, inputOnly, wantsAudio, waitingSource, firstFrame, restoring;
        boolean features, pairedSession, supportsSaver;
        int qualityMode = 2;
        final EditorFocus editorFocus = new EditorFocus();
        volatile VideoDecoder decoder = new VideoDecoder();
        boolean retryVideo, retryScheduled;
        final int[] retryDelayMs = {0, 5000, 15000, 30000, 60000};
        int videoFailures;
        long videoStarted;
        final Runnable resumeAvc = () -> {
            retryScheduled = false;
            if (session != this || pad == null || !retryVideo) return;
            if (pad.pure() || waitingSource || restoring || firstFrame) return;
            retryVideo = false;
            // 首次尝试系统软解，后续用新硬解器，JPEG 保留到首帧真正显示。
            decoder = new VideoDecoder(videoFailures == 1);
            attachDecoder();
            link.codec(true);
        };
        String videoFailure;
        long clipboardUntil;
        long connectedAt;
        int kind;
        long id;
        String name = "主显示器";
        String latestStats = "正在测量…";
        volatile RemoteSound sound;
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
        @Override public void quality(int mode) {
            runOnUiThread(() -> {
                if (session != this || pad == null) return;
                qualityMode = mode;
                pad.quality(mode);
                if (supportsSaver) prefs.edit().putBoolean("saveData",mode == 3).apply();
            });
        }
        @Override public void saverAvailable() {
            runOnUiThread(() -> {
                if (session != this || pad == null) return;
                supportsSaver = true;
                if (pad.displayingAvc()) link.videoRendered();
                if (prefs.getBoolean("saveData",false)) link.quality(3);
            });
        }
        @Override public void features() {
            link.codec(VideoDecoder.supported());
            runOnUiThread(() -> { if (session == this) features = true; });
        }
        @Override public void window(float left, float top, float width, float height) {
            runOnUiThread(() -> {
                if (session == this && pad != null) pad.focusWindow(left,top,width,height);
            });
        }
        @Override public void remembered(boolean success) {
            runOnUiThread(() -> {
                if (session != this) return;
                if (success) {
                    rememberMac();
                    byCode = false;
                }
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
                connectedAt = SystemClock.elapsedRealtime();
                pin.setText("");
                pairing.setVisibility(View.GONE);
                pad = new Pad(MainActivity.this, link, x, y);
                pad.safeEdges(left, right);
                // 重连首帧到达前，让新触控板和解码层都在旧画面下方。
                root.addView(pad,0);
                if (deferVideo) clearStill();
                if (still != null) stillStatus.setText("正在恢复画面…");
                attachDecoder();
                pad.requestFocus();
                if (!deferVideo) {
                    pad.restoreView(savedView);
                    forgetView();
                } else {
                    restoring = true;
                    busy("正在恢复上次的画面…","无法核对上次的画面，请重新连接",10000);
                }
                if (register) pad.postDelayed(() -> {
                    if (session == this && !modern)
                        Toast.makeText(MainActivity.this,"请将 Mac 端升级到 0.2，才能记住这台手机",Toast.LENGTH_LONG).show();
                },3500);
                getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
                immersive();
            });
        }
        private void attachDecoder() {
            videoStarted = 0;
            decoder.attach(root, pad, () -> {
                if (session != this) return;
                if (videoStarted == 0) videoStarted = SystemClock.elapsedRealtime();
                link.videoRendered();
                confirmFrame();
            }, () -> {
                if (session != this) return;
                videoFailure = decoder.failure;
                if (videoStarted != 0 && SystemClock.elapsedRealtime() - videoStarted >= 30000) videoFailures = 0;
                videoFailures = Math.min(retryDelayMs.length, videoFailures + 1);
                retryVideo = true;
                link.codec(false);
                if (videoFailures == 2) tip("暂用 JPEG，稍后自动重试 H.264");
            });
        }

        @Override public void frame(byte[] jpeg) {
            Bitmap bitmap = BitmapFactory.decodeByteArray(jpeg,0,jpeg.length);
            if (bitmap == null) return;
            runOnUiThread(() -> {
                if (session != this || pad == null || ((waitingSource || restoring) && !firstFrame)) return;
                pad.frame(bitmap);
                confirmFrame();
                // 等 JPEG 分隔两条预测帧链，避免重试时将旧流在途 P 帧交给新解码器。
                if (retryVideo && !pad.pure() && !retryScheduled) {
                    retryScheduled = true;
                    if (videoFailures == 1) resumeAvc.run();
                    else main.postDelayed(resumeAvc, retryDelayMs[videoFailures - 1]);
                }
            });
        }
        @Override public void avc(byte[] au, int width, int height, boolean key, Runnable ack) {
            // 切源确认前保留旧流的预测帧链，若选择失败可继续观看；重连时只接收已确认的新来源。
            decoder.post(au, width, height, key, () -> session == this && pad != null && !pad.pure()
                    && (!restoring || firstFrame),ack);
        }
        private void confirmFrame() {
            if (session != this || pad == null) return;
            clearStill();
            if (!firstFrame) return;
            firstFrame = false;
            link.confirmSource();
            finishSwitch();
        }
        private void finishSwitch() {
            if (restoring) pad.restoreView(savedView);
            restoring = false;
            forgetView();
            dismissPanel();
        }
        @Override public void focus(boolean editable) {
            editor(editable ? 1 : 0);
        }
        @Override public void editor(int action) {
            editor(action, -1);
        }
        @Override public void editor(int action, int click) {
            runOnUiThread(() -> {
                if (session != this || pad == null || (click >= 0 && !link.currentClick(click))) return;
                if (action == 0) editorFocus.reset();
                if (pad.pure() || !resumed || pip || panel != null) return;
                boolean show = editorFocus.update(action);
                if (action == 0 || action == 3) {
                    pad.caret(-1, -1);
                    if (keyboard || action == 3) hideKeyboard();
                } else if (show && !keyboard) showKeyboard();
            });
        }
        @Override public void extended() {
            runOnUiThread(() -> {
                if (session != this || pad == null) return;
                extended = true;
                pad.extended(true);
                if (!restoring) return;
                if (savedKind != 0) link.sources();
                else {
                    link.resumePad();
                    finishSwitch();
                }
            });
        }

        @Override public void inputOnly(boolean only) {
            runOnUiThread(() -> {
                if (session != this || pad == null) return;
                if (only && restoring && savedKind != 0) {
                    disconnect("Mac 仅允许键鼠，无法恢复上次的画面，请重新连接");
                    return;
                }
                if (only) clearStill();
                inputOnly = only;
                pad.inputOnly(only);
                if (only) {
                    stopAudio();
                    restoring = waitingSource = firstFrame = false;
                    forgetView();
                    dismissPanel();
                    tip("这台 Mac 仅允许触控板和键盘");
                }
            });
        }

        int pendingKind;
        long pendingID;
        String pendingName;
        boolean listing;
        @Override public void sources(int[] kinds, long[] ids, String[] names) {
            runOnUiThread(() -> {
                if (session != this || pad == null || inputOnly || waitingSource || firstFrame ||
                        (!restoring && !listing)) return;
                listing = false;
                if (restoring) {
                    for (int i = 0; i < ids.length; i++) {
                        if (kinds[i] == savedKind && ids[i] == savedID && names[i].equals(savedName)) {
                            choose(kinds[i], ids[i], names[i]);
                            return;
                        }
                    }
                    // 之前的窗口消失时，不自动改为显示整张桌面。
                    disconnect("上次的画面已变化，请重新连接并选择画面");
                    return;
                }
                LinearLayout list = sheet("窗口与显示器", false);
                for (int i = 0; i < ids.length; i++) {
                    final int j = i;
                    String type = kinds[i] == 2 ? "窗口" : "屏幕";
                    boolean selected = kinds[i] == kind && ids[i] == id;
                    action(list, names[i], selected ? "当前" : type, () -> choose(kinds[j], ids[j], names[j]));
                }
            });
        }

        void choose(int nextKind, long nextID, String nextName) {
            if (waitingSource || firstFrame || session != this) return;
            clearStill();
            pendingKind = nextKind;
            pendingID = nextID;
            pendingName = nextName;
            waitingSource = true;
            busy("正在切换画面…","画面切换超时，请重新连接",12000);
            link.selectSource(nextKind, nextID);
        }
        @Override public void sourceChanged(boolean ok, float x, float y) {
            runOnUiThread(() -> {
                if (session != this || pad == null || !waitingSource) return;
                waitingSource = false;
                if (!ok) {
                    if (restoring) {
                        disconnect("上次的画面不可用，请重新连接");
                    } else {
                        dismissPanel();
                        tip("无法切换，请检查窗口是否已关闭或最小化");
                    }
                    return;
                }
                firstFrame = true;
                editorFocus.reset();
                kind = pendingKind;
                id = pendingID;
                name = pendingName;
                pad.sourceChanged(x, y);
            });
        }
        @Override public void caret(float x, float y) {
            runOnUiThread(() -> {
                if (session == this && pad != null && !pip && panel == null) pad.caret(x,y);
            });
        }
        @Override public void stats(String value) {
            runOnUiThread(() -> {
                if (session != this || pad == null) return;
                latestStats = value;
                if (showStats) pad.stats(value);
            });
        }
        @Override public void notice(String message) {
            runOnUiThread(() -> { if (session == this) tip(message); });
        }
        @Override public void clipboard(String text) {
            runOnUiThread(() -> {
                boolean recent = clipboardUntil > SystemClock.elapsedRealtime();
                clipboardUntil = 0;
                if (session != this || !pairedSession || !resumed || pip || !recent || text.isEmpty()) return;
                ClipData clip = ClipData.newPlainText("PalmDeck",text);
                PersistableBundle extras = new PersistableBundle();
                extras.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE,true);
                clip.getDescription().setExtras(extras);
                try {
                    getSystemService(ClipboardManager.class).setPrimaryClip(clip);
                    tip("已复制到手机");
                } catch (SecurityException e) { tip("手机不允许写入剪贴板"); }
            });
        }
        @Override public void audio(byte[] pcm) {
            RemoteSound output = sound;
            if (output != null) output.offer(pcm);
        }
        void stopAudio() {
            wantsAudio = false;
            RemoteSound output = sound;
            sound = null;
            if (output != null) output.stop();
        }
        @Override public void soundState(boolean enabled) {
            runOnUiThread(() -> {
                if (session != this) return;
                if (!enabled) { stopAudio(); return; }
                if (!wantsAudio || pad == null || pad.pure()) { stopAudio(); link.audio(false); return; }
                if (sound == null) sound = new RemoteSound(() -> runOnUiThread(() -> {
                    if (session != this) return;
                    stopAudio();
                    link.audio(false);
                    tip("无法播放系统声音，请检查音频设备");
                }));
            });
        }
        @Override public void interrupted(String reason) {
            runOnUiThread(() -> {
                if (session != this) return;
                // 短暂握手成功后又掉线，仍计入同一轮重试。
                if (pad != null && SystemClock.elapsedRealtime() - connectedAt >= 30000) retry = 0;
                if (!trusted || byCode || !resumed || pip || rejected || retry >= MAX_RETRIES ||
                        (retry == 0 && pad == null)) {
                    disconnect(reason);
                    return;
                }
                saveView();
                if (pad != null && !pad.pure()) {
                    if (pad.displayingAvc()) decoder.reset(true);
                    else pad.holdFrame(null);
                }
                closeSession();
                retry++;
                showPairing(false);
                edit.setVisibility(View.INVISIBLE);
                useCode.setVisibility(View.GONE);
                connect.setEnabled(true);
                connect.setText("取消重连");
                feedback.setText("网络中断，正在重连  ·  " + retry + " / " + MAX_RETRIES);
                if (still != null) {
                    pairing.setVisibility(View.GONE);
                    stillStatus.setText("网络重连中  ·  " + retry + " / " + MAX_RETRIES);
                    cancelRetry.setVisibility(View.VISIBLE);
                }
                main.postDelayed(reconnect, 1000L << (retry - 1));
            });
        }
        @Override public void closed(String reason) {
            runOnUiThread(() -> { if (session == this) disconnect(reason); });
        }
    }

    private void tip(String text) { Toast.makeText(this, text, Toast.LENGTH_LONG).show(); }

    private void dismissPanel() {
        if (panel == null) return;
        root.removeView(panel);
        panel = null;
        if (session != null) session.listing = false;
        if (pad != null) pad.requestFocus();
    }

    private void layoutSheet(View shade) {
        int available = getResources().getDisplayMetrics().widthPixels - left - right;
        int margin = Math.max(dp(16), (available - dp(410))/2);
        shade.setPadding(left + margin, dp(12), right + margin, dp(12));
    }

    private LinearLayout sheet(String heading, boolean tools) {
        dismissPanel();
        pad.cancel();
        hideKeyboard();
        FrameLayout shade = new FrameLayout(this);
        shade.setBackgroundColor(0xa0051012);
        shade.setOnClickListener(v -> dismissPanel());
        layoutSheet(shade);
        ScrollView scroller = new ScrollView(this);
        scroller.setBackground(rounded(0xff102226,0xff395256));
        scroller.setOnClickListener(v -> {});
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(dp(18), dp(8), dp(18), dp(14));
        LinearLayout header = new LinearLayout(this);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.addView(label(heading,18, WHITE,true),new LinearLayout.LayoutParams(0, WRAP_CONTENT,1));
        if (tools) {
            Switch toggle = screenshotSwitch();
            toggle.setPadding(0, 0, dp(14), 0);
            header.addView(toggle, WRAP_CONTENT, WRAP_CONTENT);
        }
        TextView close = label("关闭",14,MINT,false);
        close.setGravity(Gravity.CENTER);
        close.setOnClickListener(v -> dismissPanel());
        header.addView(close,dp(48),dp(48));
        box.addView(header, MATCH_PARENT, WRAP_CONTENT);
        scroller.addView(box,MATCH_PARENT,WRAP_CONTENT);
        shade.addView(scroller,new FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT, Gravity.CENTER));
        panel = shade;
        root.addView(panel);
        return box;
    }

    private LinearLayout action(LinearLayout box, String name, String state, Runnable run) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(dp(14),dp(9),dp(14),dp(9));
        row.setBackground(new RippleDrawable(android.content.res.ColorStateList.valueOf(0x365adbb4),
                rounded(0xff193336,0),null));
        TextView text = label(name,15,WHITE,false);
        text.setMaxLines(2);
        text.setEllipsize(TextUtils.TruncateAt.END);
        row.addView(text,new LinearLayout.LayoutParams(0, WRAP_CONTENT,1));
        TextView value = label(state,13,MINT,false);
        value.setPadding(dp(10),0,0,0);
        row.addView(value);
        row.setMinimumHeight(dp(48));
        row.setFocusable(true);
        row.setOnClickListener(v -> run.run());
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(MATCH_PARENT,WRAP_CONTENT);
        lp.topMargin = dp(6);
        box.addView(row,lp);
        return row;
    }

    private void busy(String message, String failure, int timeout) {
        dismissPanel();
        hideKeyboard();
        pad.cancel();
        TextView wait = label(message,15,MINT,true);
        wait.setBackgroundColor(INK);
        wait.setGravity(Gravity.CENTER);
        wait.setClickable(true);
        wait.setFocusableInTouchMode(true);
        panel = wait;
        root.addView(wait);
        wait.requestFocus();
        // 一次等待对应一个遮罩，之前的超时不能结束后一次切换。
        wait.postDelayed(() -> { if (panel == wait) disconnect(failure); },timeout);
    }

    void showTools() {
        Session s = session;
        if (s == null || pad == null || pip || s.restoring || s.firstFrame || s.waitingSource) return;
        LinearLayout box = sheet("会话工具", true);
        TextView detail = label(s.inputOnly ? "Mac 仅允许键鼠" : s.extended ? s.name : "窗口与系统声音需要 Mac 0.4.0",13,MUTED,false);
        detail.setMaxLines(2);
        detail.setEllipsize(TextUtils.TruncateAt.END);
        detail.setPadding(dp(3),0,dp(3),dp(6));
        box.addView(detail);
        if (s.videoFailure != null) {
            String status = pad.displayingAvc() ? s.decoder.codecLabel() + "已恢复" : "上次解码中断";
            box.addView(label(status + " · " + s.videoFailure,13,MUTED,false));
        }
        if (s.supportsSaver && !pad.pure()) {
            boolean saving = s.qualityMode == 3;
            Switch toggle = new Switch(this);
            toggle.setChecked(saving);
            toggle.setContentDescription("省流模式");
            toggle.setThumbTintList(android.content.res.ColorStateList.valueOf(saving ? MINT : MUTED));
            toggle.setTrackTintList(android.content.res.ColorStateList.valueOf(saving ? 0xff247965 : 0xff465457));
            toggle.setPadding(dp(10),0,0,0);
            LinearLayout row = action(box,"省流模式",saving ? "已开启" : "已关闭",toggle::toggle);
            row.addView(toggle);
            toggle.setOnCheckedChangeListener((button, enabled) -> {
                s.link.quality(enabled ? 3 : 2);
                dismissPanel();
            });
        }
        action(box,"实时流量与性能",showStats ? "隐藏" : "显示",() -> {
            showStats = !showStats;
            prefs.edit().putBoolean("showStats",showStats).apply();
            pad.stats(showStats ? s.latestStats : "");
            dismissPanel();
        });
        if (s.extended && !pad.pure()) {
            action(box,"窗口与显示器","选择 ›",() -> {
                if (s.listing) return;
                s.listing = true;
                detail.setText("正在获取可共享的窗口…");
                s.link.sources();
                detail.postDelayed(() -> {
                    if (session == s && s.listing && detail.isAttachedToWindow()) {
                        s.listing = false;
                        detail.setText("未收到窗口列表，请重试");
                    }
                }, 7000);
            });
            action(box,"系统声音",s.wantsAudio ? "关闭" : "开启",() -> {
                dismissPanel();
                if (s.wantsAudio) { s.stopAudio(); s.link.audio(false); }
                else {
                    s.wantsAudio = true;
                    s.link.audio(true);
                }
            });
        }
        if (s.features) action(box,"剪贴板","传输文字 ›",() -> clipboardMenu(s));
        if (!pad.pure()) action(box,"画中画","仅观看",() -> { dismissPanel(); pictureInPicture(); });
        action(box,"断开连接",trusted ? "保留配对" : "结束本次",() -> disconnect("已断开连接"));
    }

    private void clipboardMenu(Session s) {
        if (session != s) return;
        if (!s.pairedSession) { tip("请记住这台手机，再免码连接后使用剪贴板"); return; }
        LinearLayout box = sheet("剪贴板",false);
        box.addView(label("需在 Mac 上允许传输。仅复制普通文字，最多 32 KB，替换目标剪贴板。",13,MUTED,false));
        action(box,"从 Mac 复制到手机","接收",() -> {
            dismissPanel();
            s.clipboardUntil = SystemClock.elapsedRealtime() + 10000;
            s.link.requestClipboard();
        });
        action(box,"从手机复制到 Mac","发送",() -> {
            dismissPanel();
            ClipData clip;
            try { clip = getSystemService(ClipboardManager.class).getPrimaryClip(); }
            catch (SecurityException e) { tip("手机不允许读取剪贴板"); return; }
            if (clip != null && clip.getDescription().getExtras() != null &&
                    clip.getDescription().getExtras().getBoolean(ClipDescription.EXTRA_IS_SENSITIVE,false)) {
                tip("已跳过标为敏感的剪贴板内容");
                return;
            }
            CharSequence text = clip == null || clip.getItemCount() == 0 ? null : clip.getItemAt(0).getText();
            if (TextUtils.isEmpty(text) || !s.link.sendClipboard(text.toString()))
                tip("手机剪贴板没有可传输的普通文字，最多 32 KB");
        });
    }

    void editorTap() { if (session != null) session.editorFocus.tap(); }
    void toggleKeyboard() { if (keyboard) dismissTyping(); else showKeyboard(); }
    void dismissTyping() {
        if (session != null) session.editorFocus.dismiss();
        hideKeyboard();
    }
    private void showKeyboard() {
        if (pad == null || pip || panel != null) return;
        pad.requestFocus();
        ime.restartInput(pad);
        ime.showSoftInput(pad, InputMethodManager.SHOW_IMPLICIT);
    }
    void hideKeyboard() { ime.hideSoftInputFromWindow(root.getWindowToken(), 0); }

    // 仅复用前台已显示的 JPEG 或已停止解码的纹理，不截屏、不复制视频帧。
    boolean holdFrame(Pad owner, TextureView video, Bitmap jpeg, RectF screen, float top, float bottom) {
        if (owner != pad || !resumed || pip || panel != null || still != null || session == null ||
                session.waitingSource || session.restoring || session.firstFrame) return false;
        RectF area = new RectF(screen);
        if (area.isEmpty()) return false;
        stillVideo = video;
        if (video != null) video.bringToFront();
        still = new LinearLayout(this) {
            final Paint paint = new Paint(Paint.FILTER_BITMAP_FLAG);
            @Override protected void onDraw(Canvas c) {
                c.save();
                if (video != null) c.clipOutRect(area.left,Math.max(top,area.top),area.right,Math.min(bottom,area.bottom));
                c.drawColor(INK);
                c.restore();
                if (jpeg != null) {
                    c.save();
                    c.clipRect(0,top,getWidth(),bottom);
                    c.drawBitmap(jpeg,null,area,paint);
                    c.restore();
                }
            }
        };
        still.setWillNotDraw(false);
        still.setClickable(true);
        still.setGravity(Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        still.setPadding(0,0,0,dp(24));
        stillStatus = label("正在恢复画面…",14,MINT,true);
        cancelRetry = label("取消重连",14,WHITE,true);
        cancelRetry.setOnClickListener(v -> disconnect("已取消自动重连"));
        cancelRetry.setVisibility(View.GONE);
        for (TextView item : new TextView[]{stillStatus,cancelRetry}) {
            item.setBackground(rounded(0xf2091519,0xff395256));
            item.setGravity(Gravity.CENTER);
            item.setPadding(dp(14),0,dp(14),0);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(WRAP_CONTENT,dp(48));
            if (item == cancelRetry) lp.leftMargin = dp(8);
            still.addView(item,lp);
        }
        root.addView(still);
        main.postDelayed(expireStill,5000);
        return true;
    }

    boolean holdingFrame() { return still != null; }

    private void clearStill() {
        if (still == null) return;
        main.removeCallbacks(expireStill);
        root.removeView(still);
        if (stillVideo != null) root.removeView(stillVideo);
        still = null;
        stillVideo = null;
        stillStatus = cancelRetry = null;
        if (pad == null) pairing.setVisibility(View.VISIBLE);
    }

    private void saveView() {
        // 重试握手或恢复尚未完成时，不用空白触控板覆盖原来源。
        if (pad == null || session.restoring) return;
        Session s = session;
        savedView = s.waitingSource ? null : pad.saveView();
        savedKind = s.waitingSource ? s.pendingKind : s.kind;
        savedID = s.waitingSource ? s.pendingID : s.id;
        savedName = s.waitingSource ? s.pendingName : s.name;
        // 只在上一会话确认支持扩展时请求延迟采集，旧版沿用原握手。
        deferVideo = s.extended && (savedKind != 0 || savedView != null && savedView.pure);
    }

    private void forgetView() {
        savedView = null;
        deferVideo = false;
        savedKind = 0;
        savedID = 0;
        savedName = null;
    }

    private void closeSession() {
        main.removeCallbacks(reconnect);
        main.removeCallbacks(followTyping);
        dismissPanel();
        hideKeyboard();
        if (session != null) {
            main.removeCallbacks(session.resumeAvc);
            session.decoder.close();
        }
        if (pad != null) {
            pad.cancel();
            root.removeView(pad);
            pad = null;
        }
        if (session != null) {
            session.stopAudio();
            session.link.close();
            session = null;
        }
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        pairing.setVisibility(View.VISIBLE);
    }

    private void disconnect(String reason) {
        if (session == null && retry == 0) return;
        clearStill();
        boolean rejected = session != null && session.rejected;
        closeSession();
        retry = 0;
        forgetView();
        showPairing(!trusted || rejected);
        connect.setEnabled(true);
        feedback.setText(reason);
        feedback.setTextColor(MUTED);
        root.requestFocus();
        if (resumed) updates.onIdle();
    }
    @Override public void onBackPressed() {
        if (panel instanceof FrameLayout) dismissPanel();
        else if (retry > 0 && pad == null) disconnect("已取消自动重连");
        else if (session != null) disconnect(trusted ? "已断开，可直接重新连接" : "已断开，请用 Mac 显示的新配对码重连");
        else if (addresses.isShown() && !macIP.isEmpty()) loadAddresses();
        else super.onBackPressed();
    }
    @Override protected void onPause() {
        resumed = false;
        clearStill();
        if (pad != null) pad.cancel();
        if (session != null) session.clipboardUntil = 0;
        main.removeCallbacks(followTyping);
        if (retry > 0 && pad == null) disconnect("已取消自动重连");
        super.onPause();
    }
    @Override protected void onStop() {
        // 画中画仍可见时只会暂停；完全不可见后结束共享与声音。
        disconnect(trusted ? "已暂停共享，可直接重新连接" : "已暂停共享，请用新的配对码连接");
        super.onStop();
    }
    @Override protected void onDestroy() {
        updates.close();
        super.onDestroy();
    }
}
