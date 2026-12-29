package dev.palmdeck;

import android.app.AlertDialog;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.view.View;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.ListView;
import android.widget.TextView;
import java.io.FileOutputStream;
import java.util.ArrayList;
import java.util.concurrent.TimeUnit;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.Shadows;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;
import org.robolectric.shadows.ShadowAlertDialog;
import org.robolectric.shadows.ShadowLooper;
import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, qualifiers = "w390dp-h820dp-port-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class MacProfilesTest {
    private static final String HOME = "100.100.10.1", OFFICE = "100.100.10.3";
    private static final String PHONE = "100.100.10.2", OTHER = "100.100.10.4";
    private final SharedPreferences prefs = RuntimeEnvironment.getApplication().getSharedPreferences("MainActivity", 0);

    @Test public void migrateOldPairWhenAnotherAddressWasLastUsed() {
        prefs.edit().putString("macIP", OFFICE).putString("phoneIP", PHONE)
                .putBoolean("paired", true).putString("pairedMac", HOME).apply();
        MacProfiles profiles = new MacProfiles(prefs);
        assertFalse(profiles.trusted(OFFICE));
        assertTrue(profiles.trusted(HOME));
        profiles.save(OFFICE, OTHER);
        assertFalse(prefs.getBoolean("paired", false));
        profiles.remember(OFFICE);
        profiles = new MacProfiles(prefs);
        assertTrue(profiles.trusted(OFFICE));
        assertTrue(profiles.trusted(HOME));
        profiles.save(HOME, PHONE);
        assertEquals(HOME, prefs.getString("pairedMac", ""));
    }

    @Test public void oldUnboundPairingIsNotOfferedToEveryNewAddress() {
        prefs.edit().putBoolean("paired", true).apply();
        MacProfiles profiles = new MacProfiles(prefs);
        profiles.save(HOME, PHONE);
        assertTrue(profiles.trusted(HOME));
        assertFalse(prefs.contains("pairedMac"));
        profiles.save(OFFICE, PHONE);
        profiles = new MacProfiles(prefs);
        assertFalse(profiles.trusted(OFFICE));
        profiles.save(HOME, PHONE);
        assertTrue(profiles.trusted(HOME));
        profiles.remember(HOME);
        assertEquals(HOME, prefs.getString("pairedMac", ""));
    }

    private AlertDialog dialog() {
        ShadowLooper.idleMainLooper(80, TimeUnit.MILLISECONDS);
        AlertDialog dialog = ShadowAlertDialog.getLatestAlertDialog();
        assertTrue(dialog.isShowing());
        boolean secure = (dialog.getWindow().getAttributes().flags & WindowManager.LayoutParams.FLAG_SECURE) != 0;
        assertEquals(!prefs.getBoolean("allowScreenshots", false), secure);
        return dialog;
    }

    private void choose(int index) {
        ListView list = dialog().getListView();
        assertTrue(list.performItemClick(list.getChildAt(index), index, list.getItemIdAtPosition(index)));
    }

    private void button(int which) {
        assertTrue(dialog().getButton(which).performClick());
        ShadowLooper.idleMainLooper(32, TimeUnit.MILLISECONDS);
    }

    private View visible(MainActivity activity, String text) {
        ArrayList<View> matches = new ArrayList<>();
        activity.getWindow().getDecorView().findViewsWithText(matches, text, View.FIND_VIEWS_WITH_TEXT);
        return matches.stream().filter(View::isShown).findFirst().orElseThrow(() -> new AssertionError(text));
    }

    @Test public void selectRenameAndRemoveOnlyOnThisPhone() throws Exception {
        MacProfiles profiles = new MacProfiles(prefs);
        profiles.save(HOME, PHONE);
        profiles.remember(HOME);
        profiles.save(OFFICE, OTHER);
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity = controller.get();
            Runnable open = () -> assertTrue(visible(activity,"我的 Mac").performClick());
            open.run();
            button(AlertDialog.BUTTON_POSITIVE);
            choose(1);
            ((EditText)Shadows.shadowOf(dialog()).getView()).setText("家里的 Mac");
            button(AlertDialog.BUTTON_POSITIVE);
            assertEquals("家里的 Mac · " + HOME, profiles.label(HOME));
            open.run();
            assertEquals(2, dialog().getListView().getCount());
            View row = dialog().getListView().getChildAt(1);
            assertEquals("家里的 Mac", ((TextView)row.findViewById(android.R.id.text1)).getText());
            View root = dialog().getWindow().getDecorView();
            Bitmap bmp = Bitmap.createBitmap(root.getWidth(),root.getHeight(),Bitmap.Config.ARGB_8888);
            root.draw(new Canvas(bmp));
            try (FileOutputStream out = new FileOutputStream("mac-profiles.png")) {
                assertTrue(bmp.compress(Bitmap.CompressFormat.PNG, 100, out));
            }
            choose(1);
            assertEquals(HOME, prefs.getString("macIP", ""));
            assertEquals(PHONE, prefs.getString("phoneIP", ""));
            visible(activity,"家里的 Mac · " + HOME);
            visible(activity,"改用配对码");
            open.run();
            button(AlertDialog.BUTTON_POSITIVE);
            choose(0);
            button(AlertDialog.BUTTON_NEUTRAL);
            button(AlertDialog.BUTTON_POSITIVE);
            assertFalse(prefs.contains("macIP"));
            assertFalse(new MacProfiles(prefs).trusted(HOME));
            visible(activity,"保存地址");
            prefs.edit().putBoolean("allowScreenshots", true).apply();
            open.run();
            assertEquals(1, dialog().getListView().getCount());
            choose(0);
            assertEquals(OFFICE, prefs.getString("macIP", ""));
            assertEquals(OTHER, prefs.getString("phoneIP", ""));
            assertFalse(profiles.trusted(OFFICE));
            visible(activity,"记住这台手机");
            open.run();
            button(AlertDialog.BUTTON_NEUTRAL);
            visible(activity,"设置 Tailscale 地址");
            assertEquals(OFFICE, prefs.getString("macIP", ""));
        }
    }
}
