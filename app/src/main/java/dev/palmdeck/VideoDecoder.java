package dev.palmdeck;

import android.graphics.Matrix;
import android.graphics.RectF;
import android.graphics.SurfaceTexture;
import android.media.*;
import android.os.*;
import android.view.Surface;
import android.view.TextureView;
import android.widget.FrameLayout;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BooleanSupplier;

// 每次切源都更换 Surface。旧解码器晚到的输出绝不能确认为新窗口的第一帧。
final class VideoDecoder {
    private static final String AVC = MediaFormat.MIMETYPE_VIDEO_AVC;
    private static final int LIMIT = 24, TIMEOUT_MS = 2500;
    // Mac 同时最多有两帧在途，每帧最大 6 MiB。
    private static final int POST_LIMIT = 2 * (1 + 6);
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final AtomicInteger posted = new AtomicInteger();
    private FrameLayout root;
    private Pad pad;
    private Runnable first, fallback;
    private volatile boolean disabled;
    private Stream stream;
    private Handler worker;
    private final boolean retry;
    String failure;

    VideoDecoder() { this(false); }
    VideoDecoder(boolean retry) { this.retry = retry; }

    String codecLabel() {
        return stream != null && stream.software ? "H.264 软解" : "H.264 硬解";
    }

    static boolean supported() {
        try { return findCodec(0,0,false) != null; }
        catch (RuntimeException e) { return false; }
    }

    private static MediaCodecInfo findCodec(int width, int height, boolean software) {
        // Android 9 没有可靠的硬解标识，保留 JPEG。
        if (Build.VERSION.SDK_INT < 29) return null;
        for (MediaCodecInfo info : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) {
            if (info.isEncoder() || !(software ? info.isSoftwareOnly() : info.isHardwareAccelerated())) continue;
            for (String type : info.getSupportedTypes()) {
                if (AVC.equalsIgnoreCase(type) && (width == 0 ||
                        info.getCapabilitiesForType(AVC).getVideoCapabilities().isSizeSupported(width,height)))
                    return info;
            }
        }
        return null;
    }

    void attach(FrameLayout root, Pad pad, Runnable first, Runnable fallback) {
        this.root = root;
        this.pad = pad;
        this.first = first;
        this.fallback = fallback;
        pad.decoder = this;
    }

    // 网络线程和解码器两侧均限制积压。丢弃任意 P 帧会让其后的引用失效。
    void post(byte[] au, int width, int height, boolean key, BooleanSupplier accept, Runnable ack) {
        if (disabled) { ack.run(); return; }
        // 限制帧数，也限制高分辨率 IDR 在 UI 消息队列里占用的字节数。
        int weight = 1 + au.length / (1024*1024);
        int count = posted.addAndGet(weight);
        if (count > POST_LIMIT) {
            ack.run();
            if (count-weight <= POST_LIMIT) ui.post(() -> fail("画面队列已满"));
            return;
        }
        ui.post(() -> {
            posted.addAndGet(-weight);
            if (!disabled && pad != null && accept.getAsBoolean()) {
                offer(au,width,height,key);
                if (stream != null) {
                    stream.held.add(ack);
                    return;
                }
            }
            ack.run();
        });
    }

    private void offer(byte[] au, int width, int height, boolean key) {
        if (stream == null || stream.width != width || stream.height != height) {
            reset(true);
            if (!key || width < 2 || height < 2 || width > 2560 || height > 2560 ||
                    ((width | height) & 1) != 0) { fail("缺少新画面的关键帧"); return; }
            if (worker == null) {
                HandlerThread thread = new HandlerThread("PalmDeck-AVC");
                thread.start();
                worker = new Handler(thread.getLooper());
            }
            stream = new Stream(width,height);
            stream.offer(au);
            root.addView(stream.texture,root.indexOfChild(pad));
            return;
        }
        stream.offer(au);
    }

