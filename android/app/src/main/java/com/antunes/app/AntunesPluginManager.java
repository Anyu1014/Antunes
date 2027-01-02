package com.antunes.app;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.webkit.JavascriptInterface;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

/**
 * Antunes 独立插件系统（Android 端，与 CustomSourceManager 完全独立）。
 * 协议与 iOS AntunesPluginManager 100% 对齐：
 * - 支持单文件 JSON .antunesplugin 与 ZIP 归档 .antunesplugin
 * - 权限：net / storage / secrets / ui.web / files.pick / ui.theme / ui.slot
 * - 硬红线：禁止修改关于页（任何 about.* 插槽直接拒绝）
 * - 运行在独立无头 WebView 沙箱，与主 UI WebView 隔离
 */
final class AntunesPluginManager {
    private static final String TAG = "AntunesPlugins";
    private static final int PROTOCOL_VERSION = 1;
    private static final int MAX_PACKAGE_BYTES = 20 * 1024 * 1024;
    private static final int MAX_FETCH_BYTES = 10 * 1024 * 1024;
    private static final Set<String> ALLOWED_PERMISSIONS = Collections.unmodifiableSet(new HashSet<>(Arrays.asList(
        "net", "storage", "secrets", "ui.web", "files.pick", "ui.theme", "ui.slot", "ui.layout",
        "player.read", "player.control", "player.events", "library.read", "library.write",
        "ui.menu", "ui.modal", "ui.player", "lyrics.provider", "cover.provider", "platform.provider",
        "settings.read", "settings.write", "clipboard"
    )));
    private static final Set<String> ALLOWED_SLOTS = Collections.unmodifiableSet(new HashSet<>(Arrays.asList(
        "home.top", "library.top", "settings.actions",
        "settings.playback", "settings.appearance", "settings.sections", "settings.player", "settings.general"
    )));

    interface HostCallbacks {
        void onPluginToast(String message);
        void onPluginsChanged();
        void onShowModal(JSONObject modalSpec);
        String onPlayerState();
        void onPlayerControl(String action, double value);
        String onLibrarySummary();
        void onLibraryWrite(String op, String arg);
        String onSettingsGet(String key);
        String onSettingsSet(String key, String value);
    }

    private final Context appContext;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final ExecutorService netPool = Executors.newCachedThreadPool();
    private final File rootDir;
    private final File registryFile;
    private final HostCallbacks callbacks;

    private final List<JSONObject> registry = new ArrayList<>();
    private final Map<String, SandboxInstance> runtimes = new ConcurrentHashMap<>();
    private final Map<String, JSONObject> themesByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> cardsByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> libraryRowsByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> topActionsByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> navItemsByPlugin = new ConcurrentHashMap<>();
    private final Map<String, JSONObject> layoutPresetsByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> menuActionsByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> playerActionsByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> playerStylesByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> libraryStylesByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> providersByPlugin = new ConcurrentHashMap<>();
    private final Map<String, List<JSONObject>> logsByPlugin = new ConcurrentHashMap<>();

    AntunesPluginManager(Context context, HostCallbacks callbacks) {
        this.appContext = context.getApplicationContext();
        this.callbacks = callbacks;
        this.rootDir = new File(appContext.getFilesDir(), "antunes_plugins");
        if (!rootDir.exists()) rootDir.mkdirs();
        this.registryFile = new File(rootDir, "registry.json");
        loadRegistry();
        bootEnabledPlugins();
    }

    synchronized JSONObject stateJson() {
        JSONObject out = new JSONObject();
        JSONArray list = new JSONArray();
        JSONObject activeTheme = null;
        JSONArray allCards = new JSONArray();
        JSONArray allLibRows = new JSONArray();
        JSONArray allTopActions = new JSONArray();
        JSONArray allNavItems = new JSONArray();
        JSONArray allMenuActions = new JSONArray();
        JSONArray allPlayerActions = new JSONArray();
        JSONArray allPlayerStyles = new JSONArray();
        JSONArray allLibraryStyles = new JSONArray();
        JSONArray allProviders = new JSONArray();
        JSONObject activeLayoutPreset = null;
        try {
            for (JSONObject rec : registry) {
                String id = rec.optString("id");
                JSONObject copy = new JSONObject(rec.toString());
                JSONArray logArr = new JSONArray();
                List<JSONObject> logs = logsByPlugin.get(id);
                if (logs != null) {
                    synchronized (logs) {
                        for (JSONObject entry : logs) logArr.put(entry);
                    }
                }
                copy.put("logs", logArr);
                list.put(copy);
                if (rec.optBoolean("enabled", false)) {
                    JSONObject t = themesByPlugin.get(id);
                    if (t != null) activeTheme = t;
                    List<JSONObject> cards = cardsByPlugin.get(id);
                    if (cards != null) {
                        synchronized (cards) {
                            for (JSONObject c : cards) allCards.put(c);
                        }
                    }
                    List<JSONObject> rows = libraryRowsByPlugin.get(id);
                    if (rows != null) {
                        synchronized (rows) {
                            for (JSONObject r : rows) allLibRows.put(r);
                        }
                    }
                    List<JSONObject> acts = topActionsByPlugin.get(id);
                    if (acts != null) {
                        synchronized (acts) {
                            for (JSONObject a : acts) allTopActions.put(a);
                        }
                    }
                    List<JSONObject> navs = navItemsByPlugin.get(id);
                    if (navs != null) {
                        synchronized (navs) {
                            for (JSONObject n : navs) allNavItems.put(n);
                        }
                    }
                    JSONObject lp = layoutPresetsByPlugin.get(id);
                    if (lp != null) activeLayoutPreset = lp;
                    List<JSONObject> menus = menuActionsByPlugin.get(id);
                    if (menus != null) { synchronized (menus) { for (JSONObject m : menus) allMenuActions.put(m); } }
                    List<JSONObject> pacts = playerActionsByPlugin.get(id);
                    if (pacts != null) { synchronized (pacts) { for (JSONObject pa : pacts) allPlayerActions.put(pa); } }
                    List<JSONObject> pstyles = playerStylesByPlugin.get(id);
                    if (pstyles != null) { synchronized (pstyles) { for (JSONObject ps : pstyles) allPlayerStyles.put(ps); } }
                    List<JSONObject> lstyles = libraryStylesByPlugin.get(id);
                    if (lstyles != null) { synchronized (lstyles) { for (JSONObject ls : lstyles) allLibraryStyles.put(ls); } }
                    List<JSONObject> provs = providersByPlugin.get(id);
                    if (provs != null) { synchronized (provs) { for (JSONObject pr : provs) allProviders.put(pr); } }
                }
            }
            out.put("plugins", list);
            out.put("activeTheme", activeTheme != null ? activeTheme : JSONObject.NULL);
            out.put("slotCards", allCards);
            out.put("libraryRows", allLibRows);
            out.put("topActions", allTopActions);
            out.put("navItems", allNavItems);
            out.put("menuActions", allMenuActions);
            out.put("playerActions", allPlayerActions);
            out.put("playerStyles", allPlayerStyles);
            out.put("libraryStyles", allLibraryStyles);
            out.put("mediaProviders", allProviders);
            out.put("layoutPreset", activeLayoutPreset != null ? activeLayoutPreset : JSONObject.NULL);
        } catch (Exception ignored) {}
        return out;
    }

