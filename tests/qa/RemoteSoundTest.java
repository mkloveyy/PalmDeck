package dev.palmdeck;

import android.media.AudioFormat;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import org.robolectric.shadows.ShadowAudioTrack;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, manifest = Config.NONE)
public class RemoteSoundTest {
    @Test public void dropsBacklogAndReleasesPlayer() throws Exception {
        CountDownLatch first = new CountDownLatch(1), resume = new CountDownLatch(1), drained = new CountDownLatch(5);
        List<Integer> played = new ArrayList<>();
        AtomicReference<AudioFormat> format = new AtomicReference<>();
        AtomicReference<Thread> player = new AtomicReference<>();
        AtomicInteger failures = new AtomicInteger();
        ShadowAudioTrack.OnAudioDataWrittenListener listener = (track, bytes, f) -> {
            format.set(f);
            player.set(Thread.currentThread());
            played.add((int) bytes[0]);
            first.countDown();
            try { resume.await(5, TimeUnit.SECONDS); }
            catch (InterruptedException ex) { Thread.currentThread().interrupt(); }
            drained.countDown();
        };
        ShadowAudioTrack.addAudioDataListener(listener);
        RemoteSound sound = new RemoteSound(failures::incrementAndGet);
        try {
            sound.offer(new byte[0]);
            sound.offer(new byte[5]);
            sound.offer(new byte[16388]);
            sound.offer(new byte[]{1, 2, 3, 4});
            assertTrue(first.await(5, TimeUnit.SECONDS));
            // 模拟播放堵塞，不能阻塞网络读取，过时的音频应该被丢弃。
            for (int i = 2; i <= 16; i++) sound.offer(new byte[]{(byte)i, 1, 2, 3});
            resume.countDown();
            assertTrue(drained.await(5, TimeUnit.SECONDS));
            assertEquals(List.of(1, 13, 14, 15, 16), played);
            assertEquals(48000, format.get().getSampleRate());
            assertEquals(AudioFormat.ENCODING_PCM_16BIT, format.get().getEncoding());
            assertEquals(2, format.get().getChannelCount());
        } finally {
            resume.countDown();
            sound.stop();
            sound.stop();
            ShadowAudioTrack.removeAudioDataListener(listener);
        }
        player.get().join(3000);
        assertFalse(player.get().isAlive());
        assertEquals(0, failures.get());
    }

    @Test public void playbackFailureIsReported() throws Exception {
        CountDownLatch error = new CountDownLatch(1);
        ShadowAudioTrack.enableIllegalStateOnPlay(true);
        RemoteSound sound = new RemoteSound(error::countDown);
        try {
            sound.offer(new byte[1920]);
            assertTrue(error.await(5, TimeUnit.SECONDS));
        } finally {
            sound.stop();
            ShadowAudioTrack.enableIllegalStateOnPlay(false);
        }
    }
}
