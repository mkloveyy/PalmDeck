package dev.palmdeck;

import java.io.DataInputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.OutputStream;
import java.net.ConnectException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;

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
    }

    private final Listener listener;
    private final Socket socket;
    private final String macIP, phoneIP;
    private final ArrayDeque<byte[]> queue = new ArrayDeque<>();
    private volatile boolean stopped;
    private int buttons;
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
        new Thread(() -> read(pin, identity), "PalmDeck-in").start();
    }

    private void rejectIdentity() {
        if (stopped) return;
        listener.untrusted();
        finish("免码连接被拒绝，请核对 Mac 地址或用配对码重新连接");
    }

    private void read(String pin, Identity identity) {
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
            DataInputStream in = new DataInputStream(socket.getInputStream());
            OutputStream out = socket.getOutputStream();
            out.write((reconnect ? "PDR100000000" : "PD01" + pin).getBytes(StandardCharsets.US_ASCII));
            int accepted = in.readUnsignedByte();
            if (reconnect && accepted != 0) {
                if (accepted != 2) throw new IOException();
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
                out.write(sized(signature, 0));
                accepted = in.readUnsignedByte();
            }
            if (accepted == 0) {
                if (reconnect) rejectIdentity();
                else finish("配对失败，请检查 Mac 上的配对码");
                return;
            }
            if (accepted != 1) throw new IOException();
            float x = in.readUnsignedShort() / 65535f;
            float y = in.readUnsignedShort() / 65535f;
            if (stopped) return;
            // 旧版 Mac 会忽略未识别的键码。分别探测窗口、配对功能和高清切换。
            out.write(new byte[]{4, (byte)255, 4, (byte)254});
            boolean supportsExtras = false, registrationPending = false;
            new Thread(() -> write(out), "PalmDeck-out").start();
            listener.connected(x, y);
            while (!stopped) {
                switch (in.readUnsignedByte()) {
                    case 1:
                        int size = in.readInt();
                        if (size <= 0 || size > 6 * 1024 * 1024) {
                            finish("Mac 发来的画面大小异常");
                            return;
                        }
                        byte[] jpeg = new byte[size];
                        in.readFully(jpeg);
                        if (stopped) return;
                        listener.frame(jpeg);
                        enqueue(new byte[]{7});
                        break;
                    case 2:
                        listener.focus(in.readUnsignedByte() == 1);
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
                    default:
                        finish("请检查手机和 Mac 的 PalmDeck 版本");
                        return;
                }
            }
        } catch (SocketTimeoutException e) {
            finish("连接超时，请检查两端的 Tailscale 和 Mac 唤醒状态");
        } catch (ConnectException e) {
            finish("无法连接，请确认 Mac 已启动 PalmDeck，且两端已开启 Tailscale");
        } catch (EOFException e) {
            finish("Mac 已结束连接");
        } catch (IOException e) {
            finish("连接已中断，请检查 Tailscale 后重试");
        } catch (RuntimeException e) {
            finish("处理 Mac 数据失败，请重新连接");
        }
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

    private void write(OutputStream out) {
        long heartbeat = System.nanoTime() + 4_000_000_000L;
        try {
            while (!stopped) {
                byte[] data;
                synchronized (this) {
                    long left = heartbeat - System.nanoTime();
                    if (left <= 0) {
                        data = new byte[]{6};
                        heartbeat = System.nanoTime() + 4_000_000_000L;
                    } else if (!queue.isEmpty()) {
                        data = queue.removeFirst();
                    } else {
                        wait(left / 1_000_000L + 1);
                        continue;
                    }
                }
                out.write(data);
            }
        } catch (IOException | InterruptedException e) {
            finish("发送失败，请重新连接");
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

    synchronized void pointer(float x, float y, int mask) {
        int a = position(x), b = position(y);
        byte[] packet = {1, (byte)(a >> 8), (byte)a, (byte)(b >> 8), (byte)b, (byte)mask};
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
    void key(int code) { enqueue(new byte[]{4, (byte)code}); }
    void video(boolean enabled) { enqueue(new byte[]{5, (byte)(enabled ? 1 : 0)}); }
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

    private void shutdown(String reason) {
        try { socket.close(); } catch (IOException ignored) {}
        if (reason != null) listener.closed(reason);
    }
}
