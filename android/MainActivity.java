package local.suikouji.voice;

import android.Manifest;
import android.app.Activity;
import android.content.pm.PackageManager;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.webkit.*;
import android.widget.*;
import java.util.Arrays;

public final class MainActivity extends Activity {
    private static final String ORIGIN = BuildConfig.ORIGIN;
    static final String HOME = ORIGIN + "/voice-list/";
    private final AppUpdate update = new AppUpdate(this);
    private WebView page;
    private PermissionRequest pending;
    private Button retry;

    private boolean trusted(Uri uri) {
        return "https".equals(uri.getScheme()) && Uri.parse(ORIGIN).getHost().equals(uri.getHost())
                && (uri.getPort() == -1 || uri.getPort() == 443);
    }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        FrameLayout frame = new FrameLayout(this);
        frame.setBackgroundColor(Color.rgb(250,251,249));
        page = new WebView(this);
        frame.addView(page);
        retry = new Button(this);
        retry.setText("未连上清单，点此重试");
        retry.setVisibility(View.GONE);
        retry.setOnClickListener(v -> {
            retry.setVisibility(View.GONE);
            page.setVisibility(View.VISIBLE);
            page.loadUrl(HOME);
        });
        frame.addView(retry,new FrameLayout.LayoutParams(-2,-2,android.view.Gravity.CENTER));
        if (Build.VERSION.SDK_INT >= 30) {
            int light = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
            if (Build.VERSION.SDK_INT < 35) getWindow().setDecorFitsSystemWindows(false);
            getWindow().getInsetsController().setSystemBarsAppearance(light, light);
            frame.setOnApplyWindowInsetsListener((v, insets) -> {
                Insets i = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                v.setPadding(i.left,i.top,i.right,i.bottom);
                return WindowInsets.CONSUMED;
            });
        }
        setContentView(frame);
        WebSettings settings = page.getSettings();
        try {
            int version = getPackageManager().getPackageInfo(getPackageName(),0).versionCode;
            settings.setUserAgentString(settings.getUserAgentString()+" Suikouji/"+version);
        } catch (PackageManager.NameNotFoundException e) {
            throw new IllegalStateException(e);
        }
        if (Build.VERSION.SDK_INT >= 33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,this::handleBack);
        }
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        CookieManager.getInstance().setAcceptCookie(true);
        CookieManager.getInstance().setAcceptThirdPartyCookies(page,false);
        page.setWebViewClient(new WebViewClient() {
            private boolean saved;
            @Override public void onLoadResource(WebView view, String url) {
                if (!saved && url.equals(HOME+"api/tasks")) {
                    CookieManager cookies = CookieManager.getInstance();
                    String value = cookies.getCookie(HOME);
                    if (value != null && value.contains("voice_session=")) {
                        cookies.flush();
                        saved = true;
                    }
                }
            }
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                Uri url = request.getUrl();
                if (url.toString().equals(HOME+"update/check")) {
                    if (request.isForMainFrame() && request.hasGesture() && view.getUrl().startsWith(HOME))
                        update.check();
                    return true;
                }
                return !url.toString().startsWith(HOME);
            }
            @Override public void onReceivedError(WebView view, WebResourceRequest req, WebResourceError e) {
                if (req.isForMainFrame()) {
                    view.setVisibility(View.GONE);
                    retry.setVisibility(View.VISIBLE);
                }
            }
            @Override public void onPageFinished(WebView view, String url) {
                CookieManager.getInstance().flush();
                if (url.startsWith(HOME)) {
                    String brand = Build.MANUFACTURER, model = Build.MODEL;
                    if (!Build.UNKNOWN.equals(brand) && !model.regionMatches(true,0,brand,0,brand.length()))
                        model = brand+" "+model;
                    view.evaluateJavascript("window.voiceAndroidModel?.("+org.json.JSONObject.quote(model)+")",null);
                }
            }
        });
        page.setWebChromeClient(new WebChromeClient() {
            @Override public void onPermissionRequest(PermissionRequest r) {
                if (!trusted(r.getOrigin()) || !page.getUrl().startsWith(HOME)
                        || !Arrays.asList(r.getResources()).contains(PermissionRequest.RESOURCE_AUDIO_CAPTURE)) {
                    r.deny();
                    return;
                }
                if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                    r.grant(new String[]{PermissionRequest.RESOURCE_AUDIO_CAPTURE});
                } else {
                    pending = r;
                    requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},1);
                }
            }
            @Override public void onPermissionRequestCanceled(PermissionRequest r) {
                if (pending == r) pending = null;
            }
        });
        page.loadUrl(HOME);
    }

    @Override public void onRequestPermissionsResult(int id, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(id, permissions, results);
        if (id != 1 || pending == null) return;
        if (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED)
            pending.grant(new String[]{PermissionRequest.RESOURCE_AUDIO_CAPTURE});
        else pending.deny();
        pending = null;
    }

    private void handleBack() {
        page.evaluateJavascript("window.voiceBack?.()===true", value -> {
            if (!"true".equals(value)) moveTaskToBack(true);
        });
    }
    @Override public void onBackPressed() {handleBack();}

    @Override protected void onActivityResult(int id, int result, Intent data) {
        super.onActivityResult(id,result,data);
        if (id == AppUpdate.PERMISSION) update.afterPermission();
    }

    @Override protected void onPause() {
        update.pause();
        CookieManager.getInstance().flush();
        page.onPause();
        super.onPause();
    }
    @Override protected void onResume() {
        super.onResume();
        page.onResume();
        update.resume();
        page.evaluateJavascript("window.voiceRefresh?.()",null);
    }
    @Override protected void onDestroy() {
        update.close();
        page.destroy();
        super.onDestroy();
    }
}
