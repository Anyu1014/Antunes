package com.antunes.app;

import android.content.Context;
import android.content.SharedPreferences;
import org.json.JSONArray;
import org.json.JSONObject;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.Locale;
import java.util.Set;

final class PlaybackSources {
    private final SharedPreferences prefs;
    /// 播放来源跟着账号走：MainActivity 在启动/切号时把当前账号写进 scope，
    /// 每个账号各自记一份选择（selection.v3 = {scope: mode}）。
    PlaybackSources(Context context) {
        prefs = context.getSharedPreferences("playback-sources", Context.MODE_PRIVATE);
        // 自定义音源已移除：把旧版本的导入记录与全局选择一次性清掉。
        if (prefs.contains("entries") || prefs.contains("selection.v2")) {
            prefs.edit().remove("entries").remove("selection.v2").apply();
        }
    }
    void setScope(String value) { prefs.edit().putString("scope", value == null ? "" : value).apply(); }
    private String scope() { return prefs.getString("scope", ""); }

    enum Mode {
        AUTOMATIC, OFFICIAL, ACCOUNTS, CUSTOM;
        boolean allowsOfficial() { return this == AUTOMATIC || this == OFFICIAL; }
        boolean allowsAccounts() { return this == AUTOMATIC || this == ACCOUNTS; }
        boolean allowsCustom() { return this == AUTOMATIC || this == CUSTOM; }
    }
    record Account(String platform, String id, Boolean member, JSONObject credentials) {
        String key() { return platform + ":" + id; }
    }
    static boolean memberBadge(String value) {
        return !value.isBlank() && !Set.of("非会员","普通会员","会员状态未知").contains(value.trim());
    }

    private JSONObject selection() {
        try { return new JSONObject(prefs.getString("selection.v3", "{}")); }
        catch (Exception error) { return new JSONObject(); }
    }

    Mode mode() {
        String current = scope();
        return parseMode(selection().optString(current.isEmpty() ? "default" : current, "automatic"));
    }
    void setOptions(JSONObject input) throws Exception {
        JSONObject map = selection();
        String current = scope();
        map.put(current.isEmpty() ? "default" : current, parseMode(input.getString("mode")).name().toLowerCase(Locale.ROOT));
        prefs.edit().putString("selection.v3", map.toString()).apply();
    }

    static Mode parseMode(String value) {
        try { return Mode.valueOf(value.toUpperCase(Locale.ROOT)); }
        catch (IllegalArgumentException error) { return Mode.AUTOMATIC; }
    }

    JSONObject settings() throws Exception {
        return new JSONObject().put("mode", mode().name().toLowerCase(Locale.ROOT)).put("scope", scope());
    }

    static String mediaURL(String value) {
        try {
            URI url = new URI(value);
            String host = url.getHost();
            if (value.getBytes(StandardCharsets.UTF_8).length > 2048 || !"https".equalsIgnoreCase(url.getScheme())
                || url.getRawUserInfo() != null || url.getRawFragment() != null || (url.getPort() != -1 && url.getPort() != 443)
                || host == null) return null;
            host = host.toLowerCase(Locale.ROOT);
            if (!host.matches("(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}")
                || host.endsWith(".local") || host.endsWith(".internal") || host.endsWith(".localhost")) return null;
            return url.toASCIIString();
        } catch (Exception invalid) { return null; }
    }

    static String key(String value) {
        // 结尾的省略号/间隔号有多种码位（… ⋯ ‥ ・・・ .），统一剥掉再比对，
        // 否则「ありがとう・・・」与「ありがとう…」会被当成两首歌。
        String text = Normalizer.normalize(value, Normalizer.Form.NFKC).strip()
                .replaceAll("\\s+", " ")
                .replaceAll("[.．·・…⋯‥]+$", "")
                .strip();
        return text.toLowerCase(Locale.ROOT);
    }

    /** 歌手列表：兼容 ["ar":[{"name":…}]]、["artists":[{"name":…}]]、["artists":"A / B"]、["artist":"A"] 四种形态。 */
    static java.util.List<String> artistNames(JSONObject track) {
        ArrayList<String> result = new ArrayList<>();
        Object raw = track.opt("ar");
        if (raw == null || (raw instanceof JSONArray && ((JSONArray) raw).length() == 0)) raw = track.opt("artists");
        if (raw instanceof JSONArray names) {
            for (int i = 0; i < names.length(); i++) {
                JSONObject entry = names.optJSONObject(i);
                if (entry != null) addArtist(result, entry.optString("name"));
                else addArtist(result, names.optString(i));
            }
        } else if (raw instanceof String text) {
            for (String part : text.split("[、/,，;；&]+")) addArtist(result, part);
        }
        if (result.isEmpty()) {
            String single = track.optString("artist");
            if (normalizeArtist(single) != null) addArtist(result, single);
        }
        return result;
    }

