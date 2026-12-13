package local.suikouji.voice;

import android.app.AlertDialog;
import android.app.PendingIntent;
import android.content.*;
import android.content.pm.*;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;
import android.webkit.CookieManager;
import android.widget.Toast;
import org.json.*;
import java.io.*;
import java.math.BigInteger;
import java.net.*;
import java.security.*;
import java.util.Arrays;
import java.util.UUID;

import static local.suikouji.voice.MainActivity.HOME;

final class AppUpdate {
    static final int PERMISSION = 18;
    private final MainActivity app;
    private AlertDialog dialog;
    private File verified;
    private boolean registered, resumed;
    private Runnable next;

    AppUpdate(MainActivity app) { this.app = app; }

    void check() {
        if (dialog != null) return;
        AlertDialog current = new AlertDialog.Builder(app)
            .setTitle("检查更新").setMessage("正在检查版本…")
            .setNegativeButton("取消", (d,which) -> close())
            .setOnCancelListener(d -> close()).show();
        dialog = current;
        String cookie = CookieManager.getInstance().getCookie(HOME);
        new Thread(() -> {
            try {
                JSONObject release = json("tasks",cookie).getJSONObject("android");
                int flags = Build.VERSION.SDK_INT >= 28 ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES;
                PackageManager pm = app.getPackageManager();
                PackageInfo installed = pm.getPackageInfo(app.getPackageName(),flags);
                if (release.getInt("code") <= installed.versionCode) {
                    finish(current,"已是最新版本 · 随口记 "+installed.versionName);
                    return;
                }
                String name = release.getString("name");
                app.runOnUiThread(() -> current.setMessage("正在下载随口记 "+name+"…"));
                String url = json("update",cookie).getString("url");
                if (!url.startsWith(HOME+"update/") || !url.endsWith("/suikouji.apk"))
                    throw new SecurityException();
                File apk = File.createTempFile("upgrade-", ".apk", app.getCacheDir());
                try {
                    MessageDigest sha = MessageDigest.getInstance("SHA-256");
                    try (InputStream in = new DigestInputStream(open(url,null,false),sha);
                         OutputStream out = new FileOutputStream(apk)) { copy(in,out); }
                    String hash = String.format("%064x",new BigInteger(1,sha.digest()));
                    if (!hash.equals(release.getString("sha256"))) throw new SecurityException();
                    PackageInfo found = pm.getPackageArchiveInfo(apk.getPath(),flags);
                    if (found == null || !found.packageName.equals(installed.packageName)
                            || found.versionCode != release.getInt("code")
                            || !Arrays.equals(signers(found),signers(installed))) throw new SecurityException();
                } catch (Exception e) {
                    apk.delete();
                    throw e;
                }
                app.runOnUiThread(() -> {
                    if (dialog != current) { apk.delete(); return; }
                    verified = apk;
                    whenActive(this::askToInstall);
                });
            } catch (SecurityException | NoSuchAlgorithmException | PackageManager.NameNotFoundException e) {
                finish(current,"更新包校验失败，已停止安装");
            } catch (IOException | JSONException e) {
                finish(current,"更新失败，请检查网络后再点「检查更新」");
            }
        }).start();
    }

    private static android.content.pm.Signature[] signers(PackageInfo info) {
        return Build.VERSION.SDK_INT >= 28 ? info.signingInfo.getApkContentsSigners() : info.signatures;
    }

    private static InputStream open(String url, String cookie, boolean post) throws IOException {
        HttpURLConnection c = (HttpURLConnection)new URL(url).openConnection();
        c.setConnectTimeout(10000);
        c.setReadTimeout(20000);
        c.setInstanceFollowRedirects(false);
        c.setUseCaches(false);
        if (cookie != null) c.setRequestProperty("Cookie",cookie);
        if (post) {
            c.setRequestMethod("POST");
            c.setRequestProperty("X-Voice-List","1");
        }
        if (c.getResponseCode() != 200) {
            c.disconnect();
            throw new IOException();
        }
        return c.getInputStream();
    }

    private static JSONObject json(String endpoint,String cookie) throws IOException,JSONException {
        try (InputStream in = open(HOME+"api/"+endpoint,cookie,endpoint.equals("update"))) {
            ByteArrayOutputStream data = new ByteArrayOutputStream();
            copy(in,data);
            return new JSONObject(data.toString("UTF-8"));
        }
    }

