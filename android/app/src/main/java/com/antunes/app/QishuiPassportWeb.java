package com.antunes.app;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.CookieManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import org.json.JSONObject;

import java.io.IOException;
import java.net.URLEncoder;
import java.security.SecureRandom;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * 汽水音乐扫码登录专用后台 WebView（1:1 复刻 Coda QishuiPassportSession）。
 * 在 https://api.qishui.com/ 同源环境下加载字节官方 bdms.js 并签名请求
 * /passport/web/get_qrcode/ 与 /passport/web/check_qrconnect/，输出可直接扫码的二维码链接。
 */
final class QishuiPassportWeb {
    private static final String BASE64URL = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    private final Activity activity;
    private final ViewGroup container;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private WebView webView;
    private boolean initialized = false;
    private final AtomicInteger seq = new AtomicInteger(0);
    private final Map<String, CompletableFuture<String>> pending = new ConcurrentHashMap<>();

    QishuiPassportWeb(Activity activity, ViewGroup container) {
        this.activity = activity;
        this.container = container;
    }

    JSONObject startQR() throws Exception {
        ensureReady();
        String url = "https://api.qishui.com/passport/web/get_qrcode/"
            + "?aid=386088&passport_jssdk_version=2.4.13&passport_jssdk_type=normal"
            + "&is_from_ttaccountsdk=1&next=https%3A%2F%2Fapi.qishui.com"
            + "&need_logo=false&need_short_url=false&is_new_login=1";
        JSONObject resp = sendInPage("GET", url, null);
        JSONObject data = resp.optJSONObject("data");
        if (data == null) data = resp;
        String token = data.optString("token", "");
        String indexUrl = data.optString("qrcode_index_url", "");
        if (token.isEmpty() || indexUrl.isEmpty()) {
            throw new IOException("汽水二维码获取失败，请稍后重试");
        }
        JSONObject out = new JSONObject();
        out.put("key", token);
        out.put("url", indexUrl);
        return out;
    }

    JSONObject pollQR(String token, ExtraPlatformAuth extraAuth, int otherPlatformCount) throws Exception {
        ensureReady();
        String url = "https://api.qishui.com/passport/web/check_qrconnect/"
            + "?aid=386088&passport_jssdk_version=2.4.13&passport_jssdk_type=normal"
            + "&is_from_ttaccountsdk=1";
        String form = "token=" + enc(token)
            + "&need_logo=false&need_short_url=false&is_frontier=true&is_new_login=1"
            + "&next=" + enc("https://api.qishui.com");
        JSONObject resp = sendInPage("POST", url, form);
        JSONObject data = resp.optJSONObject("data");
        if (data == null) data = resp;

        String status = data.optString("status", data.optString("qr_status", resp.optString("status", ""))).toLowerCase();
        int err = data.optInt("error_code", resp.optInt("error_code", 0));

        JSONObject out = new JSONObject();
        if ("expired".equals(status) || "cancelled".equals(status) || "canceled".equals(status) || "timeout".equals(status) || "-1".equals(status) || err == 2 || err == 10001) {
            out.put("state", "expired");
            return out;
        }
        if (err == 2046) {
            out.put("state", "expired");
            out.put("message", "触发汽水安全验证，请改用「Cookie 导入」登录");
            return out;
        }
        if ("1".equals(status) || "scanned".equals(status) || "scaned".equals(status)) {
            out.put("state", "scanned");
            return out;
        }
        if ("confirmed".equals(status) || "3".equals(status) || "success".equals(status) || "confirm".equals(status)) {
            CookieManager cm = CookieManager.getInstance();
            cm.flush();
            StringBuilder merged = new StringBuilder();
            String c1 = cm.getCookie("https://api.qishui.com/");
            String c2 = cm.getCookie("https://qishui.com/");
            String sc = data.optString("session_cookie", "");
            if (c1 != null && !c1.isEmpty()) merged.append(c1).append("; ");
            if (c2 != null && !c2.isEmpty()) merged.append(c2).append("; ");
            if (!sc.isEmpty()) merged.append(sc);
            String cookieHeader = merged.toString();
            if (!cookieHeader.contains("sessionid=")) {
                out.put("state", "scanned");
                return out;
            }
            JSONObject st = extraAuth.cookieLogin("qishui", cookieHeader, otherPlatformCount);
            close();
            out.put("state", "success");
            out.put("status", st);
            return out;
        }
        out.put("state", "waiting");
        return out;
    }