    private static void addArtist(ArrayList<String> target, String value) {
        String normalized = normalizeArtist(value);
        if (normalized != null && !target.contains(normalized)) target.add(normalized);
    }

    private static String normalizeArtist(String value) {
        if (value == null) return null;
        String trimmed = key(value);
        return trimmed.isEmpty() ? null : trimmed;
    }

    static String artist(JSONObject track) {
        return String.join(" / ", artistNames(track));
    }

    /**
     * 跨平台认歌：歌名必须一致，歌手按「名字集合」比较（各平台的分隔符不同：网易云用 "/"、
     * 酷狗歌名里用 "、"），时长只在两边都已知时才用来排除翻唱/现场版。
     */
    static boolean matches(JSONObject original, JSONObject candidate) {
        String title = key(original.optString("name"));
        if (title.isEmpty()) return false;
        if (candidate.has("pc") || candidate.optBoolean("noCopyright")) return false;
        if (!sameTitle(original.optString("name"), candidate.optString("name"))) return false;
        var wanted = artistNames(original);
        var found = artistNames(candidate);
        // 歌手信息可能一端缺失（搜索结果里常见），此时靠歌名+时长认；两端都有时只要有交集即可，
        // 不再要求整串一致（酷狗用「、」、QQ/网易云用「/」，跨平台拼写的歌手表几乎不可能完全相同）。
        if (!wanted.isEmpty() && !found.isEmpty() && !shareArtist(wanted, found)) return false;
        long a = durationMs(original), b = durationMs(candidate);
        return a <= 0 || b <= 0 || Math.abs((double) a - b) <= 10_000;
    }

    private static boolean shareArtist(java.util.List<String> a, java.util.List<String> b) {
        for (String name : a) if (b.contains(name)) return true;
        return false;
    }

    private static long durationMs(JSONObject track) {
        long value = track.optLong("dt");
        if (value <= 0) value = track.optLong("duration");
        if (value <= 0) value = track.optLong("timelen");
        // 各平台单位不统一：网易云/QQ/汽水给毫秒，酷狗与本项目部分曲目给秒（如 285）。
        // 小于 6000 的一律按秒处理，否则「285 vs 288000」会把正确候选全部判成不匹配。
        if (value > 0 && value < 6_000) value *= 1_000;
        return value;
    }

    /**
     * 歌名比对：完整相同，或「剥掉括号片段后的基础名」相同。
     * 各平台对同一首歌的版本后缀写法不同（`(Explicit)`/`（Clean）`/`[Remix]`/`- Live` 等），
     * 直接用整串比较会把本来可用的 VIP 音源挡在门外；这里只放宽后缀，前缀与主体必须一致。
     */
    private static boolean sameTitle(String actual, String candidate) {
        String a = key(actual), b = key(candidate);
        if (a.equals(b)) return true;
        if (baseTitle(actual).equals(baseTitle(candidate))) return true;
        // 模糊：一方是另一方的前缀/包含关系（短的一方至少 4 个字），但版本关键词不能凭空多出来。
        String shorter = a.length() <= b.length() ? a : b, longer = a.length() <= b.length() ? b : a;
        if (shorter.length() >= 4 && longer.contains(shorter) && !addsVersionTag(shorter, longer)) return true;
        return false;
    }

    private static final String[] VERSION_TAGS = {
            "remix", "dj", "instrumental", "karaoke", "伴奏", "纯音乐", "cover", "翻唱", "女声版", "男声版", "片段"
    };

    private static boolean addsVersionTag(String shorter, String longer) {
        for (String tag : VERSION_TAGS) {
            if (longer.contains(tag) && !shorter.contains(tag)) return true;
        }
        return false;
    }

    /** 去掉括号片段（中英文圆括号/方括号）与结尾的「- Live/Remaster」之类注记后的基础歌名。 */
    private static String baseTitle(String value) {
        String trimmed = value == null ? "" : value.trim();
        trimmed = trimmed.replaceAll("[（(\\[【][^）)\\]】]*[）)\\]】]", " ");
        // 不使用内联标志 (‎?i)/(?U)：Android 的 ICU 正则不支持，会在 Pattern.compile 抛异常。
        trimmed = trimmed.toLowerCase(Locale.ROOT)
                .replaceAll("\\s+-\\s+(live|remaster(ed)?|demo|acoustic|version).*$", " ");
        return key(trimmed);
    }
}
