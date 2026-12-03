package com.antunes.app;

import android.content.Context;
import android.content.SharedPreferences;
import android.util.Base64;
import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.MessageDigest;
import java.security.PublicKey;
import java.security.SecureRandom;
import java.security.spec.X509EncodedKeySpec;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.UUID;
import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * 酷狗音乐（kugou）、汽水音乐（qishui）、波点音乐（bodian）的统一多账号管理与原生 API 客户端。
 * 与 MusicApi（网易云）和 QQMusicAuth（QQ 音乐）共享 5 槽位池，允许单平台重复登录多个账号，
 * 并保持单账号激活互斥及独立账号作用域（kg:<uid> / qs:<uid> / bd:<uid>）。
 */
final class ExtraPlatformAuth {
    private static ExtraPlatformAuth shared;
    private static final String PREF_NAME = "antunes_extra_platforms_v1";
    private static final String KEY_ACCOUNTS = "saved_accounts";
    private static final String KEY_ACTIVE_ID = "active_id";
    private static final String KEY_KG_GUID = "kg_guid";
    private static final String KEY_KG_MID = "kg_mid";
    private static final String KEY_BD_DEVID = "bd_devid";

    static final String KG_GATEWAY = "https://gateway.kugou.com";
    static final String KG_LOGIN = "https://login-user.kugou.com";
    static final String KG_LISTEN = "https://listenservice.kugou.com";
    static final String KG_CLOUD = "https://mcloudservice.kugou.com";
    static final String KG_RSA_PUBLIC_KEY = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDECi0Np2UR87scwrvTr72L6oO01rBbbBPriSDFPxr3Z5syug0O24QyQO8bg27+0+4kBzTBTBOZ/WWU0WryL1JSXRTXLgFVxtzIY41Pe7lPOgsfTCn5kZcvKhYKJesKnnJDNr5/abvTGf+rHG3YRwsCHcQ08/q6ifSioBszvb3QiwIDAQAB";
    static final String KG_APPID = "3116";
    static final String KG_CLIENTVER = "11440";
    static final String KG_QR_APPID = "1001";
    static final String KG_QR_SRC_APPID = "2919";
    static final String KG_WEB_SIGN = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt";
    static final String KG_ANDROID_SIGN = "LnT6xpN3khm36zse0QzvmgTZ3waWdRSA";
    static final String KG_UPSTREAM_APPID = "1005";
    static final String KG_UPSTREAM_VER = "20489";
    static final String KG_PLAY_SALT = "kgcloudv2";
    static final String KG_UA = "Android15-1070-11440-46-0-DiscoveryDRADProtocol-wifi";
    static final String BROWSER_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

    static final String BD_API = "https://bd-api.kuwo.cn";
    static final String BD_LYRIC = "https://mlyric.kuwo.cn";
    static final String QS_API = "https://api.qishui.com";

    static final class ResolvedAudio {
        final String url;
        final String quality;
        final String format;
        final Map<String, String> headers;
        ResolvedAudio(String url, String quality, String format, Map<String, String> headers) {
            this.url = url;
            this.quality = quality;
            this.format = format;
            this.headers = headers == null ? Collections.emptyMap() : headers;
        }
    }

    private final Context appContext;
    private final SharedPreferences prefs;
    private JSONArray savedAccounts = new JSONArray();
    private String activeId = "";
    private final String kgGuid;
    private final String kgMid;
    private final String bdDevId;

    static synchronized ExtraPlatformAuth shared(Context context) {
        if (shared == null) shared = new ExtraPlatformAuth(context.getApplicationContext());
        return shared;
    }

    private ExtraPlatformAuth(Context context) {
        appContext = context.getApplicationContext();
        prefs = appContext.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE);
        try {
            savedAccounts = new JSONArray(prefs.getString(KEY_ACCOUNTS, "[]"));
        } catch (Exception e) {
            savedAccounts = new JSONArray();
        }
        activeId = prefs.getString(KEY_ACTIVE_ID, "");
        if (!activeId.isEmpty() && findAccount(activeId) == null) activeId = "";