    void close() {
        ui.post(() -> {
            initialized = false;
            if (webView != null) {
                try {
                    if (container != null) container.removeView(webView);
                    webView.stopLoading();
                    webView.destroy();
                } catch (Exception ignored) {}
                webView = null;
            }
        });
    }

    private void ensureReady() throws Exception {
        if (initialized && webView != null) return;
        CompletableFuture<String> pageLoaded = new CompletableFuture<>();
        ui.post(() -> {
            try {
                if (webView != null) {
                    if (container != null) container.removeView(webView);
                    webView.destroy();
                }
                WebView wv = new WebView(activity);
                wv.setVisibility(View.INVISIBLE);
                WebSettings ws = wv.getSettings();
                ws.setJavaScriptEnabled(true);
                ws.setDomStorageEnabled(true);
                ws.setDatabaseEnabled(true);
                ws.setUserAgentString(ExtraPlatformAuth.BROWSER_UA);
                CookieManager cm = CookieManager.getInstance();
                cm.setAcceptCookie(true);
                cm.setAcceptThirdPartyCookies(wv, true);
                wv.addJavascriptInterface(new Bridge(), "AntunesQishuiBridge");
                wv.setWebViewClient(new WebViewClient() {
                    @Override public void onPageFinished(WebView view, String url) {
                        if (!pageLoaded.isDone() && url != null && url.startsWith("https://api.qishui.com")) {
                            pageLoaded.complete("ok");
                        }
                    }
                });
                webView = wv;
                if (container != null) {
                    container.addView(wv, new ViewGroup.LayoutParams(1, 1));
                }
                wv.loadUrl("https://api.qishui.com/");
            } catch (Exception e) {
                pageLoaded.completeExceptionally(e);
            }
        });
        pageLoaded.get(20, TimeUnit.SECONDS);

        String seed = randomSecuritySeed();
        String id = String.valueOf(seq.incrementAndGet());
        CompletableFuture<String> bootFut = new CompletableFuture<>();
        pending.put(id, bootFut);
        String js = "(async()=>{"
            + "try{"
            + "const seed=" + JSONObject.quote(seed) + ";"
            + "localStorage.setItem('xmst',seed);localStorage.setItem('xmsty',seed);"
            + "window.__qsToken=seed;"
            + "const ctx={hardwareConcurrency:navigator.hardwareConcurrency||4,webdriver:false,plugins:0,"
            + "innerHeight:800,innerWidth:400,outerHeight:800,outerWidth:400,"
            + "request_host:'resources',request_pathname:'/main.asar/main.html',"
            + "browser:{t:String(Date.now()).split('').reverse().join(''),bit_protocol:'false',bit_helper:false}};"
            + "const bytes=new TextEncoder().encode(JSON.stringify(ctx));"
            + "window.__qsSourceInfo=Array.from(bytes,b=>(b^5).toString(16)).join('');"
            + "if(!window.bdms){"
            + "await new Promise((res,rej)=>{const s=document.createElement('script');s.charset='utf-8';"
            + "const tm=setTimeout(()=>rej(new Error('sdk timeout')),15000);"
            + "s.src='https://lf-headquarters-speed.yhgfb-cn-static.com/obj/rc-client-security/web/stable/1.0.0.41/bdms.js';"
            + "s.onload=()=>{clearTimeout(tm);res();};s.onerror=()=>{clearTimeout(tm);rej(new Error('sdk load failed'));};"
            + "document.head.appendChild(s);});"
            + "}"
            + "if(typeof window.bdms?.init!=='function')throw new Error('bdms unavailable');"
            + "await window.bdms.init({aid:386088,paths:['/passport']});"
            + "AntunesQishuiBridge.resolve(" + JSONObject.quote(id) + ",'ok');"
            + "}catch(e){AntunesQishuiBridge.reject(" + JSONObject.quote(id) + ",String(e?.message||e));}"
            + "})();";
        ui.post(() -> { if (webView != null) webView.evaluateJavascript(js, null); });
        bootFut.get(20, TimeUnit.SECONDS);
        initialized = true;
    }

