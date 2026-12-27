package dev.palmdeck;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.provider.Settings;
import android.view.WindowManager;
import android.widget.CheckBox;
import android.widget.FrameLayout;
import android.widget.Toast;
import java.io.File;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.BooleanSupplier;

final class Updates {
    private static final long DAY = 24 * 60 * 60 * 1000L;
    private final Activity host;
    private final SharedPreferences prefs;
    private final BooleanSupplier idle;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final String current;
    private boolean busy;
    private AlertDialog dialog;

    Updates(Activity host, BooleanSupplier idle) {
        this.host = host;
        this.idle = idle;
        prefs = host.getSharedPreferences("updates", Activity.MODE_PRIVATE);
        try {
            current = host.getPackageManager().getPackageInfo(host.getPackageName(), 0).versionName;
        } catch (PackageManager.NameNotFoundException impossible) { throw new IllegalStateException(impossible); }
    }

    private boolean available() {
        return !worker.isShutdown() && !host.isFinishing() && !host.isDestroyed() && idle.getAsBoolean();
    }

    private void tip(String text) {
        Toast.makeText(host, text, Toast.LENGTH_LONG).show();
    }

    private void display(AlertDialog.Builder builder) {
        dialog = builder.create();
        dialog.getWindow().addFlags(host.getWindow().getAttributes().flags & WindowManager.LayoutParams.FLAG_SECURE);
        dialog.show();
    }

    void show() {
        if (!available()) return;
        if (busy) { tip("正在检查或下载更新"); return; }
        CheckBox auto = new CheckBox(host);
        auto.setId(android.R.id.checkbox);
        auto.setText("每天自动检查一次");
        auto.setChecked(prefs.getBoolean("auto", false));
        auto.setOnCheckedChangeListener((button, enabled) -> prefs.edit().putBoolean("auto", enabled).apply());
        FrameLayout row = new FrameLayout(host);
        int margin = Math.round(17 * host.getResources().getDisplayMetrics().density);
        row.setPadding(margin, 0, margin, 0);
        row.addView(auto);
        display(new AlertDialog.Builder(host)
                .setTitle("PalmDeck " + current)
                .setMessage("未连接时向 GitHub 查询 Android 正式版。不会发送配对信息，下载和安装前会请你确认。")
                .setView(row)
                .setNegativeButton("关闭", null)
                .setPositiveButton("立即检查", (d, which) -> check(false, "")));
    }

    void onIdle() {
        if (!available() || busy || (dialog != null && dialog.isShowing())) return;
        long now = System.currentTimeMillis();
        String pending = prefs.getString("pending", "");
        if (!pending.isEmpty()) {
            // 允许安装未知应用后，系统可能重建 Activity。只恢复刚才确认过的版本。
            prefs.edit().remove("pending").apply();
            long age = now - prefs.getLong("requested", 0);
            if (age >= 0 && age < 15 * 60 * 1000L && UpdateRelease.newer(pending, current)) {
                if (host.getPackageManager().canRequestPackageInstalls()) check(false, pending);
                else tip("未允许安装，更新已取消");
            }
            return;
        }
        long last = prefs.getLong("last", 0);
        if (prefs.getBoolean("auto", false) && (last == 0 || now < last || now - last >= DAY))
            check(true, "");
    }

    private void check(boolean automatic, String approved) {
        if (busy || !available()) return;
        busy = true;
        prefs.edit().putLong("last", System.currentTimeMillis()).apply();
        if (!automatic) tip("正在检查 GitHub 正式版");
        worker.execute(() -> {
            try {
                UpdateRelease release = UpdateRelease.latest(current);
                host.runOnUiThread(() -> {
                    busy = false;
                    if (!available() || (automatic && !prefs.getBoolean("auto", false))) return;
                    if (release == null) {
                        if (!automatic) tip("当前已是最新 Android 版本");
                    } else if (release.version.equals(approved)) download(release);
                    else offer(release);
                });
            } catch (Exception error) {
                failed(automatic, "检查失败，请稍后重试或检查 GitHub 连接");
            }
        });
    }

    void offer(UpdateRelease release) {
        boolean allowed = host.getPackageManager().canRequestPackageInstalls();
        display(new AlertDialog.Builder(host)
                .setTitle("可更新至 " + release.version)
                .setMessage("从 GitHub 下载并校验安装包，覆盖安装保留配对。"
                        + (allowed ? "" : "请先允许 PalmDeck 安装应用，返回后将继续下载，仍需系统确认。"))
                .setNegativeButton("稍后", null)
                .setPositiveButton(allowed ? "下载并安装" : "去设置并继续", (d, which) -> {
                    if (!available()) return;
                    if (allowed) { download(release); return; }
                    prefs.edit().putString("pending", release.version)
                            .putLong("requested", System.currentTimeMillis()).apply();
                    try {
                        host.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:" + host.getPackageName())));
                    } catch (RuntimeException e) {
                        prefs.edit().remove("pending").apply();
                        tip("请在系统设置中允许 PalmDeck 安装应用后重试");
                    }
                }));
    }

    private void download(UpdateRelease release) {
        busy = true;
        tip("正在下载并校验更新");
        worker.execute(() -> {
            File file = null;
            try {
                file = File.createTempFile("update-", ".apk", host.getCacheDir());
                release.download(host, file);
                int id = UpdateInstaller.stage(host, file);
                host.runOnUiThread(() -> {
                    busy = false;
                    try {
                        if (available()) {
                            UpdateInstaller.confirm(host, id);
                            return;
                        }
                    } catch (Exception e) { tip("无法启动系统安装程序"); }
                    try { host.getPackageManager().getPackageInstaller().abandonSession(id); }
                    catch (RuntimeException ignored) { } // 系统可能已清理会话。
                });
            } catch (SecurityException error) {
                failed(false, "安装包校验未通过，请确认来源、签名和版本");
            } catch (Exception error) {
                failed(false, "更新失败，请检查网络和可用空间后重试");
            } finally {
                if (file != null) file.delete();
            }
        });
    }

    private void failed(boolean automatic, String error) {
        host.runOnUiThread(() -> {
            busy = false;
            if (!automatic && available()) tip(error);
        });
    }

    void close() {
        worker.shutdownNow();
        if (dialog != null) dialog.dismiss();
    }
}
