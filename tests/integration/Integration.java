package dev.palmdeck;

import java.awt.image.BufferedImage;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.*;
import java.security.spec.ECGenParameterSpec;
import java.util.*;
import java.util.concurrent.*;
import javax.imageio.ImageIO;

public final class Integration implements Link.Listener {
    private final BlockingQueue<String> events = new LinkedBlockingQueue<>();
    private final CountDownLatch measured = new CountDownLatch(1);
    private final byte[] picture;
    private final int port;
    private Socket transport;
    private OutputStream host;

    private static final class TestDevice implements Link.Identity {
        final KeyPair pair;
        TestDevice() throws GeneralSecurityException {
            KeyPairGenerator keys = KeyPairGenerator.getInstance("EC");
            keys.initialize(new ECGenParameterSpec("secp256r1"));
            pair = keys.generateKeyPair();
        }
        public byte[] publicKey() { return pair.getPublic().getEncoded(); }
        public byte[] sign(byte[] challenge) throws GeneralSecurityException {
            if (challenge.length != 32) throw new AssertionError("挑战长度异常");
            Signature signature = Signature.getInstance("SHA256withECDSA");
            signature.initSign(pair.getPrivate());
            signature.update(challenge);
            return signature.sign();
        }
    }

    private Integration(int port) throws IOException {
        this.port = port;
        BufferedImage raster = new BufferedImage(480, 360, BufferedImage.TYPE_INT_RGB);
        Random random = new Random(42);
        for (int i = 0; i < raster.getWidth(); i++)
            for (int j = 0; j < raster.getHeight(); j++) raster.setRGB(i, j, random.nextInt());
        File file = new File("picture.jpg");
        ImageIO.write(raster, "jpg", file);
        picture = Files.readAllBytes(file.toPath());
        if (picture.length <= 65535) throw new AssertionError("需要测试多字节长度");
    }

    // 只在测试的 Socket 内将虚拟地址映射到回环，实际连接代码和地址校验不变。
    private Link newLink() {
        String mac = "100.100.10.1", phone = "100.100.10.2";
        transport = new Socket() {
            @Override public void connect(SocketAddress target, int timeout) throws IOException {
                if (!target.equals(new InetSocketAddress(mac, 48271))) throw new AssertionError(target);
                super.connect(new InetSocketAddress("127.0.0.1", port), timeout);
            }
            @Override public InetAddress getLocalAddress() {
                if (!super.getLocalAddress().isLoopbackAddress()) throw new AssertionError("非回环连接");
                return new InetSocketAddress(phone, 0).getAddress();
            }
        };
        return new Link(this, mac, phone, transport);
    }

    public void connected(float x, float y) {
        events.add(Math.abs(x-.33f) < .0001 && Math.abs(y-.67f) < .0001 ? "connected" : "cursor mismatch");
    }
    public void frame(byte[] jpeg) { events.add(Arrays.equals(jpeg, picture) ? "frame" : "bad frame"); }
    public void focus(boolean editable) { events.add("focus=" + editable); }
    public void closed(String reason) { events.add("closed=" + reason); }
    @Override public void interrupted(String reason) { events.add("interrupted"); }
    @Override public void capabilities() { events.add("capabilities"); }
    @Override public void extended() { events.add("extended"); }
    private final CountDownLatch saver = new CountDownLatch(1);
    @Override public void saverAvailable() { saver.countDown(); }
    @Override public void features() { events.add("features"); }
    @Override public void editor(int action) { events.add("editor=" + action); }
    @Override public void quality(int mode) { events.add("mode=" + mode); }
    @Override public void clipboard(String text) { events.add("clipboard=" + text); }
    @Override public void avc(byte[] au, int width, int height, boolean key, Runnable ack) {
        boolean valid = width == 1920 && height == 1080 &&
                Arrays.equals(au, new byte[]{0,0,0,1,(byte)(key ? 0x65 : 0x41)});
        events.add(valid ? "avc=" + key : "bad avc");
        ack.run();
    }
    @Override public void inputOnly(boolean only) { events.add("only=" + only); }
    @Override public void soundState(boolean enabled) { events.add("audio=" + enabled); }
    @Override public void audio(byte[] pcm) {
        events.add(Arrays.equals(pcm, new byte[]{0x11, 0x22, 0x33, 0x44}) ? "pcm" : "bad pcm");
    }
    @Override public void notice(String message) { events.add(message.isEmpty() ? "empty notice" : "notice"); }
    @Override public void sources(int[] kinds, long[] ids, String[] names) {
        boolean valid = Arrays.equals(kinds, new int[]{0, 1, 2}) &&
                Arrays.equals(ids, new long[]{0, 101, 0xf1234567L}) &&
                names.length == 3 && !names[0].isEmpty() && names[1].equals("副屏") && names[2].equals("备忘录 📝");
        events.add(valid ? "sources" : "bad sources " + Arrays.toString(names));
    }
    @Override public void sourceChanged(boolean ok, float x, float y) {
        if (!ok) events.add("source refused");
        else events.add(Math.abs(x-.33f) < .0001 && Math.abs(y-.67f) < .0001 ? "changed" : "bad cursor");
    }
    @Override public void caret(float x, float y) {
        events.add(Math.abs(x-.27f) < .0001 && Math.abs(y-.76f) < .0001 ? "caret" : "bad caret");
    }
    @Override public void stats(String stats) {
        if (stats.matches(".*[0-9]+ ms")) measured.countDown();
    }
    @Override public void quality(boolean hd) { events.add("hd=" + hd); }
    @Override public void remembered(boolean ok) { events.add("remembered=" + ok); }
    @Override public void untrusted() { events.add("untrusted"); }
    @Override public void window(float x, float y, float w, float h) {
        events.add(Math.abs(x-.12f)<.0001 && Math.abs(y-.21f)<.0001 &&
                   Math.abs(w-.43f)<.0001 && Math.abs(h-.56f)<.0001 ? "window" : "bad window");
    }

