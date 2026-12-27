package dev.palmdeck;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import java.io.*;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.DigestOutputStream;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.net.ssl.HttpsURLConnection;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

final class UpdateRelease {
    private static final String REPO = "mkloveyy/PalmDeck";
    private static final String API = "https://api.github.com/repos/" + REPO + "/releases/latest";
    private static final String VERSION = "[0-9]{1,6}\\.[0-9]{1,6}\\.[0-9]{1,6}";
    private static final Pattern APK = Pattern.compile("PalmDeck-(" + VERSION + ")\\.apk");
    private static final int MAX_APK = 32 * 1024 * 1024;
    final String version;
    private final String base, name;
    private final long size;

    private UpdateRelease(String tag, String version, long size) {
        this.version = version;
        this.size = size;
        name = "PalmDeck-" + version + ".apk";
        base = "https://github.com/" + REPO + "/releases/download/" + tag + "/";
    }

    static UpdateRelease latest(String installed) throws Exception {
        return parse(text(API), installed);
    }

    // Mac 单独发版时可能附带旧 APK，以文件名而非 Git 标签判断手机是否需要升级。
    static UpdateRelease parse(String response, String installed) throws JSONException, IOException {
        JSONObject json = new JSONObject(response);
        String tag = json.getString("tag_name");
        if (json.getBoolean("draft") || json.getBoolean("prerelease") || !tag.matches("v" + VERSION))
            return null;
        JSONArray assets = json.getJSONArray("assets");
        UpdateRelease result = null;
        boolean checksums = false;
        for (int i = 0; i < assets.length(); i++) {
            JSONObject asset = assets.getJSONObject(i);
            String name = asset.getString("name");
            if ("SHA256SUMS".equals(name)) checksums = true;
            Matcher match = APK.matcher(name);
            if (!match.matches() || !newer(match.group(1), installed)) continue;
            long size = asset.getLong("size");
            if (result != null || size < 1 || size > MAX_APK || newer(match.group(1), tag.substring(1)))
                throw new IOException();
            result = new UpdateRelease(tag, match.group(1), size);
        }
        if (result != null && !checksums) throw new IOException();
        return result;
    }

    static boolean newer(String version, String installed) {
        if (installed == null || !installed.matches(VERSION) || !version.matches(VERSION)) return false;
        String[] a = version.split("\\."), b = installed.split("\\.");
        for (int i = 0; i < 3; i++) {
            int delta = Integer.parseInt(a[i]) - Integer.parseInt(b[i]);
            if (delta != 0) return delta > 0;
        }
        return false;
    }

    static boolean validRedirect(URL url) {
        String host = url.getHost();
        return url.getProtocol().equals("https") && url.getUserInfo() == null &&
                (url.getPort() == -1 || url.getPort() == 443) &&
                (host.equals("release-assets.githubusercontent.com") ||
                 host.equals("objects.githubusercontent.com") || host.equals("github-releases.githubusercontent.com"));
    }

    private static String text(String url) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        fetch(url, out, 256 * 1024);
        return out.toString(StandardCharsets.UTF_8.name());
    }

    private static long fetch(String address, OutputStream out, long limit) throws IOException {
        URL url = new URL(address);
        for (int i = 0; i < 4; i++) {
            HttpsURLConnection con = (HttpsURLConnection)url.openConnection();
            try {
                con.setInstanceFollowRedirects(false);
                con.setUseCaches(false);
                con.setConnectTimeout(8000);
                con.setReadTimeout(12000);
                con.setRequestProperty("User-Agent", "PalmDeck-Android");
                int response = con.getResponseCode();
                if (response >= 300 && response < 400 && !API.equals(address)) {
                    url = new URL(url, con.getHeaderField("Location"));
                    if (!validRedirect(url)) throw new IOException();
                    continue;
                }
                if (response != 200 || con.getContentLengthLong() > limit) throw new IOException();
                try (InputStream in = con.getInputStream()) {
                    long size = 0;
                    byte[] buffer = new byte[16384];
                    for (int n; (n = in.read(buffer)) != -1; ) {
                        size += n;
                        if (size > limit || Thread.currentThread().isInterrupted()) throw new IOException();
                        out.write(buffer, 0, n);
                    }
                    return size;
                }
            } finally { con.disconnect(); }
        }
        throw new IOException();
    }

    boolean matches(String sums, byte[] digest) {
        Matcher m = Pattern.compile("(?m)^([a-fA-F0-9]{64})[ \\t]+\\*?" + Pattern.quote(name) + "$").matcher(sums);
        if (digest.length != 32 || !m.find()) return false;
        String hex = m.group(1);
        if (m.find()) return false;
        for (int i = 0; i < 32; i++)
            if (Integer.parseInt(hex.substring(i * 2, i * 2 + 2), 16) != (digest[i] & 255)) return false;
        return true;
    }

    boolean compatible(PackageInfo current, PackageInfo next) {
        if (next == null || !current.packageName.equals(next.packageName) || !version.equals(next.versionName)
                || !newer(version, current.versionName) || next.getLongVersionCode() <= current.getLongVersionCode()
                || current.signingInfo == null || next.signingInfo == null) return false;
        Signature[] signers = current.signingInfo.getApkContentsSigners();
        return signers != null && signers.length == 1 && signers[0] != null &&
                Arrays.equals(signers, next.signingInfo.getApkContentsSigners());
    }

    void download(Context context, File file) throws Exception {
        String sums = text(base + "SHA256SUMS");
        MessageDigest hash = MessageDigest.getInstance("SHA-256");
        try (OutputStream out = new DigestOutputStream(new FileOutputStream(file), hash)) {
            if (fetch(base + name, out, size) != size || !matches(sums, hash.digest()))
                throw new SecurityException();
        }
        PackageManager pm = context.getPackageManager();
        int flags = PackageManager.GET_SIGNING_CERTIFICATES;
        if (!compatible(pm.getPackageInfo(context.getPackageName(), flags),
                pm.getPackageArchiveInfo(file.getPath(), flags))) throw new SecurityException();
    }
}
