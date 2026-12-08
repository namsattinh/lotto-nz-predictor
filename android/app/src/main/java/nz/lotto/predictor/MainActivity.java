package nz.lotto.predictor;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.net.Uri;
import android.os.Bundle;
import android.text.InputType;
import android.view.Gravity;
import android.view.ViewGroup;
import android.webkit.JavascriptInterface;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;

/** Hien thi website cua server Lotto NZ. Moi tinh toan deu nam tren server. */
public class MainActivity extends Activity {
    private static final String PREFS = "lotto", KEY_URL = "server_url";
    private WebView web;
    private SharedPreferences prefs;

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        prefs = getSharedPreferences(PREFS, MODE_PRIVATE);
        getWindow().setStatusBarColor(Color.parseColor("#0F1720"));

        web = new WebView(this);
        web.setBackgroundColor(Color.parseColor("#0F1720"));
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setCacheMode(WebSettings.LOAD_DEFAULT);
        // Trang web bao lai ngon ngu nguoi dung chon (nut VI/EN tren trang)
        web.addJavascriptInterface(new Object() {
            @JavascriptInterface
            public void saveLang(String l) {
                if ("vi".equals(l) || "en".equals(l)) prefs.edit().putString("lang", l).apply();
            }
        }, "AndroidApp");
        web.setWebViewClient(new WebViewClient() {
            @Override
            public void onPageFinished(WebView v, String url) {
                // dong bo ngon ngu da chon trong app vao trang web
                v.evaluateJavascript("window.setLang && setLang('" + prefs.getString("lang", "vi") + "')", null);
            }

            @Override
            public void onReceivedError(WebView v, WebResourceRequest req, WebResourceError err) {
                if (req.isForMainFrame()) showError(String.valueOf(err.getDescription()));
            }
        });

        // Nut nho goc duoi: tai lai / doi dia chi server
        Button settings = new Button(this);
        settings.setText("⚙");
        settings.setTextSize(18);
        settings.setAlpha(0.7f);
        settings.setOnClickListener(v -> showMenu());
        FrameLayout root = new FrameLayout(this);
        root.addView(web, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(140, 140, Gravity.BOTTOM | Gravity.END);
        lp.setMargins(0, 0, 24, 24);
        root.addView(settings, lp);
        setContentView(root);

        String url = getServerUrl();
        if (url.isEmpty()) askServerUrl(); else web.loadUrl(url);
    }

    private String getServerUrl() {
        return prefs.getString(KEY_URL, BuildConfig.SERVER_URL).trim();
    }

    private boolean en() { return "en".equals(prefs.getString("lang", "vi")); }

    private void showMenu() {
        String[] items = en()
            ? new String[]{"Reload", "Language: Tiếng Việt", "About", "Change server address"}
            : new String[]{"Tải lại", "Ngôn ngữ: English", "Giới thiệu", "Đổi địa chỉ server"};
        new AlertDialog.Builder(this).setItems(items, (d, which) -> {
            if (which == 0) reload();
            else if (which == 1) {
                String l = en() ? "vi" : "en";
                prefs.edit().putString("lang", l).apply();
                web.evaluateJavascript("window.setLang && setLang('" + l + "')", null);
            } else if (which == 2) web.evaluateJavascript("window.toggleAbout && toggleAbout(true)", null);
            else askServerUrl();
        }).show();
    }

    private void reload() {
        String url = getServerUrl();
        if (url.isEmpty()) askServerUrl(); else web.loadUrl(url);
    }

    private void askServerUrl() {
        EditText input = new EditText(this);
        input.setInputType(InputType.TYPE_TEXT_VARIATION_URI);
        input.setHint(BuildConfig.SERVER_URL);
        input.setText(getServerUrl());
        LinearLayout box = new LinearLayout(this);
        box.setPadding(48, 16, 48, 0);
        box.addView(input, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        new AlertDialog.Builder(this)
            .setTitle(en() ? "Server address (Oracle VM)" : "Địa chỉ server (Oracle VM)")
            .setView(box)
            .setCancelable(!getServerUrl().isEmpty())
            .setNegativeButton(en() ? "Default" : "Mặc định", (d, w) -> {
                prefs.edit().remove(KEY_URL).apply();
                reload();
            })
            .setPositiveButton(en() ? "Save" : "Lưu", (d, w) -> {
                String u = input.getText().toString().trim();
                if (!u.isEmpty() && !u.startsWith("http")) u = "http://" + u;
                while (u.endsWith("/") && u.length() > 8) u = u.substring(0, u.length() - 1);
                prefs.edit().putString(KEY_URL, u).apply();
                web.loadUrl(u);
            }).show();
    }

    private void showError(String msg) {
        String html = "<html><body style='background:#0F1720;color:#e7edf3;font-family:sans-serif;padding:24px'>"
            + (en() ? "<h3>Cannot reach the server</h3>" : "<h3>Không kết nối được server</h3>")
            + "<p style='color:#8fa1b3'>" + Uri.encode(msg, " :/._-") + "<br>" + Uri.encode(getServerUrl(), ":/._-") + "</p>"
            + (en() ? "<p style='color:#8fa1b3'>Check that the server on the Oracle VM is running. Tap ⚙ at the bottom to reload or change the address.</p>"
                    : "<p style='color:#8fa1b3'>Kiểm tra server trên Oracle VM đang chạy. Bấm nút ⚙ ở góc dưới để tải lại hoặc đổi địa chỉ.</p>")
            + "<p style='color:#f5c542;font-size:12px'>Lotto NZ Predictor · Johnny_Vu</p></body></html>";
        web.loadDataWithBaseURL(null, html, "text/html", "utf-8", null);
    }

    @Override
    public void onBackPressed() {
        if (web.canGoBack()) web.goBack(); else super.onBackPressed();
    }
}
