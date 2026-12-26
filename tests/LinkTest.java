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
        expect(4, 255, 4, 254);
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
    private void reconnect(boolean trust) throws Exception {
        hello("", DEVICE);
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
            client.requestWindow();
            expect(8); // 不重复登记公钥。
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
        addressChecks();
        new LinkTest().toggleQuality();
        new LinkTest().keyStoreBusy();
        new LinkTest().registerAndFocusWindow();
        new LinkTest().reconnect(true);
        new LinkTest().reconnect(false);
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
        System.out.println("PASS Link: addresses, source check, pairing, registration, reconnect, key retry, revocation, window, quality, drag order, scroll, UTF-8, video, focus, ACK, heartbeat, errors, close");
    }
}