    private String next() throws InterruptedException {
        String event = events.poll(3, TimeUnit.SECONDS);
        if (event == null) throw new AssertionError("等待客户端事件超时");
        return event;
    }
    private void expect(String prefix) throws InterruptedException {
        String event = next();
        if (!event.startsWith(prefix)) throw new AssertionError(prefix + " / " + event);
    }
    private void expectAll(String... expected) throws InterruptedException {
        List<String> pending = new ArrayList<>(Arrays.asList(expected));
        while (!pending.isEmpty()) {
            String event = next();
            if (!pending.remove(event)) throw new AssertionError(event + " / " + pending);
        }
    }
    private void ready(boolean registering) throws InterruptedException {
        expect("connected");
        // 图像和能力协商来自不同的异步处理，允许二者交错。
        if (registering) expectAll("frame", "frame", "capabilities", "hd=true", "extended",
                "features", "mode=2", "remembered=true");
        else expectAll("frame", "frame", "capabilities", "hd=true", "extended", "features", "mode=2");
    }

    private void deniedClipboard(Link link) throws InterruptedException {
        link.requestClipboard();
        expectAll("clipboard=", "notice");
        if (!link.sendClipboard("拒绝写入")) throw new AssertionError("剪贴板请求未发送");
        expect("notice");
    }

    private void switchSource(Link link, int kind, long id, String firstFrame) throws InterruptedException {
        link.selectSource(kind, id);
        expect("changed");
        expect(firstFrame);
        // 即使图片已送达，确认前的键盘输入也不能落在新来源。
        link.key(51);
        if (kind == 2) link.scroll(0, 8);
        link.confirmSource();
        if (kind == 2) link.scroll(0, -20);
    }

    private void stopMac(boolean forget) throws IOException {
        host.write(forget ? 1 : 2);
        host.flush();
    }

    private void expectSilentStop(DataInputStream in) throws IOException {
        stopMac(false);
        try {
            if (in.read() != -1) throw new AssertionError("未完成认证或扩展协商却收到了停止消息");
        } catch (SocketException reset) { /* 直接关闭也符合预期 */ }
    }

    private void pendingChallenge() throws IOException {
        try (Socket socket = new Socket("127.0.0.1", port)) {
            socket.setSoTimeout(3000);
            socket.getOutputStream().write("PDR100000000".getBytes(StandardCharsets.US_ASCII));
            DataInputStream in = new DataInputStream(socket.getInputStream());
            if (in.readUnsignedByte() != 2 || in.readNBytes(32).length != 32)
                throw new AssertionError("没有进入待签名状态");
            expectSilentStop(in);
        }
    }

