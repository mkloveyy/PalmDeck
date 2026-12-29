package dev.palmdeck;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.*;

/** In-memory duplex socket. No network requests, pairing attempts or actual input. */
public final class LinkTest extends Socket implements Link.Listener {
    private final PipedInputStream input = new PipedInputStream();
    private final DataOutputStream host = new DataOutputStream(new PipedOutputStream(input));
    private final BlockingQueue<byte[]> packets = new LinkedBlockingQueue<>();
    private final BlockingQueue<String> callbacks = new LinkedBlockingQueue<>();
    private final BlockingQueue<Runnable> videoAcks = new LinkedBlockingQueue<>();
    private final BlockingQueue<String> stats = new LinkedBlockingQueue<>();
    private final CountDownLatch closed = new CountDownLatch(1);
    private static final String MAC = "100.100.10.1", PHONE = "100.100.10.2";
    private final Link client;
    private boolean configured;
    private String source = PHONE;
    @Override public InetAddress getLocalAddress() {
        try { return InetAddress.getByName(source); }
        catch (UnknownHostException e) { throw new AssertionError(e); }
    }

    private LinkTest() throws IOException { this(MAC, PHONE); }
    private LinkTest(String mac, String phone) throws IOException {
        client = new Link(this, mac, phone, this);
    }
    @Override public void connect(SocketAddress address, int timeout) {
        InetSocketAddress target = (InetSocketAddress) address;
        check(MAC.equals(target.getAddress().getHostAddress()));
        check(target.getPort() == 48271 && timeout > 0);
        configured = true;
    }
    @Override public void setTcpNoDelay(boolean value) { check(value); }
    @Override public void setSoTimeout(int ms) { check(ms == 15000); }
    @Override public InputStream getInputStream() { return input; }
    @Override public OutputStream getOutputStream() {
        return new OutputStream() {
            @Override public void write(int b) { throw new AssertionError(); }
            @Override public void write(byte[] b) { packets.add(b); }
        };
    }
    @Override public void close() throws IOException {
        host.close();
        input.close();
        closed.countDown();
    }
    public void connected(float x, float y) {
        check(Math.abs(x - 0.5) < 0.0001 && y == 1);
        callbacks.add("ready");
    }
    public void frame(byte[] jpeg) {
        check(Arrays.equals(jpeg, new byte[]{11, 12, 13}));
        client.key(51);
        callbacks.add("frame");
    }
    public void focus(boolean editable) { callbacks.add("focus " + editable); }
    public void closed(String reason) { callbacks.add(reason); }
    public void interrupted(String reason) { callbacks.add("retry " + reason); }
    public void extended() { callbacks.add("extended"); }
    @Override public void saverAvailable() { callbacks.add("saver"); }
    @Override public void features() { callbacks.add("features"); }
    @Override public void quality(int mode) { callbacks.add("mode " + mode); }
    @Override public void editor(int action) {
        if (action < 2) Link.Listener.super.editor(action);
        else callbacks.add("editor " + action);
    }
    @Override public void avc(byte[] au, int width, int height, boolean key, Runnable ack) {
        check(width == 2560 && height == 1440);
        check(Arrays.equals(au, new byte[]{0,0,0,1,(byte)(key ? 0x65 : 0x41)}));
        videoAcks.add(ack);
        callbacks.add("avc " + key);
    }
    @Override public void clipboard(String text) { callbacks.add("clipboard " + text); }
    public void stats(String value) { stats.add(value); }
    public void sources(int[] kinds, long[] ids, String[] names) {
        check(Arrays.equals(kinds, new int[]{1, 2}));
        check(Arrays.equals(ids, new long[]{7, 0xfedcba98L}));
        check(Arrays.equals(names, new String[]{"Display", "备忘录 📝"}));
        callbacks.add("sources");
    }
    public void sourceChanged(boolean ok, float x, float y) {
        check(x == 1 && y == 0);
        callbacks.add("changed " + ok);
    }
    public void audio(byte[] pcm) {
        check(pcm.length == 16384 && pcm[0] == 5 && pcm[16383] == 7);
        callbacks.add("pcm");
    }
    public void soundState(boolean enabled) { callbacks.add("sound " + enabled); }
    public void caret(float x, float y) {
        check(Math.abs(x - 0.5) < 0.0001 && y == 1);
        callbacks.add("caret");
    }
    public void notice(String message) { callbacks.add("notice " + message); }
    public void inputOnly(boolean only) { callbacks.add("input " + only); }
    public void capabilities() { callbacks.add("capabilities"); }
    public void quality(boolean hd) { callbacks.add("hd " + hd); }
    public void untrusted() { callbacks.add("untrusted"); }
    public void remembered(boolean ok) { callbacks.add("remembered " + ok); }
    public void window(float x, float y, float w, float h) {
        check(x == 0 && Math.abs(y - .25f) < .001 && Math.abs(w - .5f) < .001 && h == 1);
        callbacks.add("window");
    }

