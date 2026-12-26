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
        expectAll("frame", "frame", "capabilities", "hd=true", "extended");
        if (registering) expect("remembered=true");
    }

    private void switchSource(Link link, int kind, long id) throws InterruptedException {
        link.selectSource(kind, id);
        expect("changed");
        expect("frame");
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

    // 0.3 客户端只发旧探测。任何未协商的新标签都会破坏以下读取。
    private void legacy(String pin) throws IOException {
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
            expectSilentStop(in);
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
            expectAll("capabilities", "hd=true", "extended");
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
            link.quality(false);
            expect("hd=false");
            link.quality(true);
            expect("hd=true");
            link.requestWindow();
            expect("window");
            link.pointer(.21f, .80f, 1);
            link.pointer(.21f, .80f, 0);
            expect("focus=true");
            expect("caret");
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
            switchSource(trusted, 1, 101);
            switchSource(trusted, 2, 0xf1234567L);
            trusted.selectSource(2, 404); // 窗口已关闭，仍可操作原来源
            expect("source refused");
            trusted.shortcut(8, 1); // ⌘C
            trusted.requestCaret();
            expect("caret");
            switchSource(trusted, 0, 0);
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
            stopMac(false);
            expect("closed=Mac 已停止共享。");
        } finally { ordinary.close(); }

        readPin(input);
        pendingChallenge();
        legacy(readPin(input));
        Link pad = newLink();
        try {
            pad.connect(readPin(input));
            expect("connected");
            expectAll("capabilities", "hd=true", "extended", "only=true");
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
            System.out.println("通过：错码与错设备拒绝、注册、断网与免码重连、窗口与副屏重连不采主屏、纯触控板重连、撤销授权、主动停止、未认证时静默关闭、普通配对、画质与 JPEG、焦点、滚动、中文、按键、纯触控板、窗口位置、音频授权、切屏与窗口、首帧确认、快捷键、输入定位、RTT、旧客户端、仅键鼠");
        } finally { if (server.isAlive()) server.destroyForcibly(); }
    }
}
