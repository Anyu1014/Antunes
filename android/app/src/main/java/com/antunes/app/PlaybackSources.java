package com.antunes.app;

import android.content.Context;
import android.content.SharedPreferences;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.IOException;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;

final class PlaybackSources {
    static final int MAX_BYTES = 128 * 1024;
    private final SharedPreferences prefs;
    PlaybackSources(Context context) {
        prefs = context.getSharedPreferences("playback-sources", Context.MODE_PRIVATE);
    }

    enum Mode {
        AUTOMATIC, OFFICIAL, ACCOUNTS, IMPORTED;
        boolean allowsOfficial() { return this == AUTOMATIC || this == OFFICIAL; }
        boolean allowsAccounts() { return this == AUTOMATIC || this == ACCOUNTS; }
        boolean allowsImported() { return this == AUTOMATIC || this == IMPORTED; }
    }
    record Account(String platform, String id, Boolean member, JSONObject credentials) {
        String key() { return platform + ":" + id; }
    }
    static boolean memberBadge(String value) {
        return !value.isBlank() && !Set.of("非会员","普通会员","会员状态未知").contains(value.trim());
    }

    Mode mode() { return parseMode(prefs.getString("selection.v2","automatic")); }
    static Mode parseMode(String value) {
        try { return Mode.valueOf(value.toUpperCase(Locale.ROOT)); }
        catch (IllegalArgumentException error) { return Mode.AUTOMATIC; }
    }

    JSONObject settings() throws Exception {
        JSONArray sources = new JSONArray(), items = entries();
        for (int i = 0; i < items.length(); i++) {
            JSONObject item = items.getJSONObject(i);
            sources.put(new JSONObject().put("id", item.getString("id")).put("name", item.getString("name"))
                .put("enabled", item.optBoolean("enabled")).put("count", item.getJSONArray("tracks").length()));
        }
        return new JSONObject().put("mode", mode().name().toLowerCase(Locale.ROOT)).put("sources", sources);
    }

    private JSONArray entries() throws Exception {
        return new JSONArray(prefs.getString("entries", "[]"));
    }

    void setOptions(JSONObject input) throws Exception {
        prefs.edit().putString("selection.v2", parseMode(input.getString("mode")).name().toLowerCase(Locale.ROOT)).apply();
    }

    synchronized void add(String text) throws Exception {
        if (text.getBytes(StandardCharsets.UTF_8).length > MAX_BYTES) throw new IOException("音源文件过大");
        JSONObject doc = new JSONObject(text);
        String name = doc.getString("name").trim();
        JSONArray tracks = doc.getJSONArray("tracks"), clean = new JSONArray();
        if (key(name).isEmpty() || name.length() > 80 || tracks.length() < 1 || tracks.length() > 200)
            throw new IOException("音源名称或歌曲数量无效");
        for (int i = 0; i < tracks.length(); i++) {
            JSONObject song = tracks.getJSONObject(i);
            String title = song.getString("title"), artist = song.getString("artist");
            String url = mediaURL(song.getString("url"));
            if (key(title).isEmpty() || key(artist).isEmpty() || title.length() > 250 || artist.length() > 250 || url == null)
                throw new IOException("请检查歌曲名称、歌手和 HTTPS 直链");
            clean.put(new JSONObject().put("title", title).put("artist", artist).put("url", url));
        }
        JSONArray previous = entries();
        if (previous.length() >= 20) throw new IOException("最多导入 20 个音源");
        previous.put(new JSONObject().put("id", UUID.randomUUID().toString()).put("name", name)
            .put("enabled", true).put("tracks", clean));
        prefs.edit().putString("entries", previous.toString()).apply();
    }

    synchronized void update(String id, boolean remove) throws Exception {
        JSONArray previous = entries();
        for (int i = 0; i < previous.length(); i++) {
            JSONObject item = previous.getJSONObject(i);
            if (id.equals(item.optString("id"))) {
                if (remove) previous.remove(i);
                else item.put("enabled", !item.optBoolean("enabled"));
                prefs.edit().putString("entries", previous.toString()).apply();
                return;
            }
        }
    }

    String importedURL(JSONObject track, Set<String> tried) throws Exception {
        String title = key(track.optString("name")), artist = key(artist(track));
        if (title.isEmpty() || artist.isEmpty() || track.has("kugouCloudAudioId") || track.has("pc")) return null;
        JSONArray items = entries();
        for (int i = 0; i < items.length(); i++) {
            JSONObject item = items.getJSONObject(i);
            if (!item.optBoolean("enabled")) continue;
            JSONArray tracks = item.getJSONArray("tracks");
            for (int j = 0; j < tracks.length(); j++) {
                JSONObject song = tracks.getJSONObject(j);
                String url = mediaURL(song.getString("url"));
                if (url != null && !tried.contains(url) && title.equals(key(song.getString("title")))
                        && artist.equals(key(song.getString("artist")))) return url;
            }
        }
        return null;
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
        return Normalizer.normalize(value, Normalizer.Form.NFKC).strip().replaceAll("\\s+", " ").strip().toLowerCase(Locale.ROOT);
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
        if (title.isEmpty() || candidate.has("pc") || candidate.optBoolean("noCopyright")) return false;
        if (!sameTitle(original.optString("name"), candidate.optString("name"))) return false;
        var wanted = artistNames(original);
        var found = artistNames(candidate);
        if (wanted.isEmpty() || found.isEmpty()) return false;
        if (!sameArtists(wanted, found)) return false;
        long a = durationMs(original), b = durationMs(candidate);
        return a <= 0 || b <= 0 || Math.abs((double) a - b) <= 3500;
    }

    private static long durationMs(JSONObject track) {
        long value = track.optLong("dt");
        if (value <= 0) value = track.optLong("duration");
        if (value <= 0) value = track.optLong("timelen");
        return value;
    }

    /**
     * 歌手匹配：完全相等最好；否则要求「首位歌手相同 + 至少一位共同歌手」。
     * 合作曲在各平台列的歌手数量差别很大（有的缺 feat. 名字），过严会导致 VIP 平台明明有源也认不出。
     */
    private static boolean sameArtists(java.util.List<String> a, java.util.List<String> b) {
        if (new java.util.HashSet<>(a).equals(new java.util.HashSet<>(b))) return true;
        if (a.isEmpty() || b.isEmpty()) return false;
        if (!a.get(0).equals(b.get(0))) return false;
        for (String name : a) if (b.contains(name)) return true;
        return false;
    }

    /**
     * 歌名比对：完整相同，或「剥掉括号片段后的基础名」相同。
     * 各平台对同一首歌的版本后缀写法不同（`(Explicit)`/`（Clean）`/`[Remix]`/`- Live` 等），
     * 直接用整串比较会把本来可用的 VIP 音源挡在门外；这里只放宽后缀，前缀与主体必须一致。
     */
    private static boolean sameTitle(String actual, String candidate) {
        if (key(actual).equals(key(candidate))) return true;
        return baseTitle(actual).equals(baseTitle(candidate));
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
