package dev.palmdeck;

import java.awt.image.BufferedImage;
import java.io.*;
import java.net.*;
import java.nio.file.Files;
import java.security.*;
import java.security.spec.ECGenParameterSpec;
import java.util.*;
import java.util.concurrent.*;
import javax.imageio.ImageIO;

public final class Integration implements Link.Listener {
    private final BlockingQueue<String> events = new LinkedBlockingQueue<>();
    private final byte[] picture;
    private final int port;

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
        return new Link(this, mac, phone, new Socket() {
            @Override public void connect(SocketAddress target, int timeout) throws IOException {
                if (!target.equals(new InetSocketAddress(mac, 48271))) throw new AssertionError(target);
                super.connect(new InetSocketAddress("127.0.0.1", port), timeout);
            }
            @Override public InetAddress getLocalAddress() {
                if (!super.getLocalAddress().isLoopbackAddress()) throw new AssertionError("非回环连接");
                return new InetSocketAddress(phone, 0).getAddress();
            }
        });
    }

    public void connected(float x, float y) {
        events.add(Math.abs(x-.33f) < .0001 && Math.abs(y-.67f) < .0001 ? "connected" : "cursor mismatch");
    }
    public void frame(byte[] jpeg) { events.add(Arrays.equals(jpeg, picture) ? "frame" : "bad frame"); }
    public void focus(boolean editable) { events.add("focus=" + editable); }
    public void closed(String reason) { events.add("closed=" + reason); }
    @Override public void capabilities() { events.add("capabilities"); }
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
    private void ready(boolean registering) throws InterruptedException {
        expect("connected");
        // 图像和能力协商来自不同的异步处理，允许二者交错。
        List<String> pending = new ArrayList<>(Arrays.asList("frame", "frame", "capabilities", "hd=true"));
        if (registering) pending.add("remembered=true");
        while (!pending.isEmpty()) {
            String event = next();
            if (!pending.remove(event)) throw new AssertionError(event + " / " + pending);
        }
    }

    private void reject(TestDevice phone) throws InterruptedException {
        Link link = newLink();
        try {
            link.connect("", phone);
            expect("untrusted");
            expect("closed=");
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
            link.quality(false);
            expect("hd=false");
            link.quality(true);
            expect("hd=true");
            link.requestWindow();
            expect("window");
            link.pointer(.21f, .80f, 1);
            link.pointer(.21f, .80f, 0);
            expect("focus=true");
            link.scroll(-23, 74);
            link.text("你好，Mac 👋");
            link.key(36);
            link.video(false);
            link.pointer(.52f, .34f, 2);
            link.pointer(.52f, .34f, 0);
            link.video(true);
            expect("frame");
            expect("frame");
        } finally { link.close(); }

        readPin(input);
        reject(new TestDevice());
        Link trusted = newLink();
        try {
            trusted.connect("", phone);
            ready(false);
            trusted.requestWindow();
            expect("window");
        } finally { trusted.close(); }

        String freshPin = readPin(input); // Mac 已撤销授权，并重新启动监听。
        reject(phone);
        Link ordinary = newLink();
        try {
            ordinary.connect(freshPin);
            ready(false);
        } finally { ordinary.close(); }
    }

    public static void main(String[] args) throws Exception {
        Integration test = new Integration(Integer.parseInt(args[0]));
        Process server = new ProcessBuilder("./server", args[0]).redirectError(ProcessBuilder.Redirect.INHERIT).start();
        try (BufferedReader input = new BufferedReader(new InputStreamReader(server.getInputStream()))) {
            test.test(input);
            if (!server.waitFor(5, TimeUnit.SECONDS) || server.exitValue() != 0)
                throw new AssertionError("Mac 端未通过校验");
            System.out.println("通过：错码拒绝、注册、高清和流畅切换、8 帧 JPEG、点击和焦点、滚动、中文、按键、纯触控板、窗口位置、错设备拒绝、免码重连、撤销授权、普通配对");
        } finally { if (server.isAlive()) server.destroyForcibly(); }
    }
}
