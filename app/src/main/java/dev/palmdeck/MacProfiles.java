package dev.palmdeck;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.SharedPreferences;
import android.text.InputFilter;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.ArrayAdapter;
import android.widget.EditText;
import android.widget.TextView;
import java.util.ArrayList;
import java.util.Collections;

/** 地址是本机记录的索引；是否允许免码连接仍由对应的 Mac 验证。 */
final class MacProfiles {
    private static final String PHONE = "phone.", NAME = "name.", PAIRED = "paired.";
    private final SharedPreferences prefs;

    MacProfiles(SharedPreferences prefs) {
        this.prefs = prefs;
        String mac = prefs.getString("macIP", ""), phone = prefs.getString("phoneIP", "");
        if (prefs.contains(PHONE + mac)) return;
        SharedPreferences.Editor edit = prefs.edit();
        if (valid(mac, phone)) edit.putString(PHONE + mac, phone);
        if (prefs.getBoolean("paired", false)) {
            // 旧版修改地址后，最后配对的 Mac 可能与当前地址不同。
            String paired = prefs.getString("pairedMac", null);
            if (paired == null) edit.putString("legacyMac", mac);
            else if (valid(paired, phone))
                edit.putString(PHONE + paired, phone).putBoolean(PAIRED + paired, true);
        }
        edit.apply();
    }

    private boolean valid(String mac, String phone) {
        return Link.validAddress(mac) && Link.validAddress(phone) && !mac.equals(phone);
    }

    boolean trusted(String mac) {
        return prefs.getBoolean(PAIRED + mac, false) || mac.equals(prefs.getString("legacyMac", null));
    }

    void save(String mac, String phone) {
        if (!valid(mac, phone)) throw new IllegalArgumentException("地址无效");
        SharedPreferences.Editor edit = prefs.edit().putString(PHONE + mac, phone)
                .putString("macIP", mac).putString("phoneIP", phone);
        // 0.2 只保存了 paired。仅允许第一个填写的地址尝试旧密钥，成功后再确认配对。
        boolean pending = "".equals(prefs.getString("legacyMac", null));
        if (pending) edit.putString("legacyMac", mac);
        edit.putBoolean("paired", pending || trusted(mac));
        if (prefs.getBoolean(PAIRED + mac, false)) edit.putString("pairedMac", mac);
        else edit.remove("pairedMac");
        edit.apply();
    }

    void remember(String mac) {
        SharedPreferences.Editor edit = prefs.edit().putBoolean(PAIRED + mac, true)
                .putBoolean("paired", true).putString("pairedMac", mac);
        if (mac.equals(prefs.getString("legacyMac", null))) edit.remove("legacyMac");
        edit.apply();
    }

    String label(String mac) {
        String name = prefs.getString(NAME + mac, "");
        return name.isEmpty() ? mac : name + " · " + mac;
    }

    private void remove(String mac) {
        SharedPreferences.Editor edit = prefs.edit().remove(PHONE + mac).remove(NAME + mac).remove(PAIRED + mac);
        if (mac.equals(prefs.getString("legacyMac", null))) edit.remove("legacyMac");
        boolean current = mac.equals(prefs.getString("macIP", ""));
        if (current) edit.remove("macIP");
        if (current || mac.equals(prefs.getString("pairedMac", null))) edit.remove("pairedMac").remove("paired");
        edit.apply();
    }

    private void display(AlertDialog.Builder builder) {
        AlertDialog dialog = builder.create();
        if (!prefs.getBoolean("allowScreenshots", false))
            dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        dialog.show();
        TextView add = dialog.getButton(AlertDialog.BUTTON_NEUTRAL);
        if (add != null) add.setAllCaps(false);
    }

    void show(Activity activity, Runnable changed, Runnable add) {
        ArrayList<String> macs = new ArrayList<>();
        for (String key : prefs.getAll().keySet())
            if (key.startsWith(PHONE)) macs.add(key.substring(PHONE.length()));
        if (macs.isEmpty()) { add.run(); return; }
        Collections.sort(macs);
        String current = prefs.getString("macIP", "");
        if (macs.remove(current)) macs.add(0, current);
        ArrayAdapter<String> list = new ArrayAdapter<String>(activity, android.R.layout.simple_list_item_2,
                android.R.id.text1, macs) {
            @Override public View getView(int index, View recycled, ViewGroup parent) {
                View row = super.getView(index, recycled, parent);
                String mac = getItem(index);
                TextView title = row.findViewById(android.R.id.text1);
                TextView detail = row.findViewById(android.R.id.text2);
                title.setText(prefs.getString(NAME + mac, "Mac") + (mac.equals(current) ? "  ·  当前" : ""));
                title.setTextColor(mac.equals(current) ? 0xff78f4ce : 0xfff1f9f8);
                detail.setText(mac + (trusted(mac) ? "  ·  免码连接" : "  ·  需要配对码"));
                return row;
            }
        };
        display(new AlertDialog.Builder(activity).setTitle("我的 Mac")
                .setAdapter(list, (d, i) -> {
                    String mac = macs.get(i);
                    save(mac, prefs.getString(PHONE + mac, ""));
                    changed.run();
                })
                .setNeutralButton("添加 Mac", (d, i) -> add.run())
                .setNegativeButton("关闭", null)
                .setPositiveButton("管理", (d, i) -> display(new AlertDialog.Builder(activity)
                        .setTitle("选择要管理的 Mac").setNegativeButton("取消", null)
                        .setAdapter(list, (dialog, index) -> manage(activity, macs.get(index), changed)))));
    }

    private void manage(Activity activity, String mac, Runnable changed) {
        EditText name = new EditText(activity);
        name.setHint("Mac 名称");
        name.setSingleLine();
        name.setFilters(new InputFilter[]{new InputFilter.LengthFilter(16)});
        name.setText(prefs.getString(NAME + mac, ""));
        name.selectAll();
        display(new AlertDialog.Builder(activity).setTitle("管理 Mac").setMessage(mac).setView(name)
                .setPositiveButton("保存", (d, i) -> {
                    String value = name.getText().toString().trim();
                    prefs.edit().putString(NAME + mac, value.isEmpty() ? null : value).apply();
                    changed.run();
                })
                .setNegativeButton("取消", null)
                .setNeutralButton("移除", (d, i) -> display(new AlertDialog.Builder(activity)
                        .setTitle("从手机移除这台 Mac？")
                        .setMessage(label(mac) + "\n仅删除本机记录。如需撤销授权，请在 Mac 上取消授权。")
                        .setNegativeButton("取消", null)
                        .setPositiveButton("移除", (dialog, index) -> { remove(mac); changed.run(); }))));
    }
}
