package space.aquanic.app;

import android.app.Activity;
import android.os.Bundle;
import android.os.Build;
import android.graphics.Color;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.webkit.WebSettings;
import android.content.SharedPreferences;
import android.util.Log;
import android.Manifest;
import android.content.pm.PackageManager;
import androidx.core.app.ActivityCompat;
import androidx.core.content.ContextCompat;

import androidx.core.view.WindowCompat;
import com.google.firebase.messaging.FirebaseMessaging;

import org.json.JSONObject;
import java.net.HttpURLConnection;
import java.net.URL;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public class MainActivity extends Activity {
    private WebView webView;
    private static final String HOME = "https://www.aquanic.space/";
    private static final String SUPABASE_URL = "https://pldwrbjolcytodqedrqc.supabase.co";
    private static final String SUPABASE_KEY = "sb_publishable_NvlCKo8LQFIi74V0FPgZ_Q_qT40YS77";
    private static final ExecutorService network = Executors.newSingleThreadExecutor();
    private static final int APP_PERMISSION_REQUEST = 4102;

    public class AquanicBridge {
        @JavascriptInterface
        public void saveSession(String accessToken, String userId) {
            if (accessToken == null || accessToken.isEmpty() || userId == null || userId.isEmpty()) return;
            getSharedPreferences("aquanic_delivery", MODE_PRIVATE).edit()
                .putString("access_token", accessToken).putString("user_id", userId).apply();
            registerCurrentToken(accessToken);
        }
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        WindowCompat.setDecorFitsSystemWindows(getWindow(), true);
        getWindow().setStatusBarColor(Color.rgb(0, 126, 167));
        getWindow().setNavigationBarColor(Color.rgb(7, 30, 45));
        getWindow().getDecorView().setSystemUiVisibility(0);
        webView = new WebView(this);
        webView.setBackgroundColor(Color.WHITE);
        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setDatabaseEnabled(true);
        settings.setLoadWithOverviewMode(true);
        settings.setUseWideViewPort(true);
        settings.setMediaPlaybackRequiresUserGesture(true);
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(false);
        settings.setJavaScriptCanOpenWindowsAutomatically(false);
        webView.addJavascriptInterface(new AquanicBridge(), "AquanicNative");
        webView.setWebChromeClient(new WebChromeClient());
        webView.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                return false;
            }
            @Override
            public void onPageFinished(WebView view, String url) {
                super.onPageFinished(view, url);
                captureSupabaseSession();
            }
        });
        setContentView(webView);
        requestAppPermissions();
        if (savedInstanceState == null) webView.loadUrl(getLaunchUrl(getIntent()));
        else { webView.restoreState(savedInstanceState); captureSupabaseSession(); }
        FirebaseMessaging.getInstance().getToken().addOnCompleteListener(task -> {
            if (task.isSuccessful() && task.getResult() != null) {
                getSharedPreferences("aquanic_delivery", MODE_PRIVATE).edit()
                    .putString("fcm_token", task.getResult()).apply();
                SharedPreferences p = getSharedPreferences("aquanic_delivery", MODE_PRIVATE);
                registerToken(p.getString("access_token", ""), task.getResult());
            } else if (!task.isSuccessful()) Log.w("AquanicFCM", "Unable to get FCM token", task.getException());
        });
    }

    private void requestAppPermissions() {
        java.util.ArrayList<String> needed = new java.util.ArrayList<>();
        if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) needed.add(Manifest.permission.POST_NOTIFICATIONS);
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) needed.add(Manifest.permission.ACCESS_COARSE_LOCATION);
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) needed.add(Manifest.permission.ACCESS_FINE_LOCATION);
        if (!needed.isEmpty()) ActivityCompat.requestPermissions(this, needed.toArray(new String[0]), APP_PERMISSION_REQUEST);
    }

    private void captureSupabaseSession() {
        if (webView == null) return;
        String js = "(function(){try{" +
            "var s=localStorage.getItem('sb-pldwrbjolcytodqedrqc-auth-token');" +
            "if(!s)return;var j=JSON.parse(s);if(j.access_token&&j.user&&j.user.id&&window.AquanicNative)" +
            "window.AquanicNative.saveSession(j.access_token,j.user.id);" +
            "}catch(e){}})();";
        webView.evaluateJavascript(js, null);
    }

    private void registerCurrentToken(String accessToken) {
        SharedPreferences p = getSharedPreferences("aquanic_delivery", MODE_PRIVATE);
        registerToken(accessToken, p.getString("fcm_token", ""));
    }

    private void registerToken(String accessToken, String fcmToken) {
        if (accessToken == null || accessToken.isEmpty() || fcmToken == null || fcmToken.isEmpty()) return;
        network.execute(() -> {
            HttpURLConnection c = null;
            try {
                URL url = new URL(SUPABASE_URL + "/functions/v1/delivery-push");
                c = (HttpURLConnection) url.openConnection();
                c.setRequestMethod("POST");
                c.setConnectTimeout(15000);
                c.setReadTimeout(15000);
                c.setDoOutput(true);
                c.setRequestProperty("Content-Type", "application/json");
                c.setRequestProperty("Authorization", "Bearer " + accessToken);
                c.setRequestProperty("apikey", SUPABASE_KEY);
                JSONObject body = new JSONObject();
                body.put("action", "register-token");
                body.put("fcm_token", fcmToken);
                body.put("device_label", android.os.Build.MANUFACTURER + " " + android.os.Build.MODEL);
                byte[] bytes = body.toString().getBytes(StandardCharsets.UTF_8);
                try (OutputStream out = c.getOutputStream()) { out.write(bytes); }
                int code = c.getResponseCode();
                java.io.InputStream stream = code >= 200 && code < 400 ? c.getInputStream() : c.getErrorStream();
                StringBuilder responseBody = new StringBuilder();
                if (stream != null) { try (java.io.BufferedReader reader = new java.io.BufferedReader(new java.io.InputStreamReader(stream, StandardCharsets.UTF_8))) { String line; while ((line = reader.readLine()) != null) responseBody.append(line); } }
                Log.i("AquanicFCM", "Token registration HTTP " + code + " response=" + responseBody);
            } catch (Exception e) {
                Log.e("AquanicFCM", "Token registration failed", e);
            } finally { if (c != null) c.disconnect(); }
        });
    }

    @Override
    public void onBackPressed() {
        if (webView != null && webView.canGoBack()) webView.goBack();
        else super.onBackPressed();
    }

    @Override
    protected void onSaveInstanceState(Bundle outState) {
        super.onSaveInstanceState(outState);
        if (webView != null) webView.saveState(outState);
    }

    @Override
    protected void onDestroy() {
        if (webView != null) {
            webView.stopLoading();
            webView.destroy();
            webView = null;
        }
        super.onDestroy();
    }
}
