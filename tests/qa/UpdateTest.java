package dev.palmdeck;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.Signature;
import android.content.pm.SigningInfo;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.provider.Settings;
import android.view.View;
import android.widget.CheckBox;
import java.io.FileOutputStream;
import java.io.IOException;
import java.net.URL;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;
import org.robolectric.shadow.api.Shadow;
import org.robolectric.shadows.ShadowAlertDialog;
import org.robolectric.shadows.ShadowSigningInfo;
import org.robolectric.shadows.ShadowToast;
import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35)
public class UpdateTest {
    private static final String RELEASE = "{\"tag_name\":\"v0.10.1\",\"draft\":false,\"prerelease\":false,"
            + "\"assets\":[{\"name\":\"PalmDeck-0.10.0.apk\",\"size\":54000},{\"name\":\"SHA256SUMS\"}]}";

    @Test public void requiresNewerStableAndroidAsset() throws Exception {
        assertEquals("0.10.0", UpdateRelease.parse(RELEASE,"0.9.8").version);
        assertNull(UpdateRelease.parse(RELEASE,"0.10.0"));
        assertNull(UpdateRelease.parse(RELEASE,"1.0.0"));
        assertNull(UpdateRelease.parse(RELEASE.replace("false","true"),"0.5.0"));
        assertNull(UpdateRelease.parse(RELEASE.replace("v0.10.1","v0.10.1-rc1"),"0.5.0"));
        assertNull(UpdateRelease.parse(RELEASE.replace(".apk",".zip"),"0.5.0"));
        assertThrows(IOException.class, () -> UpdateRelease.parse(RELEASE.replace("54000","40000000"),"0.5.0"));
        assertThrows(IOException.class, () -> UpdateRelease.parse(RELEASE.replace("SHA256SUMS","other"),"0.5.0"));
        assertThrows(IOException.class, () -> UpdateRelease.parse(RELEASE.replace("v0.10.1","v0.9.0"),"0.5.0"));
    }

    @Test public void restrictDownloadsAndMatchExactChecksum() throws Exception {
        String host = "release-assets.githubusercontent.com";
        assertTrue(UpdateRelease.validRedirect(new URL("https://" + host + "/asset?sig=abc")));
        for (String url : new String[]{"http://" + host, "https://" + host + ".example.com",
                "https://" + host + "@example.com", "https://user@" + host, "https://" + host + ":8080"})
            assertFalse(UpdateRelease.validRedirect(new URL(url)));
        UpdateRelease release = UpdateRelease.parse(RELEASE,"0.5.0");
        String line = "00".repeat(32) + "  PalmDeck-0.10.0.apk\n";
        byte[] hash = new byte[32];
        assertTrue(release.matches("another asset\n" + line,hash));
        assertFalse(release.matches(line.replace(".apk",".apk.tmp"),hash));
        assertFalse(release.matches(line.replace("0.10.0","0.10.1"),hash));
        assertFalse(release.matches(line + line, hash));
        hash[31] = 1;
        assertFalse(release.matches(line,hash));
    }

    private static PackageInfo info(String version, int code, String signature) {
        PackageInfo app = new PackageInfo();
        app.packageName = "dev.palmdeck";
        app.versionName = version;
        app.setLongVersionCode(code);
        app.signingInfo = new SigningInfo();
        ShadowSigningInfo signing = Shadow.extract(app.signingInfo);
        signing.setSignatures(new Signature[]{new Signature(signature)});
        return app;
    }

    @Test public void rejectWrongSignerPackageVersionOrRollback() throws Exception {
        UpdateRelease release = UpdateRelease.parse(RELEASE,"0.5.0");
        PackageInfo current = info("0.5.0",7,"0123"), good = info("0.10.0",8,"0123");
        assertTrue(release.compatible(current, good));
        assertFalse(release.compatible(current, null));
        assertFalse(release.compatible(current, info("0.10.0",8,"abcd")));
        assertFalse(release.compatible(current, info("0.9.0",8,"0123")));
        assertFalse(release.compatible(current, info("0.10.0",7,"0123")));
        good.packageName = "dev.other";
        assertFalse(release.compatible(current, good));
    }