    private JSONObject sendInPage(String method, String address, String formBody) throws Exception {
        String id = String.valueOf(seq.incrementAndGet());
        CompletableFuture<String> fut = new CompletableFuture<>();
        pending.put(id, fut);
        String csrf = extractCsrf();
        String js = "(async()=>{"
            + "try{"
            + "const dest=new URL(" + JSONObject.quote(address) + ");"
            + "dest.searchParams.set('msToken',window.__qsToken);"
            + "dest.searchParams.set('account_sdk_source_info',window.__qsSourceInfo);"
            + "const res=await new Promise((resolve,reject)=>{"
            + "const x=new XMLHttpRequest();"
            + "x.open(" + JSONObject.quote(method) + ",dest.href,true);"
            + "x.withCredentials=true;x.timeout=20000;"
            + (formBody != null ? "x.setRequestHeader('Content-Type','application/x-www-form-urlencoded');" : "")
            + (!csrf.isEmpty() ? "x.setRequestHeader('X-Tt-Passport-Csrf-Token'," + JSONObject.quote(csrf) + ");" : "")
            + "x.onload=()=>resolve(x.responseText||'{}');"
            + "x.onerror=()=>reject(new Error('network'));"
            + "x.ontimeout=()=>reject(new Error('timeout'));"
            + "x.send(" + (formBody != null ? JSONObject.quote(formBody) : "null") + ");"
            + "});"
            + "AntunesQishuiBridge.resolve(" + JSONObject.quote(id) + ",res);"
            + "}catch(e){AntunesQishuiBridge.reject(" + JSONObject.quote(id) + ",String(e?.message||e));}"
            + "})();";
        ui.post(() -> { if (webView != null) webView.evaluateJavascript(js, null); });
        String text = fut.get(25, TimeUnit.SECONDS);
        return new JSONObject(text);
    }

    private String extractCsrf() {
        String c = CookieManager.getInstance().getCookie("https://api.qishui.com/");
        if (c == null) return "";
        String fallback = "";
        for (String part : c.split(";")) {
            int eq = part.indexOf('=');
            if (eq <= 0) continue;
            String k = part.substring(0, eq).trim();
            String v = part.substring(eq + 1).trim();
            if ("passport_csrf_token".equals(k)) return v;
            if ("passport_csrf_token_default".equals(k)) fallback = v;
        }
        return fallback;
    }

    private static String randomSecuritySeed() {
        SecureRandom r = new SecureRandom();
        StringBuilder sb = new StringBuilder(120);
        for (int i = 0; i < 118; i++) sb.append(BASE64URL.charAt(r.nextInt(BASE64URL.length())));
        sb.append("==");
        return sb.toString();
    }

    private static String enc(String s) {
        try { return URLEncoder.encode(s, "UTF-8"); } catch (Exception e) { return ""; }
    }

    final class Bridge {
        @JavascriptInterface
        public void resolve(String id, String payload) {
            CompletableFuture<String> f = pending.remove(id);
            if (f != null) f.complete(payload == null ? "" : payload);
        }

        @JavascriptInterface
        public void reject(String id, String err) {
            CompletableFuture<String> f = pending.remove(id);
            if (f != null) f.completeExceptionally(new IOException(err == null || err.isEmpty() ? "汽水安全组件请求失败" : err));
        }
    }
}
