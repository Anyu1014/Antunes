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
        return Normalizer.normalize(value, Normalizer.Form.NFKC).strip().replaceAll("(?U)\\s+", " ").strip().toLowerCase(Locale.ROOT);
    }

    static String artist(JSONObject track) {
        JSONArray names = track.optJSONArray("ar");
        if (names == null) names = track.optJSONArray("artists");
        if (names == null) return track.optString("artist");
        ArrayList<String> result = new ArrayList<>();
        for (int i = 0; i < names.length(); i++) {
            JSONObject entry = names.optJSONObject(i);
            if (entry != null && !entry.optString("name").isEmpty()) result.add(entry.optString("name"));
        }
        return String.join(" / ", result);
    }

    static boolean matches(JSONObject original, JSONObject candidate) {
        long a = original.optLong("dt"), b = candidate.optLong("dt");
        if (a <= 0) a = original.optLong("duration");
        if (b <= 0) b = candidate.optLong("duration");
        String title = key(original.optString("name")), artist = key(artist(original));
        return !title.isEmpty() && !artist.isEmpty() && !candidate.has("pc") &&
            !candidate.optBoolean("noCopyright") && a > 0 && b > 0 && Math.abs((double)a - b) <= 3000 &&
            title.equals(key(candidate.optString("name"))) && artist.equals(key(artist(candidate)));
    }
}