    private static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }
    private String event() throws Exception {
        String result = callbacks.poll(2, TimeUnit.SECONDS);
        check(result != null);
        return result;
    }
    private void expect(int... expected) throws Exception {
        byte[] actual = packets.poll(2, TimeUnit.SECONDS);
        check(actual != null && actual.length == expected.length);
        for (int i = 0; i < expected.length; i++) check((actual[i] & 255) == expected[i]);
    }
    private void hello() throws Exception { hello("00123456", null); }
    private void hello(String pin, Link.Identity identity) throws Exception {
        client.connect(pin, identity);
        String header = pin.isEmpty() ? "PDR100000000" : "PD01" + pin;
        check(Arrays.equals(header.getBytes(StandardCharsets.US_ASCII),
                packets.poll(2, TimeUnit.SECONDS)));
        check(configured);
    }
    private void accept() throws Exception {
        host.write(new byte[]{1, (byte)128, 0, -1, -1});
        host.flush();
        check("ready".equals(event()));
        expect(4, 255, 4, 254, 4, 253);
    }
    private void success() throws Exception {
        hello();
        // Hold the handshake open to build a deterministic backlog for move coalescing.
        client.pointer(0, 0, 0);
        client.pointer(0.5f, 1, 0);
        client.pointer(0.5f, 1, 1);
        client.pointer(0.7f, 0.8f, 1);
        client.pointer(1, 0, 1);
        client.pointer(1, 0, 0);
        client.scroll(-3, 2048);
        client.video(false);
        client.video(true);
        accept();
        expect(1, 128, 0, 255, 255, 0);
        expect(1, 128, 0, 255, 255, 1);
        expect(1, 255, 255, 0, 0, 1);
        expect(1, 255, 255, 0, 0, 0);
        expect(2, 255, 253, 8, 0);
        expect(5, 0);
        expect(5, 1);
        String text = new String(new char[2730]).replace('\0', '中') + "😊你好";
        client.text(text);
        StringBuilder result = new StringBuilder();
        for (int i = 0; i < 2; i++) {
            byte[] part = packets.poll(2, TimeUnit.SECONDS);
            check(part != null && part[0] == 3 && part.length <= 8195);
            int size = (part[1] & 255) * 256 + (part[2] & 255);
            check(size + 3 == part.length);
            result.append(new String(part, 3, size, StandardCharsets.UTF_8));
        }
        check(text.contentEquals(result));
        host.write(new byte[]{3, 2, 1, 1, 0, 0, 0, 3, 11, 12, 13, 2, 0});
        host.flush();
        check("focus true".equals(event()));
        check("frame".equals(event()));
        check("focus false".equals(event()));
        expect(4, 51);
        expect(7);
        check(Arrays.equals(packets.poll(5, TimeUnit.SECONDS), new byte[]{6}));
        byte[] error = "Mac 已暂停".getBytes(StandardCharsets.UTF_8);
        host.writeByte(4);
        host.writeShort(error.length);
        host.write(error);
        host.flush();
        check("Mac 已暂停".equals(event()));
    }
    // 使用固定字节串只验证帧边界，实际签名由两端集成测试覆盖。
    private static final Link.Identity DEVICE = new Link.Identity() {
        public byte[] publicKey() { return new byte[]{33,44,55}; }
        public byte[] sign(byte[] challenge) {
            check(challenge.length == 32 && challenge[0] == 42 && challenge[31] == 15);
            return new byte[]{77,88};
        }
    };
    private void registerAndFocusWindow() throws Exception {
        hello("12345678", DEVICE);
        accept();
        check(packets.isEmpty());
        host.write(new byte[]{5,1});
        host.flush();
        check("capabilities".equals(event()));
        expect(9,0,3,33,44,55);
        host.write(new byte[]{7,1});
        host.flush();
        check("remembered true".equals(event()));
        client.requestWindow();
        expect(8);
        host.write(new byte[]{6,0,0,64,0,-128,0,-1,-1});
        host.flush();
        check("window".equals(event()));
        client.close();
    }
    private void toggleQuality() throws Exception {
        hello();
        accept();
        // No extension ack on older Macs: none of these may go on the wire.
        client.sources();
        client.selectSource(2, 123);
        client.shortcut(8, 1);
        client.audio(true);
        client.requestCaret();
        client.confirmSource();
        host.write(new byte[]{5,1,8,1});
        host.flush();
        check("capabilities".equals(event()));
        check("hd true".equals(event()));
        client.quality(false);
        expect(10,0);
        host.write(new byte[]{8,0});
        host.flush();
        check("hd false".equals(event()));
        client.quality(true);
        expect(10,1);
        host.write(new byte[]{8,1,2,1});
        host.flush();
        check("hd true".equals(event()));
        check("focus true".equals(event()));
        client.close();
    }

    private void utf8(String value) throws IOException {
        byte[] bytes = value.getBytes(StandardCharsets.UTF_8);
        host.writeShort(bytes.length);
        host.write(bytes);
    }

    private void extendedSession() throws Exception {
        hello();
        accept();
        host.write(new byte[]{9, 9, 17, 1, 17, 0});
        host.flush();
        check("extended".equals(event()));
        check("input true".equals(event()) && "input false".equals(event()));
        expect(4, 252);
        // 0.4 Mac 忽略最后的探测。未协商时不允许发送 0.5 指令。
        client.codec(true);
        client.quality(2);
        client.requestClipboard();
        check(!client.sendClipboard("test"));
        client.sources();
        expect(11);
        host.write(new byte[]{10, 0, 2, 1, 0, 0, 0, 7});
        utf8("Display");
        host.writeByte(2);
        host.writeInt(0xfedcba98);
        utf8("备忘录 📝");
        host.flush();
        check("sources".equals(event()));
        client.selectSource(2, 0xfedcba98L);
        expect(12, 2, 254, 220, 186, 152);
        host.write(new byte[]{11, 1, -1, -1, 0, 0});
        host.flush();
        check("changed true".equals(event()));
        client.confirmSource();
        expect(17);
        client.shortcut(8, 1);
        expect(13, 8, 1);
        client.requestCaret();
        expect(16);
        host.write(new byte[]{15, -128, 0, -1, -1, 16});
        utf8("窗口已关闭");
        host.flush();
        check("caret".equals(event()) && "notice 窗口已关闭".equals(event()));
        client.audio(true);
        expect(14, 1);
        host.write(new byte[]{13, 1, 12, 64, 0});
        byte[] pcm = new byte[16384];
        pcm[0] = 5;
        pcm[16383] = 7;
        host.write(pcm);
        host.flush();
        check("sound true".equals(event()) && "pcm".equals(event()));
        client.audio(false);
        expect(14, 0);
        host.write(new byte[]{13, 0, 1, 0, 0, 0, 3, 11, 12, 13});
        host.flush();
        check("sound false".equals(event()) && "frame".equals(event()));
        expect(4, 51);
        expect(7);
        byte[] ping = packets.poll(3, TimeUnit.SECONDS);
        check(ping != null && ping.length == 5 && ping[0] == 15);
        host.writeByte(14);
        host.write(ping, 1, 4);
        host.flush();
        String first = stats.poll(2, TimeUnit.SECONDS);
        check(first != null && first.startsWith("1 fps") && !first.contains("0.00 Mbps"));
        String second = stats.poll(3, TimeUnit.SECONDS);
        check(second != null && second.matches("0 fps · 0[.]00 Mbps · 累计 16[.][0-9] KB · [0-9]+ ms"));
        host.close();
        check(event().startsWith("retry "));
    }

    private void acceptFeatures() throws Exception {
        hello();
        accept();
        host.write(new byte[]{9,18,1,19,2});
        host.flush();
        check("extended".equals(event()) && "features".equals(event()) && "mode 2".equals(event()));
        expect(4,252);
        expect(4,251);
    }

    private void featuresSession() throws Exception {
        acceptFeatures();
        client.videoRendered();
        client.quality(3);
        client.quality(-1);
        host.writeByte(23);
        host.flush();
        check("saver".equals(event()));
        for (int mode = 0; mode <= 3; mode++) {
            client.quality(mode);
            expect(10,mode);
            host.writeByte(19);
            host.writeByte(mode);
            host.flush();
            check(("mode " + mode).equals(event()));
        }
        client.pointer(0,0,1);
        client.pointer(0,0,0);
        expect(1,0,0,0,0,1);
        expect(20,0,0,0,0,0,0,1);
        client.pointer(0,0,1);
        client.pointer(0,0,0);
        expect(1,0,0,0,0,1);
        expect(20,0,0,0,0,0,0,2);
        // 第一次点击的回报晚到，不应盖掉第二次点击。
        host.write(new byte[]{2,0,0,1, 2,2,0,2, 2,3,0,2, 2,0,0,2});
        host.flush();
        check("editor 2".equals(event()) && "editor 3".equals(event()) && "focus false".equals(event()));
        client.codec(true);
        expect(18,1);
        client.videoRendered();
        expect(4,250);
        client.video(false);
        client.video(true);
        expect(5,3);
        expect(5,1);
        host.write(new byte[]{20,10,0,5,-96,0,0,0,0,5,0,0,0,1,0x41,22});
        host.flush();
        expect(7);
        for (int key : new int[]{1,0,0}) {
            host.write(new byte[]{20,10,0,5,-96,(byte)key,0,0,0,5,0,0,0,1,(byte)(key == 1 ? 0x65 : 0x41)});
            host.flush();
            check(("avc " + (key == 1)).equals(event()));
            // UI 尚未接纳画面时不能确认，且控制通道仍可发送消息。
            client.requestCaret();
            expect(16);
            videoAcks.remove().run();
            expect(7);
        }
        client.codec(false);
        expect(18,0);
        // 回退时丢弃在途 AVC 帧，但仍须应答，保证下一张 JPEG 不被限流。
        host.write(new byte[]{20,10,0,5,-96,0,0,0,0,5,0,0,0,1,0x41,1,0,0,0,3,11,12,13});
        host.flush();
        check("frame".equals(event()));
        expect(7);
        expect(4,51);
        expect(7);

        String limit = "中".repeat(10920) + "📎📎";
        check(!client.sendClipboard("") && !client.sendClipboard(limit + "a"));
        check(client.sendClipboard(limit));
        byte[] packet = packets.poll(2, TimeUnit.SECONDS);
        check(packet != null && packet.length == 32771 && packet[0] == 19 && packet[1] == -128 && packet[2] == 0);
        check(limit.equals(new String(packet,3,32768,StandardCharsets.UTF_8)));
        client.requestClipboard();
        client.requestClipboard();
        expect(19,0,0);
        host.writeByte(21);
        utf8(limit);
        host.flush();
        check(("clipboard " + limit).equals(event()));
        client.requestClipboard();
        expect(19,0,0);
        host.write(new byte[]{21,0,0,21,0,1,65});
        host.flush();
        check("clipboard ".equals(event()));
        check(event().contains("版本")); // 未请求的响应不能覆盖剪贴板。
        check(callbacks.isEmpty());
    }

    private void protocolError(int... bytes) throws Exception {
        hello();
        accept();
        malformed(bytes);
    }
    private void featureError(int... bytes) throws Exception {
        acceptFeatures();
        if (bytes[0] == 21) {
            client.requestClipboard();
            expect(19,0,0);
        }
        malformed(bytes);
    }
    private void malformed(int... bytes) throws Exception {
        for (int b : bytes) host.writeByte(b);
        host.flush();
        if (bytes[0] == 23) check("saver".equals(event()));
        if (bytes[0] == 9) check("extended".equals(event()));
        String result = event();
        check(!result.startsWith("retry ") && result.contains("版本"));
    }
    private void keyStoreBusy() throws Exception {
        hello("", new Link.Identity() {
            public byte[] publicKey() { throw new AssertionError(); }
            public byte[] sign(byte[] challenge) throws Exception { throw new IOException(); }
        });
        host.writeByte(2);
        host.write(new byte[32]);
        host.flush();
        check(event().contains("重试") && packets.isEmpty() && callbacks.isEmpty());
    }
    private void reconnect(boolean trust, boolean deferVideo) throws Exception {
        if (deferVideo) {
            client.connect("", DEVICE, true);
            check(Arrays.equals("PDR200000000".getBytes(StandardCharsets.US_ASCII),
                    packets.poll(2, TimeUnit.SECONDS)));
        } else hello("", DEVICE);
        if (trust) {
            byte[] challenge = new byte[32];
            challenge[0] = 42;
            challenge[31] = 15;
            host.writeByte(2);
            host.write(challenge);
            host.flush();
            expect(0,2,77,88);
            accept();
            host.write(new byte[]{5,1});
            host.flush();
            check("capabilities".equals(event()));
            if (deferVideo) {
                client.resumePad(); // 本次握手尚未确认扩展，不发指令。
                host.writeByte(9);
                host.flush();
                check("extended".equals(event()));
                expect(4,252);
                client.sources();
                expect(11);
                client.resumePad();
                expect(5,2);
            } else {
                client.requestWindow();
                expect(8); // 不重复登记公钥。
            }
            client.close();
        } else {
            host.writeByte(0);
            host.flush();
            check("untrusted".equals(event()));
            check(event().contains("重新连接") && packets.isEmpty());
        }
    }
    private static void addressChecks() throws Exception {
        for (String ip : new String[]{"100.64.0.0", "100.127.255.255", MAC, PHONE})
            check(Link.validAddress(ip));
        for (String ip : new String[]{null, "", "localhost", "127.0.0.1", "192.168.1.2",
                "100.63.255.255", "100.128.0.0", "100.100.1.256", "100.100.-1.0",
                "100.100.2.00", "100.064.1.1", "100.64.1", "100.64.1.", "100.64.1.2.3",
                "100.64.１.1", " 100.64.0.1", "100.64.1.1\n", "::ffff:100.64.1.2"}) {
            check(!Link.validAddress(ip));
            new LinkTest(ip, PHONE).invalidAddress();
            new LinkTest(MAC, ip).invalidAddress();
        }
        new LinkTest(MAC, MAC).invalidAddress();
        for (String source : new String[]{"192.168.1.25", "100.100.10.3"}) {
            LinkTest outside = new LinkTest();
            outside.source = source;
            outside.client.connect("12345678");
            check(outside.event().contains("Tailscale") && outside.packets.isEmpty());
        }
    }
    private void invalidAddress() throws Exception {
        client.connect("", DEVICE);
        check(event().contains("地址") && !configured && packets.isEmpty());
    }
    public static void main(String[] args) throws Exception {
        check("1.0 KB".equals(Link.total(1000)));
        check("12.3 MB".equals(Link.total(12300000)));
        check("27.45 GB".equals(Link.total(27452581742L)));
        addressChecks();
        new LinkTest().toggleQuality();
        new LinkTest().keyStoreBusy();
        new LinkTest().registerAndFocusWindow();
        new LinkTest().reconnect(true, false);
        new LinkTest().reconnect(false, false);
        new LinkTest().reconnect(true, true);
        new LinkTest().reconnect(false, true);
        new LinkTest().extendedSession();
        new LinkTest().featuresSession();
        new LinkTest().protocolError(13, 1); // 扩展未协商
        new LinkTest().protocolError(9, 10, 0, 129); // 来源过多
        new LinkTest().protocolError(9, 10, 0, 1, 2, 0, 0, 0, 1, 2, 1); // 名称过长
        new LinkTest().protocolError(9, 12, 0, 3); // PCM 未对齐
        new LinkTest().protocolError(9, 12, 64, 4); // PCM 过长
        new LinkTest().protocolError(9, 13, 2); // 非布尔
        new LinkTest().protocolError(9, 254); // 未知消息
        new LinkTest().protocolError(9,2,2); // 0.4 不能发送新焦点动作
        new LinkTest().protocolError(9,18,0); // 非法的功能协商版本
        new LinkTest().protocolError(9,19,2); // 未确认自动画质
        new LinkTest().featureError(18,1); // 重复协商
        new LinkTest().featureError(2,4);
        new LinkTest().featureError(19,3);
        new LinkTest().featureError(23,23);
        new LinkTest().featureError(23,19,4);
        new LinkTest().featureError(20,10,2,5,0,1,0,0,0,1); // 宽度超限
        new LinkTest().featureError(20,10,0,5,1,1,0,0,0,1); // 高度为奇数
        new LinkTest().featureError(20,10,0,5,0,2); // 非法关键帧标志
        new LinkTest().featureError(20,10,0,5,0,1,0,96,0,1); // 超过 6 MiB
        new LinkTest().featureError(21,128,1); // 超过 32 KiB
        new LinkTest().featureError(21,0,1,255); // 不是 UTF-8
        new LinkTest().success();
        LinkTest refused = new LinkTest();
        refused.hello();
        refused.host.writeByte(0);
        refused.host.flush();
        check(refused.event().contains("配对"));
        LinkTest malformed = new LinkTest();
        malformed.hello();
        malformed.accept();
        malformed.host.writeByte(1);
        malformed.host.writeInt(6 * 1024 * 1024 + 1);
        malformed.host.flush();
        check(malformed.event().contains("画面"));
        LinkTest cancel = new LinkTest();
        cancel.hello();
        cancel.client.close();
        check(cancel.closed.await(2, TimeUnit.SECONDS));
        check(cancel.callbacks.poll(100, TimeUnit.MILLISECONDS) == null);
        LinkTest invalid = new LinkTest();
        invalid.client.connect("00xxx000");
        check(invalid.event().contains("配对") && !invalid.configured);
        System.out.println("PASS Link: addresses, source check, pairing, registration, reconnect, key retry, revocation, window, quality, drag order, scroll, UTF-8, video, focus, ACK, heartbeat, source switch, shortcuts, PCM, caret, input only, fps/Mbps/RTT, adaptive quality, AVC, editor clicks, clipboard, protocol errors, retry, close");
    }
}
