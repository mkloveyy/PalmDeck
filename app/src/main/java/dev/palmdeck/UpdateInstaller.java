package dev.palmdeck;

import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInstaller;
import android.os.Build;
import android.widget.Toast;
import java.io.*;

public final class UpdateInstaller extends BroadcastReceiver {
    // 已验签的 APK 只从应用私有缓存写入安装会话，不对其它应用提供文件访问。
    static int stage(Context context, File apk) throws IOException {
        PackageInstaller installer = context.getPackageManager().getPackageInstaller();
        PackageInstaller.SessionParams params = new PackageInstaller.SessionParams(
                PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        params.setAppPackageName(context.getPackageName());
        params.setSize(apk.length());
        if (Build.VERSION.SDK_INT >= 31)
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED);
        int id = installer.createSession(params);
        try (PackageInstaller.Session session = installer.openSession(id);
             InputStream source = new FileInputStream(apk);
             OutputStream copy = session.openWrite("base.apk", 0, apk.length())) {
            byte[] buffer = new byte[16384];
            for (int n; (n = source.read(buffer)) != -1; ) copy.write(buffer, 0, n);
            session.fsync(copy);
            return id;
        } catch (IOException | RuntimeException e) {
            installer.abandonSession(id);
            throw e;
        }
    }

    static void confirm(Context context, int id) throws IOException {
        // Android 15 要求可变回调以填充安装状态。明确指向本应用不导出的接收器。
        Intent callback = new Intent(context, UpdateInstaller.class);
        int flags = Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0;
        PendingIntent pending = PendingIntent.getBroadcast(context, id, callback, flags);
        try (PackageInstaller.Session session = context.getPackageManager().getPackageInstaller().openSession(id)) {
            session.commit(pending.getIntentSender());
        }
    }

    @Override public void onReceive(Context context, Intent result) {
        int status = result.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
        if (status == PackageInstaller.STATUS_SUCCESS || status == PackageInstaller.STATUS_FAILURE_ABORTED) return;
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            Intent confirm = result.getParcelableExtra(Intent.EXTRA_INTENT);
            if (confirm != null) {
                try {
                    context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                    return;
                } catch (RuntimeException ignored) { }
            }
        }
        Toast.makeText(context, "系统未能安装更新，当前版本仍可使用", Toast.LENGTH_LONG).show();
    }
}
