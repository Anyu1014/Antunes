package com.antunes.app;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import android.webkit.CookieManager;
import org.json.*;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;
import java.io.*;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.*;

final class QQMusicAuth {
    private static QQMusicAuth shared;

    static final String WEB_LOGIN_URL = "https://y.qq.com/";
    static final String WEB_LOGIN_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15";
    private static final String API_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";

    private static final String[] IDENTITY_KEYS = {"uin", "p_uin", "wxuin", "wxopenid"};
    private static final String[] CREDENTIAL_KEYS = {
        "qm_keyst", "qqmusic_key", "music_key", "musickey",
        "wxskey", "wx_skey", "p_skey", "skey"
    };
    private static final Set<String> RETAINED_KEYS = new HashSet<>(Arrays.asList(
        "uin", "p_uin", "wxuin", "wxopenid", "euin",
        "qm_keyst", "qqmusic_key", "music_key", "musickey",
        "wxskey", "wx_skey", "p_skey", "skey",
        "pt4_token", "pt2gguin", "pt_login_sig", "pt4_aid",
        "qmusic_st", "pgv_pvid", "pgv_info",
        "ptnick", "nick", "nickname", "login_type", "tmeLoginType",
        "qqmusic_fromtag", "psrf_qqopenid", "psrf_qqaccess_token",
        "psrf_qqrefresh_token", "psrf_qqunionid", "psrf_musickey_createtime"
    ));

    private final Context appContext;
    private final SharedPreferences prefs;
    private JSONArray savedAccounts = new JSONArray();
    private String activeUin = "";
    volatile String lastResolvedType = "";
    volatile String lastResolvedLevel = "";

    static synchronized QQMusicAuth shared(Context context) {
        if (shared == null) shared = new QQMusicAuth(context.getApplicationContext());
        return shared;
    }

    private QQMusicAuth(Context context) {
        this.appContext = context.getApplicationContext();
        prefs = context.getSharedPreferences("qq_auth", Context.MODE_PRIVATE);
        try {
            String savedList = prefs.getString("saved_accounts_enc", "");
            if (!savedList.isEmpty()) {
                savedAccounts = new JSONArray(open(savedList));
                activeUin = prefs.getString("active_uin", "");
            } else {
                // Migrate legacy single-account record if present
                String legacyCookie = prefs.getString("cookie_enc", "");
                if (!legacyCookie.isEmpty()) {
                    JSONObject c = new JSONObject(open(legacyCookie));
                    String u = prefs.getString("uin", extractUin(c));
                    if (!u.isEmpty() && !extractIdentity(c).isEmpty() && hasCredential(c)) {
                        JSONObject rec = new JSONObject()
                            .put("uin", u)
                            .put("nickname", prefs.getString("nickname", defaultNickname(u)))
                            .put("vipBadge", prefs.getString("vip_badge", ""))
                            .put("avatarUrl", prefs.getString("avatar_url", ""))
                            .put("cookies", c);
                        savedAccounts.put(rec);
                        activeUin = u;
                        commit(savedAccounts, activeUin);
                    }
                }
            }
        } catch (Exception ignored) {
            savedAccounts = new JSONArray();
            activeUin = "";
        }
    }

    private SecretKey key() throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (ks.containsAlias("kumone-auth")) return (SecretKey) ks.getKey("kumone-auth", null);
        KeyGenerator gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        gen.init(new KeyGenParameterSpec.Builder("kumone-auth",
            KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build());
        return gen.generateKey();
    }

