package dev.palmdeck;

import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;
import java.nio.ByteBuffer;
import java.util.concurrent.ArrayBlockingQueue;

/** 一次打开声音对应一个播放器。网络线程只投递 PCM，播放线程独占 AudioTrack。 */
final class RemoteSound {
    private final ArrayBlockingQueue<byte[]> packets = new ArrayBlockingQueue<>(4);
    private final Thread player = new Thread(this::play, "PalmDeck-audio");
    private final Runnable onError;
    private volatile boolean stopped;

    RemoteSound(Runnable onError) {
        this.onError = onError;
        player.start();
    }

    void offer(byte[] pcm) {
        if (stopped || pcm.length == 0 || pcm.length > 16384 || pcm.length % 4 != 0) return;
        if (!packets.offer(pcm)) {
            packets.poll();
            packets.offer(pcm);
        }
    }

    void stop() {
        stopped = true;
        packets.clear();
        player.interrupt();
    }

    private void play() {
        AudioTrack track = null;
        try {
            while (!stopped) {
                ByteBuffer data = ByteBuffer.wrap(packets.take());
                if (track == null) {
                    int min = AudioTrack.getMinBufferSize(48000, AudioFormat.CHANNEL_OUT_STEREO,
                            AudioFormat.ENCODING_PCM_16BIT);
                    if (min <= 0) throw new IllegalStateException();
                    track = new AudioTrack.Builder()
                            .setAudioAttributes(new AudioAttributes.Builder()
                                    .setUsage(AudioAttributes.USAGE_MEDIA)
                                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build())
                            .setAudioFormat(new AudioFormat.Builder().setSampleRate(48000)
                                    .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                            .setTransferMode(AudioTrack.MODE_STREAM)
                            .setBufferSizeInBytes(Math.max(min, 9600)).build();
                    if (stopped) return;
                    track.play();
                }
                while (!stopped && data.hasRemaining()) {
                    int n = track.write(data, data.remaining(), AudioTrack.WRITE_NON_BLOCKING);
                    if (n < 0) throw new IllegalStateException();
                    if (n == 0) Thread.sleep(3);
                }
            }
        } catch (InterruptedException ignored) {
            // stop() 唤醒正在等待网络数据或播放空间的线程。
        } catch (RuntimeException error) {
            if (!stopped) onError.run();
        } finally {
            stopped = true;
            packets.clear();
            if (track != null) track.release();
        }
    }
}
