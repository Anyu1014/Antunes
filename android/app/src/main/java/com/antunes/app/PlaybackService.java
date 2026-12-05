package com.antunes.app;

import android.app.*;
import android.content.*;
import android.media.*;
import android.media.audiofx.Equalizer;
import android.media.session.*;
import android.net.Uri;
import android.os.*;
import androidx.media3.common.C;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.database.StandaloneDatabaseProvider;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DataSpec;
import androidx.media3.datasource.DefaultDataSource;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.datasource.cache.CacheDataSource;
import androidx.media3.datasource.cache.ContentMetadata;
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor;
import androidx.media3.datasource.cache.SimpleCache;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.SeekParameters;
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory;
import androidx.media3.exoplayer.source.MediaSource;
import org.json.*;
import java.io.*;
import java.util.Collections;
import java.util.Set;
import java.util.concurrent.*;

public class PlaybackService extends Service {
    static PlaybackService current;
    static final String EVENT = "com.antunes.app.PLAYBACK";
    private static final long AUDIO_CACHE_MAX_BYTES = 512L * 1024 * 1024;
    private static SimpleCache mediaCache;

    ExoPlayer player;
    MediaSession session;
    Equalizer equalizer;
    AudioManager audio;
    AudioFocusRequest focus;
    PowerManager.WakeLock transitionWakeLock;
    JSONArray queue = new JSONArray();
    int index = 0;
    String mode = "list", error = "";
    volatile boolean prepared = false, loading = false, lastPlaying = false;
    volatile long lastPositionMs = 0, lastDurationMs = 0, lastSnapshotAtMs = 0;
    boolean resumeAfterFocus = false;
    long generation = 0;
    long sleepAt = 0;
    final Handler handler = new Handler(Looper.getMainLooper());
    long lastPersistAt = 0;
    final ExecutorService worker = Executors.newSingleThreadExecutor();
    MusicApi api;
    QQMusicAuth qqAuth;
    ExtraPlatformAuth extraAuth;
    final BroadcastReceiver noisy = new BroadcastReceiver() { public void onReceive(Context c, Intent i) { pause(); } };

    static synchronized SimpleCache sharedCache(Context context) {
        if (mediaCache == null) {
            File dir = new File(context.getApplicationContext().getCacheDir(), "exo_audio");
            if (!dir.isDirectory()) dir.mkdirs();
            mediaCache = new SimpleCache(
                dir,
                new LeastRecentlyUsedCacheEvictor(AUDIO_CACHE_MAX_BYTES),
                new StandaloneDatabaseProvider(context.getApplicationContext())
            );
        }
        return mediaCache;
    }

    /** 若在线播放缓存已完整持有该曲，直接导出到下载临时文件，免重复网络下载。 */
    static boolean exportFromCacheIfComplete(Context context, String cacheKey, File destFile) {
        if (cacheKey == null || cacheKey.isEmpty()) return false;
        try {
            SimpleCache cache = sharedCache(context);
            long length = ContentMetadata.getContentLength(cache.getContentMetadata(cacheKey));
            if (length <= 1024 || !cache.isCached(cacheKey, 0, length)) return false;
            CacheDataSource cds = new CacheDataSource(cache, null);
            DataSpec spec = new DataSpec.Builder()
                .setUri(Uri.parse("cache://" + cacheKey))
                .setKey(cacheKey)
                .setPosition(0)
                .setLength(length)
                .build();
            long total = 0;
            cds.open(spec);
            try (FileOutputStream out = new FileOutputStream(destFile)) {
                byte[] buf = new byte[64 * 1024];
                int n;
                while ((n = cds.read(buf, 0, buf.length)) != C.RESULT_END_OF_INPUT) {
                    if (n > 0) {
                        out.write(buf, 0, n);
                        total += n;
                    }
                }
                out.getFD().sync();
            } finally {
                try { cds.close(); } catch (Exception ignored) {}
            }
            return total == length;
        } catch (Exception ignored) {
            return false;
        }
    }

    /** 歌曲已进入「我的下载」后清除对应在线缓存（SimpleCache），确保不占双份空间。 */
    static void evictTrackCache(Context context, String prefix) {
        try {
            SimpleCache cache = sharedCache(context);
            String keyPrefix = prefix + "_";
            for (String key : new java.util.ArrayList<>(cache.getKeys())) {
                if (key != null && (key.equals(prefix) || key.startsWith(keyPrefix))) {
                    cache.removeResource(key);
                }
            }
        } catch (Exception ignored) {}
    }