    @Test @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(qualifiers = "w820dp-h390dp-land-xhdpi")
    public void automaticChecksAreOptInAndRespectIdleAndInterval() throws Exception {
        try (var controller = Robolectric.buildActivity(Activity.class).setup()) {
            Activity host = controller.get();
            SharedPreferences prefs = host.getSharedPreferences("updates",0);
            AtomicBoolean idle = new AtomicBoolean(true);
            Updates updates = new Updates(host,idle::get);
            updates.onIdle();
            assertFalse(prefs.contains("last"));
            updates.show();
            AlertDialog dialog = ShadowAlertDialog.getLatestAlertDialog();
            CheckBox auto = dialog.findViewById(android.R.id.checkbox);
            assertFalse(auto.isChecked());
            org.robolectric.shadows.ShadowLooper.idleMainLooper(60, java.util.concurrent.TimeUnit.MILLISECONDS);
            View root = dialog.getWindow().getDecorView();
            Bitmap bitmap = Bitmap.createBitmap(root.getWidth(),root.getHeight(),Bitmap.Config.ARGB_8888);
            root.draw(new Canvas(bitmap));
            try (FileOutputStream out = new FileOutputStream("updates.png")) {
                assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG, 100, out));
            }
            auto.performClick();
            assertTrue(prefs.getBoolean("auto",false));
            updates.close();
            Updates next = new Updates(host,idle::get);
            idle.set(false);
            next.onIdle();
            assertFalse(prefs.contains("last"));
            idle.set(true);
            long recent = System.currentTimeMillis() - 60000;
            prefs.edit().putLong("last",recent).apply();
            next.onIdle();
            assertEquals(recent,prefs.getLong("last",0));
            next.show();
            CheckBox saved = ShadowAlertDialog.getLatestAlertDialog().findViewById(android.R.id.checkbox);
            assertTrue(saved.isChecked());
            saved.performClick();
            assertFalse(prefs.getBoolean("auto",true));
            next.close();
        }
    }

    @Test public void cancelledPermissionDoesNotInstallAfterActivityRecreation() throws Exception {
        try (var controller = Robolectric.buildActivity(Activity.class).setup()) {
            Activity host = controller.get();
            shadowOf(host.getPackageManager()).setCanRequestPackageInstalls(false);
            Updates updates = new Updates(host, () -> true);
            updates.offer(UpdateRelease.parse(RELEASE,"0.5.0"));
            ShadowAlertDialog.getLatestAlertDialog().getButton(AlertDialog.BUTTON_POSITIVE).performClick();
            org.robolectric.shadows.ShadowLooper.idleMainLooper();
            Intent settings = shadowOf(host).getNextStartedActivity();
            assertEquals(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, settings.getAction());
            assertEquals("package:" + host.getPackageName(), settings.getDataString());
            updates.close();
            Updates next = new Updates(host, () -> true);
            next.onIdle();
            assertEquals("未允许安装，更新已取消", ShadowToast.getTextOfLatestToast());
            assertFalse(host.getSharedPreferences("updates",0).contains("pending"));
            assertNull(shadowOf(host).getNextStartedActivity());
            next.close();
        }
    }

    @Test public void expiredApprovalCannotStartDownload() {
        try (var controller = Robolectric.buildActivity(Activity.class).setup()) {
            Activity host = controller.get();
            shadowOf(host.getPackageManager()).setCanRequestPackageInstalls(true);
            SharedPreferences prefs = host.getSharedPreferences("updates",0);
            prefs.edit().putString("pending","0.10.0")
                    .putLong("requested",System.currentTimeMillis() - 16 * 60 * 1000L).apply();
            Updates updates = new Updates(host, () -> true);
            updates.onIdle();
            assertFalse(prefs.contains("pending"));
            assertFalse(prefs.contains("last"));
            updates.close();
        }
    }

    @Test public void onlyPendingUserActionCanOpenInstaller() {
        try (var controller = Robolectric.buildActivity(Activity.class).setup()) {
            Activity host = controller.get();
            UpdateInstaller receiver = new UpdateInstaller();
            Intent event = new Intent().putExtra(Intent.EXTRA_INTENT,new Intent("test.confirm"));
            receiver.onReceive(host, event.putExtra(PackageInstaller.EXTRA_STATUS,PackageInstaller.STATUS_FAILURE_ABORTED));
            assertNull(shadowOf(host).getNextStartedActivity());
            receiver.onReceive(host, event.putExtra(PackageInstaller.EXTRA_STATUS,PackageInstaller.STATUS_PENDING_USER_ACTION));
            Intent prompt = shadowOf(host).getNextStartedActivity();
            assertEquals("test.confirm",prompt.getAction());
            assertNotEquals(0,prompt.getFlags() & Intent.FLAG_ACTIVITY_NEW_TASK);
        }
    }
}