    // 0.3 和 0.4 客户端只发各自的旧探测。任何未协商的新标签都会破坏以下读取。
    private void legacy(String pin, boolean extended) throws IOException {
        try (Socket socket = new Socket("127.0.0.1", port)) {
            socket.setSoTimeout(3000);
            OutputStream out = socket.getOutputStream();
            DataInputStream in = new DataInputStream(socket.getInputStream());
            out.write(("PD01" + pin).getBytes(StandardCharsets.US_ASCII));
            if (in.readUnsignedByte() != 1) throw new AssertionError("旧客户端连接失败");
            in.readInt(); // 光标坐标
            out.write(new byte[]{4, (byte)255, 4, (byte)254, 8});
            for (int frame = 0; frame < 2; frame++) {
                if (in.readUnsignedByte() != 1 || in.readInt() != picture.length ||
                        !Arrays.equals(in.readNBytes(picture.length), picture))
                    throw new AssertionError("旧客户端画面错误");
                out.write(7);
            }
            if (!Arrays.equals(in.readNBytes(5), new byte[]{5, 1, 8, 1, 6}) || in.readNBytes(8).length != 8)
                throw new AssertionError("旧客户端收到未协商的数据");
            if (!extended) { expectSilentStop(in); return; }
            // 仅协商 0.4。仍应收到布尔焦点、旧版画质和光标信息。
            out.write(new byte[]{4,(byte)253,10,0,1,53,(byte)194,(byte)204,(byte)204,1,
                    1,53,(byte)194,(byte)204,(byte)204,0});
            if (!Arrays.equals(in.readNBytes(6), new byte[]{9,8,0,2,1,15}) || in.readNBytes(4).length != 4)
                throw new AssertionError("0.4 客户端焦点或画质回包错误");
        }
    }

    private void reject(TestDevice phone, boolean deferVideo) throws InterruptedException {
        Link link = newLink();
        try {
            link.connect("", phone, deferVideo);
            expect("untrusted");
            expect("closed=");
        } finally { link.close(); }
    }

    private void restore(TestDevice phone, int kind, long id) throws InterruptedException {
        Link link = newLink();
        try {
            link.connect("", phone, true);
            expect("connected");
            expectAll("capabilities", "hd=true", "extended", "features", "mode=2");
            // 授权成功仍不能发主屏、音频或键鼠。普通开关视频与过早的确认都不能绕过。
            link.video(false);
            link.video(true);
            link.confirmSource();
            link.key(51);
            link.audio(true);
            expectAll("audio=false", "notice");
            if (kind == 0) {
                link.resumePad();
                link.video(false);
                link.key(36);
                link.video(true); // 明确恢复画面后才采集主屏。
                expectAll("frame", "frame");
                return;
            }
            link.sources();
            expect("sources");
            if (kind == 2) {
                link.selectSource(2, 404);
                expect("source refused");
                link.video(false);
                link.video(true);
                link.key(51);
                link.audio(true);
                expectAll("audio=false", "notice");
            }
            link.selectSource(kind, id);
            expect("changed");
            expect("frame");
            link.video(false);
            link.key(51);
            link.confirmSource();
            link.key(36);
            link.requestCaret();
            expect("caret");
            deniedClipboard(link); // 已通过免码验证，Mac 尚未开启剪贴板许可。
        } finally { link.close(); }
    }

    private String readPin(BufferedReader input) throws IOException {
        String pin = input.readLine();
        if (pin == null || !pin.matches("[0-9]{8}")) throw new AssertionError("未收到测试配对码");
        return pin;
    }