    /** 启动时后台一次性清理旧版本遗留的 files/flac 整曲缓存目录。 */
    private void cleanupLegacyFlacDir() {
        worker.execute(() -> {
            try {
                File legacyDir = new File(getFilesDir(), "flac");
                File[] files = legacyDir.listFiles();
                if (files != null) {
                    for (File f : files) f.delete();
                }
                legacyDir.delete();
            } catch (Exception ignored) {}
        });
    }

    /** 检查本地 `.audio` 文件头（自动跳过可能内嵌封面的 ID3v2 标签），精准识别 FLAC 格式。 */
    static boolean isFlacFile(File file) {
        if (file == null || !file.isFile()) return false;
        try (RandomAccessFile raf = new RandomAccessFile(file, "r")) {
            if (raf.length() < 4) return false;
            byte[] head = new byte[10];
            int n = raf.read(head);
            if (n >= 4 && head[0] == 0x66 && head[1] == 0x4C && head[2] == 0x61 && head[3] == 0x43) {
                return true;
            }
            if (n == 10 && head[0] == 0x49 && head[1] == 0x44 && head[2] == 0x33) {
                long id3Len = ((long)(head[6] & 0x7F) << 21)
                    | ((long)(head[7] & 0x7F) << 14)
                    | ((long)(head[8] & 0x7F) << 7)
                    | (long)(head[9] & 0x7F);
                long offset = 10L + id3Len;
                if (offset + 4 <= raf.length()) {
                    raf.seek(offset);
                    byte[] magic = new byte[4];
                    if (raf.read(magic) == 4) {
                        return magic[0] == 0x66 && magic[1] == 0x4C && magic[2] == 0x61 && magic[3] == 0x43;
                    }
                }
            }
        } catch (Exception ignored) {}
        return false;
    }