    private static void copy(InputStream in, OutputStream out) throws IOException {
        byte[] buf = new byte[16384];
        int n;
        while ((n=in.read(buf))!=-1) out.write(buf,0,n);
    }

    private void askToInstall() {
        if (app.getPackageManager().canRequestPackageInstalls()) { install(); return; }
        dialog.dismiss();
        dialog = new AlertDialog.Builder(app).setTitle("允许随口记安装更新")
            .setMessage("请为「随口记」打开“允许来自此来源的应用”。返回后，系统会让你确认本次更新。")
            .setNegativeButton("取消",(d,which) -> close()).setOnCancelListener(d -> close())
            .setPositiveButton("去设置",(d,which) -> {
                Intent settings = new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:"+app.getPackageName()));
                try { app.startActivityForResult(settings,PERMISSION); }
                catch (ActivityNotFoundException e) { finish(dialog,"请在系统设置中允许随口记安装应用"); }
            }).show();
    }

    void afterPermission() {
        if (verified == null) return;
        if (app.getPackageManager().canRequestPackageInstalls()) whenActive(this::install);
        else finish(dialog,"未授权安装，仍使用当前版本");
    }

    private void install() {
        CookieManager.getInstance().flush();
        dialog.dismiss();
        dialog = new AlertDialog.Builder(app).setTitle("更新随口记")
            .setMessage("正在打开系统安装确认…").setCancelable(false).show();
        PackageInstaller installer = app.getPackageManager().getPackageInstaller();
        PackageInstaller.SessionParams params = new PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        params.setAppPackageName(app.getPackageName());
        if (Build.VERSION.SDK_INT >= 31)
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED);
        String action = app.getPackageName()+".UPDATE."+UUID.randomUUID();
        IntentFilter filter = new IntentFilter(action);
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(result,filter,Context.RECEIVER_NOT_EXPORTED);
        else app.registerReceiver(result,filter);
        registered = true;
        Intent callback = new Intent(action).setPackage(app.getPackageName());
        PendingIntent status = PendingIntent.getBroadcast(app,0,callback,
            Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0);
        File apk = verified;
        AlertDialog current = dialog;
        new Thread(() -> {
            int id = -1;
            try {
                id = installer.createSession(params);
                try (PackageInstaller.Session session = installer.openSession(id)) {
                    try (InputStream in = new FileInputStream(apk);
                         OutputStream out = session.openWrite("base.apk",0,apk.length())) {
                        copy(in,out);
                        session.fsync(out);
                    }
                    session.commit(status.getIntentSender());
                }
            } catch (IOException | SecurityException | IllegalArgumentException e) {
                if (id >= 0) installer.abandonSession(id);
                finish(current,"系统未能安装更新，请重试");
            } finally { apk.delete(); }
        }).start();
    }

    private final BroadcastReceiver result = new BroadcastReceiver() {
        @Override public void onReceive(Context context,Intent status) {
            int code = status.getIntExtra(PackageInstaller.EXTRA_STATUS,PackageInstaller.STATUS_FAILURE);
            if (code == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                Intent confirm = status.getParcelableExtra(Intent.EXTRA_INTENT);
                whenActive(() -> {
                    dialog.hide();
                    app.startActivity(confirm);
                });
            } else if (code == PackageInstaller.STATUS_SUCCESS) finish(dialog,"更新成功");
            else if (code == PackageInstaller.STATUS_FAILURE_ABORTED) finish(dialog,"已取消更新");
            else finish(dialog,"安装未完成，请重新检查更新");
        }
    };

    private void whenActive(Runnable step) {
        if (resumed) step.run();
        else next = step;
    }
    void pause() { resumed = false; }
    void resume() {
        resumed = true;
        if (next != null) { Runnable step = next; next = null; step.run(); }
    }
    private void finish(AlertDialog current, String message) {
        app.runOnUiThread(() -> {
            if (dialog != current) return;
            close();
            Toast.makeText(app,message,Toast.LENGTH_LONG).show();
        });
    }
    void close() {
        next = null;
        if (registered) { app.unregisterReceiver(result); registered = false; }
        if (dialog != null) { dialog.dismiss(); dialog = null; }
        if (verified != null) { verified.delete(); verified = null; }
    }
}
