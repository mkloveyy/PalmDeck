package dev.palmdeck;

import java.io.DataInputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.FilterInputStream;
import java.io.OutputStream;
import java.net.ConnectException;
import java.net.InetSocketAddress;
import java.net.ProtocolException;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.Locale;

/** One connection between the configured Tailscale peers. */
final class Link {
    interface Identity {
        byte[] publicKey() throws Exception;
        byte[] sign(byte[] challenge) throws Exception;
    }

    interface Listener {
        void connected(float x, float y);
        void frame(byte[] jpeg);
        void focus(boolean editable);
        void closed(String reason);
        default void capabilities() {}
        default void remembered(boolean ok) {}
        default void window(float x, float y, float w, float h) {}
        default void quality(boolean hd) {}
        default void untrusted() {}
        default void extended() {}
        default void features() {}
        default void saverAvailable() {}
        default void editor(int action) { focus(action == 1 || action == 2); }
        default void editor(int action, int click) { editor(action); }
        default void quality(int mode) {}
        default void avc(byte[] au, int width, int height, boolean key, Runnable ack) { ack.run(); }
        default void clipboard(String text) {}
        default void sources(int[] kinds, long[] ids, String[] names) {}
        default void sourceChanged(boolean ok, float x, float y) {}
        default void audio(byte[] pcm) {}
        default void soundState(boolean enabled) {}
        default void caret(float x, float y) {}
        default void notice(String message) {}
        default void inputOnly(boolean only) {}
        default void stats(String stats) {}
        default void interrupted(String reason) { closed(reason); }
    }

    private final Listener listener;
    private final Socket socket;
    private final String macIP, phoneIP;
    private final ArrayDeque<byte[]> queue = new ArrayDeque<>();
    private volatile boolean stopped, extended, features, requestedClipboard, avcEnabled;
    static final int MAX_CLIP = 32768;
    private volatile boolean supportsSaver;
    private volatile long received;
    private long sent;
    private volatile int mediaFrames, rtt = -1;
    private int buttons;
    private volatile int clickId, videoStops;
    private byte[] pendingMove;

    Link(Listener listener, String macIP, String phoneIP) {
        this(listener, macIP, phoneIP, new Socket());
    }

    Link(Listener listener, String macIP, String phoneIP, Socket socket) {
        this.listener = listener;
        this.macIP = macIP;
        this.phoneIP = phoneIP;
        this.socket = socket;
    }

    // Only canonical IPv4 literals in 100.64.0.0/10. Never resolve user input as a hostname.
    static boolean validAddress(String ip) {
        if (ip == null || ip.length() > 15 || !ip.startsWith("100.")) return false;
        String[] parts = ip.split("\\.", -1);
        if (parts.length != 4) return false;
        for (int i = 1; i < 4; i++) {
            if (!parts[i].matches("0|[1-9][0-9]{0,2}")) return false;
            int value = Integer.parseInt(parts[i]);
            if (value > 255 || (i == 1 && (value < 64 || value > 127))) return false;
        }
        return true;
    }

    void connect(String pin) { connect(pin, null); }

    void connect(String pin, Identity identity) {
        connect(pin, identity, false);
    }

    void connect(String pin, Identity identity, boolean deferVideo) {
        new Thread(() -> read(pin, identity, deferVideo), "PalmDeck-in").start();
    }

    private void rejectIdentity() {
        if (stopped) return;
        listener.untrusted();
        finish("免码连接被拒绝，请核对 Mac 地址或用配对码重新连接");
    }