    @Override public void onCreate() {
        super.onCreate(); current = this;
        try { api = MusicApi.shared(this); qqAuth = QQMusicAuth.shared(this); extraAuth = ExtraPlatformAuth.shared(this); } catch (Exception e) { stopSelf(); return; }
        audio = (AudioManager)getSystemService(AUDIO_SERVICE);
        PowerManager pm = (PowerManager)getSystemService(POWER_SERVICE);
        if (pm != null) {
            transitionWakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Antunes:TrackTransition");
            transitionWakeLock.setReferenceCounted(false);
        }
        focus = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(new AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setOnAudioFocusChangeListener(change -> {
                if (change == AudioManager.AUDIOFOCUS_LOSS) { resumeAfterFocus = false; pause(); }
                else if (change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) { resumeAfterFocus = isPlaying(); pause(); }
                else if (change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK && player != null) player.setVolume(.2f);
                else if (change == AudioManager.AUDIOFOCUS_GAIN) { if (player != null) player.setVolume(1f); if (resumeAfterFocus) { resumeAfterFocus=false; resume(); } }
            }).build();
        session = new MediaSession(this, "Antunes");
        session.setCallback(new MediaSession.Callback() {
            @Override public void onPlay() { resume(); }
            @Override public void onPause() { pause(); }
            @Override public void onSkipToNext() { next(1, false); }
            @Override public void onSkipToPrevious() { next(-1, false); }
            @Override public void onSeekTo(long pos) { seek(pos); }
            @Override public void onStop() { pause(); stopForeground(STOP_FOREGROUND_REMOVE); }
        }); session.setActive(true);
        ((NotificationManager)getSystemService(NOTIFICATION_SERVICE)).createNotificationChannel(new NotificationChannel("playback", "音乐播放", NotificationManager.IMPORTANCE_LOW));
        registerReceiver(noisy, new IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), RECEIVER_NOT_EXPORTED);
        cleanupLegacyFlacDir();
        handler.post(tick);
    }

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        showNotification();
        if (intent != null) {
            String action = intent.getStringExtra("action");
            if ("queue".equals(action)) {
                try {
                    JSONArray next = new JSONArray(intent.getStringExtra("queue"));
                    if (next.length() == 0 || next.length() > 2000) throw new Exception();
                    queue=next; index=Math.max(0,Math.min(intent.getIntExtra("index",0),queue.length()-1));
                    mode=intent.getStringExtra("mode"); load();
                } catch (Exception e) { error="播放队列无效"; changed(); }
            } else if ("replaceQueue".equals(action)) {
                try { JSONArray next = new JSONArray(intent.getStringExtra("queue")); if(next.length() > 0 && next.length() <= 2000) { queue = next; index = Math.max(0,Math.min(intent.getIntExtra("index",index),queue.length()-1));persist();changed(); } } catch(Exception e) { error="播放队列无效";changed(); }
            } else if ("reload".equals(action)) {
                long resumePos = intent.hasExtra("value") ? Math.max(0, intent.getLongExtra("value", 0)) : currentPositionMs();
                load(resumePos, intent.getBooleanExtra("force", true));
            } else if ("next".equals(action)) next(1, false);
            else if ("previous".equals(action)) next(-1, false);
            else if ("toggle".equals(action)) { if (isPlaying()) pause(); else resume(); }
            else if ("pause".equals(action)) pause();
            else if ("seek".equals(action)) seek(intent.getLongExtra("value",0));
            else if ("mode".equals(action)) { mode=intent.getStringExtra("mode"); persist(); changed(); }
            else if ("sleep".equals(action)) { long mins = intent.getLongExtra("value",0); sleepAt=mins > 0 ? System.currentTimeMillis()+mins*60000 : 0; changed(); }
            else if ("eq".equals(action)) applyEQ();
            else if ("remove".equals(action)) {
                int n=(int)intent.getLongExtra("value",-1);
                if (n >= 0 && n < queue.length() && n != index) { queue.remove(n); if(n<index)index--; persist(); changed(); }
            }
        }
        return START_NOT_STICKY;
    }

    private void acquireTransitionWakeLock() {
        try {
            if (transitionWakeLock != null) transitionWakeLock.acquire(30_000L);
        } catch (Exception ignored) {}
    }

    private void releaseTransitionWakeLock() {
        try {
            if (transitionWakeLock != null && transitionWakeLock.isHeld()) transitionWakeLock.release();
        } catch (Exception ignored) {}
    }

    void load() {
        load(-1, false);
    }

    void load(final long initialSeekMs, final boolean forceNetwork) {
        load(initialSeekMs, forceNetwork, new java.util.HashSet<>(), false);
    }

    private void load(final long initialSeekMs, final boolean forceNetwork, final Set<String> tried,
                      final boolean fallbackOnly) {
        final long token=++generation, submittedSession=api.sessionEpoch();
        prepared=false; loading=true; error="";
        lastPositionMs=0; lastDurationMs=0; lastPlaying=false; lastSnapshotAtMs=SystemClock.elapsedRealtime();
        acquireTransitionWakeLock();
        releasePlayer();
        final JSONObject track=queue.optJSONObject(index); if(track==null){loading=false;releaseTransitionWakeLock();changed();return;}
        showNotification(); changed(); persist();
        worker.execute(() -> {
            try {
                String id=""+track.getLong("id");
                String platform=track.optString("platform","");
                boolean isQQ="qq".equals(platform)||!track.optString("mid").isEmpty();
                boolean isExtra="kugou".equals(platform)||"qishui".equals(platform)||"bodian".equals(platform);
                String localName=isExtra?(platform+"_"+id):(isQQ?("qq_"+id):id);
                File offline=new File(getFilesDir(), "audio/"+localName+".audio");
                PlaybackSources sources = new PlaybackSources(this);
                if (fallbackOnly || !sources.mode().allowsOfficial()) {
                    if (tryAlternate(track, sources, tried, token, submittedSession, initialSeekMs)) return;
                    throw new IOException("当前选择的来源暂无可用音源");
                }
                final String url;
                final boolean isLocal;
                final String mimeType;
                final String referer;
                final String cacheKey;
                if (!forceNetwork && offline.exists()) {
                    evictTrackCache(this, isExtra ? (platform + "_" + id) : (isQQ ? ("qq_" + id) : ("ne_" + id)));
                    url = Uri.fromFile(offline).toString();
                    servedQuality = "local";
                    isLocal = true;
                    mimeType = isFlacFile(offline) ? MimeTypes.AUDIO_FLAC : null;
                    referer = null;
                    cacheKey = null;
                } else if (isExtra) {
                    String q = getSharedPreferences("player",MODE_PRIVATE).getString("quality","exhigh");
                    ExtraPlatformAuth.ResolvedAudio ra = extraAuth.resolveAudio(track, q);
                    url = ra.url;
                    servedQuality = ra.quality;
                    isLocal = (url != null && url.startsWith("file://"));
                    mimeType = "flac".equalsIgnoreCase(ra.format) ? MimeTypes.AUDIO_FLAC : null;
                    referer = null;
                    cacheKey = isLocal ? null : (platform + "_" + id + "_" + (servedQuality == null || servedQuality.isEmpty() ? "lossless" : servedQuality));
                } else if (isQQ) {
                    String q = getSharedPreferences("player",MODE_PRIVATE).getString("quality","exhigh");
                    QQMusicAuth.ResolvedAudio ra = qqAuth.resolveAudio(track.optString("mid"), track.optString("mediaMid"), q);
                    url = ra.url;
                    servedQuality = ra.level;
                    isLocal = false;
                    mimeType = "flac".equalsIgnoreCase(ra.type) ? MimeTypes.AUDIO_FLAC : null;
                    referer = "https://y.qq.com/";
                    cacheKey = "qq_" + id + "_" + (servedQuality == null || servedQuality.isEmpty() ? "lossless" : servedQuality);
                    android.util.Log.i("Kumone", "QQ resolved type="+ra.type+" level="+servedQuality+" url="+url);
                } else {
                    url = api.audioURL(track.getLong("id"),getSharedPreferences("player",MODE_PRIVATE).getString("quality","exhigh"),submittedSession);
                    if (sources.mode()==PlaybackSources.Mode.AUTOMATIC && api.lastResolvedWasPreview() &&
                        tryAlternate(track,sources,tried,token,submittedSession,initialSeekMs)) return;
                    servedQuality = api.lastResolvedLevel;
                    isLocal = false;
                    mimeType = "flac".equalsIgnoreCase(api.lastResolvedType) ? MimeTypes.AUDIO_FLAC : null;
                    referer = null;
                    cacheKey = "ne_" + id + "_" + (servedQuality == null || servedQuality.isEmpty() ? "lossless" : servedQuality);
                    android.util.Log.i("Kumone", "resolved type="+api.lastResolvedType+" level="+servedQuality+" url="+url);
                }
                handler.post(() -> {
                    if (token != generation) return;
                    // 这一代要播的必须是队列里这一格，别把上一格的声音接上来。
                    JSONObject expect = queue.optJSONObject(index);
                    if (expect == null || expect.optLong("id") != track.optLong("id")) { loading=false; releaseTransitionWakeLock(); changed(); return; }
                    startExoPlayer(token, url, isLocal, mimeType, referer, cacheKey, initialSeekMs, tried, false, false);
                });
            } catch(Exception e) {
                if (!fallbackOnly && tryAlternate(track, new PlaybackSources(this), tried, token,
                    submittedSession, initialSeekMs)) return;
                handler.post(() -> {
                    if (token != generation) return;
                    loading=false;
                    releaseTransitionWakeLock();
                    error = e.getMessage()==null ? "歌曲加载失败" : e.getMessage();
                    showNotification(); changed();
                });
            }
        });
    }

    private java.util.List<PlaybackSources.Account> savedAccounts(String original) {
        java.util.List<PlaybackSources.Account> result=new java.util.ArrayList<>();
        try { result.addAll(api.savedPlaybackAccounts()); } catch (Exception ignored) {}
        try { result.addAll(qqAuth.savedPlaybackAccounts()); } catch (Exception ignored) {}
        try { result.addAll(extraAuth.savedPlaybackAccounts()); } catch (Exception ignored) {}
        result.removeIf(account->account.platform().equals(original));
        return result;
    }

    private java.util.List<PlaybackSources.Account> rankedAccounts(String original) {
        var accounts=savedAccounts(original);
        for(int i=0;i<accounts.size();i++){
            var account=accounts.get(i);
            if(!account.platform().equals("netease")||account.member()!=null)continue;
            try{
                JSONObject profile=api.savedPlaybackRequest(account,"/nuser/account/get",new JSONObject()).optJSONObject("profile");
                if(profile!=null&&account.id().equals(profile.optString("userId")))
                    accounts.set(i,new PlaybackSources.Account(account.platform(),account.id(),
                            profile.optInt("vipType")>0,account.credentials()));
            }catch(Exception ignored){}
        }
        accounts.sort(java.util.Comparator.comparing((PlaybackSources.Account a)->Boolean.TRUE.equals(a.member())).reversed());
        return accounts;
    }

    private boolean tryAlternate(JSONObject track, PlaybackSources sources, Set<String> tried, long token,
                                 long submittedSession, long seek) {
        try {
            // 「pc」是导入音源的占位字段，带它的曲目只能走导入匹配；kugouCloudAudioId 只是酷狗云盘的标记，
            // 不影响跨平台认歌（之前把它也挡在这里，导致酷狗来源的曲目永远匹配不到其他平台）。
            if (track.has("pc")) return false;
            PlaybackSources.Mode mode=sources.mode();
            String original=track.optString("platform","netease");
            if (original.isBlank()) original=track.optString("mid").isBlank()?"netease":"qq";
            String url=null, referer=null, level="", mime=null;
            if (mode.allowsAccounts()) {
                String artist=PlaybackSources.artist(track);
                // 只用「歌名 + 首位歌手」检索：把整串歌手拼进去会让各平台搜索退化成 0 结果。
                java.util.List<String> artistList=PlaybackSources.artistNames(track);
                String query=track.optString("name")+(artistList.isEmpty()?"":" "+artistList.get(0));
                for (PlaybackSources.Account account:rankedAccounts(original)) {
                    if (submittedSession!=api.sessionEpoch()||sources.mode()!=mode) return false;
                    if (!tried.add(account.key()) || artist.isBlank()) continue;
                    try {
                        JSONObject response=switch(account.platform()) {
                            case "netease" -> api.savedPlaybackRequest(account,"/cloudsearch/pc",new JSONObject().put("s",query)
                                    .put("type",1).put("limit",10).put("offset",0).put("total",true)).optJSONObject("result");
                            case "qq" -> qqAuth.search(query,1,10,account).optJSONObject("result");
                            default -> extraAuth.search(query,1,10,account);
                        };
                        JSONArray songs=response==null?null:response.optJSONArray("songs");
                        for (int i=0;songs!=null&&i<songs.length();i++) {
                            JSONObject candidate=songs.optJSONObject(i);
                            if (candidate==null) continue;
                            boolean ok=PlaybackSources.matches(track,candidate);
                            if(!ok) continue;
                            if (account.platform().equals("netease")) {
                                JSONArray results=api.savedPlaybackRequest(account,"/song/enhance/player/url/v1",
                                    new JSONObject().put("ids","["+candidate.getLong("id")+"]")
                                        .put("level","standard").put("encodeType","flac")).optJSONArray("data");
                                JSONObject audio=results==null?null:results.optJSONObject(0);
                                if (audio!=null&&audio.optInt("code")==200&&audio.isNull("freeTrialInfo")) {
                                    url=PlaybackSources.mediaURL(audio.optString("url"));level="standard";
                                    mime="flac".equalsIgnoreCase(audio.optString("type"))?MimeTypes.AUDIO_FLAC:null;
                                }
                            } else if(account.platform().equals("qq")) {
                                QQMusicAuth.ResolvedAudio audio=qqAuth.resolveSavedAudio(candidate.optString("mid"),
                                    candidate.optString("mediaMid"),account);
                                url=PlaybackSources.mediaURL(audio.url);level=audio.level;referer="https://y.qq.com/";
                            } else {
                                ExtraPlatformAuth.ResolvedAudio audio=extraAuth.resolveAudio(candidate,"standard",account);
                                url=PlaybackSources.mediaURL(audio.url);level=audio.quality;referer=null;
                                mime="flac".equalsIgnoreCase(audio.format)?MimeTypes.AUDIO_FLAC:null;
                            }
                            break;
                        }
                    } catch (Exception resolveError) {
                        // 单个平台解析失败（例如无播放授权）只跳过它，继续试下一个账号。
                    }
                    if(url!=null && savedAccounts(original).stream().anyMatch(a->a.key().equals(account.key())&&
                            a.credentials().toString().equals(account.credentials().toString()))) break;
                    url=null;referer=null;level="";mime=null;
                }
            }
            boolean imported=false;
            if(url==null&&mode.allowsImported()){
                url=sources.importedURL(track,tried);referer=null;level="";mime=null;imported=true;
            }
            if (url==null||submittedSession!=api.sessionEpoch()||sources.mode()!=mode) return false;
            tried.add(url);
            final String selected=url, selectedReferer=referer, selectedLevel=level, selectedMime=mime;
            final boolean requiresFullDuration=!imported;
            handler.post(()->{
                if(token!=generation||submittedSession!=api.sessionEpoch())return;
                if(sources.mode()!=mode){ loading=false;releaseTransitionWakeLock();changed();return; }
                servedQuality=selectedLevel;
                startExoPlayer(token,selected,false,selectedMime,selectedReferer,null,seek,tried,true,requiresFullDuration);
            });
            return true;
        } catch(Exception ignored) {return false;}
    }

    private void startExoPlayer(long token, String url, boolean isLocal, String mimeType, String referer, String cacheKey,
                                long initialSeekMs, Set<String> tried, boolean alternate, boolean validateDuration) {
        try {
            releasePlayer();
            DataSource.Factory dsFactory;
            if (isLocal) {
                dsFactory = new DefaultDataSource.Factory(this);
            } else {
                DefaultHttpDataSource.Factory httpFactory = new DefaultHttpDataSource.Factory()
                    .setAllowCrossProtocolRedirects(!alternate)
                    .setConnectTimeoutMs(15000)
                    .setReadTimeoutMs(30000);
                if (referer != null && !referer.isEmpty()) {
                    httpFactory.setDefaultRequestProperties(Collections.singletonMap("Referer", referer));
                }
                dsFactory = alternate ? httpFactory : new CacheDataSource.Factory()
                    .setCache(sharedCache(this))
                    .setUpstreamDataSourceFactory(httpFactory)
                    .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR);
            }

            ExoPlayer exo = new ExoPlayer.Builder(this)
                .setWakeMode(C.WAKE_MODE_NETWORK)
                .build();
            // 帧精确跳转：确保无损/Hi-Res/母带 FLAC 在边下边播与任意 seek 时，声音与进度条、歌词严格对齐。
            exo.setSeekParameters(SeekParameters.EXACT);
            exo.setAudioAttributes(new androidx.media3.common.AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(), false);

            exo.addListener(new Player.Listener() {
                @Override public void onPlaybackStateChanged(int playbackState) {
                    if (exo != player || token != generation) return;
                    if (playbackState == Player.STATE_READY) {
                        boolean firstReady = !prepared;
                        if(firstReady&&validateDuration){
                            JSONObject original=queue.optJSONObject(index);
                            long expected=original==null?0:original.optLong("dt",original.optLong("duration"));
                            long actual=exo.getDuration();
                            if(expected<=0||actual<=0||Math.abs((double)expected-actual)>3000){
                                handler.post(()->{if(token==generation&&exo==player)load(initialSeekMs,true,tried,true);});
                                return;
                            }
                            exo.setPlayWhenReady(audio.requestAudioFocus(focus)==AudioManager.AUDIOFOCUS_REQUEST_GRANTED);
                        }
                        prepared = true;
                        loading = false;
                        releaseTransitionWakeLock();
                        if (firstReady) {
                            applyEQ();
                            if (initialSeekMs > 0) {
                                exo.seekTo(initialSeekMs);
                            }
                        }
                        updateSnapshot();
                        showNotification();
                        changed();
                    } else if (playbackState == Player.STATE_BUFFERING) {
                        loading = true;
                        updateSnapshot();
                        changed();
                    } else if (playbackState == Player.STATE_ENDED) {
                        updateSnapshot();
                        next(1, true);
                    }
                }

                @Override public void onIsPlayingChanged(boolean playing) {
                    if (exo != player || token != generation) return;
                    updateSnapshot();
                    showNotification();
                    changed();
                }

                @Override public void onPlayerError(PlaybackException err) {
                    if (exo != player || token != generation) return;
                    PlaybackSources sources = new PlaybackSources(PlaybackService.this);
                    if (alternate || sources.mode()==PlaybackSources.Mode.AUTOMATIC) {
                        load(Math.max(initialSeekMs,currentPositionMs()),true,tried,true);
                        return;
                    }
                    prepared = false;
                    loading = false;
                    releaseTransitionWakeLock();
                    error = "音频播放失败 (" + err.errorCode + ")";
                    updateSnapshot();
                    showNotification();
                    changed();
                }
            });

            MediaItem.Builder itemBuilder = new MediaItem.Builder().setUri(Uri.parse(url));
            if (mimeType != null && !mimeType.isEmpty()) itemBuilder.setMimeType(mimeType);
            if (cacheKey != null && !cacheKey.isEmpty()) itemBuilder.setCustomCacheKey(cacheKey);
            MediaSource source = new DefaultMediaSourceFactory(dsFactory).createMediaSource(itemBuilder.build());

            player = exo;
            exo.setMediaSource(source);
            exo.prepare();
            if (validateDuration) {
                exo.setPlayWhenReady(false);
            } else if (audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
                exo.setPlayWhenReady(true);
            } else {
                error = "其他应用正在使用音频";
                exo.setPlayWhenReady(false);
                changed();
            }
        } catch (Exception e) {
            loading = false;
            releaseTransitionWakeLock();
            error = "音频加载失败";
            changed();
        }
    }

    void next(int direction, boolean ended) {
        if(queue.length()==0)return;
        if(ended && "single".equals(mode)) {seek(0);resume();return;}
        if("shuffle".equals(mode)&&direction>0&&queue.length()>1) index=(index+1+new java.security.SecureRandom().nextInt(queue.length()-1))%queue.length();
        else index=(index+direction+queue.length())%queue.length();
        load();
    }

    void resume() {
        if(player==null) {if(queue.length()>0)load();return;}
        if(audio.requestAudioFocus(focus)!=AudioManager.AUDIOFOCUS_REQUEST_GRANTED){error="其他应用正在使用音频";changed();return;}
        player.setPlayWhenReady(true);
        error="";
        updateSnapshot();
        showNotification();
        changed();
    }

    void clearForAccountChange() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            handler.post(this::clearForAccountChange);
            return;
        }
        generation++;
        releasePlayer();
        queue = new JSONArray();
        index = 0;
        loading = false;
        prepared = false;
        lastPlaying = false;
        lastPositionMs = 0;
        lastDurationMs = 0;
        resumeAfterFocus = false;
        sleepAt = 0;
        error = "";
        servedQuality = "";
        persist();
        changed();
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
    }

    void pause() {
        if (player != null) player.setPlayWhenReady(false);
        updateSnapshot();
        showNotification();
        changed();
    }

    void seek(long pos) {
        if (player != null) {
            long dur = player.getDuration();
            long target = dur > 0 ? Math.max(0, Math.min(pos, dur)) : Math.max(0, pos);
            player.seekTo(target);
            lastPositionMs = target;
            lastSnapshotAtMs = SystemClock.elapsedRealtime();
        }
        changed();
    }

    boolean isPlaying() {
        if (Looper.myLooper() == Looper.getMainLooper() && player != null) {
            return player.isPlaying();
        }
        return lastPlaying;
    }

    private void updateSnapshot() {
        if (Looper.myLooper() != Looper.getMainLooper()) return;
        if (player != null && prepared) {
            long dur = player.getDuration();
            long validDur = dur != C.TIME_UNSET && dur > 0 ? dur : 0;
            long pos = Math.max(0, player.getCurrentPosition());
            if (validDur > 0 && pos > validDur) pos = validDur;
            lastPositionMs = pos;
            lastDurationMs = validDur;
            lastPlaying = player.isPlaying();
        } else {
            lastPlaying = false;
        }
        lastSnapshotAtMs = SystemClock.elapsedRealtime();
    }

    private long currentPositionMs() {
        if (Looper.myLooper() == Looper.getMainLooper() && player != null && prepared) {
            long pos = Math.max(0, player.getCurrentPosition());
            long dur = player.getDuration();
            if (dur != C.TIME_UNSET && dur > 0 && pos > dur) pos = dur;
            return pos;
        }
        if (!prepared) return 0;
        long pos = lastPositionMs;
        if (lastPlaying) {
            long delta = Math.max(0, SystemClock.elapsedRealtime() - lastSnapshotAtMs);
            pos += delta;
            long dur = lastDurationMs;
            if (dur > 0 && pos > dur) pos = dur;
        }
        return pos;
    }

    private long currentDurationMs() {
        if (Looper.myLooper() == Looper.getMainLooper() && player != null && prepared) {
            long dur = player.getDuration();
            return dur != C.TIME_UNSET && dur > 0 ? dur : 0;
        }
        return prepared ? lastDurationMs : 0;
    }

    JSONObject positionState() {
        JSONObject s=new JSONObject();
        try { s.put("position",currentPositionMs()).put("duration",currentDurationMs()).put("playing",isPlaying()); } catch(Exception ignored) {}
        return s;
    }

    /** 当前这首实际用的档位（本地下载时会写 local）。 */
    String servedQuality = "";

    JSONObject state() {
        JSONObject s=new JSONObject();
        try { s.put("queue",queue).put("index",index).put("playing",isPlaying()).put("loading",loading).put("error",error).put("mode",mode).put("sleepAt",sleepAt).put("position",currentPositionMs()).put("duration",currentDurationMs()).put("quality",servedQuality); } catch(Exception ignored){}
        return s;
    }

    void persist() {
        int pos = (int) currentPositionMs();
        getSharedPreferences("player",MODE_PRIVATE).edit().putString("queue",queue.toString()).putInt("index",index).putString("mode",mode).putInt("position",pos).apply();
    }

    void changed() { sendBroadcast(new Intent(EVENT).setPackage(getPackageName())); }

    final Runnable tick=new Runnable(){
        public void run(){
            if(sleepAt>0&&System.currentTimeMillis()>=sleepAt){sleepAt=0;pause();}
            updateSnapshot();
            if(isPlaying()){
                updateSession();
                if(System.currentTimeMillis()-lastPersistAt>3000){lastPersistAt=System.currentTimeMillis();persist();}
            }
            handler.postDelayed(this,250);
        }
    };

    void updateSession() {
        long actions=PlaybackState.ACTION_PLAY|PlaybackState.ACTION_PAUSE|PlaybackState.ACTION_PLAY_PAUSE|PlaybackState.ACTION_SKIP_TO_NEXT|PlaybackState.ACTION_SKIP_TO_PREVIOUS|PlaybackState.ACTION_SEEK_TO;
        session.setPlaybackState(new PlaybackState.Builder().setActions(actions).setState(isPlaying()?PlaybackState.STATE_PLAYING:PlaybackState.STATE_PAUSED,currentPositionMs(),isPlaying()?1:0).build());
        JSONObject t=queue.optJSONObject(index);
        if(t!=null)session.setMetadata(new MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE,t.optString("name")).putString(MediaMetadata.METADATA_KEY_ARTIST,t.optString("artist")).putLong(MediaMetadata.METADATA_KEY_DURATION,currentDurationMs()).build());
    }

    void showNotification() {
        if(session==null)return;
        updateSession(); JSONObject t=queue.optJSONObject(index);
        Notification n=new Notification.Builder(this,"playback").setSmallIcon(R.drawable.ic_music).setContentTitle(t==null?"Antunes":t.optString("name")).setContentText(t==null?"Antunes":t.optString("artist")).setVisibility(Notification.VISIBILITY_PUBLIC).setOngoing(isPlaying()).setContentIntent(PendingIntent.getActivity(this,0,new Intent(this,MainActivity.class),PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT))
            .addAction(new Notification.Action.Builder(null,"上一首",pending("previous",1)).build())
            .addAction(new Notification.Action.Builder(null,isPlaying()?"暂停":"播放",pending("toggle",2)).build())
            .addAction(new Notification.Action.Builder(null,"下一首",pending("next",3)).build())
            .setStyle(new Notification.MediaStyle().setMediaSession(session.getSessionToken()).setShowActionsInCompactView(0,1,2)).build();
        startForeground(1,n);
    }

    PendingIntent pending(String action,int id){return PendingIntent.getService(this,id,new Intent(this,PlaybackService.class).putExtra("action",action),PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);}

    void applyEQ(){
        if(player==null||!prepared)return;
        int sessionId = player.getAudioSessionId();
        if (sessionId == C.AUDIO_SESSION_ID_UNSET || sessionId == 0) return;
        try{
            if(equalizer!=null)equalizer.release();
            equalizer=new Equalizer(0,sessionId);
            android.content.SharedPreferences p=getSharedPreferences("player",MODE_PRIVATE);
            JSONArray levels=new JSONArray(p.getString("eq","[]"));
            short[] range=equalizer.getBandLevelRange();
            for(short b=0;b<equalizer.getNumberOfBands();b++) {
                double frequency=equalizer.getCenterFreq(b)/1000.0;
                double[] centers={31,62,125,250,500,1000,2000,4000,8000,16000}; int nearest=0;
                for(int i=1;i<centers.length;i++)if(Math.abs(Math.log(frequency/centers[i]))<Math.abs(Math.log(frequency/centers[nearest])))nearest=i;
                int db=levels.optInt(nearest,0)*100;equalizer.setBandLevel(b,(short)Math.max(range[0],Math.min(range[1],db)));
            }
            equalizer.setEnabled(p.getBoolean("eqEnabled",false));
        }catch(Exception e){error="当前设备不支持音效处理";changed();}
    }

    void releasePlayer(){
        if(equalizer!=null){equalizer.release();equalizer=null;}
        if(player!=null){player.release();player=null;}
        prepared=false;
        lastPlaying=false;
    }

    @Override public void onDestroy(){
        generation++;
        handler.removeCallbacksAndMessages(null);
        releaseTransitionWakeLock();
        releasePlayer();
        worker.shutdownNow();
        if(session!=null)session.release();
        if(audio!=null&&focus!=null)audio.abandonAudioFocusRequest(focus);
        try{unregisterReceiver(noisy);}catch(Exception ignored){}
        current=null;
        super.onDestroy();
    }
}