    synchronized JSONObject installFromBytes(byte[] data, String sourceUrl) throws Exception {
        UnpackedPackage pkg = unpack(data);
        String id = pkg.manifest.getString("id");
        File dir = pluginDir(id);
        if (!dir.exists()) dir.mkdirs();
        writeString(new File(dir, "index.js"), pkg.script);

        stopRuntime(id);
        JSONObject rec = new JSONObject();
        rec.put("id", id);
        rec.put("manifest", pkg.manifest);
        rec.put("sha256", pkg.sha256);
        rec.put("enabled", true);
        rec.put("installedAt", System.currentTimeMillis());
        if (sourceUrl != null && !sourceUrl.isEmpty()) rec.put("sourceURL", sourceUrl);
        rec.put("lastError", "");

        int idx = indexOfPlugin(id);
        if (idx >= 0) registry.set(idx, rec);
        else registry.add(rec);
        saveRegistry();

        startRuntime(id, pkg.manifest, pkg.script);
        notifyChanged();
        return stateJson();
    }

    JSONObject installFromUrl(String rawUrl) throws Exception {
        String trimmed = rawUrl == null ? "" : rawUrl.trim();
        if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) {
            throw new IOException("请输入有效的 http / https 插件链接");
        }
        HttpURLConnection conn = (HttpURLConnection) new URL(trimmed).openConnection();
        conn.setRequestMethod("GET");
        conn.setConnectTimeout(15_000);
        conn.setReadTimeout(20_000);
        int code = conn.getResponseCode();
        if (code < 200 || code >= 300) {
            conn.disconnect();
            throw new IOException("下载插件失败（HTTP " + code + "）");
        }
        byte[] bytes = readAllBytes(conn.getInputStream(), MAX_PACKAGE_BYTES);
        conn.disconnect();
        return installFromBytes(bytes, trimmed);
    }

    synchronized JSONObject setEnabled(String id, boolean enabled) throws Exception {
        int idx = indexOfPlugin(id);
        if (idx < 0) throw new IOException("未找到插件：" + id);
        JSONObject rec = registry.get(idx);
        rec.put("enabled", enabled);
        rec.put("lastError", "");
        saveRegistry();
        if (enabled) {
            File scriptFile = new File(pluginDir(id), "index.js");
            String script = readString(scriptFile);
            if (script.isEmpty()) {
                rec.put("lastError", "缺少插件脚本 index.js");
                saveRegistry();
            } else {
                startRuntime(id, rec.getJSONObject("manifest"), script);
            }
        } else {
            stopRuntime(id);
        }
        notifyChanged();
        return stateJson();
    }

    synchronized JSONObject uninstall(String id) {
        stopRuntime(id);
        int idx = indexOfPlugin(id);
        if (idx >= 0) registry.remove(idx);
        logsByPlugin.remove(id);
        deleteRecursive(pluginDir(id));
        saveRegistry();
        notifyChanged();
        return stateJson();
    }

    synchronized JSONObject clearLogs(String id) {
        logsByPlugin.remove(id);
        return stateJson();
    }

    String invokeAction(String pluginId, String actionId, JSONObject payload) throws Exception {
        SandboxInstance inst = runtimes.get(pluginId);
        if (inst == null) throw new IOException("插件未运行");
        return inst.invokeAction(actionId, payload != null ? payload : new JSONObject());
    }

    void broadcastEvent(String name, JSONObject payload) {
        if (runtimes.isEmpty() || name == null || name.isEmpty()) return;
        String json = payload != null ? payload.toString() : "{}";
        for (SandboxInstance inst : runtimes.values()) {
            inst.emitEvent(name, json);
        }
    }

    void destroyAll() {
        for (String id : new ArrayList<>(runtimes.keySet())) {
            stopRuntime(id);
        }
        netPool.shutdownNow();
    }

    // MARK: - Boot & Runtime

    private void bootEnabledPlugins() {
        List<JSONObject> snapshot;
        synchronized (this) {
            snapshot = new ArrayList<>(registry);
        }
        for (JSONObject rec : snapshot) {
            if (!rec.optBoolean("enabled", false)) continue;
            String id = rec.optString("id");
            JSONObject manifest = rec.optJSONObject("manifest");
            if (id.isEmpty() || manifest == null) continue;
            String script = readString(new File(pluginDir(id), "index.js"));
            if (!script.isEmpty()) {
                try { startRuntime(id, manifest, script); } catch (Exception e) {
                    setPluginError(id, e.getMessage());
                }
            }
        }
    }

    private void startRuntime(String id, JSONObject manifest, String script) {
        stopRuntime(id);
        SandboxInstance inst = new SandboxInstance(id, manifest, pluginDir(id));
        runtimes.put(id, inst);
        inst.activate(script);
    }

    private void stopRuntime(String id) {
        SandboxInstance inst = runtimes.remove(id);
        if (inst != null) inst.dispose();
        themesByPlugin.remove(id);
        cardsByPlugin.remove(id);
        libraryRowsByPlugin.remove(id);
        topActionsByPlugin.remove(id);
        navItemsByPlugin.remove(id);
        layoutPresetsByPlugin.remove(id);
        menuActionsByPlugin.remove(id);
        playerActionsByPlugin.remove(id);
        playerStylesByPlugin.remove(id);
        libraryStylesByPlugin.remove(id);
        providersByPlugin.remove(id);
    }

    private void appendLog(String id, String level, String message) {
        List<JSONObject> list = logsByPlugin.computeIfAbsent(id, k -> Collections.synchronizedList(new ArrayList<>()));
        try {
            JSONObject entry = new JSONObject()
                .put("timestamp", System.currentTimeMillis())
                .put("level", level)
                .put("message", message);
            list.add(entry);
            synchronized (list) {
                while (list.size() > 100) list.remove(0);
            }
        } catch (Exception ignored) {}
    }

    private synchronized void setPluginError(String id, String message) {
        int idx = indexOfPlugin(id);
        if (idx >= 0) {
            try {
                registry.get(idx).put("lastError", message == null ? "" : message);
                saveRegistry();
            } catch (Exception ignored) {}
        }
        notifyChanged();
    }

    private void notifyChanged() {
        if (callbacks != null) {
            mainHandler.post(callbacks::onPluginsChanged);
        }
    }

    private int indexOfPlugin(String id) {
        for (int i = 0; i < registry.size(); i++) {
            if (id.equals(registry.get(i).optString("id"))) return i;
        }
        return -1;
    }

    private File pluginDir(String id) {
        return new File(rootDir, id);
    }

    private void loadRegistry() {
        registry.clear();
        String raw = readString(registryFile);
        if (raw.isEmpty()) return;
        try {
            JSONArray arr = new JSONArray(raw);
            for (int i = 0; i < arr.length(); i++) {
                JSONObject o = arr.optJSONObject(i);
                if (o != null && !o.optString("id").isEmpty()) registry.add(o);
            }
        } catch (Exception ignored) {}
    }

    private void saveRegistry() {
        JSONArray arr = new JSONArray();
        for (JSONObject o : registry) arr.put(o);
        writeString(registryFile, arr.toString());
    }

    // MARK: - Sandbox WebView

    private final class SandboxInstance {
        final String pluginId;
        final JSONObject manifest;
        final Set<String> permissions = new HashSet<>();
        final List<String> hosts = new ArrayList<>();
        final File storageFile;
        final File secretsFile;
        private WebView webView;
        private final AtomicInteger callSeq = new AtomicInteger(1);
        private final Map<String, ActionWaiter> waiters = new ConcurrentHashMap<>();
        private volatile boolean disposed = false;

        SandboxInstance(String pluginId, JSONObject manifest, File dir) {
            this.pluginId = pluginId;
            this.manifest = manifest;
            this.storageFile = new File(dir, "storage.json");
            this.secretsFile = new File(dir, "secrets.json");
            JSONArray pArr = manifest.optJSONArray("permissions");
            if (pArr != null) {
                for (int i = 0; i < pArr.length(); i++) permissions.add(pArr.optString(i));
            }
            JSONArray hArr = manifest.optJSONArray("hosts");
            if (hArr != null) {
                for (int i = 0; i < hArr.length(); i++) hosts.add(hArr.optString(i));
            }
        }

        void activate(String script) {
            mainHandler.post(() -> {
                if (disposed) return;
                try {
                    WebView wv = new WebView(appContext);
                    WebSettings ws = wv.getSettings();
                    ws.setJavaScriptEnabled(true);
                    ws.setAllowFileAccess(false);
                    ws.setAllowContentAccess(false);
                    wv.addJavascriptInterface(new Bridge(), "__antunesBridge");
                    wv.setWebViewClient(new WebViewClient() {
                        @Override
                        public void onPageFinished(WebView view, String url) {
                            if (disposed) return;
                            String hostVersion = "5.9";
                            try {
                                hostVersion = appContext.getPackageManager().getPackageInfo(appContext.getPackageName(), 0).versionName;
                            } catch (Exception ignored) {}
                            String boot = buildPreloadScript(pluginId, manifest.optString("version", "1.0.0"), hostVersion)
                                + "\ntry {\n" + script + "\n"
                                + "var __exp = (globalThis.module && globalThis.module.exports) || globalThis.exports || {};\n"
                                + "globalThis.__antunesExports = __exp;\n"
                                + "if (typeof __exp.activate === 'function') { __exp.activate(globalThis.antunes); }\n"
                                + "__antunesBridge.onActivated('');\n"
                                + "} catch (e) { __antunesBridge.onActivated(e && e.message ? e.message : String(e)); }\n";
                            view.evaluateJavascript(boot, null);
                        }
                    });
                    wv.loadDataWithBaseURL("https://plugin.antunes.local/", "<!doctype html><html><body></body></html>", "text/html", "utf-8", null);
                    this.webView = wv;
                } catch (Throwable t) {
                    appendLog(pluginId, "error", String.valueOf(t.getMessage()));
                    setPluginError(pluginId, String.valueOf(t.getMessage()));
                }
            });
        }

        String invokeAction(String actionId, JSONObject payload) throws Exception {
            if (disposed) throw new IOException("插件已停止");
            String cid = "act_" + callSeq.getAndIncrement();
            ActionWaiter waiter = new ActionWaiter();
            waiters.put(cid, waiter);
            String js = "(function(){try{"
                + "var fn=globalThis.__antunesActions&&globalThis.__antunesActions[" + JSONObject.quote(actionId) + "];"
                + "if(typeof fn!=='function'){__antunesBridge.onActionDone(" + JSONObject.quote(cid) + ",false,'未找到插件动作：" + actionId.replace("'", "") + "');return;}"
                + "Promise.resolve(fn(" + payload.toString() + ")).then(function(r){"
                + "__antunesBridge.onActionDone(" + JSONObject.quote(cid) + ",true,r==null?'':(typeof r==='string'?r:JSON.stringify(r)));"
                + "},function(e){__antunesBridge.onActionDone(" + JSONObject.quote(cid) + ",false,e&&e.message?e.message:String(e));});"
                + "}catch(e){__antunesBridge.onActionDone(" + JSONObject.quote(cid) + ",false,e&&e.message?e.message:String(e));}})();";
            mainHandler.post(() -> {
                if (!disposed && webView != null) webView.evaluateJavascript(js, null);
                else waiter.fail("插件未运行");
            });
            if (!waiter.latch.await(15, TimeUnit.SECONDS)) {
                waiters.remove(cid);
                throw new IOException("插件动作执行超时");
            }
            waiters.remove(cid);
            if (waiter.error != null) throw new IOException(waiter.error);
            return waiter.result;
        }

        void emitEvent(String name, String payloadJson) {
            if (disposed || !permissions.contains("player.events")) return;
            String js = "(function(){try{var l=globalThis.__antunesEventListeners&&globalThis.__antunesEventListeners["
                + JSONObject.quote(name) + "];if(!Array.isArray(l)||!l.length)return;var d=JSON.parse("
                + JSONObject.quote(payloadJson) + ");for(var i=0;i<l.length;i++){try{l[i](d);}catch(e){__antunesBridge.log('error',String(e&&e.message||e));}}}catch(_){}})();";
            mainHandler.post(() -> {
                if (!disposed && webView != null) webView.evaluateJavascript(js, null);
            });
        }

        void dispose() {
            disposed = true;
            for (ActionWaiter w : waiters.values()) w.fail("插件已停用");
            waiters.clear();
            mainHandler.post(() -> {
                if (webView != null) {
                    try {
                        webView.evaluateJavascript("if(globalThis.__antunesExports&&typeof globalThis.__antunesExports.deactivate==='function'){try{globalThis.__antunesExports.deactivate();}catch(_){}}", null);
                        webView.stopLoading();
                        webView.destroy();
                    } catch (Throwable ignored) {}
                    webView = null;
                }
            });
        }

        private boolean allowsHost(String host) {
            if (host == null) return false;
            String target = host.toLowerCase(Locale.US);
            for (String raw : hosts) {
                String p = raw.trim().toLowerCase(Locale.US);
                if ("*".equals(p)) return true;
                if (p.startsWith("*.")) {
                    String suffix = p.substring(1);
                    if (target.equals(p.substring(2)) || target.endsWith(suffix)) return true;
                } else if (target.equals(p)) {
                    return true;
                }
            }
            return false;
        }

        private final class Bridge {
            @JavascriptInterface
            public void onActivated(String err) {
                if (err != null && !err.isEmpty()) {
                    appendLog(pluginId, "error", err);
                    setPluginError(pluginId, err);
                } else {
                    setPluginError(pluginId, "");
                }
            }

            @JavascriptInterface
            public void log(String level, String msg) {
                appendLog(pluginId, level == null ? "info" : level, msg == null ? "" : msg);
            }

            @JavascriptInterface
            public void toast(String msg) {
                if (msg != null && !msg.isEmpty() && callbacks != null) {
                    mainHandler.post(() -> callbacks.onPluginToast(msg));
                }
            }

            @JavascriptInterface
            public String kvOp(String scope, String op, String key, String value) {
                boolean isSecret = "secrets".equals(scope);
                String perm = isSecret ? "secrets" : "storage";
                if (!permissions.contains(perm)) {
                    appendLog(pluginId, "error", "permission-denied: " + perm);
                    return "__ERR__:permission-denied:" + perm;
                }
                if (isSecret) {
                    return runEncryptedSecretKv(appContext, pluginId, op, key, value);
                }
                return runKv(storageFile, op, key, value);
            }

            @JavascriptInterface
            public String registerTheme(String rawJson) {
                if (!permissions.contains("ui.theme")) {
                    appendLog(pluginId, "error", "permission-denied: ui.theme");
                    return "permission-denied:ui.theme";
                }
                try {
                    JSONObject obj = new JSONObject(rawJson == null ? "{}" : rawJson);
                    if (obj.optString("id").isEmpty()) obj.put("id", pluginId);
                    themesByPlugin.put(pluginId, obj);
                    notifyChanged();
                    return "";
                } catch (Exception e) {
                    return "invalid-theme-spec";
                }
            }

            @JavascriptInterface
            public String registerSlot(String rawJson) {
                if (!permissions.contains("ui.slot")) {
                    appendLog(pluginId, "error", "permission-denied: ui.slot");
                    return "permission-denied:ui.slot";
                }
                try {
                    JSONObject obj = new JSONObject(rawJson == null ? "{}" : rawJson);
                    String slot = obj.optString("slot", "").toLowerCase(Locale.US);
                    if (slot.contains("about")) {
                        appendLog(pluginId, "error", "安全限制：禁止向关于页注册插槽 (" + slot + ")");
                        return "forbidden-about";
                    }
                    if (!ALLOWED_SLOTS.contains(slot)) {
                        return "unsupported-slot:" + slot;
                    }
                    String cardId = obj.optString("id", "");
                    if (cardId.isEmpty()) cardId = pluginId + "." + slot;
                    obj.put("id", cardId);
                    obj.put("pluginId", pluginId);
                    obj.put("slot", slot);
                    List<JSONObject> list = cardsByPlugin.computeIfAbsent(pluginId, k -> Collections.synchronizedList(new ArrayList<>()));
                    synchronized (list) {
                        int existing = -1;
                        for (int i = 0; i < list.size(); i++) {
                            if (cardId.equals(list.get(i).optString("id"))) { existing = i; break; }
                        }
                        if (existing >= 0) list.set(existing, obj);
                        else list.add(obj);
                    }
                    notifyChanged();
                    return "";
                } catch (Exception e) {
                    return "invalid-slot-spec";
                }
            }

            @JavascriptInterface
            public String registerLayoutItem(String kind, String rawJson) {
                if (!permissions.contains("ui.layout")) {
                    appendLog(pluginId, "error", "permission-denied: ui.layout");
                    return "permission-denied:ui.layout";
                }
                try {
                    JSONObject obj = new JSONObject(rawJson == null ? "{}" : rawJson);
                    String rawId = obj.optString("id", "");
                    if (rawId.toLowerCase(Locale.US).contains("about")) {
                        appendLog(pluginId, "error", "安全限制：禁止向关于页注册布局项");
                        return "forbidden-about";
                    }
                    if ("preset".equals(kind)) {
                        layoutPresetsByPlugin.put(pluginId, obj);
                        notifyChanged();
                        return "";
                    }
                    String title = obj.optString("title", "");
                    String actionId = obj.optString("actionId", "");
                    if (title.isEmpty() || actionId.isEmpty()) return "missing-title-or-actionId";
                    String itemId = rawId.isEmpty() ? (pluginId + "." + kind + "." + actionId) : rawId;
                    obj.put("id", itemId);
                    obj.put("pluginId", pluginId);
                    Map<String, List<JSONObject>> targetMap = "libraryRow".equals(kind) ? libraryRowsByPlugin
                        : ("topAction".equals(kind) ? topActionsByPlugin : navItemsByPlugin);
                    List<JSONObject> list = targetMap.computeIfAbsent(pluginId, k -> Collections.synchronizedList(new ArrayList<>()));
                    synchronized (list) {
                        int existing = -1;
                        for (int i = 0; i < list.size(); i++) {
                            if (itemId.equals(list.get(i).optString("id"))) { existing = i; break; }
                        }
                        if (existing >= 0) list.set(existing, obj);
                        else list.add(obj);
                    }
                    notifyChanged();
                    return "";
                } catch (Exception e) {
                    return "invalid-layout-item";
                }
            }

            @JavascriptInterface
            public String registerPlayerStyle(String rawJson) {
                if (!permissions.contains("ui.player")) {
                    appendLog(pluginId, "error", "permission-denied: ui.player");
                    return "permission-denied:ui.player";
                }
                try {
                    JSONObject obj = new JSONObject(rawJson == null ? "{}" : rawJson);
                    String rawId = obj.optString("id", "").trim();
                    if (rawId.toLowerCase(Locale.US).contains("about")) return "forbidden-about";
                    String name = obj.optString("name", "").trim();
                    if (name.isEmpty()) return "missing-style-name";
                    String styleId = rawId.isEmpty() ? ("plugin." + pluginId) : ("plugin." + pluginId + "." + rawId);
                    String tpl = obj.optString("template", "vinyl").toLowerCase(Locale.US);
                    if (!"vinyl".equals(tpl) && !"minimal".equals(tpl) && !"poster".equals(tpl)) tpl = "vinyl";
                    obj.put("id", styleId);
                    obj.put("pluginId", pluginId);
                    obj.put("name", name);
                    obj.put("template", tpl);
                    List<JSONObject> list = playerStylesByPlugin.computeIfAbsent(pluginId, k -> Collections.synchronizedList(new ArrayList<>()));
                    synchronized (list) {
                        int existing = -1;
                        for (int i = 0; i < list.size(); i++) {
                            if (styleId.equals(list.get(i).optString("id"))) { existing = i; break; }
                        }
                        if (existing >= 0) list.set(existing, obj);
                        else list.add(obj);
                    }
                    notifyChanged();
                    return "";
                } catch (Exception e) {
                    return "invalid-player-style";
                }
            }

            @JavascriptInterface
            public String registerLibraryStyle(String rawJson) {
                if (!permissions.contains("ui.layout")) {
                    appendLog(pluginId, "error", "permission-denied: ui.layout");
                    return "permission-denied:ui.layout";
                }
                try {
                    JSONObject obj = new JSONObject(rawJson == null ? "{}" : rawJson);
                    String rawId = obj.optString("id", "").trim();
                    if (rawId.toLowerCase(Locale.US).contains("about")) return "forbidden-about";
                    String name = obj.optString("name", "").trim();
                    if (name.isEmpty()) return "missing-style-name";
                    String styleId = rawId.isEmpty() ? ("plugin." + pluginId) : ("plugin." + pluginId + "." + rawId);
                    String tpl = obj.optString("template", "coda").toLowerCase(Locale.US);
                    if (!"coda".equals(tpl)) tpl = "coda";
                    String rawDefLayout = obj.optString("defaultLayout", "merged").toLowerCase(Locale.US);
                    String defLayout = "byplatform".equals(rawDefLayout) ? "byPlatform" : "merged";
                    obj.put("id", styleId);
                    obj.put("pluginId", pluginId);
                    obj.put("name", name);
                    obj.put("template", tpl);
                    obj.put("defaultLayout", defLayout);
                    List<JSONObject> list = libraryStylesByPlugin.computeIfAbsent(pluginId, k -> Collections.synchronizedList(new ArrayList<>()));
                    synchronized (list) {
                        int existing = -1;
                        for (int i = 0; i < list.size(); i++) {
                            if (styleId.equals(list.get(i).optString("id"))) { existing = i; break; }
                        }
                        if (existing >= 0) list.set(existing, obj);
                        else list.add(obj);
                    }
                    notifyChanged();
                    return "";
                } catch (Exception e) {
                    return "invalid-library-style";
                }
            }

            @JavascriptInterface
            public String registerExtItem(String kind, String rawJson) {
                String needed = "menu".equals(kind) ? "ui.menu"
                    : "playerAction".equals(kind) ? "ui.player"
                    : "lyrics".equals(kind) ? "lyrics.provider"
                    : "cover".equals(kind) ? "cover.provider"
                    : "platform".equals(kind) ? "platform.provider" : "";
                if (needed.isEmpty() || !permissions.contains(needed)) {
                    appendLog(pluginId, "error", "permission-denied: " + needed);
                    return "permission-denied:" + needed;
                }
                try {
                    JSONObject obj = new JSONObject(rawJson == null ? "{}" : rawJson);
                    String rawId = obj.optString("id", "");
                    if (rawId.toLowerCase(Locale.US).contains("about") || obj.optString("scope", "").toLowerCase(Locale.US).contains("about")) {
                        return "forbidden-about";
                    }
                    String itemId = rawId.isEmpty() ? (pluginId + "." + kind + "." + obj.optString("actionId", "default")) : rawId;
                    obj.put("id", itemId);
                    obj.put("pluginId", pluginId);
                    obj.put("kind", kind);
                    Map<String, List<JSONObject>> targetMap = "menu".equals(kind) ? menuActionsByPlugin
                        : "playerAction".equals(kind) ? playerActionsByPlugin : providersByPlugin;
                    List<JSONObject> list = targetMap.computeIfAbsent(pluginId, k -> Collections.synchronizedList(new ArrayList<>()));
                    synchronized (list) {
                        int existing = -1;
                        for (int i = 0; i < list.size(); i++) {
                            if (itemId.equals(list.get(i).optString("id"))) { existing = i; break; }
                        }
                        if (existing >= 0) list.set(existing, obj);
                        else list.add(obj);
                    }
                    notifyChanged();
                    return "";
                } catch (Exception e) {
                    return "invalid-ext-item";
                }
            }

            @JavascriptInterface
            public String showModal(String rawJson) {
                if (!permissions.contains("ui.modal")) {
                    appendLog(pluginId, "error", "permission-denied: ui.modal");
                    return "permission-denied:ui.modal";
                }
                try {
                    JSONObject obj = new JSONObject(rawJson == null ? "{}" : rawJson);
                    obj.put("pluginId", pluginId);
                    if (callbacks != null) mainHandler.post(() -> callbacks.onShowModal(obj));
                    return "";
                } catch (Exception e) {
                    return "invalid-modal-spec";
                }
            }

            @JavascriptInterface
            public String playerState() {
                if (!permissions.contains("player.read")) {
                    appendLog(pluginId, "error", "permission-denied: player.read");
                    return "__ERR__:permission-denied:player.read";
                }
                return callbacks != null ? callbacks.onPlayerState() : "{}";
            }

            @JavascriptInterface
            public String playerControl(String action, double value) {
                if (!permissions.contains("player.control")) {
                    appendLog(pluginId, "error", "permission-denied: player.control");
                    return "permission-denied:player.control";
                }
                if (callbacks != null) callbacks.onPlayerControl(action, value);
                return "";
            }

            @JavascriptInterface
            public String librarySummary() {
                if (!permissions.contains("library.read")) {
                    appendLog(pluginId, "error", "permission-denied: library.read");
                    return "__ERR__:permission-denied:library.read";
                }
                return callbacks != null ? callbacks.onLibrarySummary() : "{}";
            }

            @JavascriptInterface
            public String libraryWrite(String op, String arg) {
                if (!permissions.contains("library.write")) {
                    appendLog(pluginId, "error", "permission-denied: library.write");
                    return "permission-denied:library.write";
                }
                if (callbacks != null) callbacks.onLibraryWrite(op, arg);
                return "";
            }

            @JavascriptInterface
            public String settingsGet(String key) {
                if (!permissions.contains("settings.read")) {
                    appendLog(pluginId, "error", "permission-denied: settings.read");
                    return "__ERR__:permission-denied:settings.read";
                }
                return callbacks != null ? callbacks.onSettingsGet(key) : "__NULL__";
            }

            @JavascriptInterface
            public String settingsSet(String key, String value) {
                if (!permissions.contains("settings.write")) {
                    appendLog(pluginId, "error", "permission-denied: settings.write");
                    return "permission-denied:settings.write";
                }
                if (key != null && key.toLowerCase(Locale.US).contains("about")) return "forbidden-about";
                return callbacks != null ? callbacks.onSettingsSet(key, value) : "";
            }

            @JavascriptInterface
            public String clipboardOp(String op, String text) {
                if (!permissions.contains("clipboard")) {
                    appendLog(pluginId, "error", "permission-denied: clipboard");
                    return "__ERR__:permission-denied:clipboard";
                }
                try {
                    android.content.ClipboardManager cm = (android.content.ClipboardManager) appContext.getSystemService(Context.CLIPBOARD_SERVICE);
                    if (cm == null) return "";
                    if ("write".equals(op)) {
                        mainHandler.post(() -> cm.setPrimaryClip(android.content.ClipData.newPlainText("Antunes", text == null ? "" : text)));
                        return "ok";
                    }
                    android.content.ClipData clip = cm.getPrimaryClip();
                    if (clip != null && clip.getItemCount() > 0 && clip.getItemAt(0).getText() != null) {
                        return clip.getItemAt(0).getText().toString();
                    }
                    return "";
                } catch (Exception e) {
                    return "";
                }
            }

            @JavascriptInterface
            public String checkEventsPerm() {
                if (!permissions.contains("player.events")) {
                    appendLog(pluginId, "error", "permission-denied: player.events");
                    return "permission-denied:player.events";
                }
                return "";
            }

            @JavascriptInterface
            public void fetchAsync(String reqId, String urlStr, String optsJson) {
                if (!permissions.contains("net")) {
                    appendLog(pluginId, "error", "permission-denied: net");
                    deliverFetch(reqId, "{\"error\":\"permission-denied: net\"}");
                    return;
                }
                netPool.execute(() -> {
                    try {
                        URL url = new URL(urlStr);
                        String scheme = url.getProtocol() == null ? "" : url.getProtocol().toLowerCase(Locale.US);
                        if (!"http".equals(scheme) && !"https".equals(scheme)) {
                            deliverFetch(reqId, "{\"error\":\"disallowed-scheme\"}");
                            return;
                        }
                        if (!allowsHost(url.getHost())) {
                            appendLog(pluginId, "error", "host-not-allowed: " + url.getHost());
                            deliverFetch(reqId, new JSONObject().put("error", "host-not-allowed: " + url.getHost()).toString());
                            return;
                        }
                        JSONObject opts = new JSONObject(optsJson == null || optsJson.isEmpty() ? "{}" : optsJson);
                        HttpURLConnection conn = (HttpURLConnection) url.openConnection();
                        String method = opts.optString("method", "GET").toUpperCase(Locale.US);
                        conn.setRequestMethod(method);
                        conn.setConnectTimeout(15_000);
                        conn.setReadTimeout(15_000);
                        JSONObject headers = opts.optJSONObject("headers");
                        if (headers != null) {
                            Iterator<String> it = headers.keys();
                            while (it.hasNext()) {
                                String k = it.next();
                                conn.setRequestProperty(k, headers.optString(k));
                            }
                        }
                        if (opts.has("body") && !opts.isNull("body")) {
                            byte[] b = opts.optString("body", "").getBytes(StandardCharsets.UTF_8);
                            conn.setDoOutput(true);
                            try (OutputStream os = conn.getOutputStream()) { os.write(b); }
                        }
                        int status = conn.getResponseCode();
                        InputStream is = status >= 400 ? conn.getErrorStream() : conn.getInputStream();
                        String text = is != null ? new String(readAllBytes(is, MAX_FETCH_BYTES), StandardCharsets.UTF_8) : "";
                        conn.disconnect();
                        JSONObject res = new JSONObject()
                            .put("status", status)
                            .put("ok", status >= 200 && status < 300)
                            .put("text", text);
                        deliverFetch(reqId, res.toString());
                    } catch (Exception e) {
                        try {
                            deliverFetch(reqId, new JSONObject().put("error", String.valueOf(e.getMessage())).toString());
                        } catch (Exception ignored) {}
                    }
                });
            }

            @JavascriptInterface
            public void onActionDone(String callId, boolean ok, String text) {
                ActionWaiter w = waiters.get(callId);
                if (w == null) return;
                if (ok) w.succeed(text);
                else w.fail(text);
            }

            private void deliverFetch(String reqId, String json) {
                mainHandler.post(() -> {
                    if (!disposed && webView != null) {
                        webView.evaluateJavascript(
                            "globalThis.__antunesFetchDone && globalThis.__antunesFetchDone(" + JSONObject.quote(reqId) + "," + JSONObject.quote(json) + ");",
                            null
                        );
                    }
                });
            }
        }
    }

    private static final class ActionWaiter {
        final CountDownLatch latch = new CountDownLatch(1);
        volatile String result = "";
        volatile String error = null;
        void succeed(String r) { this.result = r == null ? "" : r; latch.countDown(); }
        void fail(String e) { this.error = e == null ? "动作执行失败" : e; latch.countDown(); }
    }

    private static String buildPreloadScript(String id, String version, String hostVersion) {
        return "(function(){"
            + "globalThis.__antunesActions=Object.create(null);globalThis.__antunesEventListeners=Object.create(null);"
            + "var __fetches=Object.create(null),__fseq=1;"
            + "globalThis.__antunesFetchDone=function(id,raw){var cb=__fetches[id];delete __fetches[id];if(!cb)return;var r={};try{r=JSON.parse(raw);}catch(e){r={error:String(e)};}if(r.error){cb[1](new Error(r.error));return;}var txt=String(r.text||'');cb[0]({status:r.status||0,ok:!!r.ok,text:txt,json:function(){return JSON.parse(txt);}});};"
            + "globalThis.console={log:function(){__antunesBridge.log('info',Array.prototype.slice.call(arguments).join(' '));},warn:function(){__antunesBridge.log('warn',Array.prototype.slice.call(arguments).join(' '));},error:function(){__antunesBridge.log('error',Array.prototype.slice.call(arguments).join(' '));}};"
            + "function makeStore(scope){return Object.freeze({get:function(k){var r=__antunesBridge.kvOp(scope,'get',String(k),'');if(r.indexOf('__ERR__:')===0)throw new Error(r.slice(8));return r==='__NULL__'?null:r;},set:function(k,v){var r=__antunesBridge.kvOp(scope,'set',String(k),v==null?'':String(v));if(r.indexOf('__ERR__:')===0)throw new Error(r.slice(8));},remove:function(k){var r=__antunesBridge.kvOp(scope,'remove',String(k),'');if(r.indexOf('__ERR__:')===0)throw new Error(r.slice(8));}});}"
            + "globalThis.antunes=Object.freeze({"
            + "plugin:Object.freeze({id:" + JSONObject.quote(id) + ",version:" + JSONObject.quote(version) + ",hostVersion:" + JSONObject.quote(hostVersion) + ",platform:'android'}),"
            + "log:Object.freeze({info:function(m){__antunesBridge.log('info',String(m));},warn:function(m){__antunesBridge.log('warn',String(m));},error:function(m){__antunesBridge.log('error',String(m));}}),"
            + "net:Object.freeze({fetch:function(url,opts){return new Promise(function(res,rej){var fid='f'+(++__fseq);__fetches[fid]=[res,rej];__antunesBridge.fetchAsync(fid,String(url),JSON.stringify(opts||{}));});}}),"
            + "storage:makeStore('storage'),"
            + "secrets:makeStore('secrets'),"
            + "ui:Object.freeze({toast:function(m){__antunesBridge.toast(String(m));},registerTheme:function(spec){var err=__antunesBridge.registerTheme(JSON.stringify(spec||{}));if(err)throw new Error(err);},registerSlot:function(spec){var err=__antunesBridge.registerSlot(JSON.stringify(spec||{}));if(err)throw new Error(err);},registerLibraryRow:function(spec){var err=__antunesBridge.registerLayoutItem('libraryRow',JSON.stringify(spec||{}));if(err)throw new Error(err);},registerTopAction:function(spec){var err=__antunesBridge.registerLayoutItem('topAction',JSON.stringify(spec||{}));if(err)throw new Error(err);},registerNavItem:function(spec){var err=__antunesBridge.registerLayoutItem('navItem',JSON.stringify(spec||{}));if(err)throw new Error(err);},applyLayoutPreset:function(spec){var err=__antunesBridge.registerLayoutItem('preset',JSON.stringify(spec||{}));if(err)throw new Error(err);},registerMenuAction:function(spec){var err=__antunesBridge.registerExtItem('menu',JSON.stringify(spec||{}));if(err)throw new Error(err);},registerPlayerAction:function(spec){var err=__antunesBridge.registerExtItem('playerAction',JSON.stringify(spec||{}));if(err)throw new Error(err);},registerPlayerStyle:function(spec){var err=__antunesBridge.registerPlayerStyle(JSON.stringify(spec||{}));if(err)throw new Error(err);},registerLibraryStyle:function(spec){var err=__antunesBridge.registerLibraryStyle(JSON.stringify(spec||{}));if(err)throw new Error(err);},showModal:function(spec){var err=__antunesBridge.showModal(JSON.stringify(spec||{}));if(err)throw new Error(err);},registerAction:function(aid,fn){if(typeof fn!=='function')throw new Error('action handler must be a function');globalThis.__antunesActions[String(aid)]=fn;}}),"
            + "player:Object.freeze({getState:function(){var r=__antunesBridge.playerState();if(r.indexOf('__ERR__:')===0)throw new Error(r.slice(8));return JSON.parse(r||'{}');},play:function(){var e=__antunesBridge.playerControl('play',0);if(e)throw new Error(e);},pause:function(){var e=__antunesBridge.playerControl('pause',0);if(e)throw new Error(e);},toggle:function(){var e=__antunesBridge.playerControl('toggle',0);if(e)throw new Error(e);},next:function(){var e=__antunesBridge.playerControl('next',0);if(e)throw new Error(e);},previous:function(){var e=__antunesBridge.playerControl('previous',0);if(e)throw new Error(e);},seek:function(ms){var e=__antunesBridge.playerControl('seek',Number(ms)||0);if(e)throw new Error(e);}}),"
            + "events:Object.freeze({on:function(n,fn){var e=__antunesBridge.checkEventsPerm();if(e)throw new Error(e);if(typeof fn!=='function')throw new Error('listener must be a function');var k=String(n);if(!globalThis.__antunesEventListeners[k])globalThis.__antunesEventListeners[k]=[];globalThis.__antunesEventListeners[k].push(fn);}}),"
            + "library:Object.freeze({getSummary:function(){var r=__antunesBridge.librarySummary();if(r.indexOf('__ERR__:')===0)throw new Error(r.slice(8));return JSON.parse(r||'{}');},toggleLikeCurrent:function(){var e=__antunesBridge.libraryWrite('toggleLikeCurrent','');if(e)throw new Error(e);},createPlaylist:function(name){var e=__antunesBridge.libraryWrite('createPlaylist',String(name||''));if(e)throw new Error(e);}}),"
            + "providers:Object.freeze({registerLyrics:function(spec){var e=__antunesBridge.registerExtItem('lyrics',JSON.stringify(spec||{}));if(e)throw new Error(e);},registerCover:function(spec){var e=__antunesBridge.registerExtItem('cover',JSON.stringify(spec||{}));if(e)throw new Error(e);},registerPlatform:function(spec){var e=__antunesBridge.registerExtItem('platform',JSON.stringify(spec||{}));if(e)throw new Error(e);}}),"
            + "settings:Object.freeze({get:function(k){var r=__antunesBridge.settingsGet(String(k));if(r.indexOf('__ERR__:')===0)throw new Error(r.slice(8));return r==='__NULL__'?null:r;},set:function(k,v){var e=__antunesBridge.settingsSet(String(k),v==null?'':String(v));if(e)throw new Error(e);}}),"
            + "clipboard:Object.freeze({read:function(){var r=__antunesBridge.clipboardOp('read','');if(r.indexOf('__ERR__:')===0)throw new Error(r.slice(8));return r;},write:function(t){var r=__antunesBridge.clipboardOp('write',String(t||''));if(r.indexOf('__ERR__:')===0)throw new Error(r.slice(8));}})"
            + "});"
            + "globalThis.module={exports:{}};"
            + "globalThis.exports=globalThis.module.exports;"
            + "})();";
    }

    // MARK: - Package Unpacking & Validation

    private static final class UnpackedPackage {
        final JSONObject manifest;
        final String script;
        final String sha256;
        UnpackedPackage(JSONObject manifest, String script, String sha256) {
            this.manifest = manifest;
            this.script = script;
            this.sha256 = sha256;
        }
    }

    private static UnpackedPackage unpack(byte[] data) throws Exception {
        if (data == null || data.length < 4) throw new IOException("插件包为空");
        String sha256 = sha256Hex(data);
        // ZIP magic: PK\x03\x04
        if (data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04) {
            Map<String, byte[]> files = new LinkedHashMap<>();
            int totalUnzipped = 0;
            try (ZipInputStream zis = new ZipInputStream(new ByteArrayInputStream(data))) {
                ZipEntry e;
                while ((e = zis.getNextEntry()) != null) {
                    if (e.isDirectory() || e.getName().contains("..")) continue;
                    int remain = MAX_PACKAGE_BYTES - totalUnzipped;
                    if (remain <= 0) throw new IOException("ZIP 插件包解压后超过 20MB 上限");
                    byte[] entryBytes = readAllBytes(zis, remain);
                    totalUnzipped += entryBytes.length;
                    files.put(e.getName(), entryBytes);
                }
            }
            byte[] mBytes = findZipFile(files, "manifest.json");
            if (mBytes == null) throw new IOException("ZIP 插件包中缺少 manifest.json");
            JSONObject manifest = new JSONObject(new String(mBytes, StandardCharsets.UTF_8));
            validateManifest(manifest);
            String mainPath = manifest.optString("main", "index.js");
            if (mainPath.isEmpty()) mainPath = "index.js";
            byte[] sBytes = findZipFile(files, mainPath);
            if (sBytes == null) throw new IOException("ZIP 插件包中缺少入口脚本：" + mainPath);
            return new UnpackedPackage(manifest, new String(sBytes, StandardCharsets.UTF_8), sha256);
        }

        // Single-file JSON .antunesplugin
        JSONObject env;
        try {
            env = new JSONObject(new String(data, StandardCharsets.UTF_8));
        } catch (Exception e) {
            throw new IOException("插件包格式无效，请选择有效的 .antunesplugin 文件");
        }
        String code = env.optString("code", "");
        if (code.trim().isEmpty()) throw new IOException("插件脚本内容为空");
        JSONObject manifest = new JSONObject(env.toString());
        manifest.remove("code");
        validateManifest(manifest);
        return new UnpackedPackage(manifest, code, sha256);
    }

    private static byte[] findZipFile(Map<String, byte[]> files, String name) {
        if (files.containsKey(name)) return files.get(name);
        String suffix = "/" + name;
        for (Map.Entry<String, byte[]> e : files.entrySet()) {
            if (e.getKey().endsWith(suffix)) return e.getValue();
        }
        return null;
    }

    private static void validateManifest(JSONObject m) throws IOException {
        if (m.optInt("antunes", 0) != PROTOCOL_VERSION) {
            throw new IOException("不支持的插件协议版本：v" + m.optInt("antunes", 0));
        }
        String id = m.optString("id", "").trim();
        if (id.isEmpty() || id.length() > 80 || !id.matches("^[a-z0-9][a-z0-9._-]*$")) {
            throw new IOException("插件 ID 无效：" + id);
        }
        if (m.optString("version", "").trim().isEmpty()) {
            throw new IOException("插件版本号不能为空");
        }
        JSONArray perms = m.optJSONArray("permissions");
        if (perms != null) {
            for (int i = 0; i < perms.length(); i++) {
                String p = perms.optString(i, "");
                if (!ALLOWED_PERMISSIONS.contains(p)) {
                    throw new IOException("不支持的权限声明：" + p);
                }
            }
        }
    }

    // MARK: - Helpers

    private static synchronized String runKv(File file, String op, String key, String value) {
        JSONObject map = new JSONObject();
        String raw = readString(file);
        if (!raw.isEmpty()) {
            try { map = new JSONObject(raw); } catch (Exception ignored) {}
        }
        try {
            if ("get".equals(op)) {
                return map.has(key) ? map.optString(key, "") : "__NULL__";
            }
            if ("set".equals(op)) {
                map.put(key, value == null ? "" : value);
                writeString(file, map.toString());
                return "ok";
            }
            if ("remove".equals(op)) {
                map.remove(key);
                writeString(file, map.toString());
                return "ok";
            }
        } catch (Exception ignored) {}
        return "";
    }

    private static synchronized String runEncryptedSecretKv(Context ctx, String pluginId, String op, String key, String value) {
        try {
            android.content.SharedPreferences sp = ctx.getSharedPreferences("antunes_plugin_secrets_" + pluginId, Context.MODE_PRIVATE);
            String masterKey = ensureMasterKey(ctx);
            if ("get".equals(op)) {
                String enc = sp.getString(key, null);
                if (enc == null) return "__NULL__";
                return aesGcmDecrypt(masterKey, enc);
            }
            if ("set".equals(op)) {
                String enc = aesGcmEncrypt(masterKey, value == null ? "" : value);
                sp.edit().putString(key, enc).apply();
                return "ok";
            }
            if ("remove".equals(op)) {
                sp.edit().remove(key).apply();
                return "ok";
            }
        } catch (Exception e) {
            Log.w(TAG, "secret kv failed: " + e.getMessage());
        }
        return "__NULL__";
    }

    private static synchronized String ensureMasterKey(Context ctx) {
        android.content.SharedPreferences sp = ctx.getSharedPreferences("antunes_plugin_keystore", Context.MODE_PRIVATE);
        String k = sp.getString("k1", null);
        if (k != null && k.length() >= 32) return k;
        byte[] raw = new byte[32];
        new java.security.SecureRandom().nextBytes(raw);
        k = android.util.Base64.encodeToString(raw, android.util.Base64.NO_WRAP);
        sp.edit().putString("k1", k).apply();
        return k;
    }

    private static String aesGcmEncrypt(String b64Key, String plain) throws Exception {
        byte[] keyBytes = android.util.Base64.decode(b64Key, android.util.Base64.NO_WRAP);
        byte[] iv = new byte[12];
        new java.security.SecureRandom().nextBytes(iv);
        javax.crypto.Cipher c = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
        c.init(javax.crypto.Cipher.ENCRYPT_MODE, new javax.crypto.spec.SecretKeySpec(keyBytes, "AES"), new javax.crypto.spec.GCMParameterSpec(128, iv));
        byte[] ct = c.doFinal(plain.getBytes(StandardCharsets.UTF_8));
        byte[] out = new byte[iv.length + ct.length];
        System.arraycopy(iv, 0, out, 0, iv.length);
        System.arraycopy(ct, 0, out, iv.length, ct.length);
        return android.util.Base64.encodeToString(out, android.util.Base64.NO_WRAP);
    }

    private static String aesGcmDecrypt(String b64Key, String b64Cipher) throws Exception {
        byte[] keyBytes = android.util.Base64.decode(b64Key, android.util.Base64.NO_WRAP);
        byte[] all = android.util.Base64.decode(b64Cipher, android.util.Base64.NO_WRAP);
        if (all.length < 13) return "";
        byte[] iv = Arrays.copyOfRange(all, 0, 12);
        byte[] ct = Arrays.copyOfRange(all, 12, all.length);
        javax.crypto.Cipher c = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
        c.init(javax.crypto.Cipher.DECRYPT_MODE, new javax.crypto.spec.SecretKeySpec(keyBytes, "AES"), new javax.crypto.spec.GCMParameterSpec(128, iv));
        return new String(c.doFinal(ct), StandardCharsets.UTF_8);
    }

    private static byte[] readAllBytes(InputStream is, int maxBytes) throws IOException {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int total = 0;
        int n;
        while ((n = is.read(buf)) != -1) {
            total += n;
            if (total > maxBytes) throw new IOException("数据大小超过安全上限（" + (maxBytes / (1024 * 1024)) + "MB）");
            bos.write(buf, 0, n);
        }
        return bos.toByteArray();
    }

    private static String readString(File file) {
        if (file == null || !file.exists()) return "";
        try (InputStream is = new FileInputStream(file)) {
            return new String(readAllBytes(is, MAX_PACKAGE_BYTES), StandardCharsets.UTF_8);
        } catch (Exception e) {
            return "";
        }
    }

    private static void writeString(File file, String content) {
        if (file == null) return;
        File parent = file.getParentFile();
        if (parent != null && !parent.exists()) parent.mkdirs();
        try (FileOutputStream fos = new FileOutputStream(file)) {
            fos.write((content == null ? "" : content).getBytes(StandardCharsets.UTF_8));
        } catch (Exception e) {
            Log.w(TAG, "writeString failed: " + e.getMessage());
        }
    }

    private static void deleteRecursive(File f) {
        if (f == null || !f.exists()) return;
        if (f.isDirectory()) {
            File[] children = f.listFiles();
            if (children != null) {
                for (File c : children) deleteRecursive(c);
            }
        }
        f.delete();
    }

    private static String sha256Hex(byte[] data) throws Exception {
        byte[] d = MessageDigest.getInstance("SHA-256").digest(data);
        StringBuilder sb = new StringBuilder();
        for (byte b : d) sb.append(String.format(Locale.US, "%02x", b));
        return sb.toString();
    }
}