    private void read(String pin, Identity identity, boolean deferVideo) {
        if (stopped) return;
        if (!validAddress(macIP) || !validAddress(phoneIP) || macIP.equals(phoneIP)) {
            finish("请填写 Mac 和手机各自的 Tailscale IPv4 地址");
            return;
        }
        boolean reconnect = "".equals(pin) && identity != null;
        if (!reconnect && (pin == null || !pin.matches("[0-9]{8}"))) {
            finish("请输入 8 位数字配对码");
            return;
        }
        try {
            socket.connect(new InetSocketAddress(macIP, 48271), 7500);
            // Tailscale 断开时，运营商内网也可能使用同一地址段。发送配对码前核对本机出口。
            if (!phoneIP.equals(socket.getLocalAddress().getHostAddress())) {
                finish("手机出口地址不符，请检查 Tailscale 地址、VPN 和分应用设置");
                return;
            }
            socket.setTcpNoDelay(true);
            socket.setSoTimeout(15000);
            // 统计此连接的应用层字节，包括握手、控制、声音和丢弃的在途帧。
            DataInputStream in = new DataInputStream(new FilterInputStream(socket.getInputStream()) {
                @Override public int read() throws IOException {
                    int value = super.read();
                    if (value >= 0) received++;
                    return value;
                }
                @Override public int read(byte[] b, int off, int len) throws IOException {
                    int n = super.read(b,off,len);
                    if (n > 0) received += n;
                    return n;
                }
            });
            OutputStream out = socket.getOutputStream();
            // PDR2 沿用免码签名，要求 Mac 等待明确选源后再采集。
            String header = !reconnect ? "PD01" + pin : deferVideo ? "PDR200000000" : "PDR100000000";
            send(out,header.getBytes(StandardCharsets.US_ASCII));
            int accepted = in.readUnsignedByte();
            if (reconnect && accepted != 0) {
                if (accepted != 2) throw new ProtocolException();
                byte[] challenge = new byte[32];
                in.readFully(challenge);
                byte[] signature;
                try {
                    signature = identity.sign(challenge);
                } catch (Exception e) {
                    // 本地密钥服务暂时不可用，不代表 Mac 已撤销配对。
                    finish("暂时无法使用本机配对密钥，请解锁手机后重试");
                    return;
                }
                send(out,sized(signature, 0));
                accepted = in.readUnsignedByte();
            }
            if (accepted == 0) {
                if (reconnect) rejectIdentity();
                else finish("配对失败，请检查 Mac 上的配对码");
                return;
            }
            if (accepted != 1) throw new ProtocolException();
            float x = in.readUnsignedShort() / 65535f;
            float y = in.readUnsignedShort() / 65535f;
            if (stopped) return;
            // 旧版 Mac 忽略未知键码。收到 253 对应的确认后才启用扩展消息。
            send(out,new byte[]{4, (byte)255, 4, (byte)254, 4, (byte)253});
            boolean supportsExtras = false, registrationPending = false;
            new Thread(() -> write(out), "PalmDeck-out").start();
            listener.connected(x, y);
            while (!stopped) {
                int tag = in.readUnsignedByte();
                if (tag > 9 && !extended) throw new ProtocolException();
                switch (tag) {
                    case 1:
                        int size = in.readInt();
                        if (size <= 0 || size > 6 * 1024 * 1024) {
                            finish("Mac 发来的画面大小异常");
                            return;
                        }
                        byte[] jpeg = new byte[size];
                        in.readFully(jpeg);
                        if (stopped) return;
                        mediaFrames++;
                        if (videoStops == 0) listener.frame(jpeg);
                        enqueue(new byte[]{7});
                        break;
                    case 2:
                        int action = in.readUnsignedByte();
                        if (action > (features ? 3 : 1)) throw new ProtocolException();
                        if (features) {
                            int click = in.readUnsignedShort();
                            if (currentClick(click)) listener.editor(action, click);
                        } else listener.editor(action);
                        break;
                    case 3:
                        break;
                    case 4:
                        byte[] error = new byte[in.readUnsignedShort()];
                        in.readFully(error);
                        finish(new String(error, StandardCharsets.UTF_8));
                        return;
                    case 5:
                        if (in.readUnsignedByte() != 1 || supportsExtras) break;
                        supportsExtras = true;
                        listener.capabilities();
                        if (!reconnect && identity != null) {
                            try {
                                enqueue(sized(identity.publicKey(), 9));
                                registrationPending = true;
                            } catch (Exception e) {
                                listener.remembered(false);
                            }
                        }
                        break;
                    case 6:
                        listener.window(in.readUnsignedShort()/65535f, in.readUnsignedShort()/65535f,
                                in.readUnsignedShort()/65535f, in.readUnsignedShort()/65535f);
                        break;
                    case 7:
                        boolean ok = in.readUnsignedByte() == 1;
                        if (registrationPending) listener.remembered(ok);
                        registrationPending = false;
                        break;
                    case 8:
                        listener.quality(in.readUnsignedByte() == 1);
                        break;
                    case 9:
                        if (!extended) {
                            extended = true;
                            // 旧 Mac 忽略保留键码，在明确答复前不发送 0.5 消息。
                            key(252);
                            listener.extended();
                        }
                        break;
                    case 10:
                        readSources(in);
                        break;
                    case 11:
                        listener.sourceChanged(readFlag(in), in.readUnsignedShort()/65535f,
                                in.readUnsignedShort()/65535f);
                        break;
                    case 12:
                        int length = in.readUnsignedShort();
                        // 48 kHz 双声道，每个采样帧由两个 16 位样本组成。
                        if (length == 0 || length > 16384 || length % 4 != 0)
                            throw new ProtocolException();
                        byte[] pcm = new byte[length];
                        in.readFully(pcm);
                        if (!stopped) listener.audio(pcm);
                        break;
                    case 13:
                        listener.soundState(readFlag(in));
                        break;
                    case 14:
                        int sent = in.readInt();
                        // 毫秒计数取低 32 位，减法允许跨越计数器回绕点。
                        int elapsed = (int)(System.nanoTime()/1_000_000L) - sent;
                        if (elapsed >= 0 && elapsed <= 15000) rtt = elapsed;
                        break;
                    case 15:
                        listener.caret(in.readUnsignedShort()/65535f, in.readUnsignedShort()/65535f);
                        break;
                    case 16:
                        byte[] message = new byte[in.readUnsignedShort()];
                        in.readFully(message);
                        listener.notice(new String(message, StandardCharsets.UTF_8));
                        break;
                    case 17:
                        listener.inputOnly(readFlag(in));
                        break;
                    case 18:
                        if (features || in.readUnsignedByte() != 1) throw new ProtocolException();
                        features = true;
                        listener.features();
                        key(251); // 旧 Mac 会忽略。收到确认后才可请求省流档。
                        break;
                    case 23:
                        if (!features || supportsSaver) throw new ProtocolException();
                        supportsSaver = true;
                        listener.saverAvailable();
                        break;
                    case 19:
                        int mode = in.readUnsignedByte();
                        if (!features || mode > (supportsSaver ? 3 : 2)) throw new ProtocolException();
                        listener.quality(mode);
                        break;
                    case 20:
                        int w = in.readUnsignedShort(), h = in.readUnsignedShort();
                        boolean keyFrame = readFlag(in);
                        int n = in.readInt();
                        if (!features || w < 2 || h < 2 || w > 2560 || h > 2560 ||
                                ((w | h) & 1) != 0 || n <= 0 || n > 6 * 1024 * 1024)
                            throw new ProtocolException();
                        byte[] au = new byte[n];
                        in.readFully(au);
                        // 回退 JPEG 时，线上仍可能有至多两帧需要确认。
                        if (!stopped && avcEnabled && videoStops == 0) {
                            mediaFrames++;
                            // Mac 最多保留两个未确认帧。等手机接纳后再确认，网络线程仍能处理控制消息。
                            listener.avc(au, w, h, keyFrame, () -> enqueue(new byte[]{7}));
                        } else enqueue(new byte[]{7});
                        break;
                    case 21:
                        int count = in.readUnsignedShort();
                        if (!features || !requestedClipboard || count > MAX_CLIP) throw new ProtocolException();
                        byte[] text = new byte[count];
                        in.readFully(text);
                        requestedClipboard = false;
                        try {
                            listener.clipboard(StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(text)).toString());
                        } catch (CharacterCodingException e) {
                            throw new ProtocolException();
                        }
                        break;
                    case 22:
                        if (!features) throw new ProtocolException();
                        synchronized (this) { if (videoStops > 0) videoStops--; }
                        break;
                    default:
                        throw new ProtocolException();
                }
            }
        } catch (ProtocolException e) {
            finish("请检查手机和 Mac 的 PalmDeck 版本");
        } catch (SocketTimeoutException e) {
            interrupted("连接超时，请检查两端的 Tailscale 和 Mac 唤醒状态");
        } catch (ConnectException e) {
            interrupted("无法连接，请确认 Mac 已启动 PalmDeck，且两端已开启 Tailscale");
        } catch (EOFException e) {
            interrupted("Mac 已结束连接");
        } catch (IOException e) {
            interrupted("连接已中断，请检查 Tailscale 后重试");
        } catch (RuntimeException e) {
            finish("处理 Mac 数据失败，请重新连接");
        }
    }

    private static boolean readFlag(DataInputStream in) throws IOException {
        int value = in.readUnsignedByte();
        if (value > 1) throw new ProtocolException();
        return value == 1;
    }

    private void readSources(DataInputStream in) throws IOException {
        int n = in.readUnsignedShort();
        if (n > 128) throw new ProtocolException();
        int[] kinds = new int[n];
        long[] ids = new long[n];
        String[] names = new String[n];
        for (int i = 0; i < n; i++) {
            kinds[i] = in.readUnsignedByte();
            ids[i] = in.readInt() & 0xffffffffL;
            int size = in.readUnsignedShort();
            if (kinds[i] > 2 || size > 512) throw new ProtocolException();
            byte[] name = new byte[size];
            in.readFully(name);
            names[i] = new String(name, StandardCharsets.UTF_8);
        }
        listener.sources(kinds, ids, names);
    }

    // 配对签名只有长度前缀，登记公钥还需要消息类型。
    private static byte[] sized(byte[] value, int type) throws IOException {
        int n = value.length;
        if (n == 0 || n > 256) throw new IOException();
        int offset = type == 0 ? 0 : 1;
        byte[] packet = new byte[offset + 2 + n];
        if (offset > 0) packet[0] = (byte)type;
        packet[offset] = (byte)(n >> 8);
        packet[offset+1] = (byte)n;
        System.arraycopy(value, 0, packet, offset+2, n);
        return packet;
    }

    private void send(OutputStream out, byte[] data) throws IOException {
        out.write(data);
        sent += data.length;
    }

    static String total(long bytes) {
        if (bytes < 1_000_000) return String.format(Locale.ROOT,"%.1f KB",bytes/1e3);
        if (bytes < 1_000_000_000) return String.format(Locale.ROOT,"%.1f MB",bytes/1e6);
        return String.format(Locale.ROOT,"%.2f GB",bytes/1e9);
    }

    private void write(OutputStream out) {
        long sampled = System.nanoTime(), heartbeat = sampled + 4_000_000_000L;
        long previousBytes = 0;
        int previousFrames = 0;
        try {
            while (!stopped) {
                long now = System.nanoTime();
                if (now - sampled >= 1_000_000_000L) {
                    long bytes = received + sent;
                    int frames = mediaFrames, delay = rtt;
                    double seconds = (now - sampled)/1_000_000_000.0;
                    listener.stats(String.format(Locale.ROOT, "%.0f fps · %.2f Mbps · 累计 %s · %s ms",
                            (frames - previousFrames)/seconds, (bytes - previousBytes)*8e-6/seconds, total(bytes),
                            delay < 0 ? "—" : Integer.toString(delay)));
                    sampled = now;
                    previousBytes = bytes;
                    previousFrames = frames;
                    if (extended) {
                        int ms = (int)(System.nanoTime()/1_000_000L);
                        send(out,new byte[]{15, (byte)(ms >> 24), (byte)(ms >> 16),
                                (byte)(ms >> 8), (byte)ms});
                    }
                }
                byte[] data;
                synchronized (this) {
                    long left = heartbeat - System.nanoTime();
                    if (left <= 0) {
                        data = new byte[]{6};
                        heartbeat = System.nanoTime() + 4_000_000_000L;
                    } else if (!queue.isEmpty()) {
                        data = queue.removeFirst();
                    } else {
                        long next = Math.min(left, sampled + 1_000_000_000L - System.nanoTime());
                        if (next > 0) wait(next / 1_000_000L + 1);
                        continue;
                    }
                }
                send(out,data);
            }
        } catch (IOException e) {
            interrupted("发送失败，请重新连接");
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            finish("发送已停止");
        }
    }

    private synchronized void enqueue(byte[] packet) {
        if (stopped) return;
        if (queue.size() >= 512) {
            stopAsync("网络拥堵，已断开以避免延迟操作");
            return;
        }
        queue.addLast(packet);
        notifyAll();
    }

    private static int position(float v) {
        return Math.max(0, Math.min(65535, Math.round(v * 65535f)));
    }

    boolean currentClick(int click) { return click == clickId; }

    synchronized void pointer(float x, float y, int mask) {
        int a = position(x), b = position(y);
        byte[] packet = {1, (byte)(a >> 8), (byte)a, (byte)(b >> 8), (byte)b, (byte)mask};
        if (mask == 1 && buttons != 1) clickId = (clickId + 1) & 65535;
        // 回报可能晚于下一次点击。仅新版左键释放携带本次编号。
        if (features && buttons == 1 && mask == 0) {
            packet = java.util.Arrays.copyOf(packet,8);
            packet[0] = 20;
            packet[6] = (byte)(clickId >> 8);
            packet[7] = (byte)clickId;
        }
        // Only collapse adjacent absolute moves. Keep each press, release and drag origin.
        if (mask == buttons && pendingMove != null && pendingMove == queue.peekLast()) {
            queue.removeLast();
        }
        pendingMove = mask == buttons ? packet : null;
        buttons = mask;
        enqueue(packet);
    }

    void scroll(int dx, int dy) {
        dx = Math.max(-32768, Math.min(32767, dx));
        dy = Math.max(-32768, Math.min(32767, dy));
        enqueue(new byte[]{2, (byte)(dx >> 8), (byte)dx, (byte)(dy >> 8), (byte)dy});
    }

    void text(String s) {
        byte[] bytes = s.getBytes(StandardCharsets.UTF_8);
        for (int offset = 0; offset < bytes.length && !stopped;) {
            int end = Math.min(offset + 8192, bytes.length);
            while (end < bytes.length && (bytes[end] & 0xc0) == 0x80) end--;
            int length = end - offset;
            byte[] packet = new byte[length + 3];
            packet[0] = 3;
            packet[1] = (byte)(length >> 8);
            packet[2] = (byte)length;
            System.arraycopy(bytes, offset, packet, 3, length);
            enqueue(packet);
            offset = end;
        }
    }

    void requestWindow() { enqueue(new byte[]{8}); }
    void quality(boolean hd) { enqueue(new byte[]{10, (byte)(hd ? 1 : 0)}); }
    void quality(int mode) {
        if (features && mode >= 0 && mode <= (supportsSaver ? 3 : 2)) enqueue(new byte[]{10, (byte)mode});
    }
    void codec(boolean h264) {
        if (!features) return;
        avcEnabled = h264;
        enqueue(new byte[]{18, (byte)(h264 ? 1 : 0)});
    }
    void videoRendered() {
        if (supportsSaver && avcEnabled) key(250);
    }
    synchronized void requestClipboard() {
        if (!features || requestedClipboard || stopped) return;
        requestedClipboard = true;
        enqueue(new byte[]{19, 0, 0});
    }
    boolean sendClipboard(String text) {
        if (!features || stopped || text.isEmpty() || text.length() > MAX_CLIP) return false;
        byte[] data = text.getBytes(StandardCharsets.UTF_8);
        if (data.length > MAX_CLIP) return false;
        enqueue(ByteBuffer.allocate(3 + data.length).put((byte)19).putShort((short)data.length).put(data).array());
        return true;
    }
    void key(int code) { enqueue(new byte[]{4, (byte)code}); }
    synchronized void video(boolean enabled) {
        // 立即切回画面时，旧流已在途的帧只回 ACK，等 Mac 报告停止后再解码。
        boolean waitForStop = !enabled && features;
        if (waitForStop) videoStops++;
        enqueue(new byte[]{5, (byte)(enabled ? 1 : waitForStop ? 3 : 0)});
    }
    void resumePad() { if (extended) enqueue(new byte[]{5, 2}); }
    void sources() { if (extended) enqueue(new byte[]{11}); }
    void selectSource(int kind, long id) {
        if (!extended || kind < 0 || kind > 2 || id < 0 || id > 0xffffffffL) return;
        enqueue(new byte[]{12, (byte)kind, (byte)(id >> 24), (byte)(id >> 16), (byte)(id >> 8), (byte)id});
    }
    void shortcut(int key, int flags) {
        if (extended && key >= 0 && key < 128 && (flags & ~15) == 0)
            enqueue(new byte[]{13, (byte)key, (byte)flags});
    }
    void audio(boolean enabled) { if (extended) enqueue(new byte[]{14, (byte)(enabled ? 1 : 0)}); }
    void requestCaret() { if (extended) enqueue(new byte[]{16}); }
    void confirmSource() { if (extended) enqueue(new byte[]{17}); }
    void close() { stopAsync(null); }

    private synchronized boolean stop() {
        if (stopped) return false;
        stopped = true;
        queue.clear();
        notifyAll();
        return true;
    }

    private void stopAsync(String reason) {
        if (stop()) new Thread(() -> shutdown(reason), "PalmDeck-close").start();
    }

    private void finish(String reason) {
        if (stop()) shutdown(reason);
    }

    private void interrupted(String reason) {
        if (!stop()) return;
        shutdown(null);
        listener.interrupted(reason);
    }

    private void shutdown(String reason) {
        try { socket.close(); } catch (IOException ignored) {}
        if (reason != null) listener.closed(reason);
    }
}