    private void test(BufferedReader input) throws Exception {
        TestDevice phone = new TestDevice();
        String pin = readPin(input);
        Link wrong = newLink();
        wrong.connect(pin.equals("12345678") ? "00000000" : "12345678");
        expect("closed=配对失败");
        Link link = newLink();
        try {
            link.connect(pin, phone);
            ready(true);
            link.audio(true); // Mac 尚未授权播放声
            expectAll("audio=false", "notice");
            if (!saver.await(2, TimeUnit.SECONDS)) throw new AssertionError("省流协商超时");
            for (int mode : new int[]{0,1,3,2}) {
                link.quality(mode);
                expect("mode=" + mode);
            }
            link.requestWindow();
            expect("window");
            link.pointer(.21f, .80f, 1);
            link.pointer(.21f, .80f, 0);
            expect("editor=2");
            expect("caret");
            link.pointer(.72f, .80f, 1);
            link.pointer(.72f, .80f, 0);
            expect("editor=3");
            link.scroll(-23, 74);
            link.text("你好，Mac 👋");
            link.key(36);
            link.video(false);
            link.pointer(.52f, .34f, 2);
            link.pointer(.52f, .34f, 0);
            link.video(true);
            expect("frame");
            expect("frame");
            transport.close(); // 模拟网络中断，手机应收到可重试的 interrupted。
            expect("interrupted");
        } finally { link.close(); }

        readPin(input);
        reject(new TestDevice(), true);
        restore(phone, 2, 0xf1234567L);
        readPin(input);
        restore(phone, 1, 101);
        readPin(input);
        restore(phone, 0, 0);
        readPin(input);
        reject(new TestDevice(), false);
        Link trusted = newLink();
        try {
            trusted.connect("", phone);
            ready(false);
            trusted.requestClipboard();
            expect("clipboard=来自 Mac 📎");
            if (!trusted.sendClipboard("手机复制的文字 👋")) throw new AssertionError("剪贴板请求未发送");
            expect("notice");
            trusted.requestClipboard();
            expect("clipboard=手机复制的文字 👋");
            trusted.audio(true);
            expectAll("audio=true", "pcm");
            trusted.audio(false);
            expect("audio=false");
            trusted.audio(true);
            expectAll("audio=true", "pcm");
            trusted.video(false);
            expect("audio=false");
            trusted.video(true);
            expectAll("frame", "frame");
            trusted.audio(true);
            expectAll("audio=true", "pcm");
            expect("audio=false"); // Mac 在第三次播放时撤销授权
            trusted.audio(true);
            expectAll("audio=false", "notice");
            trusted.sources();
            expect("sources");
            trusted.codec(true);
            expect("avc=true");
            expect("avc=false");
            expect("avc=false");
            switchSource(trusted, 1, 101, "avc=true");
            trusted.videoRendered();
            trusted.codec(false);
            expect("frame");
            // 用户切换画质时硬解异常。以 JPEG 分隔新旧流，从关键帧重试。
            trusted.codec(true);
            expect("avc=true");
            expect("avc=false");
            expect("avc=false");
            trusted.videoRendered();
            trusted.codec(false);
            expect("frame");
            switchSource(trusted, 2, 0xf1234567L, "frame");
            trusted.selectSource(2, 404); // 窗口已关闭，仍可操作原来源
            expect("source refused");
            trusted.shortcut(8, 1); // ⌘C
            trusted.requestCaret();
            expect("caret");
            switchSource(trusted, 0, 0, "frame");
            trusted.requestWindow();
            expect("window");
            if (!measured.await(4, TimeUnit.SECONDS)) throw new AssertionError("未收到往返耗时");
            stopMac(true);
            expect("closed=Mac 已撤销免码授权，下次连接请使用配对码。");
        } finally { trusted.close(); }

        String freshPin = readPin(input); // Mac 已撤销授权，并重新启动监听。
        reject(phone, false);
        Link ordinary = newLink();
        try {
            ordinary.connect(freshPin, phone);
            ready(true);
            deniedClipboard(ordinary); // Mac 已打开许可，刚登记公钥的配对码会话仍须先重连。
            stopMac(false);
            expect("closed=Mac 已停止共享。");
        } finally { ordinary.close(); }

        readPin(input);
        pendingChallenge();
        legacy(readPin(input), false);
        legacy(readPin(input), true);
        Link pad = newLink();
        try {
            pad.connect(readPin(input));
            expect("connected");
            expectAll("capabilities", "hd=true", "extended", "features", "mode=2", "only=true");
            pad.shortcut(8, 1);
            pad.video(true);
            expectAll("notice", "only=true");
            pad.audio(true);
            expectAll("audio=false", "notice");
            pad.selectSource(1, 101);
            expect("source refused");
        } finally { pad.close(); }
    }

    public static void main(String[] args) throws Exception {
        Integration test = new Integration(Integer.parseInt(args[0]));
        Process server = new ProcessBuilder("./server", args[0]).redirectError(ProcessBuilder.Redirect.INHERIT).start();
        test.host = server.getOutputStream();
        try (BufferedReader input = new BufferedReader(new InputStreamReader(server.getInputStream()))) {
            test.test(input);
            if (!server.waitFor(5, TimeUnit.SECONDS) || server.exitValue() != 0)
                throw new AssertionError("Mac 端未通过校验");
            System.out.println("通过：错码与错设备拒绝、注册、断网与免码重连、窗口与副屏重连不采主屏、纯触控板重连、撤销授权、主动停止、未认证时静默关闭、普通配对、自动画质、JPEG 与 AVC 切换、点击输入及发送、双向剪贴板及授权拒绝、滚动、中文、按键、纯触控板、窗口位置、音频授权、切屏与窗口、首帧确认、快捷键、输入定位、RTT、0.3/0.4 客户端、仅键鼠");
        } finally { if (server.isAlive()) server.destroyForcibly(); }
    }
}