        String g = prefs.getString(KEY_KG_GUID, "");
        if (g.isEmpty()) {
            g = UUID.randomUUID().toString();
            prefs.edit().putString(KEY_KG_GUID, g).apply();
        }
        kgGuid = g;
        String m = prefs.getString(KEY_KG_MID, "");
        if (m.isEmpty()) {
            m = kgCalculateMid(kgGuid);
            prefs.edit().putString(KEY_KG_MID, m).apply();
        }
        kgMid = m;
        String bd = prefs.getString(KEY_BD_DEVID, "");
        if (bd.length() != 32) {
            bd = md5Hex(UUID.randomUUID().toString());
            prefs.edit().putString(KEY_BD_DEVID, bd).apply();
        }
        bdDevId = bd;
    }

    synchronized boolean isLoggedIn() {
        return !activeId.isEmpty() && findAccount(activeId) != null;
    }

    synchronized String activePlatform() {
        JSONObject rec = findAccount(activeId);
        return rec == null ? "" : rec.optString("platform", "");
    }

    synchronized String activeScope() {
        return isLoggedIn() ? activeId : "";
    }

    synchronized int savedCount() {
        return savedAccounts.length();
    }

    private synchronized JSONObject findAccount(String id) {
        if (id == null || id.isEmpty()) return null;
        for (int i = 0; i < savedAccounts.length(); i++) {
            JSONObject o = savedAccounts.optJSONObject(i);
            if (o != null && id.equals(o.optString("id"))) return o;
        }
        return null;
    }

    private synchronized JSONObject activeRecord() {
        return findAccount(activeId);
    }

    private String activeQishuiCookie() {
        JSONObject rec = activeRecord();
        JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
        return creds != null ? creds.optString("cookie", "") : "";
    }

    private synchronized void persist() {
        prefs.edit()
            .putString(KEY_ACCOUNTS, savedAccounts.toString())
            .putString(KEY_ACTIVE_ID, activeId)
            .apply();
    }

    synchronized JSONObject status() {
        JSONObject out = new JSONObject();
        try {
            JSONObject rec = activeRecord();
            if (rec == null) {
                out.put("loggedIn", false);
                out.put("platform", "");
                out.put("id", "");
                out.put("userId", "");
                out.put("nickname", "");
                out.put("avatarUrl", "");
                out.put("vipBadge", "");
            } else {
                out.put("loggedIn", true);
                out.put("platform", rec.optString("platform", ""));
                out.put("id", rec.optString("id", ""));
                out.put("userId", rec.optString("userId", ""));
                out.put("nickname", rec.optString("nickname", ""));
                out.put("avatarUrl", rec.optString("avatarUrl", ""));
                out.put("vipBadge", rec.optString("vipBadge", ""));
            }
        } catch (Exception ignored) {}
        return out;
    }

    synchronized JSONArray listAccounts() {
        JSONArray out = new JSONArray();
        for (int i = 0; i < savedAccounts.length(); i++) {
            JSONObject rec = savedAccounts.optJSONObject(i);
            if (rec == null) continue;
            try {
                JSONObject item = new JSONObject();
                item.put("id", rec.optString("id"));
                item.put("userId", rec.optString("userId"));
                item.put("platform", rec.optString("platform"));
                item.put("nickname", rec.optString("nickname"));
                item.put("avatarUrl", rec.optString("avatarUrl"));
                item.put("vipBadge", rec.optString("vipBadge"));
                item.put("active", rec.optString("id").equals(activeId));
                out.put(item);
            } catch (Exception ignored) {}
        }
        return out;
    }

    synchronized JSONObject saveAndActivate(String platform, String userId, String nickname,
                                            String avatarUrl, String vipBadge,
                                            JSONObject credentials, int otherPlatformCount) throws Exception {
        String prefix = scopePrefix(platform);
        if (prefix.isEmpty() || userId == null || userId.trim().isEmpty()) {
            throw new IOException("账号标识无效，请重新登录");
        }
        String uid = userId.trim();
        String id = prefix + ":" + uid;
        JSONObject record = new JSONObject();
        record.put("id", id);
        record.put("platform", platform);
        record.put("userId", uid);
        record.put("nickname", (nickname == null || nickname.isEmpty()) ? platformLabel(platform) + "用户" : nickname);
        record.put("avatarUrl", avatarUrl == null ? "" : avatarUrl);
        record.put("vipBadge", vipBadge == null ? "" : vipBadge);
        record.put("credentials", credentials == null ? new JSONObject() : credentials);

        int existingIdx = -1;
        for (int i = 0; i < savedAccounts.length(); i++) {
            JSONObject o = savedAccounts.optJSONObject(i);
            if (o != null && id.equals(o.optString("id"))) { existingIdx = i; break; }
        }
        if (existingIdx >= 0) {
            savedAccounts.put(existingIdx, record);
        } else {
            if (savedAccounts.length() + otherPlatformCount >= 5) {
                throw new IOException("最多保存五个账号，请先移除一个");
            }
            savedAccounts.put(record);
        }
        activeId = id;
        persist();
        return status();
    }

    synchronized JSONObject switchAccount(String id) throws Exception {
        JSONObject rec = findAccount(id);
        if (rec == null) throw new IOException("未找到已保存的账号");
        activeId = id;
        persist();
        return status();
    }

    synchronized void removeAccount(String id) throws Exception {
        if (id != null && id.equals(activeId)) throw new IOException("请先切换或退出当前账号");
        JSONArray next = new JSONArray();
        for (int i = 0; i < savedAccounts.length(); i++) {
            JSONObject o = savedAccounts.optJSONObject(i);
            if (o != null && !id.equals(o.optString("id"))) next.put(o);
        }
        savedAccounts = next;
        persist();
    }

    synchronized void deactivateForSwitch() {
        if (activeId.isEmpty()) return;
        activeId = "";
        persist();
    }

    synchronized JSONObject logout() {
        if (!activeId.isEmpty()) {
            String target = activeId;
            JSONArray next = new JSONArray();
            for (int i = 0; i < savedAccounts.length(); i++) {
                JSONObject o = savedAccounts.optJSONObject(i);
                if (o != null && !target.equals(o.optString("id"))) next.put(o);
            }
            savedAccounts = next;
            activeId = "";
            persist();
        }
        return status();
    }

    // MARK: - QR & Cookie Login

    JSONObject qrStart(String platform) throws Exception {
        if ("kugou".equals(platform)) return kugouQrStart();
        if ("bodian".equals(platform)) return bodianQrStart();
        throw new IOException("该平台请使用专属扫码或 Cookie 登录");
    }

    JSONObject qrPoll(String platform, String key, int otherPlatformCount) throws Exception {
        if ("kugou".equals(platform)) return kugouQrPoll(key, otherPlatformCount);
        if ("bodian".equals(platform)) return bodianQrPoll(key, otherPlatformCount);
        throw new IOException("不支持的扫码轮询平台");
    }

    JSONObject cookieLogin(String platform, String rawCookie, int otherPlatformCount) throws Exception {
        Map<String, String> cookies = parseCookieString(rawCookie);
        if ("qishui".equals(platform)) {
            String sessionId = firstNonEmpty(cookies.get("sessionid"), cookies.get("sessionid_ss"), cookies.get("sid_tt"));
            if (sessionId.isEmpty()) throw new IOException("未检测到有效的汽水音乐 sessionid，请完整复制 Cookie");
            JSONObject creds = new JSONObject();
            for (Map.Entry<String, String> e : cookies.entrySet()) creds.put(e.getKey(), e.getValue());
            String cookieHeader = buildCookieHeader(cookies);
            creds.put("cookie", cookieHeader);
            String uid = firstNonEmpty(cookies.get("user_id"), cookies.get("uid"), cookies.get("uid_tt"));
            String nick = "汽水音乐用户";
            String avatar = "";
            try {
                JSONObject info = qishuiGet("/luna/pc/me", Collections.emptyMap(), cookieHeader);
                JSONObject user = info.optJSONObject("user");
                if (user == null) user = info;
                uid = firstNonEmpty(user.optString("id"), uid);
                nick = firstNonEmpty(user.optString("nickname"), nick);
                JSONObject av = user.optJSONObject("medium_avatar_url");
                if (av != null) {
                    JSONArray urls = av.optJSONArray("urls");
                    if (urls != null && urls.length() > 0) avatar = urls.optString(0, "");
                }
            } catch (Exception ignored) {}
            if (uid.isEmpty()) uid = String.valueOf(Math.abs(sessionId.hashCode()) + 100000L);
            creds.put("user_id", uid);
            return saveAndActivate("qishui", uid, nick, avatar, "", creds, otherPlatformCount);
        }
        if ("kugou".equals(platform)) {
            String uid = digitsOnly(firstNonEmpty(cookies.get("userid"), cookies.get("user_id"), cookies.get("KUGOU_API_USERID")));
            String token = firstNonEmpty(cookies.get("token"), cookies.get("t"));
            if (uid.isEmpty() || token.isEmpty()) throw new IOException("未检测到酷狗 userid / token，请确认 Cookie 完整");
            JSONObject creds = new JSONObject();
            creds.put("userid", uid);
            creds.put("token", token);
            creds.put("dfid", firstNonEmpty(cookies.get("dfid"), "-"));
            creds.put("KUGOU_API_MID", firstNonEmpty(cookies.get("KUGOU_API_MID"), cookies.get("mid"), kgMid));
            creds.put("KUGOU_API_GUID", kgGuid);
            return saveAndActivate("kugou", uid, firstNonEmpty(cookies.get("nickname"), "酷狗音乐用户 " + uid),
                firstNonEmpty(cookies.get("avatar"), ""), "", creds, otherPlatformCount);
        }
        if ("bodian".equals(platform)) {
            String uid = digitsOnly(firstNonEmpty(cookies.get("userid"), cookies.get("uid")));
            String token = firstNonEmpty(cookies.get("token"));
            if (uid.isEmpty() || token.isEmpty()) throw new IOException("未检测到波点 userid / token");
            JSONObject creds = new JSONObject();
            creds.put("userid", uid);
            creds.put("token", token);
            return saveAndActivate("bodian", uid, firstNonEmpty(cookies.get("nickname"), "波点音乐用户"), "", "", creds, otherPlatformCount);
        }
        throw new IOException("不支持的平台：" + platform);
    }

    // MARK: - Kugou Protocol

    private JSONObject kugouQrStart() throws Exception {
        String qrTxt = "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=" + KG_APPID + "&";
        Map<String, String> params = new LinkedHashMap<>();
        params.put("appid", KG_QR_APPID);
        params.put("type", "1");
        params.put("plat", "4");
        params.put("qrcode_txt", qrTxt);
        params.put("srcappid", KG_QR_SRC_APPID);
        JSONObject json = kugouRequest(KG_LOGIN, "/v2/qrcode", params, true, null);
        String key = deepString(json, "qrcode", "key");
        if (key.isEmpty()) throw new IOException("酷狗二维码获取失败");
        JSONObject out = new JSONObject();
        out.put("key", key);
        out.put("url", "https://h5.kugou.com/apps/loginQRCode/html/index.html?qrcode=" + urlEncode(key));
        return out;
    }

    private JSONObject kugouQrPoll(String key, int otherPlatformCount) throws Exception {
        Map<String, String> params = new LinkedHashMap<>();
        params.put("plat", "4");
        params.put("appid", KG_APPID);
        params.put("srcappid", KG_QR_SRC_APPID);
        params.put("qrcode", key);
        JSONObject json = kugouRequest(KG_LOGIN, "/v2/get_userinfo_qrcode", params, true, null);
        int status = deepInt(json, "status");
        String token = deepString(json, "token", "user_token", "access_token");
        String uid = digitsOnly(deepString(json, "userid", "user_id", "uid"));
        JSONObject out = new JSONObject();
        if (token.isEmpty() || uid.isEmpty()) {
            if (status == 2) out.put("state", "scanned");
            else if (status == 3) out.put("state", "expired");
            else out.put("state", "waiting");
            return out;
        }
        String nick = firstNonEmpty(deepString(json, "nickname", "nick", "username"), "酷狗音乐用户 " + uid);
        String avatar = deepString(json, "avatar", "pic", "headpic");
        int vip = deepInt(json, "vip_type", "vipType", "isvip");
        JSONObject creds = new JSONObject();
        creds.put("userid", uid);
        creds.put("token", token);
        creds.put("nickname", nick);
        creds.put("avatar", avatar);
        creds.put("vipType", String.valueOf(vip));
        creds.put("KUGOU_API_GUID", kgGuid);
        creds.put("KUGOU_API_MID", kgMid);
        creds.put("dfid", "-");
        JSONObject st = saveAndActivate("kugou", uid, nick, avatar, vip > 0 ? "VIP" : "", creds, otherPlatformCount);
        out.put("state", "success");
        out.put("status", st);
        return out;
    }

    private JSONObject kugouRequest(String baseUrl, String path, Map<String, String> params,
                                    boolean webSign, JSONObject creds) throws Exception {
        TreeMap<String, String> sorted = new TreeMap<>(params);
        sorted.put("clienttime", String.valueOf(System.currentTimeMillis() / 1000L));
        if (!sorted.containsKey("mid")) sorted.put("mid", creds != null ? creds.optString("KUGOU_API_MID", kgMid) : kgMid);
        if (!sorted.containsKey("uuid")) sorted.put("uuid", creds != null ? creds.optString("KUGOU_API_GUID", kgGuid) : kgGuid);
        if (!sorted.containsKey("dfid")) sorted.put("dfid", creds != null ? creds.optString("dfid", "-") : "-");
        if (!sorted.containsKey("appid")) sorted.put("appid", KG_APPID);
        if (!sorted.containsKey("clientver")) sorted.put("clientver", KG_CLIENTVER);

        StringBuilder sb = new StringBuilder();
        String key = webSign ? KG_WEB_SIGN : KG_ANDROID_SIGN;
        sb.append(key);
        for (Map.Entry<String, String> e : sorted.entrySet()) {
            sb.append(e.getKey()).append('=').append(e.getValue());
        }
        sb.append(key);
        sorted.put("signature", md5Hex(sb.toString()));

        StringBuilder url = new StringBuilder(baseUrl).append(path).append('?');
        boolean first = true;
        for (Map.Entry<String, String> e : sorted.entrySet()) {
            if (!first) url.append('&');
            first = false;
            url.append(urlEncode(e.getKey())).append('=').append(urlEncode(e.getValue()));
        }
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("User-Agent", webSign ? BROWSER_UA : KG_UA);
        headers.put("dfid", sorted.get("dfid"));
        headers.put("mid", sorted.get("mid"));
        if (creds != null && !creds.optString("token").isEmpty()) {
            headers.put("Cookie", "userid=" + creds.optString("userid") + "; token=" + creds.optString("token")
                + "; KUGOU_API_MID=" + sorted.get("mid") + "; dfid=" + sorted.get("dfid"));
        }
        return new JSONObject(httpGet(url.toString(), headers));
    }

    private JSONObject kugouRequest(String baseUrl, String path, Map<String, String> params,
                                    boolean webSign, JSONObject creds, JSONObject body, String router) throws Exception {
        TreeMap<String, String> sorted = new TreeMap<>(params);
        sorted.put("clienttime", String.valueOf(System.currentTimeMillis() / 1000L));
        if (!sorted.containsKey("mid")) sorted.put("mid", creds != null ? creds.optString("KUGOU_API_MID", kgMid) : kgMid);
        if (!sorted.containsKey("uuid")) sorted.put("uuid", creds != null ? creds.optString("KUGOU_API_GUID", kgGuid) : kgGuid);
        if (!sorted.containsKey("dfid")) sorted.put("dfid", creds != null ? creds.optString("dfid", "-") : "-");
        if (!sorted.containsKey("appid")) sorted.put("appid", KG_APPID);
        if (!sorted.containsKey("clientver")) sorted.put("clientver", KG_CLIENTVER);

        if ("cloudlist.service.kugou.com".equals(router) && creds != null) {
            if (!sorted.containsKey("userid") && !creds.optString("userid").isEmpty()) sorted.put("userid", creds.optString("userid"));
            if (!sorted.containsKey("token") && !creds.optString("token").isEmpty()) sorted.put("token", creds.optString("token"));
            sorted.put("uuid", "-");
        }
        String bodyStr = body == null ? "" : body.toString();
        StringBuilder sb = new StringBuilder();
        String key = webSign ? KG_WEB_SIGN : KG_ANDROID_SIGN;
        sb.append(key);
        for (Map.Entry<String, String> e : sorted.entrySet()) {
            sb.append(e.getKey()).append('=').append(e.getValue());
        }
        sb.append(bodyStr).append(key);
        sorted.put("signature", md5Hex(sb.toString()));

        StringBuilder url = new StringBuilder(baseUrl).append(path).append('?');
        boolean first = true;
        for (Map.Entry<String, String> e : sorted.entrySet()) {
            if (!first) url.append('&');
            first = false;
            url.append(urlEncode(e.getKey())).append('=').append(urlEncode(e.getValue()));
        }
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("User-Agent", webSign ? BROWSER_UA : KG_UA);
        headers.put("Content-Type", "application/json");
        headers.put("dfid", sorted.get("dfid"));
        headers.put("mid", sorted.get("mid"));
        if (router != null && !router.isEmpty()) headers.put("x-router", router);
        if (creds != null && !creds.optString("token").isEmpty()) {
            headers.put("Cookie", "userid=" + creds.optString("userid") + "; token=" + creds.optString("token")
                + "; KUGOU_API_MID=" + sorted.get("mid") + "; dfid=" + sorted.get("dfid"));
        }
        return new JSONObject(httpPost(url.toString(), bodyStr, headers));
    }

    // MARK: - Bodian Protocol

    private JSONObject bodianQrStart() throws Exception {
        JSONObject json = bodianCall("/api/ucenter/login/qrCode", Collections.emptyMap(), null, "GET", true, true);
        JSONObject data = json.optJSONObject("data");
        String key = data == null ? "" : data.optString("qrCode", "");
        if (key.isEmpty()) throw new IOException("波点二维码获取失败");
        JSONObject out = new JSONObject();
        out.put("key", key);
        out.put("url", "https://bodian-oia.kuwo.cn/bodian/download.html?pageName=login_pc&pt=3&id=" + urlEncode(key));
        return out;
    }

    private JSONObject bodianQrPoll(String key, int otherPlatformCount) throws Exception {
        Map<String, String> params = new LinkedHashMap<>();
        params.put("qrCode", key);
        JSONObject json = bodianCall("/api/ucenter/login/qrCodeStatus", params, null, "GET", true, true);
        JSONObject data = json.optJSONObject("data");
        int st = data == null ? 0 : data.optInt("status", 0);
        JSONObject out = new JSONObject();
        if (st == 1) { out.put("state", "waiting"); return out; }
        if (st == 2) { out.put("state", "expired"); return out; }
        if (st != 3) { out.put("state", "waiting"); return out; }

        JSONObject loginBody = new JSONObject();
        loginBody.put("authType", 10);
        loginBody.put("qrCode", key);
        JSONObject loginResp;
        try {
            loginResp = bodianCall("/api/ucenter/users/login", Collections.emptyMap(), loginBody, "POST", true, true);
        } catch (IOException e) {
            if (e.getMessage() != null && e.getMessage().contains("11027")) {
                out.put("state", "scanned");
                return out;
            }
            throw e;
        }
        JSONObject d = loginResp.optJSONObject("data");
        if (d == null) throw new IOException("波点登录响应异常");
        JSONObject user = d.optJSONObject("userInfo");
        if (user == null) user = d.optJSONObject("user");
        String uid = digitsOnly(firstNonEmpty(
            d.optString("uid"), d.optString("id"),
            user != null ? user.optString("uid") : "",
            user != null ? user.optString("id") : ""
        ));
        String token = firstNonEmpty(d.optString("token"), user != null ? user.optString("token") : "");
        String nick = firstNonEmpty(user != null ? user.optString("nickname") : "", d.optString("nickname"), "波点音乐用户");
        String avatar = firstNonEmpty(user != null ? user.optString("headImg") : "", d.optString("headImg"), "");
        JSONObject creds = new JSONObject();
        creds.put("userid", uid);
        creds.put("token", token);
        creds.put("nickname", nick);
        creds.put("avatar", avatar);
        JSONObject statusObj = saveAndActivate("bodian", uid, nick, avatar, "", creds, otherPlatformCount);
        out.put("state", "success");
        out.put("status", statusObj);
        return out;
    }

    private JSONObject bodianCall(String path, Map<String, String> params, JSONObject body,
                                  String method, boolean signed, boolean anonymous) throws Exception {
        JSONObject rec = anonymous ? null : activeRecord();
        JSONObject creds = rec == null ? null : rec.optJSONObject("credentials");
        String uid = (creds != null && !creds.optString("userid").isEmpty()) ? creds.optString("userid") : "-1";
        String token = (creds != null) ? creds.optString("token", "") : "";

        List<String[]> query = new ArrayList<>();
        for (Map.Entry<String, String> e : params.entrySet()) query.add(new String[]{e.getKey(), e.getValue()});
        query.add(new String[]{"uid", uid});
        query.add(new String[]{"token", token});

        String bodyText = "";
        if (body != null && !"GET".equals(method)) bodyText = sortedJsonString(body);
        if (signed) {
            query.add(new String[]{"timestamp", String.valueOf(System.currentTimeMillis())});
            String encodedQ = formEncode(query);
            query.add(new String[]{"sign", bodianSign(path, encodedQ, bodyText)});
        }
        String url = BD_API + path + "?" + formEncode(query);
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("User-Agent", "Dart/3.3 (dart:io)");
        headers.put("plat", "win");
        headers.put("channel", "W1");
        headers.put("ver", "1.1.7");
        headers.put("svrver", "13");
        headers.put("api-ver", "application/json");
        headers.put("brand", "Windows");
        headers.put("net", "wifi");
        headers.put("devid", bdDevId);
        headers.put("qimei36", bdDevId);
        headers.put("Content-Type", "application/json");
        if (!anonymous && !token.isEmpty()) {
            headers.put("uid", uid);
            headers.put("token", token);
        }
        String respText = "GET".equals(method) ? httpGet(url, headers) : httpRequest(method, url, bodyText, headers);
        JSONObject json = new JSONObject(respText);
        int code = json.optInt("code", -1);
        if (code != 200) throw new IOException("波点请求失败 (" + code + ")");
        return json;
    }

    private static String bodianSign(String path, String query, String body) {
        StringBuilder alnum = new StringBuilder();
        for (int i = 0; i < query.length(); i++) {
            char c = query.charAt(i);
            if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) alnum.append(c);
        }
        char[] chars = alnum.toString().toCharArray();
        Arrays.sort(chars);
        String seed = "kuwotest" + new String(chars);
        if (body != null && !body.isEmpty()) seed += md5Hex(body + "kuwotest");
        return md5Hex(seed + path);
    }

    // MARK: - Qishui Protocol

    private JSONObject qishuiGet(String path, Map<String, String> params, String cookieHeader) throws Exception {
        StringBuilder url = new StringBuilder(QS_API).append(path);
        if (!params.isEmpty()) {
            url.append('?');
            boolean first = true;
            for (Map.Entry<String, String> e : params.entrySet()) {
                if (!first) url.append('&');
                first = false;
                url.append(urlEncode(e.getKey())).append('=').append(urlEncode(e.getValue()));
            }
        }
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("User-Agent", BROWSER_UA);
        headers.put("Referer", "https://music.douyin.com/");
        if (cookieHeader != null && !cookieHeader.isEmpty()) headers.put("Cookie", cookieHeader);
        return new JSONObject(httpGet(url.toString(), headers));
    }

    private JSONObject qishuiPcPost(String path, JSONObject payload, String cookieHeader) throws Exception {
        long ts = System.currentTimeMillis();
        String url = QS_API + path
            + "?aid=386088&app_name=luna_pc&region=cn&geo_region=cn&os_region=cn"
            + "&device_platform=windows&version_name=3.3.0&version_code=30030000"
            + "&device_id=" + ts + "&iid=" + (ts + 1);
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("User-Agent", "LunaPC/3.3.0(359450208)");
        headers.put("Referer", "https://music.douyin.com/");
        headers.put("Content-Type", "application/json");
        if (cookieHeader != null && !cookieHeader.isEmpty()) headers.put("Cookie", cookieHeader);
        String resp = httpPost(url, payload == null ? "{}" : payload.toString(), headers);
        JSONObject json = new JSONObject(resp);
        if (json.has("status_code") && json.optInt("status_code", -1) != 0) {
            throw new IOException("汽水音乐操作失败 (" + json.optInt("status_code", -1) + ")");
        }
        return json;
    }

    private JSONObject kugouCloudlistEncrypted(String path, JSONObject payload, String uid, String token, JSONObject creds) throws Exception {
        String password = randomLower(6);
        byte[] encrypted = aesCBCEncrypt(payload.toString().getBytes(StandardCharsets.UTF_8), password);
        long uidNum = 0;
        try { uidNum = Long.parseLong(uid); } catch (Exception ignored) {}
        JSONObject envJson = new JSONObject();
        envJson.put("aes", password);
        envJson.put("uid", uidNum);
        envJson.put("token", token);
        byte[] rsa = rsaEncryptPKCS1(envJson.toString().getBytes(StandardCharsets.UTF_8), KG_RSA_PUBLIC_KEY);
        if (encrypted == null || rsa == null) throw new IOException("酷狗歌单加密失败");

        String ts = String.valueOf(System.currentTimeMillis() / 1000L);
        String mid = creds.optString("KUGOU_API_MID", kgMid);
        String key = md5Hex(KG_APPID + KG_ANDROID_SIGN + KG_CLIENTVER + ts);
        String url = KG_GATEWAY + path + "?clienttime=" + ts + "&mid=" + urlEncode(mid)
            + "&key=" + key + "&clientver=" + KG_CLIENTVER + "&appid=" + KG_APPID
            + "&last_area=gztx&last_time=" + ts + "&p=" + bytesToHex(rsa).toUpperCase(Locale.ROOT);
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("User-Agent", KG_UA);
        headers.put("x-router", "cloudlist.service.kugou.com");
        headers.put("Content-Type", "application/json");
        String b64 = android.util.Base64.encodeToString(encrypted, android.util.Base64.NO_WRAP);
        HttpURLConnection conn = (HttpURLConnection) new URL(url).openConnection();
        conn.setRequestMethod("POST");
        conn.setConnectTimeout(15000);
        conn.setReadTimeout(20000);
        conn.setDoOutput(true);
        for (Map.Entry<String, String> e : headers.entrySet()) conn.setRequestProperty(e.getKey(), e.getValue());
        try (OutputStream os = conn.getOutputStream()) { os.write(b64.getBytes(StandardCharsets.UTF_8)); }
        int code = conn.getResponseCode();
        InputStream is = (code >= 200 && code < 300) ? conn.getInputStream() : conn.getErrorStream();
        if (is == null) throw new IOException("HTTP " + code);
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        while ((n = is.read(buf)) != -1) bos.write(buf, 0, n);
        is.close();
        byte[] raw = bos.toByteArray();
        byte[] dec = aesCBCDecrypt(raw, password);
        String text = dec != null ? new String(dec, StandardCharsets.UTF_8) : new String(raw, StandardCharsets.UTF_8);
        JSONObject json = new JSONObject(text);
        int status = json.optInt("status", 1);
        int err = json.optInt("error_code", json.optInt("errcode", 0));
        if (status == 0 || (err != 0 && err != 200)) {
            throw new IOException(firstNonEmpty(json.optString("error"), json.optString("errmsg"), "酷狗歌单操作失败"));
        }
        return json;
    }

    JSONObject createPlaylist(String name, boolean isPrivate) throws Exception {
        String trimmed = name == null ? "" : name.trim();
        if (trimmed.isEmpty()) throw new IOException("请输入歌单名称");
        JSONObject rec = activeRecord();
        if (rec == null) throw new IOException("请先登录");
        String p = rec.optString("platform", "");
        JSONObject creds = rec.optJSONObject("credentials");
        if (creds == null) creds = new JSONObject();

        if ("kugou".equals(p)) {
            String uid = creds.optString("userid", rec.optString("uid", ""));
            String token = creds.optString("token", "");
            long uidNum = 0;
            try { uidNum = Long.parseLong(uid); } catch (Exception ignored) {}
            JSONObject body = new JSONObject();
            body.put("userid", uidNum);
            body.put("token", token);
            body.put("total_ver", 0);
            body.put("name", trimmed);
            body.put("type", 0);
            body.put("source", 1);
            body.put("is_pri", isPrivate ? 1 : 0);
            body.put("from_shupinmv", 0);
            body.put("list_create_userid", uid);
            body.put("list_create_listid", "0");
            body.put("list_create_gid", "");
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("last_time", String.valueOf(System.currentTimeMillis() / 1000L));
            pr.put("last_area", "gztx");
            JSONObject resp = kugouRequest(KG_GATEWAY, "/v5/add_list", pr, false, creds, body, "cloudlist.service.kugou.com");
            JSONObject data = resp.optJSONObject("data");
            String listId = data != null ? firstNonEmpty(data.optString("listid"), data.optString("id")) : firstNonEmpty(resp.optString("listid"), resp.optString("id"));
            if (listId.isEmpty()) throw new IOException("酷狗创建歌单失败");
            JSONObject out = new JSONObject();
            out.put("id", listId);
            out.put("name", trimmed);
            return out;
        } else if ("qishui".equals(p)) {
            String cookie = creds.optString("cookie", "");
            JSONObject body = new JSONObject();
            body.put("title", trimmed);
            body.put("is_private", isPrivate);
            JSONObject resp = qishuiPcPost("/luna/pc/me/playlist/create", body, cookie);
            JSONObject pl = resp.optJSONObject("playlist");
            String pid = pl != null ? pl.optString("id", "") : resp.optString("playlist_id", "");
            if (pid.isEmpty()) throw new IOException("汽水音乐创建歌单失败");
            JSONObject out = new JSONObject();
            out.put("id", pid);
            out.put("name", trimmed);
            return out;
        } else if ("bodian".equals(p)) {
            JSONObject body = new JSONObject();
            body.put("name", trimmed);
            body.put("private", isPrivate);
            JSONObject resp = bodianCall("/api/service/playlist", Collections.emptyMap(), body, "POST", true, false);
            JSONObject data = resp.optJSONObject("data");
            String pid = data != null ? data.optString("id", "") : "";
            if (pid.isEmpty()) throw new IOException("波点音乐创建歌单失败");
            JSONObject out = new JSONObject();
            out.put("id", pid);
            out.put("name", trimmed);
            return out;
        }
        throw new IOException("当前平台暂不支持创建歌单");
    }

    JSONObject deletePlaylist(JSONObject playlist) throws Exception {
        JSONObject rec = activeRecord();
        if (rec == null) throw new IOException("请先登录");
        String p = rec.optString("platform", "");
        JSONObject creds = rec.optJSONObject("credentials");
        if (creds == null) creds = new JSONObject();
        String pid = playlist == null ? "" : firstNonEmpty(playlist.optString("rawId"), playlist.optString("id"));
        if (pid.isEmpty()) throw new IOException("歌单标识无效");

        if ("kugou".equals(p)) {
            String uid = creds.optString("userid", rec.optString("uid", ""));
            String token = creds.optString("token", "");
            long listId = 0;
            try { listId = Long.parseLong(pid); } catch (Exception ignored) {}
            if (listId <= 0) throw new IOException("酷狗歌单标识无效");
            JSONObject body = new JSONObject();
            body.put("listid", listId);
            body.put("total_ver", 0);
            body.put("type", 1);
            kugouCloudlistEncrypted("/v2/delete_list", body, uid, token, creds);
            return new JSONObject().put("ok", true);
        } else if ("qishui".equals(p)) {
            String cookie = creds.optString("cookie", "");
            JSONObject body = new JSONObject();
            body.put("playlist_ids", new JSONArray().put(pid));
            qishuiPcPost("/luna/pc/me/playlist/delete", body, cookie);
            return new JSONObject().put("ok", true);
        } else if ("bodian".equals(p)) {
            long num = 0;
            try { num = Long.parseLong(pid); } catch (Exception ignored) {}
            if (num <= 0) throw new IOException("波点歌单标识无效");
            JSONObject body = new JSONObject();
            body.put("playlistIds", new JSONArray().put(num));
            bodianCall("/api/service/playlist", Collections.emptyMap(), body, "DELETE", true, false);
            return new JSONObject().put("ok", true);
        }
        throw new IOException("当前平台暂不支持删除歌单");
    }

    JSONObject renamePlaylist(JSONObject playlist, String name) throws Exception {
        String trimmed = name == null ? "" : name.trim();
        if (trimmed.isEmpty()) throw new IOException("请输入歌单名称");
        JSONObject rec = activeRecord();
        if (rec == null) throw new IOException("请先登录");
        String p = rec.optString("platform", "");
        JSONObject creds = rec.optJSONObject("credentials");
        if (creds == null) creds = new JSONObject();
        String pid = playlist == null ? "" : firstNonEmpty(playlist.optString("rawId"), playlist.optString("id"));
        if (pid.isEmpty()) throw new IOException("歌单标识无效");

        if ("kugou".equals(p)) {
            String uid = creds.optString("userid", rec.optString("uid", ""));
            String token = creds.optString("token", "");
            long listId = 0;
            try { listId = Long.parseLong(pid); } catch (Exception ignored) {}
            if (listId <= 0) throw new IOException("酷狗歌单标识无效");
            JSONObject body = new JSONObject();
            body.put("total_ver", 0);
            body.put("listid", listId);
            body.put("type", 0);
            body.put("sort", 0);
            body.put("tags", "");
            body.put("intro", playlist.optString("description", ""));
            body.put("name", trimmed);
            kugouCloudlistEncrypted("/v1/modify_list", body, uid, token, creds);
            return new JSONObject().put("name", trimmed);
        } else if ("qishui".equals(p)) {
            String cookie = creds.optString("cookie", "");
            JSONObject body = new JSONObject();
            body.put("playlist_id", pid);
            body.put("name", trimmed);
            qishuiPcPost("/luna/pc/me/playlist/update", body, cookie);
            return new JSONObject().put("name", trimmed);
        } else if ("bodian".equals(p)) {
            long num = 0;
            try { num = Long.parseLong(pid); } catch (Exception ignored) {}
            if (num <= 0) throw new IOException("波点歌单标识无效");
            Map<String, String> infoPr = new LinkedHashMap<>();
            infoPr.put("source", "5");
            JSONObject infoResp = bodianCall("/api/service/playlist/info/" + pid, infoPr, null, "GET", true, false);
            JSONObject info = infoResp.optJSONObject("data");
            JSONArray tags = new JSONArray();
            if (info != null && info.optJSONArray("categories") != null) {
                JSONArray cats = info.optJSONArray("categories");
                for (int i = 0; i < cats.length(); i++) {
                    JSONObject c = cats.optJSONObject(i);
                    if (c != null && c.optInt("id", 0) > 0) tags.put(c.optInt("id"));
                }
            }
            JSONObject body = new JSONObject();
            body.put("id", num);
            body.put("name", trimmed);
            body.put("description", info != null ? info.optString("description", "") : "");
            body.put("pic", info != null ? info.optString("pic", "") : "");
            body.put("categoryList", tags);
            bodianCall("/api/service/playlist", Collections.emptyMap(), body, "PUT", true, false);
            return new JSONObject().put("name", trimmed);
        }
        throw new IOException("当前平台暂不支持编辑歌单");
    }

    JSONObject playlistTracks(JSONObject playlist, JSONArray tracks, boolean adding) throws Exception {
        JSONObject rec = activeRecord();
        if (rec == null) throw new IOException("请先登录");
        if (tracks == null || tracks.length() == 0) throw new IOException("未选择歌曲");
        String p = rec.optString("platform", "");
        JSONObject creds = rec.optJSONObject("credentials");
        if (creds == null) creds = new JSONObject();
        String pid = playlist == null ? "" : firstNonEmpty(playlist.optString("rawId"), playlist.optString("id"));
        if (pid.isEmpty()) throw new IOException("歌单标识无效");

        if ("kugou".equals(p)) {
            String uid = creds.optString("userid", rec.optString("uid", ""));
            String token = creds.optString("token", "");
            long uidNum = 0, listId = 0;
            try { uidNum = Long.parseLong(uid); } catch (Exception ignored) {}
            try { listId = Long.parseLong(pid); } catch (Exception ignored) {}
            if (listId <= 0) throw new IOException("酷狗歌单标识无效");
            if (adding) {
                JSONArray resources = new JSONArray();
                for (int i = 0; i < tracks.length(); i++) {
                    JSONObject t = tracks.optJSONObject(i);
                    if (t == null) continue;
                    String hash = firstNonEmpty(t.optString("hash"), t.optString("kugouHash"));
                    if (hash.isEmpty()) continue;
                    String tName = t.optString("name", "");
                    String tAr = t.optString("artist", "");
                    JSONObject res = new JSONObject();
                    res.put("number", 1);
                    res.put("name", tAr.isEmpty() ? tName : (tAr + " - " + tName));
                    res.put("hash", hash);
                    res.put("size", 0);
                    res.put("sort", 0);
                    res.put("timelen", 0);
                    res.put("bitrate", 0);
                    long albumId = 0, mixId = 0;
                    try { albumId = Long.parseLong(t.optString("albumId", "0")); } catch (Exception ignored) {}
                    try { mixId = Long.parseLong(firstNonEmpty(t.optString("kugouAlbumAudioId"), t.optString("mixSongId"), "0")); } catch (Exception ignored) {}
                    res.put("album_id", albumId);
                    res.put("mixsongid", mixId);
                    resources.put(res);
                }
                if (resources.length() == 0) throw new IOException("未找到有效的酷狗歌曲标识");
                JSONObject body = new JSONObject();
                body.put("userid", uidNum);
                body.put("token", token);
                body.put("listid", listId);
                body.put("list_ver", 0);
                body.put("type", 0);
                body.put("slow_upload", 1);
                body.put("scene", "false;null");
                body.put("data", resources);
                Map<String, String> pr = new LinkedHashMap<>();
                pr.put("last_time", String.valueOf(System.currentTimeMillis() / 1000L));
                pr.put("last_area", "gztx");
                kugouRequest(KG_GATEWAY, "/v6/add_song", pr, false, creds, body, "cloudlist.service.kugou.com");
            } else {
                // 先拉歌单条目匹配 fileid
                JSONObject listBody = new JSONObject();
                listBody.put("userid", uidNum);
                listBody.put("token", token);
                listBody.put("listid", listId);
                listBody.put("type", 0);
                listBody.put("page", 1);
                listBody.put("pagesize", 500);
                JSONObject listResp = kugouRequest(KG_GATEWAY, "/v2/get_list_all_file", Collections.emptyMap(), false, creds, listBody, "cloudlist.service.kugou.com");
                JSONArray rows = listResp.optJSONObject("data") != null ? listResp.optJSONObject("data").optJSONArray("info") : listResp.optJSONArray("info");
                JSONArray fileIds = new JSONArray();
                if (rows != null) {
                    for (int i = 0; i < tracks.length(); i++) {
                        JSONObject t = tracks.optJSONObject(i);
                        if (t == null) continue;
                        String hash = firstNonEmpty(t.optString("hash"), t.optString("kugouHash")).toLowerCase(Locale.ROOT);
                        String mix = firstNonEmpty(t.optString("kugouAlbumAudioId"), t.optString("mixSongId"));
                        for (int j = 0; j < rows.length(); j++) {
                            JSONObject row = rows.optJSONObject(j);
                            if (row == null) continue;
                            String rHash = firstNonEmpty(row.optString("hash"), row.optString("FileHash")).toLowerCase(Locale.ROOT);
                            String rMix = firstNonEmpty(row.optString("mixsongid"), row.optString("album_audio_id"));
                            boolean hit = (!mix.isEmpty() && !"0".equals(mix) && mix.equals(rMix)) || (!hash.isEmpty() && hash.equals(rHash));
                            if (hit) {
                                long fid = row.optLong("fileid", row.optLong("file_id", 0));
                                if (fid > 0) {
                                    fileIds.put(new JSONObject().put("fileid", fid));
                                    break;
                                }
                            }
                        }
                    }
                }
                if (fileIds.length() == 0) throw new IOException("未在歌单中找到该歌曲，请刷新后重试");
                JSONObject delBody = new JSONObject();
                delBody.put("listid", listId);
                delBody.put("userid", uidNum);
                delBody.put("token", token);
                delBody.put("type", 0);
                delBody.put("list_ver", 0);
                delBody.put("data", fileIds);
                kugouRequest(KG_GATEWAY, "/v4/delete_songs", Collections.emptyMap(), false, creds, delBody, "cloudlist.service.kugou.com");
            }
            return new JSONObject().put("ok", true);
        } else if ("qishui".equals(p)) {
            String cookie = creds.optString("cookie", "");
            JSONArray media = new JSONArray();
            for (int i = 0; i < tracks.length(); i++) {
                JSONObject t = tracks.optJSONObject(i);
                if (t == null) continue;
                String tid = firstNonEmpty(t.optString("qishuiTrackId"), t.optString("rawId"), t.optString("id"));
                if (!tid.isEmpty()) media.put(new JSONObject().put("id", tid).put("type", "track"));
            }
            if (media.length() == 0) throw new IOException("未找到有效的汽水歌曲标识");
            JSONObject body = new JSONObject();
            body.put("playlist_id", pid);
            body.put("media", media);
            qishuiPcPost(adding ? "/luna/pc/me/playlist/media/append" : "/luna/pc/me/playlist/media/delete", body, cookie);
            return new JSONObject().put("ok", true);
        } else if ("bodian".equals(p)) {
            long num = 0;
            try { num = Long.parseLong(pid); } catch (Exception ignored) {}
            if (num <= 0) throw new IOException("波点歌单标识无效");
            JSONArray ids = new JSONArray();
            for (int i = 0; i < tracks.length(); i++) {
                JSONObject t = tracks.optJSONObject(i);
                if (t == null) continue;
                String mid = firstNonEmpty(t.optString("bodianMusicId"), t.optString("rawId"), t.optString("id"));
                try {
                    long midNum = Long.parseLong(mid);
                    if (midNum > 0) ids.put(midNum);
                } catch (Exception ignored) {}
            }
            if (ids.length() == 0) throw new IOException("未找到有效的波点歌曲标识");
            JSONObject body = new JSONObject();
            body.put("playlistId", num);
            body.put("musicIds", ids);
            bodianCall(adding ? "/api/service/playlist/music" : "/api/service/playlist/music/delete",
                Collections.emptyMap(), body, "POST", true, false);
            return new JSONObject().put("ok", true);
        }
        throw new IOException("当前平台暂不支持修改歌单歌曲");
    }

    // MARK: - Unified Feature APIs

    JSONObject fetchHome() throws Exception {
        String p = activePlatform();
        JSONObject out = new JSONObject();
        out.put("playlists", new JSONArray());
        out.put("charts", new JSONArray());
        out.put("newSongs", new JSONArray());
        out.put("newAlbums", new JSONArray());
        out.put("topArtists", new JSONArray());
        if ("kugou".equals(p)) {
            JSONObject rec = activeRecord();
            JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
            try {
                Map<String, String> pr = new LinkedHashMap<>();
                pr.put("category_id", "0");
                pr.put("page", "1");
                pr.put("pagesize", "16");
                JSONObject resp = kugouRequest(KG_GATEWAY, "/v2/special_recommend", pr, false, creds);
                JSONArray lists = parseKugouPlaylists(resp);
                if (lists.length() == 0) lists = fetchKugouWebPlaylists(1);
                out.put("playlists", lists);
            } catch (Exception ignored) {
                try { out.put("playlists", fetchKugouWebPlaylists(1)); } catch (Exception ignored2) {}
            }
            try {
                JSONObject resp = kugouRequest(KG_GATEWAY, "/rank/v1/list", Collections.emptyMap(), false, creds);
                JSONArray charts = parseKugouCharts(resp);
                if (charts.length() == 0) charts = fetchKugouWebCharts();
                out.put("charts", charts);
            } catch (Exception ignored) {
                try { out.put("charts", fetchKugouWebCharts()); } catch (Exception ignored2) {}
            }
            try { out.put("newSongs", fetchDaily()); } catch (Exception ignored) {}
        } else if ("bodian".equals(p)) {
            try {
                JSONObject resp = bodianCall("/api/service/playlist/recommend", Collections.emptyMap(), null, "GET", true, false);
                out.put("playlists", parseBodianPlaylists(resp));
            } catch (Exception ignored) {}
            try {
                JSONObject resp = bodianCall("/api/service/bang/list", Collections.emptyMap(), null, "GET", true, false);
                out.put("charts", parseBodianCharts(resp));
            } catch (Exception ignored) {}
            try { out.put("newSongs", fetchDaily()); } catch (Exception ignored) {}
        } else if ("qishui".equals(p)) {
            String cookie = activeQishuiCookie();
            try {
                JSONObject resp = qishuiGet("/luna/discover/mix", Collections.emptyMap(), cookie);
                out.put("playlists", parseQishuiPlaylists(resp));
            } catch (Exception ignored) {}
            try {
                JSONObject resp = qishuiGet("/luna/pc/discover", Collections.emptyMap(), cookie);
                out.put("charts", parseQishuiCharts(resp));
            } catch (Exception ignored) {}
            try { out.put("newSongs", fetchFM()); } catch (Exception ignored) {}
        }
        return out;
    }

    JSONObject fetchExplore(String category, int offset) throws Exception {
        String p = activePlatform();
        JSONObject out = new JSONObject();
        out.put("playlists", new JSONArray());
        out.put("more", false);
        boolean isRank = "排行榜".equals(category);
        if ("kugou".equals(p)) {
            JSONObject rec = activeRecord();
            JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
            if (isRank) {
                JSONArray charts = new JSONArray();
                try {
                    JSONObject resp = kugouRequest(KG_GATEWAY, "/rank/v1/list", Collections.emptyMap(), false, creds);
                    charts = parseKugouCharts(resp);
                } catch (Exception ignored) {}
                if (charts.length() == 0) charts = fetchKugouWebCharts();
                out.put("playlists", charts);
            } else {
                int pageNum = Math.max(1, offset / 30 + 1);
                JSONArray list = new JSONArray();
                try {
                    Map<String, String> pr = new LinkedHashMap<>();
                    pr.put("category_id", "0");
                    pr.put("page", String.valueOf(pageNum));
                    pr.put("pagesize", "30");
                    JSONObject resp = kugouRequest(KG_GATEWAY, "/v2/special_recommend", pr, false, creds);
                    list = parseKugouPlaylists(resp);
                } catch (Exception ignored) {}
                if (list.length() == 0) list = fetchKugouWebPlaylists(pageNum);
                out.put("playlists", list);
                out.put("more", list.length() >= 20);
            }
        } else if ("bodian".equals(p)) {
            if (isRank) {
                JSONObject resp = bodianCall("/api/service/bang/list", Collections.emptyMap(), null, "GET", true, false);
                out.put("playlists", parseBodianCharts(resp));
            } else {
                Map<String, String> pr = new LinkedHashMap<>();
                pr.put("pn", String.valueOf(Math.max(1, offset / 30 + 1)));
                pr.put("rn", "30");
                JSONObject resp = bodianCall("/api/service/playlist/recommend", pr, null, "GET", true, false);
                JSONArray list = parseBodianPlaylists(resp);
                out.put("playlists", list);
                out.put("more", list.length() >= 30);
            }
        } else if ("qishui".equals(p)) {
            String cookie = activeQishuiCookie();
            if (isRank) {
                JSONObject resp = qishuiGet("/luna/pc/discover", Collections.emptyMap(), cookie);
                out.put("playlists", parseQishuiCharts(resp));
            } else {
                JSONObject resp = qishuiGet("/luna/discover/mix", Collections.emptyMap(), cookie);
                out.put("playlists", parseQishuiPlaylists(resp));
            }
        }
        return out;
    }

    JSONArray fetchDaily() throws Exception {
        String p = activePlatform();
        if ("kugou".equals(p)) {
            JSONObject rec = activeRecord();
            JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("page", "1");
            pr.put("pagesize", "30");
            JSONObject resp = kugouRequest(KG_GATEWAY, "/everydayrec.service/everyday_song_recommend", pr, false, creds);
            return parseKugouTracks(resp);
        }
        if ("bodian".equals(p)) {
            try {
                Map<String, String> pr = new LinkedHashMap<>();
                pr.put("index", "0");
                pr.put("passRecName", "潮趣日推");
                JSONObject resp = bodianCall("/api/service/home/aiPlaylistDetail", pr, null, "GET", true, false);
                JSONArray tracks = parseBodianTracks(resp);
                if (tracks.length() > 0) return tracks;
            } catch (Exception ignored) {}
            JSONObject resp = bodianCall("/api/service/daily/recommend", Collections.emptyMap(), null, "GET", true, false);
            return parseBodianTracks(resp);
        }
        return new JSONArray();
    }

    JSONArray fetchFM() throws Exception {
        String p = activePlatform();
        if ("kugou".equals(p)) {
            JSONObject rec = activeRecord();
            JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("page", "1");
            pr.put("pagesize", "20");
            JSONObject resp = kugouRequest(KG_GATEWAY, "/everydayrec.service/everyday_song_recommend", pr, false, creds);
            return parseKugouTracks(resp);
        }
        if ("bodian".equals(p)) {
            try {
                JSONObject resp = bodianCall("/api/service/music/recommendList", Collections.emptyMap(), null, "GET", true, false);
                JSONArray tracks = parseBodianTracks(resp);
                if (tracks.length() > 0) return tracks;
            } catch (Exception ignored) {}
            JSONObject resp = bodianCall("/api/service/daily/recommend", Collections.emptyMap(), null, "GET", true, false);
            return parseBodianTracks(resp);
        }
        if ("qishui".equals(p)) {
            try {
                JSONObject resp = qishuiGet("/luna/pc/feed", Collections.singletonMap("count", "20"), activeQishuiCookie());
                return parseQishuiTracks(resp);
            } catch (Exception ignored) {}
        }
        return new JSONArray();
    }

    JSONArray fetchRank(boolean week) throws Exception {
        if (!"kugou".equals(activePlatform())) return new JSONArray();
        JSONObject rec = activeRecord();
        JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
        if (creds == null) return new JSONArray();
        String uid = creds.optString("userid", "");
        String token = creds.optString("token", "");
        if (uid.isEmpty() || token.isEmpty()) return new JSONArray();

        long timestamp = System.currentTimeMillis() / 1000L;
        String msg = "{\"clienttime\":" + timestamp + ",\"token\":\"" + token.replace("\"", "") + "\"}";
        byte[] enc = rsaEncryptRaw(msg.getBytes(StandardCharsets.UTF_8), KG_RSA_PUBLIC_KEY);
        if (enc == null) throw new IOException("酷狗听歌排行加密失败");

        JSONObject body = new JSONObject();
        body.put("t_userid", uid);
        body.put("userid", uid);
        body.put("list_type", week ? 0 : 1);
        body.put("area_code", 1);
        body.put("cover", 2);
        body.put("p", bytesToHex(enc).toUpperCase(Locale.ROOT));
        String bodyStr = body.toString();

        TreeMap<String, String> sorted = new TreeMap<>();
        sorted.put("appid", KG_APPID);
        sorted.put("clienttime", String.valueOf(timestamp));
        sorted.put("clientver", KG_CLIENTVER);
        sorted.put("dfid", creds.optString("dfid", "-"));
        sorted.put("mid", creds.optString("KUGOU_API_MID", kgMid));
        sorted.put("plat", "0");
        sorted.put("token", token);
        sorted.put("userid", uid);
        sorted.put("uuid", "-");
        StringBuilder sb = new StringBuilder(KG_ANDROID_SIGN);
        for (Map.Entry<String, String> e : sorted.entrySet()) sb.append(e.getKey()).append('=').append(e.getValue());
        sb.append(bodyStr).append(KG_ANDROID_SIGN);
        sorted.put("signature", md5Hex(sb.toString()));

        StringBuilder url = new StringBuilder(KG_LISTEN).append("/v2/get_list?");
        boolean first = true;
        for (Map.Entry<String, String> e : sorted.entrySet()) {
            if (!first) url.append('&');
            first = false;
            url.append(urlEncode(e.getKey())).append('=').append(urlEncode(e.getValue()));
        }
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("User-Agent", KG_UA);
        headers.put("Content-Type", "application/json");
        headers.put("dfid", sorted.get("dfid"));
        headers.put("mid", sorted.get("mid"));
        headers.put("Cookie", "userid=" + uid + "; token=" + token + "; KUGOU_API_MID=" + sorted.get("mid") + "; dfid=" + sorted.get("dfid"));
        JSONObject resp = new JSONObject(httpPost(url.toString(), bodyStr, headers));
        JSONObject data = resp.optJSONObject("data");
        JSONArray lists = data != null ? data.optJSONArray("lists") : null;
        JSONArray out = new JSONArray();
        if (lists == null) return out;
        for (int i = 0; i < lists.length(); i++) {
            JSONObject row = lists.optJSONObject(i);
            if (row == null) continue;
            JSONObject track = parseKugouSingleTrack(row);
            if (track == null) continue;
            JSONObject item = new JSONObject();
            item.put("song", track);
            item.put("playCount", Math.max(0, row.optInt("listen_count", 0)));
            out.put(item);
        }
        return out;
    }

    JSONObject fetchCloud() throws Exception {
        JSONObject out = new JSONObject();
        out.put("data", new JSONArray());
        out.put("usedSize", 0L);
        out.put("maxSize", 0L);
        if (!"kugou".equals(activePlatform())) return out;
        JSONObject rec = activeRecord();
        JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
        if (creds == null) return out;
        String uid = creds.optString("userid", "");
        String token = creds.optString("token", "");
        if (uid.isEmpty() || token.isEmpty()) return out;

        JSONArray songs = new JSONArray();
        long usedSize = 0L, maxSize = 0L;
        for (int page = 1; page <= 20; page++) {
            JSONObject payload = new JSONObject();
            payload.put("page", page);
            payload.put("pagesize", 100);
            payload.put("getkmr", 1);
            JSONObject resp = kugouCloudRequest("/v1/get_list", payload, uid, token, creds);
            JSONObject data = resp.optJSONObject("data");
            if (data == null) break;
            usedSize = data.optLong("used_size", usedSize);
            maxSize = data.optLong("max_size", maxSize);
            JSONArray list = data.optJSONArray("list");
            if (list == null || list.length() == 0) break;
            for (int i = 0; i < list.length(); i++) {
                JSONObject row = list.optJSONObject(i);
                if (row == null) continue;
                String hash = firstNonEmpty(row.optString("hash"), row.optString("FileHash"));
                String name = firstNonEmpty(row.optString("name"), row.optString("songname"), row.optString("SongName"));
                if (hash.isEmpty() || name.isEmpty()) continue;
                String artist = firstNonEmpty(row.optString("author_name"), row.optString("singername"), "");
                String title = name;
                if (artist.isEmpty() && name.contains(" - ")) {
                    int idx = name.indexOf(" - ");
                    artist = name.substring(0, idx).trim();
                    title = name.substring(idx + 3).trim();
                }
                if (title.endsWith(".mp3") || title.endsWith(".flac") || title.endsWith(".m4a") || title.endsWith(".wav")) {
                    title = title.substring(0, title.lastIndexOf('.'));
                }
                JSONObject t = new JSONObject();
                t.put("id", stablePositiveId("kugou:cloud:" + hash));
                t.put("platform", "kugou");
                t.put("name", title);
                t.put("artists", artist.isEmpty() ? "云盘音乐" : artist);
                t.put("album", firstNonEmpty(row.optString("album_name"), "酷狗云盘"));
                t.put("coverUrl", firstNonEmpty(row.optString("pic"), row.optString("sizable_cover")).replace("{size}", "300"));
                long dur = row.optLong("timelength", row.optLong("duration", 0));
                t.put("duration", dur > 1000 ? dur : dur * 1000L);
                t.put("kugouHash", hash);
                t.put("kugouAlbumAudioId", firstNonEmpty(row.optString("album_audio_id"), "0"));
                t.put("kugouAlbumId", firstNonEmpty(row.optString("album_id"), "0"));
                t.put("kugouCloudAudioId", firstNonEmpty(row.optString("audio_id"), "0"));
                t.put("kugouCloudName", name);
                t.put("kugouCloudOwnerId", uid);
                songs.put(t);
            }
            if (list.length() < 100 || page * 100 >= data.optInt("list_count", 0)) break;
        }
        out.put("data", songs);
        out.put("usedSize", usedSize);
        out.put("maxSize", maxSize);
        return out;
    }

    private JSONObject kugouCloudRequest(String path, JSONObject payload, String uid, String token, JSONObject creds) throws Exception {
        String password = randomLower(6);
        byte[] bodyBytes = aesCBCEncrypt(payload.toString().getBytes(StandardCharsets.UTF_8), password);
        long uidNum = 0;
        try { uidNum = Long.parseLong(uid); } catch (Exception ignored) {}
        JSONObject envJson = new JSONObject();
        envJson.put("aes", password);
        envJson.put("uid", uidNum > 0 ? uidNum : uid);
        envJson.put("token", token);
        byte[] envelope = rsaEncryptPKCS1(envJson.toString().getBytes(StandardCharsets.UTF_8), KG_RSA_PUBLIC_KEY);
        if (bodyBytes == null || envelope == null) throw new IOException("酷狗云盘加密失败");

        String ts = String.valueOf(System.currentTimeMillis() / 1000L);
        String mid = creds.optString("KUGOU_API_MID", kgMid);
        String key = md5Hex(KG_APPID + KG_ANDROID_SIGN + KG_CLIENTVER + ts);
        String url = KG_CLOUD + path + "?clienttime=" + ts + "&mid=" + urlEncode(mid)
            + "&key=" + key + "&clientver=" + KG_CLIENTVER + "&appid=" + KG_APPID
            + "&p=" + bytesToHex(envelope).toUpperCase(Locale.ROOT);

        HttpURLConnection conn = (HttpURLConnection) new URL(url).openConnection();
        conn.setRequestMethod("POST");
        conn.setConnectTimeout(15000);
        conn.setReadTimeout(20000);
        conn.setDoOutput(true);
        conn.setRequestProperty("User-Agent", KG_UA);
        conn.setRequestProperty("Content-Type", "application/octet-stream");
        try (OutputStream os = conn.getOutputStream()) { os.write(bodyBytes); }
        int code = conn.getResponseCode();
        InputStream is = (code >= 200 && code < 300) ? conn.getInputStream() : conn.getErrorStream();
        if (is == null) throw new IOException("HTTP " + code);
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        while ((n = is.read(buf)) != -1) bos.write(buf, 0, n);
        is.close();
        byte[] raw = bos.toByteArray();
        byte[] dec = aesCBCDecrypt(raw, password);
        String text = dec != null ? new String(dec, StandardCharsets.UTF_8) : new String(raw, StandardCharsets.UTF_8);
        return new JSONObject(text);
    }

    private JSONObject parseKugouSingleTrack(JSONObject row) {
        String hash = firstNonEmpty(row.optString("FileHash"), row.optString("hash"), row.optString("Hash"));
        String title = firstNonEmpty(row.optString("SongName"), row.optString("songname"), row.optString("name"));
        if (hash.isEmpty() || title.isEmpty()) return null;
        try {
            JSONObject t = new JSONObject();
            t.put("id", stablePositiveId("kugou:song:" + hash));
            t.put("platform", "kugou");
            t.put("name", title);
            t.put("artists", firstNonEmpty(row.optString("SingerName"), row.optString("singername"), row.optString("author_name"), "未知歌手"));
            t.put("album", firstNonEmpty(row.optString("AlbumName"), row.optString("album_name"), ""));
            t.put("coverUrl", firstNonEmpty(row.optString("Image"), row.optString("pic"), row.optString("sizable_cover")).replace("{size}", "300"));
            long dur = row.optLong("Duration", row.optLong("timelength", 0));
            t.put("duration", dur > 1000 ? dur : dur * 1000L);
            t.put("kugouHash", hash);
            t.put("kugouAlbumAudioId", firstNonEmpty(row.optString("MixSongID"), row.optString("album_audio_id"), "0"));
            t.put("kugouAlbumId", firstNonEmpty(row.optString("AlbumID"), row.optString("album_id"), "0"));
            return t;
        } catch (Exception e) {
            return null;
        }
    }

    JSONObject fetchLibrary() throws Exception {
        String p = activePlatform();
        JSONObject out = new JSONObject();
        out.put("likedPlaylist", JSONObject.NULL);
        out.put("likedIds", new JSONArray());
        out.put("created", new JSONArray());
        out.put("collected", new JSONArray());
        JSONObject rec = activeRecord();
        if (rec == null) return out;
        JSONObject creds = rec.optJSONObject("credentials");

        if ("kugou".equals(p)) {
            String uidStr = creds != null ? creds.optString("userid", "") : "";
            String tokenStr = creds != null ? creds.optString("token", "") : "";
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("total_ver", "979");
            pr.put("type", "2");
            pr.put("page", "1");
            pr.put("pagesize", "200");
            pr.put("userid", uidStr);
            pr.put("token", tokenStr);
            JSONObject body = new JSONObject();
            body.put("total_ver", 979);
            body.put("type", 2);
            body.put("page", 1);
            body.put("pagesize", 200);
            try { body.put("userid", Long.parseLong(uidStr)); } catch (Exception e) { body.put("userid", 0); }
            body.put("token", tokenStr);
            JSONObject resp = kugouRequest(KG_GATEWAY, "/v7/get_all_list", pr, false, creds, body, "cloudlist.service.kugou.com");
            JSONArray lists = parseKugouPlaylists(resp, uidStr);
            JSONArray created = new JSONArray();
            JSONArray collected = new JSONArray();
            for (int i = 0; i < lists.length(); i++) {
                JSONObject pl = lists.optJSONObject(i);
                if (pl == null) continue;
                String name = pl.optString("name");
                if (("我喜欢".equals(name) || "我喜欢的音乐".equals(name)) && out.isNull("likedPlaylist")) {
                    pl.put("name", "我喜欢的音乐");
                    pl.put("owned", true);
                    out.put("likedPlaylist", pl);
                } else if (pl.optBoolean("owned", true)) {
                    created.put(pl);
                } else {
                    collected.put(pl);
                }
            }
            out.put("created", created);
            out.put("collected", collected);
        } else if ("bodian".equals(p)) {
            String uid = creds != null ? creds.optString("userid", "") : "";
            Map<String, String> userPr = new LinkedHashMap<>();
            userPr.put("userId", uid);
            userPr.put("fromUid", uid);
            JSONArray created = new JSONArray();
            JSONArray collected = new JSONArray();
            java.util.Set<String> ownIds = new java.util.HashSet<>();
            try {
                JSONObject fondResp = bodianCall("/api/service/playlist/fond", userPr, null, "GET", true, false);
                JSONObject fondData = fondResp.optJSONObject("data");
                if (fondData != null) {
                    String fid = firstNonEmpty(fondData.optString("id"), fondData.optString("playlistId"));
                    if (!fid.isEmpty()) {
                        JSONObject likedPl = new JSONObject();
                        likedPl.put("id", fid);
                        likedPl.put("platform", "bodian");
                        likedPl.put("name", "我喜欢的音乐");
                        likedPl.put("coverUrl", firstNonEmpty(fondData.optString("pic"), fondData.optString("img")));
                        likedPl.put("trackCount", fondData.optInt("musicNum", fondData.optInt("total", 0)));
                        likedPl.put("owned", true);
                        out.put("likedPlaylist", likedPl);
                        ownIds.add(fid);
                    }
                }
            } catch (Exception ignored) {}
            try {
                JSONObject ownResp = bodianCall("/api/service/playlist/userCreate", userPr, null, "GET", true, false);
                JSONArray lists = parseBodianPlaylists(ownResp);
                for (int i = 0; i < lists.length(); i++) {
                    JSONObject pl = lists.optJSONObject(i);
                    if (pl == null) continue;
                    String pid = pl.optString("id");
                    if (ownIds.contains(pid)) continue;
                    if ("我喜欢".equals(pl.optString("name")) && out.isNull("likedPlaylist")) {
                        pl.put("name", "我喜欢的音乐");
                        out.put("likedPlaylist", pl);
                        ownIds.add(pid);
                    } else {
                        pl.put("owned", true);
                        created.put(pl);
                        ownIds.add(pid);
                    }
                }
            } catch (Exception ignored) {}
            try {
                Map<String, String> colPr = new LinkedHashMap<>(userPr);
                colPr.put("pn", "1");
                colPr.put("rn", "100");
                JSONObject colResp = bodianCall("/api/service/collect/4/list", colPr, null, "GET", true, false);
                JSONObject colData = colResp.optJSONObject("data");
                JSONArray rawRows = colData != null ? colData.optJSONArray("playLists") : null;
                if (rawRows != null) {
                    for (int i = 0; i < rawRows.length(); i++) {
                        JSONObject row = rawRows.optJSONObject(i);
                        if (row == null || row.optInt("sourceType", 0) == 6) continue;
                        String pid = firstNonEmpty(row.optString("id"), row.optString("playlistId"));
                        String name = firstNonEmpty(row.optString("name"), row.optString("title"));
                        if (pid.isEmpty() || name.isEmpty() || ownIds.contains(pid)) continue;
                        JSONObject pl = new JSONObject();
                        pl.put("id", pid);
                        pl.put("platform", "bodian");
                        pl.put("name", name);
                        pl.put("coverUrl", firstNonEmpty(row.optString("pic"), row.optString("img"), row.optString("cover")));
                        pl.put("trackCount", row.optInt("musicNum", row.optInt("total", 0)));
                        pl.put("owned", false);
                        collected.put(pl);
                        ownIds.add(pid);
                    }
                }
            } catch (Exception ignored) {}
            out.put("created", created);
            out.put("collected", collected);
        } else if ("qishui".equals(p)) {
            String cookie = activeQishuiCookie();
            JSONArray created = new JSONArray();
            JSONArray collected = new JSONArray();
            java.util.Set<String> seenIds = new java.util.HashSet<>();
            try {
                JSONObject resp = qishuiGet("/luna/pc/me/playlist", Collections.emptyMap(), cookie);
                JSONArray lists = parseQishuiPlaylists(resp);
                for (int i = 0; i < lists.length(); i++) {
                    JSONObject pl = lists.optJSONObject(i);
                    if (pl == null) continue;
                    String pid = pl.optString("id");
                    if (!seenIds.add(pid)) continue;
                    if (("我喜欢的音乐".equals(pl.optString("name")) || pl.optBoolean("isLiked", false)) && out.isNull("likedPlaylist")) {
                        pl.put("name", "我喜欢的音乐");
                        out.put("likedPlaylist", pl);
                    } else {
                        pl.put("owned", true);
                        created.put(pl);
                    }
                }
            } catch (Exception ignored) {}
            try {
                Map<String, String> cpr = new LinkedHashMap<>();
                cpr.put("aid", "386088");
                cpr.put("app_name", "luna_pc");
                cpr.put("device_platform", "windows");
                cpr.put("version_code", "30030000");
                cpr.put("cursor", "");
                cpr.put("count", "100");
                cpr.put("item_types", "playlist");
                JSONObject cresp = qishuiGet("/luna/me/collection/mixed", cpr, cookie);
                JSONArray mixed = cresp.optJSONArray("mixed_collections");
                if (mixed != null) {
                    for (int i = 0; i < mixed.length(); i++) {
                        JSONObject row = mixed.optJSONObject(i);
                        JSONObject item = row != null ? row.optJSONObject("playlist") : null;
                        if (item == null) continue;
                        String pid = item.optString("id", "");
                        String name = item.optString("title", item.optString("name", ""));
                        if (pid.isEmpty() || name.isEmpty() || !seenIds.add(pid)) continue;
                        String cover = "";
                        JSONObject urlCover = item.optJSONObject("url_cover");
                        if (urlCover != null) {
                            JSONArray urls = urlCover.optJSONArray("urls");
                            if (urls != null && urls.length() > 0) cover = urls.optString(0, "");
                        }
                        JSONObject pl = new JSONObject();
                        pl.put("id", pid);
                        pl.put("platform", "qishui");
                        pl.put("name", name);
                        pl.put("coverUrl", cover);
                        pl.put("trackCount", item.optInt("count_tracks", item.optInt("track_count", 0)));
                        pl.put("owned", false);
                        collected.put(pl);
                    }
                }
            } catch (Exception ignored) {}
            out.put("created", created);
            out.put("collected", collected);
        }
        applyLocalCoversToLibrary(p, out);
        return out;
    }

    private String localCoverFileName(String platform, String uid, String playlistId) {
        String safe = (platform + "_" + (uid == null ? "" : uid) + "_" + (playlistId == null ? "" : playlistId))
            .replaceAll("[^a-zA-Z0-9._-]", "_");
        return safe + ".jpg";
    }

    String updatePlaylistCover(String playlistId, String jpegBase64) throws Exception {
        JSONObject rec = activeRecord();
        if (rec == null) throw new IOException("请先登录");
        if (playlistId == null || playlistId.trim().isEmpty() || jpegBase64 == null || jpegBase64.isEmpty()) {
            throw new IOException("封面数据无效");
        }
        byte[] bytes = android.util.Base64.decode(jpegBase64, android.util.Base64.DEFAULT);
        if (bytes.length < 100 || bytes.length > 2 * 1024 * 1024) throw new IOException("图片尺寸无效");
        java.io.File dir = new java.io.File(appContext.getFilesDir(), "extra_covers");
        if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("封面缓存目录创建失败");
        String p = rec.optString("platform", "");
        String uid = firstNonEmpty(rec.optString("userId"), rec.optString("uid"), rec.optString("id"));
        java.io.File target = new java.io.File(dir, localCoverFileName(p, uid, playlistId.trim()));
        try (java.io.FileOutputStream out = new java.io.FileOutputStream(target)) {
            out.write(bytes);
            out.getFD().sync();
        }
        return "data:image/jpeg;base64," + android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP);
    }

    private String loadLocalPlaylistCover(String platform, String uid, String playlistId) {
        if (playlistId == null || playlistId.trim().isEmpty()) return "";
        java.io.File target = new java.io.File(new java.io.File(appContext.getFilesDir(), "extra_covers"), localCoverFileName(platform, uid, playlistId.trim()));
        if (!target.isFile() || target.length() < 100 || target.length() > 2 * 1024 * 1024) return "";
        try (java.io.FileInputStream in = new java.io.FileInputStream(target)) {
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int n;
            while ((n = in.read(buf)) != -1) bos.write(buf, 0, n);
            return "data:image/jpeg;base64," + android.util.Base64.encodeToString(bos.toByteArray(), android.util.Base64.NO_WRAP);
        } catch (Exception ignored) {
            return "";
        }
    }

    private void applyLocalCoversToLibrary(String platform, JSONObject lib) {
        JSONObject rec = activeRecord();
        if (rec == null || lib == null) return;
        String uid = firstNonEmpty(rec.optString("userId"), rec.optString("uid"), rec.optString("id"));
        JSONObject liked = lib.optJSONObject("likedPlaylist");
        if (liked != null) {
            String local = loadLocalPlaylistCover(platform, uid, liked.optString("id", ""));
            if (!local.isEmpty()) {
                try { liked.put("coverUrl", local); liked.put("coverImgUrl", local); } catch (Exception ignored) {}
            }
        }
        JSONArray created = lib.optJSONArray("created");
        if (created != null) {
            for (int i = 0; i < created.length(); i++) {
                JSONObject pl = created.optJSONObject(i);
                if (pl == null) continue;
                String local = loadLocalPlaylistCover(platform, uid, pl.optString("id", ""));
                if (!local.isEmpty()) {
                    try { pl.put("coverUrl", local); pl.put("coverImgUrl", local); } catch (Exception ignored) {}
                }
            }
        }
    }

    JSONObject search(String query, int type, int limit) throws Exception {
        String p = activePlatform();
        JSONObject out = new JSONObject();
        out.put("songs", new JSONArray());
        out.put("playlists", new JSONArray());
        out.put("albums", new JSONArray());
        out.put("artists", new JSONArray());
        if (query == null || query.trim().isEmpty()) return out;

        if ("kugou".equals(p)) {
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("keyword", query.trim());
            pr.put("page", "1");
            pr.put("pagesize", String.valueOf(Math.max(10, limit)));
            JSONObject rec = activeRecord();
            JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
            if (type == 1) {
                JSONObject resp = kugouRequest("https://complexsearch.kugou.com", "/v2/search/song", pr, true, creds);
                out.put("songs", parseKugouTracks(resp));
            } else if (type == 1000) {
                JSONObject resp = kugouRequest("https://complexsearch.kugou.com", "/v1/search/special", pr, true, creds);
                out.put("playlists", parseKugouPlaylists(resp));
            } else if (type == 10) {
                JSONObject resp = kugouRequest("https://complexsearch.kugou.com", "/v1/search/album", pr, true, creds);
                out.put("albums", parseKugouAlbums(resp));
            } else if (type == 100) {
                JSONObject resp = kugouRequest("https://complexsearch.kugou.com", "/v1/search/author", pr, true, creds);
                out.put("artists", parseKugouArtists(resp));
            }
        } else if ("bodian".equals(p)) {
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("key", query.trim());
            pr.put("pn", "1");
            pr.put("rn", String.valueOf(Math.max(10, limit)));
            if (type == 1) {
                JSONObject resp = bodianCall("/api/search/music/list", pr, null, "GET", true, false);
                out.put("songs", parseBodianTracks(resp));
            } else if (type == 1000) {
                JSONObject resp = bodianCall("/api/search/playlist/list", pr, null, "GET", true, false);
                out.put("playlists", parseBodianPlaylists(resp));
            } else if (type == 10) {
                JSONObject resp = bodianCall("/api/search/album/list", pr, null, "GET", true, false);
                out.put("albums", parseBodianAlbums(resp));
            } else if (type == 100) {
                JSONObject resp = bodianCall("/api/search/artist/list", pr, null, "GET", true, false);
                out.put("artists", parseBodianArtists(resp));
            }
        } else if ("qishui".equals(p)) {
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("q", query.trim());
            pr.put("count", String.valueOf(Math.max(10, limit)));
            String cookie = activeQishuiCookie();
            if (type == 1) {
                JSONObject resp = qishuiGet("/luna/search/track", pr, cookie);
                out.put("songs", parseQishuiTracks(resp));
            } else if (type == 1000) {
                JSONObject resp = qishuiGet("/luna/search/playlist", pr, cookie);
                out.put("playlists", parseQishuiPlaylists(resp));
            }
        }
        return out;
    }

    JSONObject fetchPlaylistDetail(String id) throws Exception {
        String p = activePlatform();
        JSONObject out = new JSONObject();
        out.put("id", id);
        out.put("name", "歌单");
        out.put("coverUrl", "");
        out.put("description", "");
        out.put("tracks", new JSONArray());
        JSONObject rec = activeRecord();
        JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;

        if ("kugou".equals(p)) {
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("global_collection_id", id);
            pr.put("page", "1");
            pr.put("pagesize", "200");
            JSONObject resp = kugouRequest(KG_GATEWAY, "/v2/get_list_info", pr, false, creds);
            out.put("tracks", parseKugouTracks(resp));
        } else if ("bodian".equals(p)) {
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("pn", "1");
            pr.put("rn", "200");
            JSONObject resp = bodianCall("/api/service/playlist/" + id + "/musics", pr, null, "GET", true, false);
            out.put("tracks", parseBodianTracks(resp));
        } else if ("qishui".equals(p)) {
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("playlist_id", id);
            pr.put("count", "200");
            JSONObject resp = qishuiGet("/luna/playlist/detail", pr, activeQishuiCookie());
            out.put("tracks", parseQishuiTracks(resp));
        }
        if (rec != null) {
            String uid = firstNonEmpty(rec.optString("userId"), rec.optString("uid"), rec.optString("id"));
            String localCover = loadLocalPlaylistCover(p, uid, id);
            if (!localCover.isEmpty()) {
                out.put("coverUrl", localCover);
                out.put("coverImgUrl", localCover);
            }
        }
        return out;
    }

    JSONObject fetchLyrics(JSONObject track) throws Exception {
        String p = track != null && !track.optString("platform").isEmpty() ? track.optString("platform") : activePlatform();
        JSONObject out = new JSONObject();
        out.put("lyric", "");
        out.put("tlyric", "");
        if ("bodian".equals(p) && track != null) {
            String mid = track.optString("musicId", String.valueOf(track.optLong("id", 0)));
            try {
                String url = BD_LYRIC + "/mobi.s?f=web&source=kwplayer_ar_5.0.0.0_B_jiakong_vh.apk&type=lyric&musicId=" + urlEncode(mid);
                String text = httpGet(url, Collections.singletonMap("User-Agent", BROWSER_UA));
                JSONObject json = new JSONObject(text);
                JSONObject data = json.optJSONObject("data");
                if (data != null) out.put("lyric", data.optString("lrclist", ""));
            } catch (Exception ignored) {}
        }
        return out;
    }

    JSONObject fetchFallbackLyrics(JSONObject track) {
        return fetchFallbackLyrics(track, "auto");
    }

    /**
     * 五平台统一免登录兜底歌词 & 单曲手动指定歌词来源：
     * source 可为 auto / netease / qq / kugou / lrclib
     */
    JSONObject fetchFallbackLyrics(JSONObject track, String source) {
        JSONObject empty = new JSONObject();
        if (track == null) return empty;
        String src = source == null ? "auto" : source.trim().toLowerCase(Locale.ROOT);
        if (src.isEmpty()) src = "auto";
        String rawTitle = firstNonEmpty(track.optString("name"), "");
        String rawArtist = firstNonEmpty(track.optString("artist"), track.optString("artists"), "");
        if (rawTitle.isEmpty()) return empty;

        String title = rawTitle.trim();
        for (String ext : new String[]{".mp3", ".flac", ".m4a", ".wav", ".aac", ".ogg", ".ape", ".wma"}) {
            if (title.toLowerCase(Locale.ROOT).endsWith(ext)) {
                title = title.substring(0, title.length() - ext.length()).trim();
            }
        }
        String artist = rawArtist.trim();
        String lowerArtist = artist.toLowerCase(Locale.ROOT);
        if ("未知歌手".equals(artist) || "未知".equals(artist) || "unknown".equals(lowerArtist)
            || "云盘音乐".equals(artist) || "本地音乐".equals(artist)) {
            artist = "";
        }
        if (artist.isEmpty() && title.contains(" - ")) {
            int idx = title.indexOf(" - ");
            String left = title.substring(0, idx).trim();
            String right = title.substring(idx + 3).trim();
            if (!left.isEmpty() && !right.isEmpty()) {
                artist = left;
                title = right;
            }
        }
        if (title.isEmpty()) return empty;

        long rawDur = track.optLong("duration", 0L);
        long durMs = rawDur > 0 && rawDur < 10000 ? rawDur * 1000L : rawDur;
        double durSec = durMs / 1000.0;
        long excludeId = "auto".equals(src) ? track.optLong("id", 0L) : -1L;

        if ("netease".equals(src)) {
            try { JSONObject r = matchNeteaseFallbackLyric(title, artist, durSec, -1L); if (hasUsableLyricJson(r)) { r.put("matchedSource", "netease"); return r; } } catch (Exception ignored) {}
            return empty;
        }
        if ("qq".equals(src)) {
            try { JSONObject r = matchQQFallbackLyric(title, artist, durSec); if (hasUsableLyricJson(r)) { r.put("matchedSource", "qq"); return r; } } catch (Exception ignored) {}
            return empty;
        }
        if ("kugou".equals(src)) {
            try { JSONObject r = matchKugouFallbackLyric(title, artist, durMs); if (hasUsableLyricJson(r)) { r.put("matchedSource", "kugou"); return r; } } catch (Exception ignored) {}
            return empty;
        }
        if ("bodian".equals(src)) {
            try { JSONObject r = matchBodianFallbackLyric(title, artist, durSec); if (hasUsableLyricJson(r)) { r.put("matchedSource", "bodian"); return r; } } catch (Exception ignored) {}
            return empty;
        }
        if ("lrclib".equals(src)) {
            try { JSONObject r = matchLrclibFallbackLyric(title, artist, durSec); if (hasUsableLyricJson(r)) { r.put("matchedSource", "lrclib"); return r; } } catch (Exception ignored) {}
            return empty;
        }

        // auto: 依次在五个可选歌词来源中分别配对，命中后带上 matchedSource 供前端自动切换并记忆
        try {
            JSONObject ne = matchNeteaseFallbackLyric(title, artist, durSec, excludeId);
            if (hasUsableLyricJson(ne)) { ne.put("matchedSource", "netease"); return ne; }
        } catch (Exception ignored) {}

        try {
            JSONObject qq = matchQQFallbackLyric(title, artist, durSec);
            if (hasUsableLyricJson(qq)) { qq.put("matchedSource", "qq"); return qq; }
        } catch (Exception ignored) {}

        try {
            JSONObject kg = matchKugouFallbackLyric(title, artist, durMs);
            if (hasUsableLyricJson(kg)) { kg.put("matchedSource", "kugou"); return kg; }
        } catch (Exception ignored) {}

        try {
            JSONObject bd = matchBodianFallbackLyric(title, artist, durSec);
            if (hasUsableLyricJson(bd)) { bd.put("matchedSource", "bodian"); return bd; }
        } catch (Exception ignored) {}

        try {
            JSONObject lrc = matchLrclibFallbackLyric(title, artist, durSec);
            if (hasUsableLyricJson(lrc)) { lrc.put("matchedSource", "lrclib"); return lrc; }
        } catch (Exception ignored) {}

        return empty;
    }

    private JSONObject matchBodianFallbackLyric(String title, String artist, double durSec) throws Exception {
        String kw = artist.isEmpty() ? title : (title + " " + artist);
        Map<String, String> pr = new LinkedHashMap<>();
        pr.put("key", kw);
        pr.put("pn", "1");
        pr.put("rn", "8");
        JSONObject resp = bodianCall("/api/search/music/list", pr, null, "GET", true, true);
        JSONArray tracks = parseBodianTracks(resp);
        if (tracks.length() == 0) return null;

        String targetTitle = normalizeLyricKey(title);
        String targetArtist = normalizeLyricKey(artist);
        String bestMid = "";
        int bestScore = -1;
        for (int i = 0; i < tracks.length(); i++) {
            JSONObject t = tracks.optJSONObject(i);
            if (t == null) continue;
            String mid = firstNonEmpty(t.optString("musicId"), String.valueOf(t.optLong("id", 0)));
            if (mid.isEmpty() || "0".equals(mid)) continue;
            String normName = normalizeLyricKey(t.optString("name", ""));
            if (normName.isEmpty()) continue;
            double sDur = t.optDouble("duration", 0.0) / 1000.0;
            if (durSec > 5 && sDur > 5 && Math.abs(sDur - durSec) > 10.0) continue;

            int score = 0;
            if (normName.equals(targetTitle)) score += 50;
            else if (normName.contains(targetTitle) || targetTitle.contains(normName)) score += 25;
            else continue;

            String normAr = normalizeLyricKey(t.optString("artists", ""));
            if (!targetArtist.isEmpty() && !normAr.isEmpty()
                && (normAr.contains(targetArtist) || targetArtist.contains(normAr))) {
                score += 30;
            }
            if (durSec > 5 && sDur > 5) {
                double diff = Math.abs(sDur - durSec);
                if (diff <= 2.0) score += 20;
                else if (diff <= 5.0) score += 10;
            }
            if (score > bestScore) {
                bestScore = score;
                bestMid = mid;
            }
        }
        if (bestMid.isEmpty()) return null;
        String url = BD_LYRIC + "/mobi.s?f=web&source=kwplayer_ar_5.0.0.0_B_jiakong_vh.apk&type=lyric&musicId=" + urlEncode(bestMid);
        JSONObject json = new JSONObject(httpGet(url, Collections.singletonMap("User-Agent", BROWSER_UA)));
        JSONObject data = json.optJSONObject("data");
        if (data == null) return null;
        JSONArray lrclist = data.optJSONArray("lrclist");
        StringBuilder lrcSb = new StringBuilder();
        if (lrclist != null) {
            for (int i = 0; i < lrclist.length(); i++) {
                JSONObject line = lrclist.optJSONObject(i);
                if (line == null) continue;
                double sec = 0.0;
                try { sec = Double.parseDouble(line.optString("time", "0")); } catch (Exception ignored) {}
                String txt = line.optString("lineLyric", "").trim();
                if (txt.isEmpty()) continue;
                int mm = (int) (sec / 60);
                double ss = sec - mm * 60;
                lrcSb.append(String.format(Locale.US, "[%02d:%05.2f]%s\n", mm, ss, txt));
            }
        } else {
            String raw = data.optString("lrclist", "").trim();
            if (!raw.isEmpty()) lrcSb.append(raw);
        }
        if (lrcSb.length() == 0) return null;
        JSONObject out = new JSONObject();
        out.put("lrc", new JSONObject().put("lyric", lrcSb.toString()));
        out.put("nolyric", false);
        return out;
    }

    private JSONObject matchQQFallbackLyric(String title, String artist, double durSec) throws Exception {
        String kw = artist.isEmpty() ? title : (title + " " + artist);
        String url = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?w=" + urlEncode(kw) + "&p=1&n=8&format=json";
        Map<String, String> h = new LinkedHashMap<>();
        h.put("User-Agent", BROWSER_UA);
        h.put("Referer", "https://y.qq.com/");
        JSONObject root = new JSONObject(httpGet(url, h));
        JSONObject data = root.optJSONObject("data");
        JSONObject song = data != null ? data.optJSONObject("song") : null;
        JSONArray list = song != null ? song.optJSONArray("list") : null;
        if (list == null) return null;

        String targetTitle = normalizeLyricKey(title);
        String targetArtist = normalizeLyricKey(artist);
        String bestMid = "";
        int bestScore = -1;
        for (int i = 0; i < list.length(); i++) {
            JSONObject item = list.optJSONObject(i);
            if (item == null) continue;
            String mid = item.optString("songmid", "");
            if (mid.isEmpty()) continue;
            String normName = normalizeLyricKey(item.optString("songname", ""));
            if (normName.isEmpty()) continue;
            double sDur = item.optDouble("interval", 0.0);
            if (durSec > 5 && sDur > 5 && Math.abs(sDur - durSec) > 10.0) continue;

            int score = 0;
            if (normName.equals(targetTitle)) score += 50;
            else if (normName.contains(targetTitle) || targetTitle.contains(normName)) score += 25;
            else continue;

            JSONArray singers = item.optJSONArray("singer");
            StringBuilder sb = new StringBuilder();
            if (singers != null) {
                for (int j = 0; j < singers.length(); j++) {
                    JSONObject sg = singers.optJSONObject(j);
                    if (sg != null) sb.append(sg.optString("name", "")).append(' ');
                }
            }
            String normAr = normalizeLyricKey(sb.toString());
            if (!targetArtist.isEmpty() && !normAr.isEmpty()
                && (normAr.contains(targetArtist) || targetArtist.contains(normAr))) {
                score += 30;
            }
            if (durSec > 5 && sDur > 5) {
                double diff = Math.abs(sDur - durSec);
                if (diff <= 2.0) score += 20;
                else if (diff <= 5.0) score += 10;
            }
            if (score > bestScore) {
                bestScore = score;
                bestMid = mid;
            }
        }
        if (bestMid.isEmpty()) return null;
        String lrcUrl = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=" + urlEncode(bestMid)
            + "&format=json&nobase64=1&g_tk=5381";
        JSONObject lrcRoot = new JSONObject(httpGet(lrcUrl, h));
        String lyric = lrcRoot.optString("lyric", "");
        if (lyric.trim().isEmpty()) return null;
        String trans = lrcRoot.optString("trans", "");
        JSONObject out = new JSONObject();
        out.put("lrc", new JSONObject().put("lyric", lyric));
        if (!trans.trim().isEmpty()) out.put("tlyric", new JSONObject().put("lyric", trans));
        out.put("nolyric", false);
        return out;
    }

    private static boolean hasUsableLyricJson(JSONObject obj) {
        if (obj == null || obj.optBoolean("nolyric", false)) return false;
        String[] keys = {"yrc", "lrc"};
        for (String k : keys) {
            JSONObject sub = obj.optJSONObject(k);
            if (sub == null) continue;
            String text = sub.optString("lyric", "").trim();
            if (text.isEmpty()) continue;
            String[] rawLines = text.split("\\r?\\n");
            int validCount = 0;
            String single = "";
            for (String line : rawLines) {
                String stripped = line.replaceAll("\\[[^\\]]*\\]", "").trim();
                if (!stripped.isEmpty()) {
                    validCount++;
                    single = stripped;
                }
            }
            if (validCount == 0) continue;
            if (validCount == 1 && (single.contains("暂无歌词") || single.contains("纯音乐") || single.contains("没有填词") || single.contains("无歌词"))) {
                continue;
            }
            return true;
        }
        return false;
    }

    private JSONObject matchNeteaseFallbackLyric(String title, String artist, double durSec, long excludeId) throws Exception {
        String kw = artist.isEmpty() ? title : (title + " " + artist);
        String url = "https://music.163.com/api/search/get/web?s=" + urlEncode(kw) + "&type=1&limit=8&offset=0";
        Map<String, String> h = new LinkedHashMap<>();
        h.put("User-Agent", BROWSER_UA);
        h.put("Referer", "https://music.163.com/");
        JSONObject root = new JSONObject(httpGet(url, h));
        JSONObject result = root.optJSONObject("result");
        JSONArray songs = result != null ? result.optJSONArray("songs") : null;
        if (songs == null) return null;

        String targetTitle = normalizeLyricKey(title);
        String targetArtist = normalizeLyricKey(artist);
        long bestId = 0L;
        int bestScore = -1;

        for (int i = 0; i < songs.length(); i++) {
            JSONObject s = songs.optJSONObject(i);
            if (s == null) continue;
            long sid = s.optLong("id", 0L);
            if (sid <= 0L || sid == excludeId) continue;
            String normName = normalizeLyricKey(s.optString("name", ""));
            if (normName.isEmpty()) continue;
            double sDur = s.optDouble("duration", 0.0) / 1000.0;
            if (durSec > 5 && sDur > 5 && Math.abs(sDur - durSec) > 10.0) continue;

            int score = 0;
            if (normName.equals(targetTitle)) score += 50;
            else if (normName.contains(targetTitle) || targetTitle.contains(normName)) score += 25;
            else continue;

            JSONArray ars = s.optJSONArray("artists");
            StringBuilder arSb = new StringBuilder();
            if (ars != null) {
                for (int j = 0; j < ars.length(); j++) {
                    JSONObject a = ars.optJSONObject(j);
                    if (a != null) arSb.append(a.optString("name", "")).append(' ');
                }
            }
            String normAr = normalizeLyricKey(arSb.toString());
            if (!targetArtist.isEmpty() && !normAr.isEmpty()) {
                if (normAr.contains(targetArtist) || targetArtist.contains(normAr)) score += 30;
            }
            if (durSec > 5 && sDur > 5) {
                double diff = Math.abs(sDur - durSec);
                if (diff <= 2.0) score += 20;
                else if (diff <= 5.0) score += 10;
            }
            if (score > bestScore) {
                bestScore = score;
                bestId = sid;
            }
        }
        if (bestId <= 0L) return null;
        String lrcUrl = "https://music.163.com/api/song/lyric?id=" + bestId + "&lv=-1&tv=-1&rv=-1&yv=-1";
        return new JSONObject(httpGet(lrcUrl, h));
    }

    private JSONObject matchKugouFallbackLyric(String title, String artist, long durMs) throws Exception {
        String kw = artist.isEmpty() ? title : (artist + " - " + title);
        String url = "https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&keyword=" + urlEncode(kw)
            + (durMs > 5000 ? ("&duration=" + durMs) : "");
        JSONObject root = new JSONObject(httpGet(url, Collections.singletonMap("User-Agent", BROWSER_UA)));
        JSONArray cands = root.optJSONArray("candidates");
        if (cands == null || cands.length() == 0) return null;
        JSONObject first = cands.optJSONObject(0);
        if (first == null) return null;
        String cid = first.optString("id", "");
        String key = first.optString("accesskey", "");
        if (cid.isEmpty() || key.isEmpty()) return null;
        String dlUrl = "https://lyrics.kugou.com/download?ver=1&client=pc&id=" + urlEncode(cid)
            + "&accesskey=" + urlEncode(key) + "&fmt=lrc&charset=utf8";
        JSONObject dl = new JSONObject(httpGet(dlUrl, Collections.singletonMap("User-Agent", BROWSER_UA)));
        String b64 = dl.optString("content", "");
        if (b64.isEmpty()) return null;
        String lrc = new String(Base64.decode(b64, Base64.DEFAULT), StandardCharsets.UTF_8);
        if (lrc.trim().isEmpty()) return null;
        JSONObject out = new JSONObject();
        out.put("lrc", new JSONObject().put("lyric", lrc));
        out.put("nolyric", false);
        return out;
    }

    private JSONObject matchLrclibFallbackLyric(String title, String artist, double durSec) throws Exception {
        String url = "https://lrclib.net/api/search?track_name=" + urlEncode(title)
            + (artist.isEmpty() ? "" : ("&artist_name=" + urlEncode(artist)));
        String text = httpGet(url, Collections.singletonMap("User-Agent", "Antunes/2.5"));
        JSONArray rows = new JSONArray(text);
        for (int i = 0; i < rows.length(); i++) {
            JSONObject row = rows.optJSONObject(i);
            if (row == null) continue;
            String synced = row.optString("syncedLyrics", "").trim();
            if (synced.isEmpty()) continue;
            double d = row.optDouble("duration", 0.0);
            if (durSec > 5 && d > 5 && Math.abs(d - durSec) > 10.0) continue;
            JSONObject out = new JSONObject();
            out.put("lrc", new JSONObject().put("lyric", synced));
            out.put("nolyric", false);
            return out;
        }
        return null;
    }

    private static String normalizeLyricKey(String s) {
        if (s == null) return "";
        String lower = s.toLowerCase(Locale.ROOT)
            .replaceAll("\\([^)]*\\)|（[^）]*）|\\[[^\\]]*\\]", "");
        StringBuilder sb = new StringBuilder(lower.length());
        for (int i = 0; i < lower.length(); i++) {
            char c = lower.charAt(i);
            if (Character.isLetterOrDigit(c)) sb.append(c);
        }
        return sb.toString();
    }

    JSONObject fetchComments(JSONObject track) throws Exception {
        String p = track != null && !track.optString("platform").isEmpty() ? track.optString("platform") : activePlatform();
        JSONObject out = new JSONObject();
        out.put("hotComments", new JSONArray());
        out.put("comments", new JSONArray());
        out.put("total", 0);
        out.put("supportsLatest", false);
        if (track == null) return out;

        if ("qishui".equals(p)) {
            out.put("supportsLatest", true);
            String trackId = firstNonEmpty(track.optString("qishuiTrackId"), track.optString("trackId"), String.valueOf(track.optLong("id", 0)));
            if (trackId.isEmpty() || "0".equals(trackId)) return out;
            String cookie = activeQishuiCookie();
            int total = 0;
            try {
                Map<String, String> hp = new LinkedHashMap<>();
                hp.put("aid", "386088");
                hp.put("group_id", trackId);
                hp.put("group_type", "0");
                hp.put("count", "30");
                hp.put("cursor", "");
                hp.put("sort_type", "hot");
                hp.put("image_strategy", "2");
                JSONObject hresp = qishuiGet("/luna/pc/comments", hp, cookie);
                out.put("hotComments", parseQishuiComments(hresp));
                total = Math.max(total, hresp.optInt("count", 0));
            } catch (Exception ignored) {}
            try {
                Map<String, String> lp = new LinkedHashMap<>();
                lp.put("aid", "386088");
                lp.put("group_id", trackId);
                lp.put("group_type", "0");
                lp.put("count", "30");
                lp.put("cursor", "");
                lp.put("sort_type", "time");
                lp.put("image_strategy", "2");
                JSONObject lresp = qishuiGet("/luna/pc/comments", lp, cookie);
                out.put("comments", parseQishuiComments(lresp));
                total = Math.max(total, lresp.optInt("count", 0));
            } catch (Exception ignored) {}
            out.put("total", total);
            return out;
        }

        if ("bodian".equals(p)) {
            out.put("supportsLatest", true);
            String musicId = firstNonEmpty(track.optString("musicId"), String.valueOf(track.optLong("id", 0)));
            if (musicId.isEmpty() || "0".equals(musicId)) return out;
            int total = 0;
            try {
                JSONObject hresp = bodianCommentCall("/api/comments/v3/hot", musicId);
                JSONObject hdata = hresp.optJSONObject("data");
                out.put("hotComments", parseBodianComments(hdata));
                if (hdata != null) total = Math.max(total, hdata.optInt("comment_total", 0));
            } catch (Exception ignored) {}
            try {
                JSONObject lresp = bodianCommentCall("/api/comments/v3/new", musicId);
                JSONObject ldata = lresp.optJSONObject("data");
                out.put("comments", parseBodianComments(ldata));
                if (ldata != null) total = Math.max(total, ldata.optInt("comment_total", 0));
            } catch (Exception ignored) {}
            out.put("total", total);
            return out;
        }

        if ("kugou".equals(p)) {
            // 酷狗仅提供默认/热门评论流，无独立最新评论接口
            out.put("supportsLatest", false);
            String mixId = firstNonEmpty(track.optString("kugouAlbumAudioId"), "");
            String hash = track.optString("kugouHash", "");
            if ((mixId.isEmpty() || "0".equals(mixId)) && !hash.isEmpty()) {
                try {
                    String gurl = "https://wwwapi.kugou.com/yy/index.php?r=play/getdata&hash=" + urlEncode(hash.toUpperCase(Locale.ROOT));
                    JSONObject gresp = new JSONObject(httpGet(gurl, Collections.singletonMap("User-Agent", BROWSER_UA)));
                    JSONObject gdata = gresp.optJSONObject("data");
                    if (gdata != null) mixId = firstNonEmpty(gdata.optString("album_audio_id"), gdata.optString("audio_id"));
                } catch (Exception ignored) {}
            }
            if (mixId.isEmpty() || "0".equals(mixId)) return out;
            JSONObject resp = null;
            try {
                JSONObject rec = activeRecord();
                JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;
                Map<String, String> pr = new LinkedHashMap<>();
                pr.put("mixsongid", mixId);
                pr.put("need_show_image", "1");
                pr.put("p", "1");
                pr.put("pagesize", "30");
                pr.put("show_classify", "1");
                pr.put("show_hotword_list", "1");
                pr.put("extdata", "0");
                pr.put("code", "fc4be23b4e972707f36b8a828a93ba8a");
                resp = kugouRequest(KG_GATEWAY, "/mcomment/v1/cmtlist", pr, false, creds);
            } catch (Exception ignored) {}
            if (resp == null || parseKugouComments(resp).length() == 0) {
                try {
                    String lurl = "http://m.comment.service.kugou.com/index.php?r=commentsv2/getCommentWithLike&childrenid="
                        + urlEncode(mixId) + "&code=fc4be23b4e972707f36b8a828a93ba8a&extdata=0&p=1&pagesize=30";
                    resp = new JSONObject(httpGet(lurl, Collections.singletonMap("User-Agent", BROWSER_UA)));
                } catch (Exception ignored) {}
            }
            if (resp != null) {
                JSONArray list = parseKugouComments(resp);
                out.put("hotComments", list);
                int total = deepInt(resp, "total", "commenttotal", "comment_total", "count");
                out.put("total", Math.max(total, list.length()));
            }
            return out;
        }
        return out;
    }

    private JSONObject bodianCommentCall(String path, String musicId) throws Exception {
        JSONObject rec = activeRecord();
        JSONObject creds = rec == null ? null : rec.optJSONObject("credentials");
        String uid = (creds != null && !creds.optString("userid").isEmpty()) ? creds.optString("userid") : "-1";
        String token = creds != null ? creds.optString("token", "") : "";
        List<String[]> query = new ArrayList<>();
        query.add(new String[]{"moduleType", "2"});
        query.add(new String[]{"moduleId", musicId});
        query.add(new String[]{"pn", "1"});
        query.add(new String[]{"rn", "30"});
        query.add(new String[]{"uid", uid});
        query.add(new String[]{"token", token});
        query.add(new String[]{"timestamp", String.valueOf(System.currentTimeMillis())});
        String encodedQ = formEncode(query);
        query.add(new String[]{"sign", bodianSign(path, encodedQ, "")});
        String url = BD_API + path + "?" + formEncode(query);
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put("User-Agent", "Dart/3.3 (dart:io)");
        headers.put("plat", "android");
        headers.put("channel", "W1");
        headers.put("ver", "1.1.7");
        headers.put("svrver", "13");
        headers.put("api-ver", "application/json");
        headers.put("brand", "Android");
        headers.put("net", "wifi");
        headers.put("devid", bdDevId);
        headers.put("qimei36", bdDevId);
        if (!token.isEmpty()) {
            headers.put("uid", uid);
            headers.put("token", token);
        }
        return new JSONObject(httpGet(url, headers));
    }

    private static JSONArray parseQishuiComments(JSONObject root) {
        JSONArray out = new JSONArray();
        if (root == null) return out;
        JSONArray arr = root.optJSONArray("comments");
        if (arr == null) return out;
        for (int i = 0; i < arr.length(); i++) {
            JSONObject row = arr.optJSONObject(i);
            if (row == null) continue;
            String content = row.optString("content", "").trim();
            if (content.isEmpty()) continue;
            try {
                JSONObject user = row.optJSONObject("user");
                String nick = user != null ? firstNonEmpty(user.optString("nickname"), "汽水用户") : "汽水用户";
                String avatar = "";
                if (user != null) {
                    JSONObject av = user.optJSONObject("medium_avatar_url");
                    if (av == null) av = user.optJSONObject("avatar_url");
                    if (av != null) {
                        JSONArray urls = av.optJSONArray("urls");
                        if (urls != null && urls.length() > 0) avatar = urls.optString(0, "");
                    }
                }
                long t = row.optLong("time_created", row.optLong("create_time", 0));
                if (t > 0 && t < 10_000_000_000L) t *= 1000L;
                JSONObject c = new JSONObject();
                c.put("commentId", row.optString("id", String.valueOf(i)));
                c.put("content", content);
                c.put("time", t);
                c.put("likedCount", row.optInt("count_digged", row.optInt("digg_count", 0)));
                JSONObject u = new JSONObject();
                u.put("nickname", nick);
                u.put("avatarUrl", avatar);
                c.put("user", u);
                out.put(c);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private static JSONArray parseBodianComments(JSONObject data) {
        JSONArray out = new JSONArray();
        if (data == null) return out;
        JSONArray arr = data.optJSONArray("comment_list");
        if (arr == null) return out;
        java.text.SimpleDateFormat sdfFull = new java.text.SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US);
        java.text.SimpleDateFormat sdfDay = new java.text.SimpleDateFormat("yyyy-MM-dd", Locale.US);
        for (int i = 0; i < arr.length(); i++) {
            JSONObject row = arr.optJSONObject(i);
            if (row == null) continue;
            String content = row.optString("content", "").trim();
            if (content.isEmpty()) continue;
            try {
                JSONObject user = row.optJSONObject("userInfo");
                String nick = firstNonEmpty(row.optString("nickname"), user != null ? user.optString("nickname") : "", "波点用户");
                String avatar = firstNonEmpty(row.optString("headImg"), user != null ? user.optString("headImg") : "");
                String created = row.optString("createTime", "");
                long ms = 0L;
                if (!created.isEmpty()) {
                    try { ms = (created.length() > 10 ? sdfFull : sdfDay).parse(created).getTime(); } catch (Exception ignored) {}
                }
                JSONObject c = new JSONObject();
                c.put("commentId", row.optString("id", String.valueOf(i)));
                c.put("content", content);
                c.put("time", ms);
                c.put("likedCount", row.optInt("likeCount", 0));
                JSONObject u = new JSONObject();
                u.put("nickname", nick);
                u.put("avatarUrl", avatar);
                c.put("user", u);
                out.put(c);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private static JSONArray parseKugouComments(JSONObject root) {
        JSONArray out = new JSONArray();
        if (root == null) return out;
        JSONArray arr = findFirstArray(root, "weightlist", "list", "commentlist", "comments");
        if (arr == null) return out;
        for (int i = 0; i < arr.length(); i++) {
            JSONObject row = arr.optJSONObject(i);
            if (row == null) continue;
            String content = firstNonEmpty(row.optString("content"), row.optString("comment_content"), row.optString("text"));
            if (content.isEmpty()) continue;
            try {
                String nick = firstNonEmpty(row.optString("user_name"), row.optString("username"), row.optString("nickname"), row.optString("nick"), "酷狗用户");
                String avatar = firstNonEmpty(row.optString("user_pic"), row.optString("avatarurl"), row.optString("avatar"), row.optString("headurl"));
                long t = row.optLong("addtime", row.optLong("add_time", row.optLong("time", 0)));
                if (t > 0 && t < 10_000_000_000L) t *= 1000L;
                int likes = row.optInt("praisenum", row.optInt("like_count", row.optInt("liked_count", 0)));
                JSONObject likeObj = row.optJSONObject("like");
                if (likes == 0 && likeObj != null) likes = likeObj.optInt("likenum", likeObj.optInt("count", 0));
                JSONObject c = new JSONObject();
                c.put("commentId", firstNonEmpty(row.optString("id"), row.optString("commentid"), String.valueOf(i)));
                c.put("content", content);
                c.put("time", t);
                c.put("likedCount", likes);
                JSONObject u = new JSONObject();
                u.put("nickname", nick);
                u.put("avatarUrl", avatar);
                c.put("user", u);
                out.put(c);
            } catch (Exception ignored) {}
        }
        return out;
    }

    ResolvedAudio resolveAudio(JSONObject track, String quality) throws Exception {
        String p = track != null && !track.optString("platform").isEmpty() ? track.optString("platform") : activePlatform();
        JSONObject rec = activeRecord();
        JSONObject creds = rec != null ? rec.optJSONObject("credentials") : null;

        if ("kugou".equals(p) && track != null) {
            String hash = track.optString("kugouHash", "");
            if (hash.isEmpty()) throw new IOException("缺少酷狗歌曲 Hash，无法播放");
            String cloudAudioId = track.optString("kugouCloudAudioId", "");
            String cloudName = track.optString("kugouCloudName", "");
            if (!cloudAudioId.isEmpty() && !cloudName.isEmpty()) {
                String lower = hash.toLowerCase(Locale.ROOT);
                Map<String, String> cpr = new LinkedHashMap<>();
                cpr.put("hash", lower);
                cpr.put("ssa_flag", "is_fromtrack");
                cpr.put("version", "20102");
                cpr.put("ssl", "1");
                cpr.put("pid", "20026");
                cpr.put("album_audio_id", track.optString("kugouAlbumAudioId", "0"));
                cpr.put("audio_id", cloudAudioId);
                cpr.put("kv_id", "2");
                cpr.put("key", md5Hex("musicclound" + lower + "20026ebd1ac3134c880bda6a2194537843caa0162e2e7"));
                cpr.put("bucket", "musicclound");
                cpr.put("name", cloudName);
                cpr.put("with_res_tag", "0");
                JSONObject cresp = kugouRequest(KG_GATEWAY, "/bsstrackercdngz/v2/query_musicclound_url", cpr, false, creds);
                JSONObject cdata = cresp.optJSONObject("data");
                String curl = cdata != null ? firstNonEmpty(cdata.optString("url"), cdata.optString("backup_url")) : "";
                if (!curl.isEmpty()) {
                    String cext = curl.contains(".flac") ? "flac" : "mp3";
                    return new ResolvedAudio(curl, quality, cext, Collections.singletonMap("User-Agent", KG_UA));
                }
            }
            String uid = creds != null ? creds.optString("userid", "0") : "0";
            String token = creds != null ? creds.optString("token", "") : "";
            String mid = creds != null ? creds.optString("KUGOU_API_MID", kgMid) : kgMid;
            String key = md5Hex(hash.toLowerCase(Locale.ROOT) + KG_PLAY_SALT + KG_UPSTREAM_APPID + mid + uid);
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("hash", hash.toLowerCase(Locale.ROOT));
            pr.put("album_audio_id", track.optString("kugouAlbumAudioId", "0"));
            pr.put("album_id", track.optString("kugouAlbumId", "0"));
            pr.put("appid", KG_UPSTREAM_APPID);
            pr.put("clientver", KG_UPSTREAM_VER);
            pr.put("mid", mid);
            pr.put("userid", uid);
            pr.put("token", token);
            pr.put("key", key);
            pr.put("pid", "2");
            pr.put("behavior", "play");
            pr.put("quality", mapKugouQuality(quality));
            JSONObject resp = kugouRequest(KG_GATEWAY, "/v5/url", pr, false, creds);
            JSONArray urls = resp.optJSONArray("url");
            String playUrl = (urls != null && urls.length() > 0) ? urls.optString(0, "") : "";
            if (playUrl.isEmpty()) throw new IOException("酷狗音乐暂无播放链接（可能需要 VIP 或重新登录）");
            String ext = resp.optString("extName", playUrl.contains(".flac") ? "flac" : "mp3");
            return new ResolvedAudio(playUrl, quality, ext, Collections.singletonMap("User-Agent", KG_UA));
        }

        if ("bodian".equals(p) && track != null) {
            String musicId = track.optString("musicId", String.valueOf(track.optLong("id", 0)));
            Map<String, String> pr = new LinkedHashMap<>();
            pr.put("musicId", musicId);
            pr.put("br", mapBodianBitrate(quality));
            JSONObject resp = bodianCall("/api/play/music/v2/audioUrl", pr, null, "GET", true, false);
            JSONObject data = resp.optJSONObject("data");
            String playUrl = data != null ? data.optString("audioUrl", "") : "";
            if (playUrl.isEmpty()) throw new IOException("波点音乐暂无播放权限");
            String fmt = playUrl.contains(".flac") ? "flac" : "mp3";
            return new ResolvedAudio(playUrl, quality, fmt, Collections.emptyMap());
        }

        throw new IOException("当前平台暂未获取到播放链接");
    }

    // MARK: - Parsers & Utilities

    private JSONArray parseKugouTracks(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "lists", "info", "songs", "song_list");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String hash = firstNonEmpty(row.optString("FileHash"), row.optString("hash"), row.optString("Hash"));
            String title = firstNonEmpty(row.optString("SongName"), row.optString("songname"), row.optString("name"));
            if (hash.isEmpty() || title.isEmpty()) continue;
            try {
                JSONObject t = new JSONObject();
                t.put("id", stablePositiveId("kugou:song:" + hash));
                t.put("platform", "kugou");
                t.put("name", title);
                t.put("artists", firstNonEmpty(row.optString("SingerName"), row.optString("singername"), row.optString("author_name"), "未知歌手"));
                t.put("album", firstNonEmpty(row.optString("AlbumName"), row.optString("album_name"), ""));
                t.put("coverUrl", firstNonEmpty(row.optString("Image"), row.optString("pic"), row.optString("sizable_cover")).replace("{size}", "300"));
                long dur = row.optLong("Duration", row.optLong("timelength", 0));
                t.put("duration", dur > 1000 ? dur : dur * 1000L);
                t.put("kugouHash", hash);
                t.put("kugouAlbumAudioId", firstNonEmpty(row.optString("MixSongID"), row.optString("album_audio_id"), "0"));
                t.put("kugouAlbumId", firstNonEmpty(row.optString("AlbumID"), row.optString("album_id"), "0"));
                out.put(t);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray fetchKugouWebPlaylists(int page) throws Exception {
        Map<String, String> hdrs = new LinkedHashMap<>();
        hdrs.put("User-Agent", BROWSER_UA);
        JSONObject root = new JSONObject(httpGet("https://m.kugou.com/plist/index?json=true&page=" + Math.max(1, page), hdrs));
        JSONObject plist = root.optJSONObject("plist");
        JSONObject listObj = plist != null ? plist.optJSONObject("list") : null;
        JSONArray rows = listObj != null ? listObj.optJSONArray("info") : null;
        JSONArray out = new JSONArray();
        if (rows == null) return out;
        for (int i = 0; i < rows.length(); i++) {
            JSONObject row = rows.optJSONObject(i);
            if (row == null) continue;
            String id = firstNonEmpty(row.optString("specialid"), row.optString("global_collection_id"), row.optString("id"));
            String name = firstNonEmpty(row.optString("specialname"), row.optString("name"));
            if (id.isEmpty() || name.isEmpty()) continue;
            JSONObject p = new JSONObject();
            p.put("id", id);
            p.put("platform", "kugou");
            p.put("name", name);
            p.put("coverUrl", firstNonEmpty(row.optString("imgurl"), row.optString("pic")).replace("{size}", "400"));
            p.put("trackCount", row.optInt("songcount", 0));
            p.put("owned", false);
            out.put(p);
        }
        return out;
    }

    private JSONArray fetchKugouWebCharts() throws Exception {
        Map<String, String> hdrs = new LinkedHashMap<>();
        hdrs.put("User-Agent", BROWSER_UA);
        JSONObject root = new JSONObject(httpGet("https://m.kugou.com/rank/list?json=true", hdrs));
        JSONObject rank = root.optJSONObject("rank");
        JSONArray rows = rank != null ? rank.optJSONArray("list") : null;
        JSONArray out = new JSONArray();
        if (rows == null) return out;
        for (int i = 0; i < Math.min(rows.length(), 20); i++) {
            JSONObject row = rows.optJSONObject(i);
            if (row == null) continue;
            String id = firstNonEmpty(row.optString("rankid"), row.optString("id"));
            String name = firstNonEmpty(row.optString("rankname"), row.optString("name"));
            if (id.isEmpty() || name.isEmpty()) continue;
            JSONObject p = new JSONObject();
            p.put("id", "rank:" + id);
            p.put("platform", "kugou");
            p.put("name", name);
            p.put("coverUrl", firstNonEmpty(row.optString("album_img_9"), row.optString("img_9"), row.optString("imgurl")).replace("{size}", "400"));
            p.put("isToplist", true);
            out.put(p);
        }
        return out;
    }

    private JSONArray parseKugouPlaylists(JSONObject root) {
        return parseKugouPlaylists(root, "");
    }

    private JSONArray parseKugouPlaylists(JSONObject root, String currentUserId) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "info", "lists", "special_list");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String id = firstNonEmpty(row.optString("global_collection_id"), row.optString("specialid"), row.optString("listid"));
            String listId = row.optString("listid", "");
            String name = firstNonEmpty(row.optString("specialname"), row.optString("name"));
            if (id.isEmpty() || name.isEmpty()) continue;
            try {
                JSONObject p = new JSONObject();
                p.put("id", id);
                if (!listId.isEmpty()) p.put("listId", listId);
                p.put("platform", "kugou");
                p.put("name", name);
                p.put("coverUrl", firstNonEmpty(row.optString("imgurl"), row.optString("pic")).replace("{size}", "300"));
                p.put("trackCount", row.optInt("songcount", row.optInt("count", 0)));
                String createUid = row.optString("list_create_userid", "");
                boolean owned = row.optInt("is_edit", 1) == 1
                    || row.optInt("source", 0) == 1
                    || (!currentUserId.isEmpty() && currentUserId.equals(createUid));
                p.put("owned", owned);
                out.put(p);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseKugouCharts(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "info", "list");
        if (list == null) return out;
        for (int i = 0; i < Math.min(list.length(), 12); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String id = firstNonEmpty(row.optString("rankid"), row.optString("id"));
            String name = firstNonEmpty(row.optString("rankname"), row.optString("name"));
            if (id.isEmpty() || name.isEmpty()) continue;
            try {
                JSONObject p = new JSONObject();
                p.put("id", id);
                p.put("platform", "kugou");
                p.put("name", name);
                p.put("coverUrl", firstNonEmpty(row.optString("imgurl"), row.optString("banner7url")).replace("{size}", "300"));
                p.put("isToplist", true);
                out.put(p);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseKugouAlbums(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "lists", "info");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String id = firstNonEmpty(row.optString("albumid"), row.optString("id"));
            String name = firstNonEmpty(row.optString("albumname"), row.optString("name"));
            if (id.isEmpty() || name.isEmpty()) continue;
            try {
                JSONObject a = new JSONObject();
                a.put("id", id);
                a.put("platform", "kugou");
                a.put("name", name);
                a.put("picUrl", firstNonEmpty(row.optString("img"), row.optString("pic")).replace("{size}", "300"));
                a.put("artist", new JSONObject().put("name", firstNonEmpty(row.optString("singer"), row.optString("singername"), "")));
                out.put(a);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseKugouArtists(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "lists", "info");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String id = firstNonEmpty(row.optString("AuthorId"), row.optString("singerid"), row.optString("id"));
            String name = firstNonEmpty(row.optString("AuthorName"), row.optString("singername"), row.optString("name"));
            if (id.isEmpty() || name.isEmpty()) continue;
            try {
                JSONObject a = new JSONObject();
                a.put("id", id);
                a.put("platform", "kugou");
                a.put("name", name);
                a.put("picUrl", firstNonEmpty(row.optString("Avatar"), row.optString("imgurl"), row.optString("pic")).replace("{size}", "300"));
                out.put(a);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseBodianTracks(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "list", "musicList", "songs");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String mid = row.optString("id", "");
            String title = firstNonEmpty(row.optString("songName"), row.optString("name"));
            if (mid.isEmpty() || title.isEmpty()) continue;
            try {
                JSONObject t = new JSONObject();
                long numId = 0;
                try { numId = Long.parseLong(mid); } catch (Exception ignored) {}
                t.put("id", numId > 0 ? numId : stablePositiveId("bodian:song:" + mid));
                t.put("platform", "bodian");
                t.put("musicId", mid);
                t.put("name", title);
                t.put("artists", firstNonEmpty(row.optString("artist"), "未知歌手"));
                t.put("album", row.optString("album", ""));
                t.put("coverUrl", row.optString("albumPic", ""));
                long dur = row.optLong("duration", 0);
                t.put("duration", dur > 1000 ? dur : dur * 1000L);
                out.put(t);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseBodianPlaylists(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "list", "playlists");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String id = row.optString("id", "");
            String name = firstNonEmpty(row.optString("name"), row.optString("title"));
            if (id.isEmpty() || name.isEmpty()) continue;
            try {
                JSONObject p = new JSONObject();
                p.put("id", id);
                p.put("platform", "bodian");
                p.put("name", name);
                p.put("coverUrl", firstNonEmpty(row.optString("pic"), row.optString("img")));
                p.put("trackCount", row.optInt("total", row.optInt("musicCount", 0)));
                out.put(p);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseBodianCharts(JSONObject root) {
        JSONArray list = parseBodianPlaylists(root);
        for (int i = 0; i < list.length(); i++) {
            JSONObject o = list.optJSONObject(i);
            if (o != null) try { o.put("isToplist", true); } catch (Exception ignored) {}
        }
        return list;
    }

    private JSONArray parseBodianAlbums(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "list", "albums");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String id = row.optString("id", "");
            String name = firstNonEmpty(row.optString("name"), row.optString("album"));
            if (id.isEmpty() || name.isEmpty()) continue;
            try {
                JSONObject a = new JSONObject();
                a.put("id", id);
                a.put("platform", "bodian");
                a.put("name", name);
                a.put("picUrl", firstNonEmpty(row.optString("pic"), row.optString("albumPic")));
                a.put("artist", new JSONObject().put("name", row.optString("artist", "")));
                out.put(a);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseBodianArtists(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "list", "artists");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            String id = row.optString("id", "");
            String name = row.optString("name", "");
            if (id.isEmpty() || name.isEmpty()) continue;
            try {
                JSONObject a = new JSONObject();
                a.put("id", id);
                a.put("platform", "bodian");
                a.put("name", name);
                a.put("picUrl", firstNonEmpty(row.optString("pic"), row.optString("avatar")));
                out.put(a);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseQishuiTracks(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "tracks", "result_groups", "media_resources", "items");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            JSONObject track = row.optJSONObject("track");
            if (track == null) track = row.optJSONObject("entity");
            if (track == null) track = row;
            String tid = track.optString("id", "");
            String title = track.optString("name", "");
            if (tid.isEmpty() || title.isEmpty()) continue;
            try {
                JSONObject t = new JSONObject();
                t.put("id", stablePositiveId("qishui:song:" + tid));
                t.put("platform", "qishui");
                t.put("qishuiId", tid);
                t.put("name", title);
                JSONArray arts = track.optJSONArray("artists");
                StringBuilder artistNames = new StringBuilder();
                if (arts != null) {
                    for (int j = 0; j < arts.length(); j++) {
                        JSONObject ar = arts.optJSONObject(j);
                        if (ar != null && !ar.optString("name").isEmpty()) {
                            if (artistNames.length() > 0) artistNames.append(" / ");
                            artistNames.append(ar.optString("name"));
                        }
                    }
                }
                t.put("artists", artistNames.length() > 0 ? artistNames.toString() : "汽水音乐");
                JSONObject al = track.optJSONObject("album");
                t.put("album", al != null ? al.optString("name", "") : "");
                String cover = "";
                if (al != null) {
                    JSONObject uc = al.optJSONObject("url_cover");
                    if (uc != null) {
                        JSONArray urls = uc.optJSONArray("urls");
                        if (urls != null && urls.length() > 0) cover = urls.optString(0, "");
                    }
                }
                t.put("coverUrl", cover);
                t.put("duration", track.optLong("duration", 0));
                out.put(t);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseQishuiPlaylists(JSONObject root) {
        JSONArray out = new JSONArray();
        JSONArray list = findFirstArray(root, "playlists", "items", "blocks");
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject row = list.optJSONObject(i);
            if (row == null) continue;
            JSONObject pl = row.optJSONObject("playlist");
            if (pl == null) pl = row;
            String id = pl.optString("id", "");
            String name = firstNonEmpty(pl.optString("title"), pl.optString("name"));
            if (id.isEmpty() || name.isEmpty()) continue;
            try {
                JSONObject p = new JSONObject();
                p.put("id", id);
                p.put("platform", "qishui");
                p.put("name", name);
                String cover = "";
                JSONObject uc = pl.optJSONObject("url_cover");
                if (uc != null) {
                    JSONArray urls = uc.optJSONArray("urls");
                    if (urls != null && urls.length() > 0) cover = urls.optString(0, "");
                }
                p.put("coverUrl", cover);
                p.put("trackCount", pl.optInt("count_tracks", pl.optInt("track_count", 0)));
                p.put("isLiked", pl.optInt("type", 0) == 1);
                out.put(p);
            } catch (Exception ignored) {}
        }
        return out;
    }

    private JSONArray parseQishuiCharts(JSONObject root) {
        JSONArray list = parseQishuiPlaylists(root);
        for (int i = 0; i < list.length(); i++) {
            JSONObject o = list.optJSONObject(i);
            if (o != null) try { o.put("isToplist", true); } catch (Exception ignored) {}
        }
        return list;
    }

    private static JSONArray findFirstArray(JSONObject obj, String... keys) {
        if (obj == null) return null;
        for (String k : keys) {
            JSONArray a = obj.optJSONArray(k);
            if (a != null) return a;
        }
        JSONObject data = obj.optJSONObject("data");
        if (data != null) {
            for (String k : keys) {
                JSONArray a = data.optJSONArray(k);
                if (a != null) return a;
            }
        }
        return null;
    }

    private static String mapKugouQuality(String q) {
        if ("hires".equals(q) || "jymaster".equals(q)) return "high";
        if ("lossless".equals(q)) return "flac";
        if ("exhigh".equals(q)) return "320";
        return "128";
    }

    private static String mapBodianBitrate(String q) {
        if ("hires".equals(q) || "jymaster".equals(q) || "lossless".equals(q)) return "2000kflac";
        if ("exhigh".equals(q)) return "320kmp3";
        return "128kmp3";
    }

    private static String scopePrefix(String platform) {
        if ("kugou".equals(platform)) return "kg";
        if ("qishui".equals(platform)) return "qs";
        if ("bodian".equals(platform)) return "bd";
        return "";
    }

    static String platformLabel(String platform) {
        if ("kugou".equals(platform)) return "酷狗音乐";
        if ("qishui".equals(platform)) return "汽水音乐";
        if ("bodian".equals(platform)) return "波点音乐";
        if ("qq".equals(platform)) return "QQ 音乐";
        return "网易云音乐";
    }

    private static long stablePositiveId(String seed) {
        try {
            byte[] h = MessageDigest.getInstance("SHA-256").digest(seed.getBytes(StandardCharsets.UTF_8));
            long v = 0;
            for (int i = 0; i < 6; i++) v = (v << 8) | (h[i] & 0xFFL);
            return (v & 0x0FFF_FFFF_FFFFL) + 10_000_000_000L;
        } catch (Exception e) {
            return Math.abs(seed.hashCode()) + 10_000_000_000L;
        }
    }

    private static String kgCalculateMid(String seed) {
        String hex = md5Hex(seed);
        try { return String.valueOf(Long.parseUnsignedLong(hex.substring(0, 15), 16)); }
        catch (Exception e) { return hex; }
    }

    private static String md5Hex(String text) {
        try {
            byte[] d = MessageDigest.getInstance("MD5").digest(text.getBytes(StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder();
            for (byte b : d) sb.append(String.format(Locale.US, "%02x", b));
            return sb.toString();
        } catch (Exception e) { return ""; }
    }

    private static String urlEncode(String s) {
        try { return URLEncoder.encode(s == null ? "" : s, "UTF-8").replace("+", "%20"); }
        catch (Exception e) { return ""; }
    }

    private static String formEncode(List<String[]> items) {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < items.size(); i++) {
            if (i > 0) sb.append('&');
            try {
                sb.append(URLEncoder.encode(items.get(i)[0], "UTF-8"))
                  .append('=')
                  .append(URLEncoder.encode(items.get(i)[1], "UTF-8"));
            } catch (Exception ignored) {}
        }
        return sb.toString();
    }

    private static String sortedJsonString(JSONObject obj) {
        TreeMap<String, Object> map = new TreeMap<>();
        Iterator<String> it = obj.keys();
        while (it.hasNext()) { String k = it.next(); map.put(k, obj.opt(k)); }
        StringBuilder sb = new StringBuilder("{");
        boolean first = true;
        for (Map.Entry<String, Object> e : map.entrySet()) {
            if (!first) sb.append(',');
            first = false;
            sb.append(JSONObject.quote(e.getKey())).append(':');
            Object v = e.getValue();
            if (v instanceof String) sb.append(JSONObject.quote((String) v));
            else sb.append(String.valueOf(v));
        }
        sb.append('}');
        return sb.toString();
    }

    private static String httpGet(String urlStr, Map<String, String> headers) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(urlStr).openConnection();
        conn.setRequestMethod("GET");
        conn.setConnectTimeout(15000);
        conn.setReadTimeout(15000);
        if (headers != null) {
            for (Map.Entry<String, String> e : headers.entrySet()) conn.setRequestProperty(e.getKey(), e.getValue());
        }
        return readResponse(conn);
    }

    private static String httpPost(String urlStr, String body, Map<String, String> headers) throws Exception {
        return httpRequest("POST", urlStr, body, headers);
    }

    private static String httpRequest(String method, String urlStr, String body, Map<String, String> headers) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(urlStr).openConnection();
        conn.setRequestMethod(method);
        conn.setDoOutput(true);
        conn.setConnectTimeout(15000);
        conn.setReadTimeout(15000);
        if (headers != null) {
            for (Map.Entry<String, String> e : headers.entrySet()) conn.setRequestProperty(e.getKey(), e.getValue());
        }
        try (OutputStream os = conn.getOutputStream()) {
            os.write((body == null ? "" : body).getBytes(StandardCharsets.UTF_8));
        }
        return readResponse(conn);
    }

    private static String readResponse(HttpURLConnection conn) throws Exception {
        int code = conn.getResponseCode();
        InputStream is = (code >= 200 && code < 300) ? conn.getInputStream() : conn.getErrorStream();
        if (is == null) throw new IOException("HTTP " + code);
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        while ((n = is.read(buf)) != -1) bos.write(buf, 0, n);
        is.close();
        String text = bos.toString("UTF-8");
        if (code < 200 || code >= 300) throw new IOException("HTTP " + code + ": " + text);
        return text;
    }

    private static Map<String, String> parseCookieString(String raw) {
        Map<String, String> map = new LinkedHashMap<>();
        if (raw == null) return map;
        for (String part : raw.split(";")) {
            int eq = part.indexOf('=');
            if (eq > 0) {
                String k = part.substring(0, eq).trim();
                String v = part.substring(eq + 1).trim();
                if (!k.isEmpty() && !v.isEmpty()) map.put(k, v);
            }
        }
        return map;
    }

    private static String buildCookieHeader(Map<String, String> map) {
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, String> e : map.entrySet()) {
            if (sb.length() > 0) sb.append("; ");
            sb.append(e.getKey()).append('=').append(e.getValue());
        }
        return sb.toString();
    }

    private static String firstNonEmpty(String... vals) {
        for (String v : vals) if (v != null && !v.trim().isEmpty()) return v.trim();
        return "";
    }

    private static String digitsOnly(String s) {
        if (s == null) return "";
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c >= '0' && c <= '9') sb.append(c);
        }
        return sb.toString();
    }

    private static String deepString(JSONObject obj, String... names) {
        if (obj == null) return "";
        for (String n : names) {
            String v = obj.optString(n, "");
            if (!v.isEmpty()) return v;
        }
        JSONObject data = obj.optJSONObject("data");
        if (data != null) {
            for (String n : names) {
                String v = data.optString(n, "");
                if (!v.isEmpty()) return v;
            }
        }
        return "";
    }

    private static int deepInt(JSONObject obj, String... names) {
        if (obj == null) return 0;
        for (String n : names) {
            if (obj.has(n)) return obj.optInt(n, 0);
        }
        JSONObject data = obj.optJSONObject("data");
        if (data != null) {
            for (String n : names) {
                if (data.has(n)) return data.optInt(n, 0);
            }
        }
        return 0;
    }

    private static String randomLower(int len) {
        String chars = "abcdefghijklmnopqrstuvwxyz0123456789";
        SecureRandom rng = new SecureRandom();
        StringBuilder sb = new StringBuilder(len);
        for (int i = 0; i < len; i++) sb.append(chars.charAt(rng.nextInt(chars.length())));
        return sb.toString();
    }

    private static String bytesToHex(byte[] data) {
        StringBuilder sb = new StringBuilder(data.length * 2);
        for (byte b : data) sb.append(String.format(Locale.ROOT, "%02x", b & 0xff));
        return sb.toString();
    }

    private static byte[] aesCBCEncrypt(byte[] data, String password) {
        try {
            String digest = md5Hex(password);
            SecretKeySpec key = new SecretKeySpec(digest.substring(0, 16).getBytes(StandardCharsets.UTF_8), "AES");
            IvParameterSpec iv = new IvParameterSpec(digest.substring(16, 32).getBytes(StandardCharsets.UTF_8));
            Cipher c = Cipher.getInstance("AES/CBC/PKCS5Padding");
            c.init(Cipher.ENCRYPT_MODE, key, iv);
            return c.doFinal(data);
        } catch (Exception e) {
            return null;
        }
    }

    private static byte[] aesCBCDecrypt(byte[] data, String password) {
        try {
            String digest = md5Hex(password);
            SecretKeySpec key = new SecretKeySpec(digest.substring(0, 16).getBytes(StandardCharsets.UTF_8), "AES");
            IvParameterSpec iv = new IvParameterSpec(digest.substring(16, 32).getBytes(StandardCharsets.UTF_8));
            Cipher c = Cipher.getInstance("AES/CBC/PKCS5Padding");
            c.init(Cipher.DECRYPT_MODE, key, iv);
            return c.doFinal(data);
        } catch (Exception e) {
            return null;
        }
    }

    private static byte[] rsaEncryptPKCS1(byte[] data, String pubBase64) {
        try {
            byte[] keyBytes = Base64.decode(pubBase64, Base64.DEFAULT);
            PublicKey pub = KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(keyBytes));
            Cipher c = Cipher.getInstance("RSA/ECB/PKCS1Padding");
            c.init(Cipher.ENCRYPT_MODE, pub);
            return c.doFinal(data);
        } catch (Exception e) {
            return null;
        }
    }

    private static byte[] rsaEncryptRaw(byte[] data, String pubBase64) {
        try {
            if (data.length > 128) return null;
            byte[] padded = new byte[128];
            System.arraycopy(data, 0, padded, 0, data.length);
            byte[] keyBytes = Base64.decode(pubBase64, Base64.DEFAULT);
            PublicKey pub = KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(keyBytes));
            Cipher c = Cipher.getInstance("RSA/ECB/NoPadding");
            c.init(Cipher.ENCRYPT_MODE, pub);
            return c.doFinal(padded);
        } catch (Exception e) {
            return null;
        }
    }
}