    void place(RectF screen) {
        if (stream == null) return;
        TextureView texture = stream.texture;
        int width = texture.getWidth(), height = texture.getHeight();
        if (width == 0 || height == 0) return;
        Matrix m = stream.transform;
        m.setScale(screen.width()/width,screen.height()/height);
        m.postTranslate(screen.left,screen.top);
        if (!texture.getTransform(stream.previous).equals(m)) texture.setTransform(m);
    }

    void reset() { reset(false); }

    void reset(boolean keepFrame) {
        Stream old = stream;
        if (old == null) return;
        stream = null;
        old.retired = true;
        old.resumeSender();
        ui.removeCallbacks(old.timeout);
        old.texture.setSurfaceTextureListener(null);
        if (!keepFrame || !old.visible || !pad.holdFrame(old.texture)) root.removeView(old.texture);
        worker.post(old::release);
        if (old.visible) pad.videoFrame(0,0);
    }

    private void fail(String reason) {
        if (disabled) return;
        failure = reason;
        reset(true);
        close();
        if (fallback != null) fallback.run();
    }

    void close() {
        disabled = true;
        reset();
        if (worker != null) worker.getLooper().quitSafely();
        if (pad != null) pad.decoder = null;
    }

    // Mac 的 Annex-B 关键帧以 SPS、PPS 开始。用格式参数提交一次，首包跳过这两个 NAL。
    static int configure(MediaFormat format, byte[] au) {
        int pps = next(au,0,7);
        int frame = next(au,pps,8);
        format.setByteBuffer("csd-0",ByteBuffer.wrap(Arrays.copyOf(au,pps)));
        format.setByteBuffer("csd-1",ByteBuffer.wrap(Arrays.copyOfRange(au,pps,frame)));
        return frame;
    }

    private static int next(byte[] au, int start, int type) {
        for (int i = start; i+4 < au.length; i++) {
            if (au[i] == 0 && au[i+1] == 0 && au[i+2] == 0 && au[i+3] == 1) {
                if (i != start) return i;
                if ((au[i+4] & 31) != type) break;
            } else if (i == start) break;
        }
        throw new IllegalArgumentException();
    }

    // Mac 禁用了画面重排。若硬解跳过某一帧，后续输出也代表更早的输入已处理。
    static int retire(ArrayDeque<Long> timestamps, long pts) {
        int count = 0;
        while (!timestamps.isEmpty() && timestamps.peekFirst() <= pts) {
            timestamps.removeFirst();
            count++;
        }
        return count;
    }

    private final class Stream extends MediaCodec.Callback implements TextureView.SurfaceTextureListener {
        final int width, height;
        final TextureView texture = new TextureView(root.getContext());
        final Matrix previous = new Matrix(), transform = new Matrix();
        boolean visible;
        volatile boolean software;
        volatile int submitted;
        final Runnable timeout = () -> failIfCurrent(visible ? "解码停滞" :
                (software ? "软解" : "硬解") + "首帧超时 · 已送入 " + submitted + " 帧");
        int outstanding;
        // 每送入解码器一帧，才允许 Mac 补一帧。不能等到首帧输出才放行后续输入。
        final ArrayDeque<Runnable> held = new ArrayDeque<>();
        void acceptedInput() {
            if (stream == this && !held.isEmpty()) held.removeFirst().run();
        }
        void resumeSender() {
            while (!held.isEmpty()) held.removeFirst().run();
        }
        volatile boolean retired, rendered;
        // 以下队列及编解码器只在工作线程使用。
        final ArrayDeque<byte[]> frames = new ArrayDeque<>();
        final ArrayDeque<Integer> slots = new ArrayDeque<>();
        final ArrayDeque<Long> timestamps = new ArrayDeque<>();
        int queuedBytes;
        MediaCodec codec;
        Surface output;
        int offset;

        Stream(int width, int height) {
            this.width = width;
            this.height = height;
            texture.setOpaque(false);
            texture.setSurfaceTextureListener(this);
        }

        private void failIfCurrent(String reason) { if (stream == this) fail(reason); }
        private void report(String reason) { ui.post(() -> failIfCurrent(reason)); }