    private String seal(String plain) throws Exception {
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.ENCRYPT_MODE, key());
        return Base64.encodeToString(c.getIV(), Base64.NO_WRAP) + ":" +
            Base64.encodeToString(c.doFinal(plain.getBytes(StandardCharsets.UTF_8)), Base64.NO_WRAP);
    }

    private String open(String value) throws Exception {
        String[] parts = value.split(":", 2);
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE, key(), new GCMParameterSpec(128, Base64.decode(parts[0], Base64.NO_WRAP)));
        return new String(c.doFinal(Base64.decode(parts[1], Base64.NO_WRAP)), StandardCharsets.UTF_8);
    }

    private void commit(JSONArray accounts, String nextActiveUin) throws Exception {
        String encoded = seal(accounts.toString());
        if (!prefs.edit()
            .putString("saved_accounts_enc", encoded)
            .putString("active_uin", nextActiveUin)
            .remove("cookie_enc")
            .remove("nickname")
            .remove("uin")
            .remove("vip_badge")
            .remove("avatar_url")
            .commit()) {
            throw new IOException("QQ 音乐登录状态保存失败");
        }
        savedAccounts = accounts;
        activeUin = nextActiveUin;
    }

    private JSONObject findRecord(String uin) {
        if (uin == null || uin.isEmpty()) return null;
        for (int i = 0; i < savedAccounts.length(); i++) {
            JSONObject rec = savedAccounts.optJSONObject(i);
            if (rec != null && uin.equals(rec.optString("uin"))) return rec;
        }
        return null;
    }

    synchronized int savedCount() {
        return savedAccounts.length();
    }

    synchronized boolean isLoggedIn() {
        JSONObject rec = findRecord(activeUin);
        if (rec == null) return false;
        JSONObject c = rec.optJSONObject("cookies");
        return c != null && !extractIdentity(c).isEmpty() && hasCredential(c);
    }

    synchronized JSONObject status() throws JSONException {
        JSONObject rec = isLoggedIn() ? findRecord(activeUin) : null;
        if (rec == null) {
            return new JSONObject()
                .put("loggedIn", false)
                .put("nickname", "")
                .put("uin", "")
                .put("vipBadge", "")
                .put("avatarUrl", "");
        }
        String u = rec.optString("uin", "");
        String nick = rec.optString("nickname", "");
        return new JSONObject()
            .put("loggedIn", true)
            .put("nickname", nick.isEmpty() ? defaultNickname(u) : nick)
            .put("uin", u)
            .put("vipBadge", rec.optString("vipBadge", ""))
            .put("avatarUrl", rec.optString("avatarUrl", ""));
    }

    synchronized JSONArray listAccounts() throws JSONException {
        JSONArray out = new JSONArray();
        for (int i = 0; i < savedAccounts.length(); i++) {
            JSONObject rec = savedAccounts.getJSONObject(i);
            String u = rec.optString("uin", "");
            String nick = rec.optString("nickname", "");
            out.put(new JSONObject()
                .put("id", u)
                .put("uin", u)
                .put("nickname", nick.isEmpty() ? defaultNickname(u) : nick)
                .put("vipBadge", rec.optString("vipBadge", ""))
                .put("avatarUrl", rec.optString("avatarUrl", ""))
                .put("active", !activeUin.isEmpty() && activeUin.equals(u))
                .put("platform", "qq"));
        }
        return out;
    }

    synchronized String cookieHeader() {
        JSONObject rec = isLoggedIn() ? findRecord(activeUin) : null;
        if (rec == null) return "";
        JSONObject c = rec.optJSONObject("cookies");
        return c == null ? "" : buildCookieHeader(c);
    }

    JSONObject loginWithCookieHeader(String rawHeader, int otherPlatformCount) throws Exception {
        return completeLogin(parseCookieString(rawHeader), false, otherPlatformCount);
    }

    JSONObject loginWithMergedCookies(Map<String, String> rawMap, int otherPlatformCount) throws Exception {
        return completeLogin(rawMap, true, otherPlatformCount);
    }

    private JSONObject completeLogin(Map<String, String> rawMap, boolean fromWeb, int otherPlatformCount) throws Exception {
        JSONObject filtered = new JSONObject();
        for (Map.Entry<String, String> entry : rawMap.entrySet()) {
            String k = entry.getKey() == null ? "" : entry.getKey().trim();
            String v = entry.getValue() == null ? "" : entry.getValue().trim();
            if (k.isEmpty() || v.isEmpty()) continue;
            if (RETAINED_KEYS.contains(k) || !fromWeb) {
                filtered.put(k, v);
            }
        }
        String identity = extractIdentity(filtered);
        if (identity.isEmpty()) {
            throw new IOException(fromWeb
                ? "未读取到 QQ/微信账号标识，请确认网页登录已经完成"
                : "Cookie 格式或登录态无效，请确认已完整复制");
        }
        if (!hasCredential(filtered)) {
            throw new IOException(fromWeb
                ? "已读取到账号，但缺少 QQ 音乐登录凭证，请在网页中重新登录后再同步"
                : "Cookie 格式或登录态无效，请确认已完整复制");
        }

        String resolvedUin = extractUin(filtered);
        String header = buildCookieHeader(filtered);
        ProfileResult profile = fetchProfile(resolvedUin, header, filtered);
        String badge = !profile.vipBadge.isEmpty() ? profile.vipBadge : fetchVipBadge(resolvedUin, header);

        JSONObject record = new JSONObject()
            .put("uin", resolvedUin)
            .put("nickname", profile.nickname)
            .put("vipBadge", badge)
            .put("avatarUrl", profile.avatarUrl)
            .put("cookies", filtered);

        synchronized (this) {
            JSONArray next = new JSONArray();
            boolean replaced = false;
            for (int i = 0; i < savedAccounts.length(); i++) {
                JSONObject existing = savedAccounts.getJSONObject(i);
                if (resolvedUin.equals(existing.optString("uin"))) {
                    next.put(record);
                    replaced = true;
                } else {
                    next.put(existing);
                }
            }
            if (!replaced) {
                if (savedAccounts.length() + otherPlatformCount >= 5) {
                    throw new IOException("最多保存五个账号，请先移除一个");
                }
                next.put(record);
            }
            commit(next, resolvedUin);
        }
        return status();
    }

    JSONObject switchAccount(String targetUin) throws Exception {
        JSONObject targetCookies;
        synchronized (this) {
            JSONObject rec = findRecord(targetUin);
            if (rec == null) throw new IOException("未找到已保存的 QQ 音乐账号");
            targetCookies = rec.optJSONObject("cookies");
            if (targetCookies == null || extractIdentity(targetCookies).isEmpty() || !hasCredential(targetCookies)) {
                throw new IOException("该 QQ 音乐账号登录已失效，请重新登录");
            }
        }
        String header = buildCookieHeader(targetCookies);
        ProfileResult profile = fetchProfile(targetUin, header, targetCookies);
        String badge = !profile.vipBadge.isEmpty() ? profile.vipBadge : fetchVipBadge(targetUin, header);

        synchronized (this) {
            JSONArray next = new JSONArray();
            boolean found = false;
            for (int i = 0; i < savedAccounts.length(); i++) {
                JSONObject existing = savedAccounts.getJSONObject(i);
                if (targetUin.equals(existing.optString("uin"))) {
                    existing.put("nickname", profile.nickname);
                    existing.put("vipBadge", badge);
                    existing.put("avatarUrl", profile.avatarUrl);
                    found = true;
                }
                next.put(existing);
            }
            if (!found) throw new IOException("未找到已保存的 QQ 音乐账号");
            commit(next, targetUin);
        }
        return status();
    }

    synchronized void deactivateForSwitch() throws Exception {
        if (!activeUin.isEmpty()) {
            commit(savedAccounts, "");
        }
    }

    synchronized void removeAccount(String targetUin) throws Exception {
        if (targetUin == null || targetUin.isEmpty() || targetUin.equals(activeUin)) {
            throw new IOException("请先切换或退出当前账号");
        }
        JSONArray next = new JSONArray();
        for (int i = 0; i < savedAccounts.length(); i++) {
            JSONObject existing = savedAccounts.getJSONObject(i);
            if (!targetUin.equals(existing.optString("uin"))) next.put(existing);
        }
        commit(next, activeUin);
    }

    synchronized JSONObject logout() throws Exception {
        String current = activeUin;
        JSONArray next = new JSONArray();
        for (int i = 0; i < savedAccounts.length(); i++) {
            JSONObject existing = savedAccounts.getJSONObject(i);
            if (!current.equals(existing.optString("uin"))) next.put(existing);
        }
        commit(next, "");
        clearWebViewCookies();
        return status();
    }

    private static void clearWebViewCookies() {
        try {
            CookieManager cm = CookieManager.getInstance();
            for (String domain : new String[]{"https://y.qq.com", "https://c.y.qq.com", "https://u.y.qq.com", "https://qq.com", "https://ptlogin2.qq.com"}) {
                String existing = cm.getCookie(domain);
                if (existing == null || existing.isEmpty()) continue;
                for (String part : existing.split(";")) {
                    int eq = part.indexOf('=');
                    if (eq > 0) {
                        String name = part.substring(0, eq).trim();
                        if (!name.isEmpty()) {
                            cm.setCookie(domain, name + "=; Max-Age=0; Path=/");
                        }
                    }
                }
            }
            cm.flush();
        } catch (Exception ignored) {}
    }

    static Map<String, String> parseCookieString(String raw) {
        Map<String, String> out = new LinkedHashMap<>();
        if (raw == null) return out;
        String cleaned = raw.trim();
        if (cleaned.toLowerCase(Locale.ROOT).startsWith("cookie:")) {
            cleaned = cleaned.substring(7).trim();
        }
        cleaned = cleaned.replace('\r', ';').replace('\n', ';');
        for (String part : cleaned.split(";")) {
            int eq = part.indexOf('=');
            if (eq <= 0) continue;
            String k = part.substring(0, eq).trim();
            String v = part.substring(eq + 1).trim();
            if (!k.isEmpty() && !v.isEmpty()) {
                out.put(k, v);
            }
        }
        return out;
    }

    private static String extractIdentity(JSONObject obj) {
        for (String k : IDENTITY_KEYS) {
            String v = obj.optString(k, "").trim();
            if (!v.isEmpty() && !"0".equals(v) && !"o0".equalsIgnoreCase(v)) {
                return v;
            }
        }
        return "";
    }

    private static boolean hasCredential(JSONObject obj) {
        for (String k : CREDENTIAL_KEYS) {
            if (!obj.optString(k, "").trim().isEmpty()) return true;
        }
        return false;
    }

    private static String extractUin(JSONObject obj) {
        for (String k : new String[]{"uin", "p_uin", "wxuin", "wxopenid"}) {
            String v = obj.optString(k, "").trim();
            if (v.isEmpty() || "0".equals(v)) continue;
            if (k.equals("wxopenid")) return v;
            String stripped = v.replaceFirst("^[oO]+", "").replaceFirst("^0+", "");
            if (!stripped.isEmpty()) return stripped;
        }
        return "";
    }

    private static String defaultNickname(String uin) {
        return uin == null || uin.isEmpty() ? "QQ音乐用户" : ("QQ音乐用户 " + uin);
    }

    private static String buildCookieHeader(JSONObject obj) {
        StringBuilder sb = new StringBuilder();
        Iterator<String> it = obj.keys();
        while (it.hasNext()) {
            String k = it.next();
            String v = obj.optString(k, "");
            if (v.isEmpty()) continue;
            if (sb.length() > 0) sb.append("; ");
            sb.append(k).append("=").append(v);
        }
        return sb.toString();
    }

    private static final class ProfileResult {
        final String nickname;
        final String avatarUrl;
        final String vipBadge;
        ProfileResult(String nickname, String avatarUrl) {
            this(nickname, avatarUrl, "");
        }
        ProfileResult(String nickname, String avatarUrl, String vipBadge) {
            this.nickname = nickname;
            this.avatarUrl = avatarUrl;
            this.vipBadge = vipBadge == null ? "" : vipBadge;
        }
    }

    private static ProfileResult fetchProfile(String uin, String cookieHeader, JSONObject cookiesObj) {
        String fallbackNick = "";
        for (String k : new String[]{"ptnick", "nick", "nickname"}) {
            String raw = cookiesObj.optString(k, "").trim();
            if (!raw.isEmpty()) {
                try {
                    fallbackNick = URLDecoder.decode(raw, "UTF-8").trim();
                } catch (Exception e) {
                    fallbackNick = raw;
                }
                if (!fallbackNick.isEmpty()) break;
            }
        }
        if (fallbackNick.isEmpty()) fallbackNick = defaultNickname(uin);

        if (uin.isEmpty() || !uin.matches("[0-9]+")) {
            return new ProfileResult(fallbackNick, "");
        }

        HttpURLConnection con = null;
        try {
            String url = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid="
                + uin + "&reqfrom=1&g_tk=5381&loginUin=" + uin
                + "&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0";
            con = (HttpURLConnection) new URL(url).openConnection();
            con.setRequestMethod("GET");
            con.setConnectTimeout(10000);
            con.setReadTimeout(10000);
            con.setRequestProperty("Cookie", cookieHeader);
            con.setRequestProperty("Referer", "https://y.qq.com/");
            con.setRequestProperty("User-Agent", API_UA);
            if (con.getResponseCode() == 200) {
                String body = readStream(con.getInputStream());
                JSONObject json = new JSONObject(body);
                JSONObject data = json.optJSONObject("data");
                JSONObject creator = data != null ? data.optJSONObject("creator") : null;
                if (creator != null) {
                    String nick = creator.optString("nick", "").trim();
                    String head = creator.optString("headpic", "").trim();
                    if (head.startsWith("http://")) head = "https://" + head.substring(7);
                    String vip = parseVipBadgeFromCreator(creator);
                    return new ProfileResult(nick.isEmpty() ? fallbackNick : nick, head, vip);
                }
            }
        } catch (Exception ignored) {
        } finally {
            if (con != null) con.disconnect();
        }
        return new ProfileResult(fallbackNick, "");
    }

    private static String parseVipBadgeFromCreator(JSONObject creator) {
        if (creator == null) return "";
        JSONArray lvinfo = creator.optJSONArray("lvinfo");
        String best = "";
        int bestRank = 0; // 200+ for SVIP, 100+ for VIP
        if (lvinfo != null) {
            for (int i = 0; i < lvinfo.length(); i++) {
                JSONObject item = lvinfo.optJSONObject(i);
                if (item == null) continue;
                String url = item.optString("iconurl", "").toLowerCase(Locale.US);
                if (url.isEmpty() || url.contains("grey") || url.contains("gray") || url.contains("off")) continue;
                // Extract filename from iconurl, e.g. svip_g8.png, svip8.png, nsvip8.png, vip_g7.png, vip7.png, g_vip7.png
                int slash = url.lastIndexOf('/');
                String file = slash >= 0 ? url.substring(slash + 1) : url;
                java.util.regex.Matcher sm = java.util.regex.Pattern.compile("svip[^0-9]*([1-9][0-9]*)").matcher(file);
                if (sm.find()) {
                    int lv = Integer.parseInt(sm.group(1));
                    int rank = 200 + lv;
                    if (rank > bestRank) { bestRank = rank; best = "SVIP" + lv; }
                    continue;
                }
                java.util.regex.Matcher vm = java.util.regex.Pattern.compile("(?:^|[_-])(?:[a-z]*?)vip[^0-9]*([1-9][0-9]*)").matcher(file);
                if (vm.find()) {
                    int lv = Integer.parseInt(vm.group(1));
                    int rank = 100 + lv;
                    if (rank > bestRank) { bestRank = rank; best = "VIP" + lv; }
                }
            }
        }
        return best;
    }

    private static String fetchVipBadge(String uin, String cookieHeader) {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL("https://u.y.qq.com/cgi-bin/musicu.fcg").openConnection();
            con.setRequestMethod("POST");
            con.setDoOutput(true);
            con.setConnectTimeout(10000);
            con.setReadTimeout(10000);
            con.setRequestProperty("Content-Type", "application/json");
            con.setRequestProperty("Cookie", cookieHeader);
            con.setRequestProperty("Referer", "https://y.qq.com/");
            con.setRequestProperty("User-Agent", API_UA);
            JSONObject payload = new JSONObject()
                .put("comm", new JSONObject().put("ct", 24).put("cv", 0).put("uin", uin.isEmpty() ? "0" : uin))
                .put("req_0", new JSONObject()
                    .put("module", "music.member.getVipInfo")
                    .put("method", "get_vip_info")
                    .put("param", new JSONObject()));
            byte[] bytes = payload.toString().getBytes(StandardCharsets.UTF_8);
            try (OutputStream out = con.getOutputStream()) {
                out.write(bytes);
            }
            if (con.getResponseCode() == 200) {
                JSONObject res = new JSONObject(readStream(con.getInputStream()));
                JSONObject req0 = res.optJSONObject("req_0");
                JSONObject data = req0 != null ? req0.optJSONObject("data") : null;
                if (data != null) {
                    if (data.optInt("super_vip", 0) > 0 || data.optInt("svip", 0) > 0) return "超级会员";
                    if (data.optInt("vip", 0) > 0 || data.optInt("green_vip", 0) > 0 || data.optInt("is_vip", 0) > 0) return "绿钻 VIP";
                    String vipType = data.optString("vip_type", "").trim();
                    if (!vipType.isEmpty() && !"0".equals(vipType)) return "VIP";
                }
            }
        } catch (Exception ignored) {
        } finally {
            if (con != null) con.disconnect();
        }
        return "";
    }

    private static String readStream(InputStream in) throws IOException {
        try (InputStream s = in; ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            byte[] buf = new byte[8192];
            int n;
            while ((n = s.read(buf)) != -1) out.write(buf, 0, n);
            return out.toString("UTF-8");
        }
    }

    private static int calcGtk(JSONObject cookiesObj) {
        String key = "";
        for (String k : new String[]{"p_skey", "skey", "qm_keyst", "qqmusic_key"}) {
            String v = cookiesObj.optString(k, "").trim();
            if (!v.isEmpty()) { key = v; break; }
        }
        int hash = 5381;
        for (int i = 0; i < key.length(); i++) {
            hash += (hash << 5) + key.charAt(i);
        }
        return hash & 0x7fffffff;
    }

    private static String httpsUrl(String raw) {
        if (raw == null) return "";
        String s = raw.trim();
        if (s.startsWith("//")) return "https:" + s;
        if (s.startsWith("http://")) return "https://" + s.substring(7);
        return s;
    }

    private static JSONObject httpGetJson(String url, String cookieHeader, String referer) {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL(url).openConnection();
            con.setRequestMethod("GET");
            con.setConnectTimeout(10000);
            con.setReadTimeout(12000);
            con.setRequestProperty("Cookie", cookieHeader);
            con.setRequestProperty("Referer", referer);
            con.setRequestProperty("User-Agent", API_UA);
            if (con.getResponseCode() == 200) {
                String body = readStream(con.getInputStream()).trim();
                if (body.startsWith("{")) return new JSONObject(body);
                int l = body.indexOf('('), r = body.lastIndexOf(')');
                if (l >= 0 && r > l) return new JSONObject(body.substring(l + 1, r));
            }
        } catch (Exception ignored) {
        } finally {
            if (con != null) con.disconnect();
        }
        return null;
    }

    JSONObject fetchLibrary() throws Exception {
        String currentUin;
        JSONObject currentCookies;
        JSONObject currentStatus;
        synchronized (this) {
            if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
            JSONObject rec = findRecord(activeUin);
            currentUin = activeUin;
            currentCookies = rec.getJSONObject("cookies");
            currentStatus = status();
        }
        String cookieHeader = buildCookieHeader(currentCookies);
        int gtk = calcGtk(currentCookies);

        JSONObject likedPlaylist = null;
        JSONArray created = new JSONArray();
        JSONArray collected = new JSONArray();
        Set<String> createdIds = new HashSet<>();
        Set<String> collectedIds = new HashSet<>();

        // 1. Profile homepage (returns creator info, mymusic liked list, and mydiss created lists)
        if (currentUin.matches("[0-9]+")) {
            String homeUrl = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid="
                + currentUin + "&reqfrom=1&g_tk=" + gtk + "&loginUin=" + currentUin
                + "&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0";
            JSONObject home = httpGetJson(homeUrl, cookieHeader, "https://y.qq.com/portal/profile.html");
            JSONObject data = home != null ? home.optJSONObject("data") : null;
            if (data != null) {
                JSONObject creator = data.optJSONObject("creator");
                if (creator != null) {
                    String nick = creator.optString("nick", "").trim();
                    String head = httpsUrl(creator.optString("headpic", ""));
                    String vip = parseVipBadgeFromCreator(creator);
                    if (vip.isEmpty()) vip = fetchVipBadge(currentUin, cookieHeader);
                    if (!nick.isEmpty()) currentStatus.put("nickname", nick);
                    if (!head.isEmpty()) currentStatus.put("avatarUrl", head);
                    if (!vip.isEmpty()) currentStatus.put("vipBadge", vip);
                    synchronized (this) {
                        JSONObject rec = findRecord(currentUin);
                        if (rec != null) {
                            if (!nick.isEmpty()) rec.put("nickname", nick);
                            if (!head.isEmpty()) rec.put("avatarUrl", head);
                            if (!vip.isEmpty()) rec.put("vipBadge", vip);
                            try { commit(savedAccounts, activeUin); } catch (Exception ignored) {}
                        }
                    }
                }
                JSONArray mymusic = data.optJSONArray("mymusic");
                if (mymusic != null && mymusic.length() > 0) {
                    JSONObject fav = mymusic.optJSONObject(0);
                    if (fav != null) {
                        String id = fav.optString("id", "").trim();
                        if (!id.isEmpty() && !"0".equals(id)) {
                            likedPlaylist = new JSONObject()
                                .put("id", id)
                                .put("dirid", 201)
                                .put("name", "我喜欢的音乐")
                                .put("coverImgUrl", resolvePlaylistCover(id, ""))
                                .put("trackCount", fav.optInt("num0", 0))
                                .put("specialType", 5)
                                .put("platform", "qq");
                        }
                    }
                }
                JSONObject mydiss = data.optJSONObject("mydiss");
                JSONArray list = mydiss != null ? mydiss.optJSONArray("list") : null;
                if (list != null) {
                    for (int i = 0; i < list.length(); i++) {
                        JSONObject item = list.optJSONObject(i);
                        if (item == null) continue;
                        String id = item.optString("dissid", "").trim();
                        if (id.isEmpty() || "0".equals(id) || !createdIds.add(id)) continue;
                        String name = item.optString("title", "").trim();
                        int count = item.optInt("song_cnt", 0);
                        if (count == 0) {
                            String sub = item.optString("subtitle", "");
                            java.util.regex.Matcher m = java.util.regex.Pattern.compile("(\\d+)").matcher(sub);
                            if (m.find()) count = Integer.parseInt(m.group(1));
                        }
                        created.put(new JSONObject()
                            .put("id", id)
                            .put("name", name.isEmpty() ? "未命名歌单" : name)
                            .put("coverImgUrl", resolvePlaylistCover(id, item.optString("picurl", "")))
                            .put("trackCount", count)
                            .put("platform", "qq"));
                    }
                }
            }

            // 2. Supplement created playlists via fcg_user_created_diss
            String createdUrl = "https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss?hostUin=0&hostuin="
                + currentUin + "&sin=0&size=200&g_tk=" + gtk + "&loginUin=" + currentUin
                + "&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0";
            JSONObject createdRes = httpGetJson(createdUrl, cookieHeader, "https://y.qq.com/portal/profile.html");
            JSONObject cData = createdRes != null ? createdRes.optJSONObject("data") : null;
            JSONArray disslist = cData != null ? cData.optJSONArray("disslist") : null;
            if (disslist != null) {
                for (int i = 0; i < disslist.length(); i++) {
                    JSONObject item = disslist.optJSONObject(i);
                    if (item == null) continue;
                    String tid = item.optString("tid", "").trim();
                    if (tid.isEmpty() || "0".equals(tid)) continue;
                    int dirid = item.optInt("dirid", 0);
                    String name = item.optString("diss_name", "").trim();
                    String cover = httpsUrl(item.optString("diss_cover", ""));
                    int count = item.optInt("song_cnt", 0);
                    if (dirid == 201) {
                        if (likedPlaylist == null) {
                            likedPlaylist = new JSONObject()
                                .put("id", tid)
                                .put("dirid", 201)
                                .put("name", name.isEmpty() ? "我喜欢的音乐" : name)
                                .put("coverImgUrl", resolvePlaylistCover(tid, ""))
                                .put("trackCount", count)
                                .put("specialType", 5)
                                .put("platform", "qq");
                        }
                        continue;
                    }
                    if (!createdIds.add(tid)) {
                        for (int j = 0; j < created.length(); j++) {
                            JSONObject existing = created.optJSONObject(j);
                            if (existing != null && tid.equals(existing.optString("id"))) {
                                if (dirid > 0) existing.put("dirid", dirid);
                                break;
                            }
                        }
                        continue;
                    }
                    created.put(new JSONObject()
                        .put("id", tid)
                        .put("dirid", dirid)
                        .put("name", name.isEmpty() ? "未命名歌单" : name)
                        .put("coverImgUrl", cover)
                        .put("trackCount", count)
                        .put("platform", "qq"));
                }
            }

            // 3. Collected playlists
            String favUrl = "https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg?ct=20&cid=205360956&userid="
                + currentUin + "&reqtype=3&sin=0&ein=80&g_tk=" + gtk + "&loginUin=" + currentUin
                + "&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0";
            JSONObject favRes = httpGetJson(favUrl, cookieHeader, "https://y.qq.com/portal/profile.html");
            JSONObject fData = favRes != null ? favRes.optJSONObject("data") : null;
            JSONArray cdlist = fData != null ? fData.optJSONArray("cdlist") : null;
            if (cdlist != null) {
                for (int i = 0; i < cdlist.length(); i++) {
                    JSONObject item = cdlist.optJSONObject(i);
                    if (item == null) continue;
                    String id = item.optString("dissid", "").trim();
                    if (id.isEmpty() || "0".equals(id) || !collectedIds.add(id)) continue;
                    collected.put(new JSONObject()
                        .put("id", id)
                        .put("name", item.optString("dissname", "未命名歌单"))
                        .put("coverImgUrl", httpsUrl(item.optString("logo", "")))
                        .put("trackCount", item.optInt("songnum", 0))
                        .put("platform", "qq"));
                }
            }
        }

        return new JSONObject()
            .put("profile", currentStatus)
            .put("likedPlaylist", likedPlaylist == null ? JSONObject.NULL : likedPlaylist)
            .put("createdPlaylists", created)
            .put("collectedPlaylists", collected);
    }

    JSONObject fetchPlaylistDetail(String dissid) throws Exception {
        String currentUin;
        String cookieHeader;
        synchronized (this) {
            if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
            currentUin = activeUin;
            cookieHeader = cookieHeader();
        }
        String url = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&new_format=1&disstid="
            + dissid + "&loginUin=" + (currentUin.isEmpty() ? "0" : currentUin)
            + "&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0&_="
            + System.currentTimeMillis();
        JSONObject res = httpGetJson(url, cookieHeader, "https://y.qq.com/n/yqq/playlist");
        JSONArray cdlist = res != null ? res.optJSONArray("cdlist") : null;
        JSONObject cd = cdlist != null && cdlist.length() > 0 ? cdlist.optJSONObject(0) : null;
        if (cd == null) {
            return fetchPlaylistDetailViaMusicu(dissid);
        }

        JSONArray songs = cd.optJSONArray("songlist");
        JSONArray tracks = new JSONArray();
        if (songs != null) {
            for (int i = 0; i < songs.length(); i++) {
                JSONObject s = songs.optJSONObject(i);
                if (s == null) continue;
                tracks.put(normalizeQQSong(s, i));
            }
        }
        long playCount = cd.optLong("visitnum", cd.optLong("listennum", cd.optLong("listen_num", 0L)));
        int dirid = cd.optInt("dirid", 0);
        String creatorUin = cd.optString("uin", "").trim();
        boolean isOwn = !currentUin.isEmpty() && currentUin.equals(creatorUin);
        JSONObject playlist = new JSONObject()
            .put("id", dissid)
            .put("dirid", dirid)
            .put("specialType", dirid == 201 ? 5 : 0)
            .put("isOwn", isOwn)
            .put("name", cd.optString("dissname", "QQ 音乐歌单"))
            .put("coverImgUrl", resolvePlaylistCover(dissid, dirid == 201 ? "" : cd.optString("logo", "")))
            .put("description", unescapeHtml(cd.optString("desc", "")))
            .put("trackCount", cd.optInt("total_song_num", tracks.length()))
            .put("playCount", playCount)
            .put("creator", new JSONObject()
                .put("userId", creatorUin)
                .put("nickname", cd.optString("nickname", cd.optString("nick", "QQ 音乐")))
                .put("avatarUrl", httpsUrl(cd.optString("headurl", ""))))
            .put("tracks", tracks)
            .put("platform", "qq");
        return new JSONObject().put("playlist", playlist);
    }

    private JSONObject fetchPlaylistDetailViaMusicu(String dissid) throws Exception {
        long tid;
        try { tid = Long.parseLong(dissid.trim()); } catch (Exception e) { throw new IOException("QQ 音乐歌单加载失败"); }
        JSONObject payload = new JSONObject()
            .put("comm", new JSONObject().put("ct", 24).put("cv", 0))
            .put("req_0", new JSONObject()
                .put("module", "music.srfDissInfo.aiDissInfo")
                .put("method", "uniform_get_Dissinfo")
                .put("param", new JSONObject()
                    .put("disstid", tid)
                    .put("userinfo", 1)
                    .put("tag", 1)
                    .put("song_begin", 0)
                    .put("song_num", 200)));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        JSONObject data = req0 != null ? req0.optJSONObject("data") : null;
        if (data == null) throw new IOException("QQ 音乐歌单加载失败");
        JSONObject dirinfo = data.optJSONObject("dirinfo");
        JSONArray songs = data.optJSONArray("songlist");
        if (dirinfo == null && (songs == null || songs.length() == 0)) {
            throw new IOException("QQ 音乐歌单加载失败");
        }
        JSONArray tracks = new JSONArray();
        if (songs != null) {
            for (int i = 0; i < songs.length(); i++) {
                JSONObject s = songs.optJSONObject(i);
                if (s != null) tracks.put(normalizeQQSong(s, i));
            }
        }
        JSONObject creator = dirinfo != null ? dirinfo.optJSONObject("creator") : null;
        long playCount = dirinfo != null ? dirinfo.optLong("listennum", 0L) : 0L;
        JSONObject playlist = new JSONObject()
            .put("id", dissid)
            .put("name", dirinfo != null ? unescapeHtml(dirinfo.optString("title", "QQ 音乐歌单")) : "QQ 音乐歌单")
            .put("coverImgUrl", dirinfo != null ? httpsUrl(dirinfo.optString("picurl", "")) : "")
            .put("description", dirinfo != null ? unescapeHtml(dirinfo.optString("desc", "")) : "")
            .put("trackCount", dirinfo != null ? dirinfo.optInt("songnum", tracks.length()) : tracks.length())
            .put("playCount", playCount)
            .put("creator", new JSONObject()
                .put("nickname", creator != null ? creator.optString("nick", "QQ 音乐") : "QQ 音乐")
                .put("avatarUrl", creator != null ? httpsUrl(creator.optString("headurl", "")) : ""))
            .put("tracks", tracks)
            .put("platform", "qq");
        return new JSONObject().put("playlist", playlist);
    }

    private synchronized String guid() {
        String g = prefs.getString("guid", "");
        if (g.isEmpty()) {
            long num = 1_000_000_000L + (Math.abs(new java.security.SecureRandom().nextLong()) % 8_999_999_999L);
            g = String.valueOf(num);
            prefs.edit().putString("guid", g).apply();
        }
        return g;
    }

    static final class ResolvedAudio {
        final String url;
        final String type;
        final String level;
        ResolvedAudio(String url, String type, String level) {
            this.url = url;
            this.type = type;
            this.level = level;
        }
    }

    ResolvedAudio resolveAudio(String songmid, String mediaMid, String preferredQuality) throws Exception {
        if (songmid == null || songmid.trim().isEmpty()) {
            throw new IOException("缺少 QQ 音乐歌曲标识");
        }
        String smid = songmid.trim();
        String mmid = (mediaMid == null || mediaMid.trim().isEmpty()) ? smid : mediaMid.trim();
        String currentUin;
        String cookieHeader;
        synchronized (this) {
            currentUin = isLoggedIn() && !activeUin.isEmpty() ? activeUin : "0";
            cookieHeader = isLoggedIn() ? cookieHeader() : "uin=0; qqmusic_fromtag=66";
        }
        String guid = guid();

        String[][] tiers;
        if ("standard".equals(preferredQuality)) {
            tiers = new String[][]{
                {"M500", "mp3", "standard"},
                {"C400", "m4a", "standard"}
            };
        } else if ("exhigh".equals(preferredQuality) || "higher".equals(preferredQuality)) {
            tiers = new String[][]{
                {"M800", "mp3", "exhigh"},
                {"M500", "mp3", "standard"},
                {"C400", "m4a", "standard"}
            };
        } else if ("lossless".equals(preferredQuality)) {
            tiers = new String[][]{
                {"F000", "flac", "lossless"},
                {"M800", "mp3", "exhigh"},
                {"M500", "mp3", "standard"},
                {"C400", "m4a", "standard"}
            };
        } else if ("hires".equals(preferredQuality)) {
            tiers = new String[][]{
                {"RS01", "flac", "hires"},
                {"F000", "flac", "lossless"},
                {"M800", "mp3", "exhigh"},
                {"M500", "mp3", "standard"},
                {"C400", "m4a", "standard"}
            };
        } else if ("sky".equals(preferredQuality) || "jyeffect".equals(preferredQuality)) {
            tiers = new String[][]{
                {"Q000", "flac", "jyeffect".equals(preferredQuality) ? "jyeffect" : "sky"},
                {"RS01", "flac", "hires"},
                {"F000", "flac", "lossless"},
                {"M800", "mp3", "exhigh"},
                {"M500", "mp3", "standard"},
                {"C400", "m4a", "standard"}
            };
        } else if ("jymaster".equals(preferredQuality)) {
            tiers = new String[][]{
                {"AI00", "flac", "jymaster"},
                {"RS01", "flac", "hires"},
                {"F000", "flac", "lossless"},
                {"M800", "mp3", "exhigh"},
                {"M500", "mp3", "standard"},
                {"C400", "m4a", "standard"}
            };
        } else {
            tiers = new String[][]{
                {"F000", "flac", "lossless"},
                {"M800", "mp3", "exhigh"},
                {"M500", "mp3", "standard"},
                {"C400", "m4a", "standard"}
            };
        }

        for (String[] tier : tiers) {
            String filename = tier[0] + mmid + "." + tier[1];
            String url = requestVkeyURL(smid, filename, currentUin, guid, cookieHeader);
            if (url != null && !url.isEmpty()) {
                // vkey 会对不存在的 AI00/Q000/RS01 也签出 404 链接；先做一次轻量 HEAD 确认文件真实存在，否则顺滑降级到下一档。
                if (("AI00".equals(tier[0]) || "Q000".equals(tier[0]) || "RS01".equals(tier[0])) && !isReachableAudioUrl(url)) {
                    continue;
                }
                lastResolvedType = tier[1];
                lastResolvedLevel = tier[2];
                return new ResolvedAudio(url, tier[1], tier[2]);
            }
        }
        // Fallback: try without explicit filename (let QQ return default m4a/mp3 purl)
        String fallback = requestVkeyURL(smid, null, currentUin, guid, cookieHeader);
        if (fallback != null && !fallback.isEmpty()) {
            String type = fallback.contains(".flac") ? "flac" : fallback.contains(".mp3") ? "mp3" : "m4a";
            lastResolvedType = type;
            lastResolvedLevel = "standard";
            return new ResolvedAudio(fallback, type, "standard");
        }
        throw new IOException("QQ 音乐暂无可用音源（可能需要 VIP 或无版权）");
    }

    String resolveAudioURL(String songmid, String mediaMid, String preferredQuality) throws Exception {
        return resolveAudio(songmid, mediaMid, preferredQuality).url;
    }

    private static boolean isReachableAudioUrl(String url) {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL(url).openConnection();
            con.setRequestMethod("HEAD");
            con.setConnectTimeout(6000);
            con.setReadTimeout(6000);
            con.setRequestProperty("Referer", "https://y.qq.com/");
            int code = con.getResponseCode();
            return code == 200 || code == 206;
        } catch (Exception ignored) {
            return false;
        } finally {
            if (con != null) con.disconnect();
        }
    }

    private static String requestVkeyURL(String songmid, String filename, String uin, String guid, String cookieHeader) {
        HttpURLConnection con = null;
        try {
            JSONObject param = new JSONObject()
                .put("guid", guid)
                .put("songmid", new JSONArray().put(songmid))
                .put("songtype", new JSONArray().put(0))
                .put("uin", uin)
                .put("loginflag", 1)
                .put("platform", "20");
            if (filename != null && !filename.isEmpty()) {
                param.put("filename", new JSONArray().put(filename));
            }
            JSONObject payload = new JSONObject()
                .put("comm", new JSONObject()
                    .put("uin", uin)
                    .put("format", "json")
                    .put("ct", 20)
                    .put("cv", 0))
                .put("req", new JSONObject()
                    .put("module", "CDN.SrfCdnDispatchServer")
                    .put("method", "GetCdnDispatch")
                    .put("param", new JSONObject()
                        .put("guid", guid)
                        .put("calltype", 0)
                        .put("userip", "")))
                .put("req_0", new JSONObject()
                    .put("module", "vkey.GetVkeyServer")
                    .put("method", "CgiGetVkey")
                    .put("param", param));

            con = (HttpURLConnection) new URL("https://u.y.qq.com/cgi-bin/musicu.fcg").openConnection();
            con.setRequestMethod("POST");
            con.setDoOutput(true);
            con.setConnectTimeout(10000);
            con.setReadTimeout(12000);
            con.setRequestProperty("Content-Type", "application/json");
            con.setRequestProperty("Referer", "https://y.qq.com");
            con.setRequestProperty("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0");
            con.setRequestProperty("Cookie", cookieHeader);
            try (OutputStream out = con.getOutputStream()) {
                out.write(payload.toString().getBytes(StandardCharsets.UTF_8));
            }
            if (con.getResponseCode() != 200) return null;
            JSONObject res = new JSONObject(readStream(con.getInputStream()));
            JSONObject req0 = res.optJSONObject("req_0");
            JSONObject data = req0 != null ? req0.optJSONObject("data") : null;
            if (data == null) return null;
            JSONArray infos = data.optJSONArray("midurlinfo");
            if (infos == null || infos.length() == 0) return null;
            String purl = infos.getJSONObject(0).optString("purl", "").trim();
            if (purl.isEmpty()) return null;
            if (purl.startsWith("http://") || purl.startsWith("https://")) {
                return httpsUrl(purl);
            }
            String host = pickCdnHost(data.optJSONArray("sip"));
            if (host.isEmpty()) {
                JSONObject req = res.optJSONObject("req");
                JSONObject rData = req != null ? req.optJSONObject("data") : null;
                host = pickCdnHost(rData != null ? rData.optJSONArray("sip") : null);
            }
            if (host.isEmpty()) host = "https://isure.stream.qqmusic.qq.com/";
            if (!host.endsWith("/")) host += "/";
            while (purl.startsWith("/")) purl = purl.substring(1);
            return host + purl;
        } catch (Exception ignored) {
            return null;
        } finally {
            if (con != null) con.disconnect();
        }
    }

    private static String pickCdnHost(JSONArray sip) {
        if (sip == null) return "";
        for (int i = 0; i < sip.length(); i++) {
            String h = httpsUrl(sip.optString(i, ""));
            if (h.startsWith("https://")) return h;
        }
        return "";
    }

    JSONObject fetchLyrics(String songmid) throws Exception {
        if (songmid == null || songmid.trim().isEmpty()) {
            throw new IOException("缺少 QQ 音乐歌曲标识");
        }
        String cookieHeader = isLoggedIn() ? cookieHeader() : "uin=0; qqmusic_fromtag=66";
        String url = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid="
            + java.net.URLEncoder.encode(songmid.trim(), "UTF-8")
            + "&format=json&nobase64=1&g_tk=5381";
        JSONObject res = httpGetJson(url, cookieHeader, "https://y.qq.com/");
        if (res == null) throw new IOException("QQ 音乐歌词获取失败");
        String lyric = unescapeHtml(res.optString("lyric", ""));
        String trans = unescapeHtml(res.optString("trans", ""));
        return new JSONObject()
            .put("lrc", new JSONObject().put("lyric", lyric))
            .put("tlyric", new JSONObject().put("lyric", trans));
    }

    private static String unescapeHtml(String raw) {
        if (raw == null || raw.isEmpty()) return "";
        return raw
            .replace("&apos;", "'")
            .replace("&#39;", "'")
            .replace("&quot;", "\"")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&#10;", "\n")
            .replace("&#13;", "\r")
            .replace("&amp;", "&");
    }

    private JSONObject postMusicu(JSONObject payload) {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL("https://u.y.qq.com/cgi-bin/musicu.fcg").openConnection();
            con.setRequestMethod("POST");
            con.setDoOutput(true);
            con.setConnectTimeout(10000);
            con.setReadTimeout(12000);
            con.setRequestProperty("Content-Type", "application/json");
            con.setRequestProperty("Referer", "https://y.qq.com/");
            con.setRequestProperty("User-Agent", API_UA);
            String cookieHeader = isLoggedIn() ? cookieHeader() : "uin=0; qqmusic_fromtag=66";
            con.setRequestProperty("Cookie", cookieHeader);
            try (OutputStream out = con.getOutputStream()) {
                out.write(payload.toString().getBytes(StandardCharsets.UTF_8));
            }
            if (con.getResponseCode() == 200) {
                return new JSONObject(readStream(con.getInputStream()));
            }
        } catch (Exception ignored) {
        } finally {
            if (con != null) con.disconnect();
        }
        return null;
    }

    private static JSONObject normalizeQQSong(JSONObject s, int fallbackIndex) throws JSONException {
        String mid = s.optString("mid", s.optString("songmid", "")).trim();
        JSONObject fileObj = s.optJSONObject("file");
        String mediaMid = fileObj != null ? fileObj.optString("media_mid", "") : "";
        if (mediaMid.isEmpty()) mediaMid = s.optString("strMediaMid", mid);
        if (mediaMid.isEmpty()) mediaMid = mid;
        long id = s.optLong("id", s.optLong("songid", 0L));
        if (id <= 0) id = Math.abs((long) mid.hashCode()) + 1_000_000_000L;
        String name = s.optString("name", s.optString("songname", "未知歌曲"));
        JSONArray singers = s.optJSONArray("singer");
        JSONArray ar = new JSONArray();
        if (singers != null) {
            for (int j = 0; j < singers.length(); j++) {
                JSONObject sg = singers.optJSONObject(j);
                if (sg == null) continue;
                ar.put(new JSONObject()
                    .put("id", sg.optLong("id", 0))
                    .put("mid", sg.optString("mid", ""))
                    .put("name", sg.optString("name", "")));
            }
        }
        JSONObject album = s.optJSONObject("album");
        String albumName = album != null ? album.optString("name", "") : s.optString("albumname", "");
        String albumMid = album != null ? album.optString("mid", "") : s.optString("albummid", "");
        long albumId = album != null ? album.optLong("id", 0) : s.optLong("albumid", 0);
        String cover = albumMid.isEmpty() ? "" : ("https://y.gtimg.cn/music/photo_new/T002R300x300M000" + albumMid + ".jpg");
        long dt = s.optLong("interval", 0) * 1000L;
        return new JSONObject()
            .put("id", id)
            .put("mid", mid)
            .put("mediaMid", mediaMid)
            .put("name", name)
            .put("ar", ar)
            .put("al", new JSONObject().put("id", albumId).put("mid", albumMid).put("name", albumName).put("picUrl", cover))
            .put("dt", dt)
            .put("platform", "qq");
    }

    private static int categoryIdFor(String name) {
        if (name == null) return 10000000;
        switch (name) {
            case "华语": return 165;
            case "流行": return 6;
            case "摇滚": return 11;
            case "民谣": return 28;
            case "电子": return 24;
            case "轻音乐": return 15;
            case "影视原声": return 133;
            case "ACG": return 39;
            case "欧美": return 167;
            case "日语": return 169;
            case "韩语": return 168;
            case "说唱": return 18;
            case "古风": return 194;
            case "爵士": return 12;
            case "古典": return 13;
            case "R&B": return 8;
            default: return 10000000;
        }
    }

    private JSONArray fetchDissByTag(int categoryId, int sortId, int sin, int ein) throws JSONException {
        String cookieHeader = isLoggedIn() ? cookieHeader() : "uin=0; qqmusic_fromtag=66";
        String url = "https://c.y.qq.com/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg?picmid=1&rnd="
            + Math.random() + "&g_tk=5381&loginUin=0&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
            + "&categoryId=" + categoryId + "&sortId=" + sortId + "&sin=" + sin + "&ein=" + ein;
        JSONObject res = httpGetJson(url, cookieHeader, "https://y.qq.com/");
        JSONObject data = res != null ? res.optJSONObject("data") : null;
        JSONArray list = data != null ? data.optJSONArray("list") : null;
        JSONArray out = new JSONArray();
        if (list != null) {
            for (int i = 0; i < list.length(); i++) {
                JSONObject item = list.optJSONObject(i);
                if (item == null) continue;
                String id = item.optString("dissid", "").trim();
                if (id.isEmpty()) continue;
                out.put(new JSONObject()
                    .put("id", id)
                    .put("name", unescapeHtml(item.optString("dissname", "QQ 音乐歌单")))
                    .put("coverImgUrl", httpsUrl(item.optString("imgurl", "")))
                    .put("playCount", item.optLong("listennum", 0))
                    .put("platform", "qq"));
            }
        }
        return out;
    }

    private JSONArray fetchTopLists() throws JSONException {
        String cookieHeader = isLoggedIn() ? cookieHeader() : "uin=0; qqmusic_fromtag=66";
        JSONObject res = httpGetJson("https://c.y.qq.com/v8/fcg-bin/fcg_myqq_toplist.fcg?format=json", cookieHeader, "https://y.qq.com/");
        JSONObject data = res != null ? res.optJSONObject("data") : null;
        JSONArray list = data != null ? data.optJSONArray("topList") : null;
        JSONArray out = new JSONArray();
        if (list != null) {
            for (int i = 0; i < list.length(); i++) {
                JSONObject item = list.optJSONObject(i);
                if (item == null) continue;
                int id = item.optInt("id", 0);
                if (id <= 0) continue;
                out.put(new JSONObject()
                    .put("id", id)
                    .put("name", item.optString("topTitle", "QQ 音乐榜单"))
                    .put("coverImgUrl", httpsUrl(item.optString("picUrl", "")))
                    .put("playCount", item.optLong("listenCount", 0))
                    .put("isToplist", true)
                    .put("platform", "qq"));
            }
        }
        return out;
    }

    JSONObject fetchHome() throws Exception {
        JSONArray playlists = fetchDissByTag(10000000, 5, 0, 15);
        JSONArray charts = fetchTopLists();
        JSONArray newSongs = new JSONArray();
        JSONArray newAlbums = new JSONArray();
        JSONArray topArtists = new JSONArray();

        JSONObject payload = new JSONObject()
            .put("comm", new JSONObject().put("ct", 24))
            .put("new_song", new JSONObject()
                .put("module", "newsong.NewSongServer")
                .put("method", "get_new_song_info")
                .put("param", new JSONObject().put("type", 5)))
            .put("new_album", new JSONObject()
                .put("module", "newalbum.NewAlbumServer")
                .put("method", "get_new_album_info")
                .put("param", new JSONObject().put("area", 1).put("sin", 0).put("num", 16)))
            .put("singers", new JSONObject()
                .put("module", "music.musichallSinger.SingerList")
                .put("method", "GetSingerListIndex")
                .put("param", new JSONObject().put("area", -100).put("sex", -100).put("genre", -100).put("index", -100).put("sin", 0).put("cur_page", 1)));
        JSONObject mu = postMusicu(payload);
        if (mu != null) {
            JSONObject ns = mu.optJSONObject("new_song");
            JSONArray nsList = ns != null && ns.optJSONObject("data") != null ? ns.optJSONObject("data").optJSONArray("songlist") : null;
            if (nsList != null) {
                for (int i = 0; i < Math.min(24, nsList.length()); i++) {
                    JSONObject s = nsList.optJSONObject(i);
                    if (s != null) newSongs.put(normalizeQQSong(s, i));
                }
            }
            JSONObject na = mu.optJSONObject("new_album");
            JSONArray naList = na != null && na.optJSONObject("data") != null ? na.optJSONObject("data").optJSONArray("albums") : null;
            if (naList != null) {
                for (int i = 0; i < naList.length(); i++) {
                    JSONObject a = naList.optJSONObject(i);
                    if (a == null) continue;
                    String mid = a.optString("mid", "").trim();
                    if (mid.isEmpty()) continue;
                    JSONArray singers = a.optJSONArray("singers");
                    String artistName = singers != null && singers.length() > 0 ? singers.optJSONObject(0).optString("name", "") : "";
                    newAlbums.put(new JSONObject()
                        .put("id", mid)
                        .put("mid", mid)
                        .put("name", a.optString("name", "未知专辑"))
                        .put("picUrl", "https://y.gtimg.cn/music/photo_new/T002R300x300M000" + mid + ".jpg")
                        .put("artist", new JSONObject().put("name", artistName))
                        .put("platform", "qq"));
                }
            }
            JSONObject sg = mu.optJSONObject("singers");
            JSONArray sgList = sg != null && sg.optJSONObject("data") != null ? sg.optJSONObject("data").optJSONArray("singerlist") : null;
            if (sgList != null) {
                for (int i = 0; i < Math.min(12, sgList.length()); i++) {
                    JSONObject item = sgList.optJSONObject(i);
                    if (item == null) continue;
                    String smid = item.optString("singer_mid", "").trim();
                    if (smid.isEmpty()) continue;
                    topArtists.put(new JSONObject()
                        .put("id", smid)
                        .put("mid", smid)
                        .put("name", item.optString("singer_name", "未知歌手"))
                        .put("picUrl", httpsUrl(item.optString("singer_pic", "https://y.gtimg.cn/music/photo_new/T001R300x300M000" + smid + ".jpg")))
                        .put("platform", "qq"));
                }
            }
        }
        return new JSONObject()
            .put("playlists", playlists)
            .put("charts", charts)
            .put("newSongs", newSongs)
            .put("newAlbums", newAlbums)
            .put("topArtists", topArtists);
    }

    JSONObject fetchExplore(String category, int offset) throws Exception {
        if ("排行榜".equals(category)) {
            return new JSONObject().put("playlists", fetchTopLists()).put("more", false);
        }
        int catId = categoryIdFor(category);
        int sortId = "精品歌单".equals(category) ? 2 : 5;
        int pageSize = 30;
        JSONArray list = fetchDissByTag(catId, sortId, offset, offset + pageSize - 1);
        return new JSONObject().put("playlists", list).put("more", list.length() >= pageSize);
    }

    JSONObject fetchToplistDetail(int topId) throws Exception {
        String cookieHeader = isLoggedIn() ? cookieHeader() : "uin=0; qqmusic_fromtag=66";
        String url = "https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg?format=json&page=detail&type=top&topid="
            + topId + "&song_begin=0&song_num=100";
        JSONObject res = httpGetJson(url, cookieHeader, "https://y.qq.com/");
        if (res == null) throw new IOException("QQ 音乐榜单加载失败");
        JSONObject info = res.optJSONObject("topinfo");
        JSONArray songlist = res.optJSONArray("songlist");
        JSONArray tracks = new JSONArray();
        if (songlist != null) {
            for (int i = 0; i < songlist.length(); i++) {
                JSONObject item = songlist.optJSONObject(i);
                JSONObject d = item != null ? item.optJSONObject("data") : null;
                if (d != null) tracks.put(normalizeQQSong(d, i));
            }
        }
        JSONObject playlist = new JSONObject()
            .put("id", String.valueOf(topId))
            .put("name", info != null ? info.optString("ListName", "QQ 音乐榜单") : "QQ 音乐榜单")
            .put("coverImgUrl", info != null ? httpsUrl(info.optString("pic_v12", info.optString("pic_album", ""))) : "")
            .put("description", info != null ? unescapeHtml(info.optString("info", "")) : "")
            .put("trackCount", tracks.length())
            .put("playCount", info != null ? info.optLong("listennum", 0L) : 0L)
            .put("creator", new JSONObject().put("nickname", "QQ 音乐巅峰榜"))
            .put("tracks", tracks)
            .put("isToplist", true)
            .put("platform", "qq");
        return new JSONObject().put("playlist", playlist);
    }

    JSONObject fetchListeningRank(boolean week) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.musicasset.PlayRecentlyRead")
                .put("method", "GetPlayRecentlyInfo")
                .put("param", new JSONObject()
                    .put("requestCnt", 500)
                    .put("type", 2)
                    .put("updateTime", 0)
                    .put("lastTime", 0)));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        JSONObject data = req0 != null ? req0.optJSONObject("data") : null;
        JSONArray list = data != null ? data.optJSONArray("songList") : null;
        if (list == null && data != null) list = data.optJSONArray("songlist");
        if (list == null && data != null) list = data.optJSONArray("list");
        long weekCutoff = System.currentTimeMillis() - 7L * 24L * 60L * 60L * 1000L;
        JSONArray out = new JSONArray();
        if (list != null) {
            for (int i = 0; i < list.length(); i++) {
                JSONObject item = list.optJSONObject(i);
                if (item == null) continue;
                JSONObject rawTrack = item.optJSONObject("track");
                if (rawTrack == null) rawTrack = item.optJSONObject("songInfo");
                if (rawTrack == null) rawTrack = item.optJSONObject("song");
                if (rawTrack == null) rawTrack = item;
                JSONObject song = normalizeQQSong(rawTrack, i);
                if (song == null || song.optString("mid", "").isEmpty()) continue;
                long rawLast = item.optLong("lastTime", item.optLong("playTime", 0L));
                long lastMs = rawLast > 10_000_000_000L ? rawLast : rawLast * 1000L;
                int cnt = Math.max(1, item.optInt("listenCnt", item.optInt("playCnt", item.optInt("count", 1))));
                if (week && lastMs > 0 && lastMs < weekCutoff) continue;
                out.put(new JSONObject()
                    .put("song", song)
                    .put("playCount", cnt)
                    .put("lastTime", lastMs));
            }
        }
        return new JSONObject().put("data", out);
    }

    JSONObject fetchFM() throws Exception {
        int[] topIds = {26, 27, 4, 62};
        int pick = topIds[new java.security.SecureRandom().nextInt(topIds.length)];
        JSONObject detail = fetchToplistDetail(pick);
        JSONArray tracks = detail.getJSONObject("playlist").getJSONArray("tracks");
        List<JSONObject> list = new ArrayList<>();
        for (int i = 0; i < tracks.length(); i++) list.add(tracks.getJSONObject(i));
        Collections.shuffle(list);
        JSONArray out = new JSONArray();
        for (int i = 0; i < Math.min(20, list.size()); i++) out.put(list.get(i));
        return new JSONObject().put("data", out);
    }

    JSONObject search(String query, int antunesType, int limit) throws Exception {
        int searchType = antunesType == 10 ? 2 : antunesType == 1000 ? 3 : antunesType == 100 ? 1 : 0;
        JSONObject payload = new JSONObject()
            .put("comm", new JSONObject().put("ct", 19).put("cv", 1859).put("uin", 0))
            .put("req", new JSONObject()
                .put("module", "music.search.SearchCgiService")
                .put("method", "DoSearchForQQMusicDesktop")
                .put("param", new JSONObject()
                    .put("query", query)
                    .put("search_type", searchType)
                    .put("num_per_page", Math.min(Math.max(limit, 10), 50))
                    .put("page_num", 1)
                    .put("grp", 1)
                    .put("remoteplace", "txt.newclient.top")));
        JSONObject res = postMusicu(payload);
        JSONObject body = res != null && res.optJSONObject("req") != null && res.optJSONObject("req").optJSONObject("data") != null
            ? res.optJSONObject("req").optJSONObject("data").optJSONObject("body") : null;
        JSONObject result = new JSONObject();

        if (antunesType == 1) {
            JSONArray songs = new JSONArray();
            JSONArray raw = body != null && body.optJSONObject("song") != null ? body.optJSONObject("song").optJSONArray("list") : null;
            if (raw != null) {
                for (int i = 0; i < raw.length(); i++) {
                    JSONObject s = raw.optJSONObject(i);
                    if (s != null) songs.put(normalizeQQSong(s, i));
                }
            }
            result.put("songs", songs);
        } else if (antunesType == 10) {
            JSONArray albums = new JSONArray();
            JSONArray raw = body != null && body.optJSONObject("album") != null ? body.optJSONObject("album").optJSONArray("list") : null;
            if (raw != null) {
                for (int i = 0; i < raw.length(); i++) {
                    JSONObject a = raw.optJSONObject(i);
                    if (a == null) continue;
                    String mid = a.optString("albumMID", a.optString("mid", "")).trim();
                    if (mid.isEmpty()) continue;
                    albums.put(new JSONObject()
                        .put("id", mid)
                        .put("mid", mid)
                        .put("name", a.optString("albumName", a.optString("name", "未知专辑")))
                        .put("picUrl", httpsUrl(a.optString("albumPic", "https://y.gtimg.cn/music/photo_new/T002R300x300M000" + mid + ".jpg")))
                        .put("artist", new JSONObject().put("name", a.optString("singerName", "")))
                        .put("platform", "qq"));
                }
            }
            result.put("albums", albums);
        } else if (antunesType == 1000) {
            JSONArray playlists = new JSONArray();
            JSONArray raw = body != null && body.optJSONObject("songlist") != null ? body.optJSONObject("songlist").optJSONArray("list") : null;
            if (raw != null) {
                for (int i = 0; i < raw.length(); i++) {
                    JSONObject p = raw.optJSONObject(i);
                    if (p == null) continue;
                    String id = p.optString("dissid", "").trim();
                    if (id.isEmpty()) continue;
                    playlists.put(new JSONObject()
                        .put("id", id)
                        .put("name", unescapeHtml(p.optString("dissname", "QQ 音乐歌单")))
                        .put("coverImgUrl", httpsUrl(p.optString("imgurl", "")))
                        .put("playCount", p.optLong("listennum", 0L))
                        .put("platform", "qq"));
                }
            }
            result.put("playlists", playlists);
        } else if (antunesType == 100) {
            JSONArray artists = new JSONArray();
            JSONArray raw = body != null && body.optJSONObject("singer") != null ? body.optJSONObject("singer").optJSONArray("list") : null;
            if (raw != null) {
                for (int i = 0; i < raw.length(); i++) {
                    JSONObject s = raw.optJSONObject(i);
                    if (s == null) continue;
                    String mid = s.optString("singerMID", s.optString("mid", "")).trim();
                    if (mid.isEmpty()) continue;
                    artists.put(new JSONObject()
                        .put("id", mid)
                        .put("mid", mid)
                        .put("name", s.optString("singerName", s.optString("name", "未知歌手")))
                        .put("picUrl", httpsUrl(s.optString("singerPic", "https://y.gtimg.cn/music/photo_new/T001R300x300M000" + mid + ".jpg")))
                        .put("platform", "qq"));
                }
            }
            result.put("artists", artists);
        }
        return new JSONObject().put("result", result);
    }

    JSONObject fetchAlbumDetail(String albumMid) throws Exception {
        String cookieHeader = isLoggedIn() ? cookieHeader() : "uin=0; qqmusic_fromtag=66";
        String url = "https://c.y.qq.com/v8/fcg-bin/fcg_v8_album_info_cp.fcg?albummid="
            + java.net.URLEncoder.encode(albumMid, "UTF-8") + "&format=json";
        JSONObject res = httpGetJson(url, cookieHeader, "https://y.qq.com/");
        JSONObject data = res != null ? res.optJSONObject("data") : null;
        if (data == null) throw new IOException("QQ 音乐专辑加载失败");
        JSONArray list = data.optJSONArray("list");
        JSONArray songs = new JSONArray();
        if (list != null) {
            for (int i = 0; i < list.length(); i++) {
                JSONObject s = list.optJSONObject(i);
                if (s != null) songs.put(normalizeQQSong(s, i));
            }
        }
        JSONObject album = new JSONObject()
            .put("id", albumMid)
            .put("mid", albumMid)
            .put("name", data.optString("name", "未知专辑"))
            .put("picUrl", "https://y.gtimg.cn/music/photo_new/T002R300x300M000" + albumMid + ".jpg")
            .put("description", data.optString("desc", ""))
            .put("artist", new JSONObject().put("name", data.optString("singername", "")))
            .put("platform", "qq");
        return new JSONObject().put("album", album).put("songs", songs);
    }

    JSONObject fetchArtistDetail(String singerMid) throws Exception {
        String smid = singerMid == null ? "" : singerMid.trim();
        if (smid.isEmpty()) throw new IOException("缺少 QQ 音乐歌手标识");
        JSONObject payload = new JSONObject()
            .put("comm", new JSONObject().put("ct", 24).put("cv", 0))
            .put("songs", new JSONObject()
                .put("module", "musichall.song_list_server")
                .put("method", "GetSingerSongList")
                .put("param", new JSONObject()
                    .put("singerMid", smid)
                    .put("order", 1)
                    .put("number", 60)
                    .put("begin", 0)))
            .put("albums", new JSONObject()
                .put("module", "music.musichallAlbum.AlbumListServer")
                .put("method", "GetAlbumList")
                .put("param", new JSONObject()
                    .put("singerMid", smid)
                    .put("order", 0)
                    .put("number", 40)
                    .put("begin", 0)));
        JSONObject mu = postMusicu(payload);
        JSONObject sReq = mu != null ? mu.optJSONObject("songs") : null;
        JSONObject sData = sReq != null ? sReq.optJSONObject("data") : null;
        JSONArray sList = sData != null ? sData.optJSONArray("songList") : null;
        if (sList == null || sList.length() == 0) {
            throw new IOException("QQ 音乐歌手加载失败");
        }
        String singerName = "";
        JSONArray hotSongs = new JSONArray();
        for (int i = 0; i < sList.length(); i++) {
            JSONObject item = sList.optJSONObject(i);
            JSONObject info = item != null ? item.optJSONObject("songInfo") : null;
            if (info == null) continue;
            if (singerName.isEmpty()) {
                JSONArray sgs = info.optJSONArray("singer");
                if (sgs != null) {
                    for (int j = 0; j < sgs.length(); j++) {
                        JSONObject sg = sgs.optJSONObject(j);
                        if (sg != null && smid.equals(sg.optString("mid", ""))) {
                            singerName = sg.optString("name", "");
                            break;
                        }
                    }
                    if (singerName.isEmpty() && sgs.length() > 0 && sgs.optJSONObject(0) != null) {
                        singerName = sgs.optJSONObject(0).optString("name", "");
                    }
                }
            }
            hotSongs.put(normalizeQQSong(info, i));
        }
        if (singerName.isEmpty()) singerName = "未知歌手";
        JSONObject artist = new JSONObject()
            .put("id", smid)
            .put("mid", smid)
            .put("name", singerName)
            .put("picUrl", "https://y.gtimg.cn/music/photo_new/T001R300x300M000" + smid + ".jpg")
            .put("platform", "qq");
        JSONArray albums = new JSONArray();
        JSONObject aReq = mu != null ? mu.optJSONObject("albums") : null;
        JSONObject aData = aReq != null ? aReq.optJSONObject("data") : null;
        JSONArray aList = aData != null ? aData.optJSONArray("albumList") : null;
        if (aList != null) {
            for (int i = 0; i < aList.length(); i++) {
                JSONObject a = aList.optJSONObject(i);
                if (a == null) continue;
                String amid = a.optString("albumMid", a.optString("mid", "")).trim();
                if (amid.isEmpty()) continue;
                albums.put(new JSONObject()
                    .put("id", amid)
                    .put("mid", amid)
                    .put("name", a.optString("albumName", a.optString("name", "未知专辑")))
                    .put("picUrl", "https://y.gtimg.cn/music/photo_new/T002R300x300M000" + amid + ".jpg")
                    .put("artist", new JSONObject().put("name", singerName))
                    .put("platform", "qq"));
            }
        }
        return new JSONObject().put("artist", artist).put("hotSongs", hotSongs).put("hotAlbums", albums);
    }

    JSONObject fetchComments(long songId) throws Exception {
        return fetchComments(songId, 0);
    }

    JSONObject fetchComments(long songId, int pageNum) throws Exception {
        String cookieHeader = isLoggedIn() ? cookieHeader() : "uin=0; qqmusic_fromtag=66";
        int page = Math.max(0, pageNum);
        int pageSize = 30;
        String url = "https://c.y.qq.com/base/fcgi-bin/fcg_global_comment_h5.fcg?format=json&cid=205360772&reqtype=2&biztype=1&topid="
            + songId + "&cmd=8&needmusiccrit=0&pagenum=" + page + "&pagesize=" + pageSize;
        JSONObject res = httpGetJson(url, cookieHeader, "https://y.qq.com/");
        if (res == null) throw new IOException("QQ 音乐评论加载失败");
        JSONObject hotObj = res.optJSONObject("hot_comment");
        JSONObject comObj = res.optJSONObject("comment");
        JSONArray hot = page == 0 ? normalizeCommentList(hotObj != null ? hotObj.optJSONArray("commentlist") : null) : new JSONArray();
        JSONArray comments = normalizeCommentList(comObj != null ? comObj.optJSONArray("commentlist") : null);
        long total = comObj != null ? comObj.optLong("commenttotal", comments.length()) : comments.length();
        boolean more = comments.length() > 0 && (long) (page + 1) * pageSize < total;
        return new JSONObject()
            .put("total", total)
            .put("more", more)
            .put("hotComments", hot)
            .put("comments", comments);
    }

    private static JSONArray normalizeCommentList(JSONArray list) throws JSONException {
        JSONArray out = new JSONArray();
        if (list == null) return out;
        for (int i = 0; i < list.length(); i++) {
            JSONObject c = list.optJSONObject(i);
            if (c == null) continue;
            String content = unescapeHtml(c.optString("rootcommentcontent", "")).replaceAll("\\[em\\]e\\d+\\[/em\\]", "").trim();
            if (content.isEmpty()) continue;
            long sec = c.optLong("time", 0L);
            out.put(new JSONObject()
                .put("commentId", c.optString("commentid", String.valueOf(i)))
                .put("content", content)
                .put("time", sec > 10_000_000_000L ? sec : sec * 1000L)
                .put("likedCount", c.optLong("praisenum", 0L))
                .put("liked", c.optInt("ispraise", 0) == 1)
                .put("user", new JSONObject()
                    .put("nickname", c.optString("nick", "QQ音乐用户"))
                    .put("avatarUrl", httpsUrl(c.optString("avatarurl", "")))));
        }
        return out;
    }

    private JSONObject buildAndroidComm() throws JSONException {
        String uin = "";
        String authst = "";
        synchronized (this) {
            if (isLoggedIn()) {
                uin = activeUin;
                JSONObject rec = findRecord(activeUin);
                JSONObject ck = rec != null ? rec.optJSONObject("cookies") : null;
                if (ck != null) {
                    for (String k : new String[]{"qm_keyst", "qqmusic_key", "musickey", "music_key", "p_skey", "skey"}) {
                        String v = ck.optString(k, "").trim();
                        if (!v.isEmpty()) { authst = v; break; }
                    }
                }
            }
        }
        JSONObject comm = new JSONObject()
            .put("ct", 11)
            .put("cv", 13020508)
            .put("tmeAppID", "qqmusic")
            .put("format", "json")
            .put("inCharset", "utf-8")
            .put("outCharset", "utf-8")
            .put("uin", uin.isEmpty() ? "0" : uin);
        if (!authst.isEmpty()) comm.put("authst", authst);
        return comm;
    }

    private static String extractQQMessageText(JSONObject msg) {
        if (msg == null) return "";
        JSONObject meta = msg.optJSONObject("meta_data");
        if (meta != null) {
            String content = meta.optString("content", "").trim();
            if (!content.isEmpty()) return content;
            String title = meta.optString("title", "").trim();
            if (!title.isEmpty()) return title;
        }
        String tips = msg.optString("tips", "").trim();
        if (!tips.isEmpty()) return tips;
        int type = msg.optInt("msg_type", 0);
        if (type == 2) return "[图片]";
        if (type == 3) return "[语音]";
        if (type == 5 || type == 6) return "[视频]";
        return "[消息]";
    }

    JSONObject fetchPrivateSessions(int size) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        JSONObject param = new JSONObject()
            .put("last_id", "")
            .put("order", 1)
            .put("size", Math.max(1, Math.min(size, 50)))
            .put("last_time", 0)
            .put("from", 0)
            .put("FansFlag", 1);
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.privateMsg.PrivateMsgRead")
                .put("method", "GetSessionList")
                .put("param", param));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        if (req0 == null) throw new IOException("QQ 音乐私信加载失败");
        int code = req0.optInt("code", -1);
        JSONObject data = req0.optJSONObject("data");
        if (code != 0 || data == null) {
            throw new IOException("QQ 音乐私信接口返回错误 (" + code + ")");
        }
        JSONArray sessions = data.optJSONArray("sessions");
        JSONArray out = new JSONArray();
        int totalUnread = data.optInt("new_msg_cnt", 0);
        if (sessions != null) {
            for (int i = 0; i < sessions.length(); i++) {
                JSONObject s = sessions.optJSONObject(i);
                if (s == null) continue;
                JSONObject user = s.optJSONObject("user");
                JSONObject newMsg = s.optJSONObject("new_msg");
                String sessionId = s.optString("session_id", "").trim();
                String peerUin = user != null ? user.optString("uin", "").trim() : "";
                if (peerUin.isEmpty() && user != null) peerUin = user.optString("encrypt_uin", "").trim();
                String nick = user != null ? user.optString("nick", "").trim() : "";
                if (nick.isEmpty()) nick = "QQ音乐用户";
                String avatar = user != null ? httpsUrl(user.optString("avatar", "")) : "";
                int unread = s.optInt("new_msg_cnt", 0);
                if (unread > 0 && totalUnread == 0) totalUnread += unread;
                long sortTime = s.optLong("sort_time", newMsg != null ? newMsg.optLong("time", 0L) : 0L);
                out.put(new JSONObject()
                    .put("sessionId", sessionId)
                    .put("userId", peerUin)
                    .put("nickname", nick)
                    .put("avatarUrl", avatar)
                    .put("lastMsg", extractQQMessageText(newMsg))
                    .put("lastTime", sortTime > 10_000_000_000L ? sortTime : sortTime * 1000L)
                    .put("unread", unread));
            }
        }
        return new JSONObject()
            .put("sessions", out)
            .put("unreadCount", totalUnread);
    }

    JSONObject fetchPrivateMessages(String sessionId, String userId, int size) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        JSONObject param = new JSONObject()
            .put("order", 1)
            .put("size", Math.max(1, Math.min(size, 50)))
            .put("flag", 0);
        if (sessionId != null && !sessionId.isEmpty()) param.put("session_id", sessionId);
        if (userId != null && !userId.isEmpty()) param.put("user_id", userId);
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.privateMsg.PrivateMsgRead")
                .put("method", "GetMessage")
                .put("param", param));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        if (req0 == null) throw new IOException("QQ 音乐聊天记录加载失败");
        int code = req0.optInt("code", -1);
        JSONObject data = req0.optJSONObject("data");
        if (code != 0 || data == null) {
            throw new IOException("QQ 音乐聊天记录接口返回错误 (" + code + ")");
        }
        String myUin;
        synchronized (this) { myUin = activeUin; }
        JSONArray msgs = data.optJSONArray("messages");
        JSONArray out = new JSONArray();
        if (msgs != null) {
            for (int i = 0; i < msgs.length(); i++) {
                JSONObject m = msgs.optJSONObject(i);
                if (m == null) continue;
                JSONObject from = m.optJSONObject("from_user");
                String fromUin = from != null ? from.optString("uin", "").trim() : "";
                long t = m.optLong("time", m.optLong("sort_time", 0L));
                out.put(new JSONObject()
                    .put("id", m.optString("id", String.valueOf(i)))
                    .put("fromUin", fromUin)
                    .put("isSelf", !myUin.isEmpty() && myUin.equals(fromUin))
                    .put("text", extractQQMessageText(m))
                    .put("time", t > 10_000_000_000L ? t : t * 1000L)
                    .put("sequence", m.optLong("sequence", 0L)));
            }
        }
        return new JSONObject().put("messages", out);
    }

    JSONObject sendPrivateMessage(String sessionId, String userId, String text) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        if (text == null || text.trim().isEmpty()) throw new IOException("消息内容不能为空");
        JSONObject param = new JSONObject()
            .put("last_msg_seq", 0)
            .put("user_id", userId == null ? "" : userId)
            .put("entrance", 0)
            .put("client_key", java.util.UUID.randomUUID().toString())
            .put("msg_type", 1)
            .put("meta_data", new JSONObject().put("content", text.trim()))
            .put("user_input", text.trim())
            .put("super_msg_flag", 0);
        if (sessionId != null && !sessionId.isEmpty()) param.put("session_id", sessionId);
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.privateMsg.PrivateMsgWrite")
                .put("method", "SendMessageAsync")
                .put("param", param));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        if (req0 == null || req0.optInt("code", -1) != 0) {
            int code = req0 != null ? req0.optInt("code", -1) : -1;
            throw new IOException("QQ 音乐私信发送失败 (" + code + ")");
        }
        return new JSONObject().put("ok", true);
    }

    JSONObject createPlaylist(String name) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        String trimmed = name == null ? "" : name.trim();
        if (trimmed.isEmpty()) throw new IOException("请输入歌单名称");
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.musicasset.PlaylistBaseWrite")
                .put("method", "AddPlaylist")
                .put("param", new JSONObject().put("dirName", trimmed)));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        JSONObject data = req0 != null ? req0.optJSONObject("data") : null;
        if (req0 == null || req0.optInt("code", -1) != 0 || data == null) {
            throw new IOException("QQ 音乐创建歌单失败");
        }
        int dirid = data.optInt("dirId", 0);
        long tid = data.optLong("tid", 0L);
        return new JSONObject()
            .put("id", tid > 0 ? String.valueOf(tid) : String.valueOf(dirid))
            .put("dirid", dirid)
            .put("name", trimmed);
    }

    JSONObject deletePlaylist(int dirid) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        if (dirid <= 0 || dirid == 201) throw new IOException("无法删除该歌单");
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.musicasset.PlaylistBaseWrite")
                .put("method", "DelPlaylist")
                .put("param", new JSONObject().put("dirId", dirid)));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        if (req0 == null || req0.optInt("code", -1) != 0) {
            throw new IOException("QQ 音乐删除歌单失败");
        }
        return new JSONObject().put("ok", true);
    }

    private String customCoverDataUrl(String playlistId) {
        if (playlistId == null || playlistId.trim().isEmpty()) return "";
        try {
            File f = new File(new File(appContext.getFilesDir(), "qq_covers"), playlistId.trim() + ".jpg");
            if (!f.isFile() || f.length() <= 0 || f.length() > 2 * 1024 * 1024) return "";
            byte[] bytes = java.nio.file.Files.readAllBytes(f.toPath());
            return "data:image/jpeg;base64," + Base64.encodeToString(bytes, Base64.NO_WRAP);
        } catch (Exception ignored) {
            return "";
        }
    }

    private String resolvePlaylistCover(String playlistId, String remoteUrl) {
        String custom = customCoverDataUrl(playlistId);
        return !custom.isEmpty() ? custom : httpsUrl(remoteUrl);
    }

    JSONObject updatePlaylistInfo(int dirid, String name, String desc) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        if (dirid <= 0) throw new IOException("歌单标识无效");
        JSONObject param = new JSONObject()
            .put("dirId", dirid)
            .put("dirDesc", desc == null ? "" : desc)
            .put("desc", desc == null ? "" : desc)
            .put("mask", 95);
        if (name != null && !name.trim().isEmpty()) param.put("dirName", name.trim());
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.musicasset.PlaylistBaseWrite")
                .put("method", "EditPlaylist")
                .put("param", param));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        if (req0 == null || req0.optInt("code", -1) != 0) {
            // Fallback to ModPlaylist
            payload.getJSONObject("req_0").put("method", "ModPlaylist");
            res = postMusicu(payload);
            req0 = res != null ? res.optJSONObject("req_0") : null;
            if (req0 == null || req0.optInt("code", -1) != 0) {
                throw new IOException("QQ 音乐保存歌单信息失败");
            }
        }
        return new JSONObject().put("ok", true);
    }

    String updatePlaylistCover(String playlistId, int dirid, String jpegBase64) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        if (playlistId == null || playlistId.trim().isEmpty() || jpegBase64 == null || jpegBase64.isEmpty()) {
            throw new IOException("封面数据无效");
        }
        byte[] bytes = Base64.decode(jpegBase64, Base64.DEFAULT);
        if (bytes.length < 100 || bytes.length > 2 * 1024 * 1024) throw new IOException("图片尺寸无效");
        File dir = new File(appContext.getFilesDir(), "qq_covers");
        if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("封面缓存目录创建失败");
        File target = new File(dir, playlistId.trim() + ".jpg");
        try (java.io.FileOutputStream out = new java.io.FileOutputStream(target)) {
            out.write(bytes);
            out.getFD().sync();
        }
        return "data:image/jpeg;base64," + Base64.encodeToString(bytes, Base64.NO_WRAP);
    }

    JSONObject modifyPlaylistSongs(int dirid, long tid, JSONArray songIds, boolean add) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        if (dirid <= 0 || songIds == null || songIds.length() == 0) throw new IOException("歌单或歌曲无效");
        JSONArray vSongInfo = new JSONArray();
        for (int i = 0; i < songIds.length(); i++) {
            long sid = songIds.optLong(i, 0L);
            if (sid > 0) vSongInfo.put(new JSONObject().put("songId", sid).put("songType", 0));
        }
        if (vSongInfo.length() == 0) throw new IOException("没有有效的歌曲 ID");
        JSONObject param = new JSONObject()
            .put("dirId", dirid)
            .put("tid", tid)
            .put("bFmtUtf8", true)
            .put("v_songInfo", vSongInfo);
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.musicasset.PlaylistDetailWrite")
                .put("method", add ? "AddSonglist" : "DelSonglist")
                .put("param", param));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        JSONObject data = req0 != null ? req0.optJSONObject("data") : null;
        if (req0 == null || req0.optInt("code", -1) != 0 || (data != null && data.optInt("retCode", 0) != 0)) {
            throw new IOException(add ? "添加到 QQ 音乐歌单失败" : "从 QQ 音乐歌单移除失败");
        }
        return new JSONObject().put("ok", true);
    }

    JSONObject subscribePlaylist(String dissid, boolean subscribe) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        long tid;
        try { tid = Long.parseLong(dissid.trim()); } catch (Exception e) { throw new IOException("歌单编号无效"); }
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.musicasset.PlaylistFavWrite")
                .put("method", subscribe ? "FavPlaylist" : "CancelFavPlaylist")
                .put("param", new JSONObject().put("v_tid", new JSONArray().put(tid))));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        if (req0 == null || req0.optInt("code", -1) != 0) {
            throw new IOException(subscribe ? "收藏歌单失败" : "取消收藏失败");
        }
        return new JSONObject().put("ok", true);
    }

    JSONObject fetchCollections() throws Exception {
        String currentUin;
        JSONObject currentCookies;
        synchronized (this) {
            if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
            currentUin = activeUin;
            currentCookies = findRecord(activeUin).getJSONObject("cookies");
        }
        String cookieHeader = buildCookieHeader(currentCookies);
        int gtk = calcGtk(currentCookies);
        JSONArray albums = new JSONArray();
        JSONArray artists = new JSONArray();
        if (currentUin.matches("[0-9]+")) {
            // Collected albums (reqtype=2 or 1)
            String albUrl = "https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg?ct=20&cid=205360956&userid="
                + currentUin + "&reqtype=2&sin=0&ein=80&g_tk=" + gtk + "&loginUin=" + currentUin
                + "&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0";
            JSONObject albRes = httpGetJson(albUrl, cookieHeader, "https://y.qq.com/portal/profile.html");
            JSONObject aData = albRes != null ? albRes.optJSONObject("data") : null;
            JSONArray aList = aData != null ? aData.optJSONArray("albumlist") : null;
            if (aList != null) {
                for (int i = 0; i < aList.length(); i++) {
                    JSONObject a = aList.optJSONObject(i);
                    if (a == null) continue;
                    String amid = a.optString("albummid", "").trim();
                    if (amid.isEmpty()) continue;
                    albums.put(new JSONObject()
                        .put("id", amid)
                        .put("mid", amid)
                        .put("name", a.optString("albumname", "未知专辑"))
                        .put("picUrl", "https://y.gtimg.cn/music/photo_new/T002R300x300M000" + amid + ".jpg")
                        .put("artist", new JSONObject().put("name", a.optString("singername", "")))
                        .put("platform", "qq"));
                }
            }
            // Followed singers
            JSONObject sgPayload = new JSONObject()
                .put("comm", buildAndroidComm())
                .put("req_0", new JSONObject()
                    .put("module", "music.concern.RelationList")
                    .put("method", "GetFollowSingerList")
                    .put("param", new JSONObject().put("From", 0).put("Size", 80).put("HostUin", currentUin)));
            JSONObject sgRes = postMusicu(sgPayload);
            JSONObject req0 = sgRes != null ? sgRes.optJSONObject("req_0") : null;
            JSONObject sData = req0 != null ? req0.optJSONObject("data") : null;
            JSONArray sList = sData != null ? sData.optJSONArray("List") : null;
            if (sList == null && sData != null) sList = sData.optJSONArray("list");
            if (sList != null) {
                for (int i = 0; i < sList.length(); i++) {
                    JSONObject s = sList.optJSONObject(i);
                    if (s == null) continue;
                    String smid = s.optString("Mid", s.optString("mid", s.optString("singer_mid", ""))).trim();
                    if (smid.isEmpty()) continue;
                    String name = s.optString("Name", s.optString("name", s.optString("nick", "未知歌手")));
                    String pic = httpsUrl(s.optString("Avatar", s.optString("pic", "https://y.gtimg.cn/music/photo_new/T001R300x300M000" + smid + ".jpg")));
                    artists.put(new JSONObject()
                        .put("id", smid)
                        .put("mid", smid)
                        .put("name", name)
                        .put("picUrl", pic)
                        .put("platform", "qq"));
                }
            }
        }
        return new JSONObject().put("albums", albums).put("artists", artists);
    }

    JSONObject likeComment(long songId, String commentId, boolean like) throws Exception {
        if (!isLoggedIn()) throw new IOException("请先登录 QQ 音乐");
        JSONObject payload = new JSONObject()
            .put("comm", buildAndroidComm())
            .put("req_0", new JSONObject()
                .put("module", "music.globalComment.CommentWriteServer")
                .put("method", "PraiseComment")
                .put("param", new JSONObject()
                    .put("BizType", 1)
                    .put("BizId", String.valueOf(songId))
                    .put("CmId", commentId == null ? "" : commentId)
                    .put("OpType", like ? 1 : 2)));
        JSONObject res = postMusicu(payload);
        JSONObject req0 = res != null ? res.optJSONObject("req_0") : null;
        if (req0 == null || req0.optInt("code", -1) != 0) {
            throw new IOException(like ? "评论点赞失败" : "取消点赞失败");
        }
        return new JSONObject().put("ok", true);
    }
}
