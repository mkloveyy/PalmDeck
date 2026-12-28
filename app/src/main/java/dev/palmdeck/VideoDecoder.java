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
    private static final int LIMIT = 10, TIMEOUT_MS = 2500;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final AtomicInteger posted = new AtomicInteger();
    private FrameLayout root;
    private Pad pad;
    private Runnable first, fallback;
    private volatile boolean disabled;
    private Stream stream;
    private Handler worker;

    static boolean supported() {
        try { return hardware(0,0) != null; }
        catch (RuntimeException e) { return false; }
    }

    private static MediaCodecInfo hardware(int width, int height) {
        // Android 9 没有可靠的硬解标识，保留 JPEG。
        if (Build.VERSION.SDK_INT < 29) return null;
        for (MediaCodecInfo info : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) {
            if (info.isEncoder() || !info.isHardwareAccelerated()) continue;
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
    void post(byte[] au, int width, int height, boolean key, BooleanSupplier accept) {
        if (disabled) return;
        // 限制帧数，也限制高分辨率 IDR 在 UI 消息队列里占用的字节数。
        int weight = 1 + au.length / (1024*1024);
        int count = posted.addAndGet(weight);
        if (count > LIMIT) {
            if (count-weight <= LIMIT) ui.post(this::fail);
            return;
        }
        ui.post(() -> {
            posted.addAndGet(-weight);
            if (!disabled && pad != null && accept.getAsBoolean()) offer(au,width,height,key);
        });
    }

    private void offer(byte[] au, int width, int height, boolean key) {
        if (stream == null || stream.width != width || stream.height != height) {
            reset();
            if (!key || width < 2 || height < 2 || width > 2560 || height > 2560 ||
                    ((width | height) & 1) != 0) { fail(); return; }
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

    void reset() {
        Stream old = stream;
        if (old == null) return;
        stream = null;
        old.retired = true;
        ui.removeCallbacks(old.timeout);
        old.texture.setSurfaceTextureListener(null);
        root.removeView(old.texture);
        worker.post(old::release);
        if (old.visible) pad.videoFrame(0,0);
    }

    private void fail() {
        if (disabled) return;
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

    private final class Stream extends MediaCodec.Callback implements TextureView.SurfaceTextureListener {
        final int width, height;
        final TextureView texture = new TextureView(root.getContext());
        final Matrix previous = new Matrix(), transform = new Matrix();
        final Runnable timeout = this::failIfCurrent;
        boolean visible;
        int outstanding;
        volatile boolean retired, rendered;
        // 以下队列及编解码器只在工作线程使用。
        final ArrayDeque<byte[]> frames = new ArrayDeque<>();
        final ArrayDeque<Integer> slots = new ArrayDeque<>();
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

        private void failIfCurrent() { if (stream == this) fail(); }

        void offer(byte[] au) {
            if (++outstanding > LIMIT) { fail(); return; }
            if (outstanding == 1) ui.postDelayed(timeout,TIMEOUT_MS);
            worker.post(() -> {
                if (retired) return;
                queuedBytes += au.length;
                if (queuedBytes > 12*1024*1024) { ui.post(this::failIfCurrent); return; }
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
                    MediaCodecInfo info = hardware(width,height);
                    if (info == null) { ui.post(this::failIfCurrent); return; }
                    MediaFormat format = MediaFormat.createVideoFormat(AVC,width,height);
                    offset = configure(format,frames.getFirst());
                    // 文字密集的首帧可能大于设备按平均码率估计的输入缓冲区。
                    format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE,Math.max(2*1024*1024,frames.getFirst().length));
                    if (Build.VERSION.SDK_INT >= 30 && info.getCapabilitiesForType(AVC)
                            .isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency))
                        format.setInteger(MediaFormat.KEY_LOW_LATENCY,1);
                    codec = MediaCodec.createByCodecName(info.getName());
                    codec.setCallback(this,worker);
                    codec.configure(format,output,null,0);
                    codec.start();
                } catch (IOException | RuntimeException e) { ui.post(this::failIfCurrent); }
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
                    codec.queueInputBuffer(index,0,size,System.nanoTime()/1000,0);
                    offset = 0;
                } catch (RuntimeException e) { ui.post(this::failIfCurrent); return; }
            }
        }

        @Override public void onOutputBufferAvailable(MediaCodec codec, int index, MediaCodec.BufferInfo info) {
            if (retired) return;
            boolean display = info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0;
            try {
                if (display) rendered = true;
                codec.releaseOutputBuffer(index,display);
            } catch (RuntimeException e) { ui.post(this::failIfCurrent); return; }
            if (display) ui.post(() -> {
                if (stream != this) return;
                outstanding--;
                if (visible) {
                    ui.removeCallbacks(timeout);
                    if (outstanding > 0) ui.postDelayed(timeout,TIMEOUT_MS);
                }
            });
        }

        @Override public void onError(MediaCodec codec, MediaCodec.CodecException e) { ui.post(this::failIfCurrent); }
        @Override public void onOutputFormatChanged(MediaCodec codec, MediaFormat format) { }
        @Override public void onSurfaceTextureSizeChanged(SurfaceTexture surface, int w, int h) { }
        @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture surface) {
            ui.post(this::failIfCurrent);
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