        void offer(byte[] au) {
            if (++outstanding > LIMIT) { fail("解码积压"); return; }
            if (outstanding == 1) ui.postDelayed(timeout,TIMEOUT_MS);
            worker.post(() -> {
                if (retired) return;
                queuedBytes += au.length;
                if (queuedBytes > 12*1024*1024) { report("视频缓冲区已满"); return; }
                frames.add(au);
                pump();
            });
        }

        @Override public void onSurfaceTextureAvailable(SurfaceTexture surface, int w, int h) {
            if (retired) return;
            Surface target = new Surface(surface);
            worker.post(() -> {
                output = target;
                if (retired) return;
                try {
                    MediaCodecInfo info = findCodec(width,height,retry);
                    software = retry && info != null;
                    // 系统没有适配该尺寸的软解时，重试硬解的标准模式。
                    if (info == null && retry) info = findCodec(width,height,false);
                    if (info == null) { report("不支持 " + width + "×" + height); return; }
                    MediaFormat format = MediaFormat.createVideoFormat(AVC,width,height);
                    offset = configure(format,frames.getFirst());
                    // 文字密集的首帧可能大于设备按平均码率估计的输入缓冲区。
                    format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE,Math.max(2*1024*1024,frames.getFirst().length));
                    if (!retry && Build.VERSION.SDK_INT >= 30 && info.getCapabilitiesForType(AVC)
                            .isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency))
                        format.setInteger(MediaFormat.KEY_LOW_LATENCY,1);
                    codec = MediaCodec.createByCodecName(info.getName());
                    codec.setCallback(this,worker);
                    codec.configure(format,output,null,0);
                    codec.start();
                } catch (IOException | RuntimeException e) { report("初始化失败 " + width + "×" + height); }
            });
        }

        @Override public void onInputBufferAvailable(MediaCodec codec, int index) {
            slots.add(index);
            pump();
        }

        private void pump() {
            while (!retired && !frames.isEmpty() && !slots.isEmpty()) {
                int index = slots.remove();
                byte[] au = frames.remove();
                queuedBytes -= au.length;
                int size = au.length-offset;
                try {
                    codec.getInputBuffer(index).put(au,offset,size);
                    long pts = System.nanoTime()/1000;
                    codec.queueInputBuffer(index,0,size,pts,0);
                    timestamps.addLast(pts);
                    submitted++;
                    ui.post(this::acceptedInput);
                    offset = 0;
                } catch (RuntimeException e) { report("视频帧输入失败"); return; }
            }
        }

        @Override public void onOutputBufferAvailable(MediaCodec codec, int index, MediaCodec.BufferInfo info) {
            if (retired) return;
            boolean display = info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0;
            try {
                if (display) rendered = true;
                codec.releaseOutputBuffer(index,display);
            } catch (RuntimeException e) { report("画面输出失败"); return; }
            if (!display) return;
            int completed = retire(timestamps,info.presentationTimeUs);
            ui.post(() -> {
                if (stream != this) return;
                outstanding -= completed;
                if (visible) {
                    ui.removeCallbacks(timeout);
                    if (outstanding > 0) ui.postDelayed(timeout,TIMEOUT_MS);
                }
            });
        }

        @Override public void onError(MediaCodec codec, MediaCodec.CodecException e) { report("解码器错误 " + e.getErrorCode()); }
        @Override public void onOutputFormatChanged(MediaCodec codec, MediaFormat format) { }
        @Override public void onSurfaceTextureSizeChanged(SurfaceTexture surface, int w, int h) { }
        @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture surface) {
            report("显示表面已关闭");
            return true;
        }
        @Override public void onSurfaceTextureUpdated(SurfaceTexture surface) {
            if (visible || !rendered || stream != this) return;
            visible = true;
            if (outstanding == 0) ui.removeCallbacks(timeout);
            // 回调可能发生在绘制阶段。等当前绘制结束后再关闭选源面板。
            ui.post(() -> {
                if (stream != this) return;
                pad.videoFrame(width,height);
                first.run();
            });
        }

        void release() {
            if (codec != null) {
                try { codec.release(); } catch (RuntimeException ignored) { }
            }
            if (output != null) output.release();
        }
    }
}
