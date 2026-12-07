package com.antunes.app;

import android.app.*;
import android.content.*;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.ImageDecoder;
import android.os.*;
import android.util.Log;
import android.view.*;
import android.webkit.*;
import org.json.*;
import java.io.*;
import java.net.*;
import java.util.*;
import java.util.concurrent.*;

public class MainActivity extends Activity {
    android.widget.FrameLayout rootContainer;
    WebView web;
    WebView qqEmbeddedWeb;
    MusicApi api;
    PlaybackSources playbackSources;
    CustomSourceManager customSources;
    QQMusicAuth qqAuth;
    ExtraPlatformAuth extraAuth;
    QishuiPassportWeb qishuiPassport;
    final ExecutorService network=Executors.newFixedThreadPool(4);
    final Handler ui=new Handler(Looper.getMainLooper());
    boolean destroyed=false;
    private int renderCrashCount=0;
    private boolean safeNoBlur=false;
    private Object backInvokedCallback;
    private static final int PLAYLIST_COVER_REQUEST=42;
    private static final int CUSTOM_SOURCE_PICK_REQUEST=43;
    private String coverPickerRequest;
    private long coverPickerSession;
    private String customSourcePickerRequest;
    final BroadcastReceiver playback=new BroadcastReceiver(){public void onReceive(Context c,Intent i){emitState();}};
    @Override public void onCreate(Bundle saved){
        super.onCreate(saved);
        try{
            api=MusicApi.shared(this);
            playbackSources=new PlaybackSources(this);
            customSources=CustomSourceManager.shared(this);
            qqAuth=QQMusicAuth.shared(this);
            extraAuth=ExtraPlatformAuth.shared(this);
            if(extraAuth.isLoggedIn()){
                if(api.loggedIn())api.deactivateForSwitch();
                if(qqAuth.isLoggedIn())qqAuth.deactivateForSwitch();
            }else if(qqAuth.isLoggedIn()&&api.loggedIn()){
                api.deactivateForSwitch();
            }
            playbackSources.setScope(currentPlaybackScope());
        }catch(Exception e){new AlertDialog.Builder(this).setMessage("登录存储读取失败，请重启后重试。原有数据已保留。").setPositiveButton("关闭",(d,w)->finish()).show();return;}
        safeNoBlur=getSharedPreferences("ui_guard",MODE_PRIVATE).getBoolean("no_blur",false);
        getWindow().setStatusBarColor(Color.TRANSPARENT);getWindow().setNavigationBarColor(Color.TRANSPARENT);
        getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LAYOUT_STABLE|View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN|View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION|View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
        try{getWindow().setNavigationBarContrastEnforced(false);}catch(Throwable ignored){}
        rootContainer=new android.widget.FrameLayout(this);
        setContentView(rootContainer);
        rootContainer.setOnApplyWindowInsetsListener((v,wi)->{applySafeAreaInsets(wi);return wi;});
        initMainWebView();
        if(Build.VERSION.SDK_INT>=Build.VERSION_CODES.TIRAMISU){
            registerReceiver(playback,new IntentFilter(PlaybackService.EVENT),RECEIVER_NOT_EXPORTED);
        }else{
            registerReceiver(playback,new IntentFilter(PlaybackService.EVENT));
        }
        if(Build.VERSION.SDK_INT>=Build.VERSION_CODES.TIRAMISU){
            android.window.OnBackInvokedCallback cb=this::handleSystemBack;
            backInvokedCallback=cb;
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,cb);
        }
        web.loadUrl("https://app.kumone.local/");
        ui.post(tick);
    }
    private void initMainWebView(){
        if(destroyed||rootContainer==null)return;
        if(web!=null){
            try{
                rootContainer.removeView(web);
                web.removeJavascriptInterface("KumoneNative");
                web.destroy();
            }catch(Exception ignored){}
            web=null;
        }
        WebView w=new WebView(this);
        w.setBackgroundColor(Color.WHITE);
        WebSettings settings=w.getSettings();settings.setJavaScriptEnabled(true);settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);settings.setAllowContentAccess(false);settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        settings.setMediaPlaybackRequiresUserGesture(true);settings.setSupportMultipleWindows(false);
        WebView.setWebContentsDebuggingEnabled(BuildConfig.DEBUG);
        w.addJavascriptInterface(new Bridge(),"KumoneNative");
        w.setWebViewClient(new WebViewClient(){
            @Override public boolean shouldOverrideUrlLoading(WebView view,WebResourceRequest req){return !"app.kumone.local".equals(req.getUrl().getHost());}
            @Override public WebResourceResponse shouldInterceptRequest(WebView view,WebResourceRequest req){
                if(!"app.kumone.local".equals(req.getUrl().getHost()))return null;
                String path=req.getUrl().getPath();
                if(path==null||path.contains(".."))return empty(403);
                if(path.equals("/"))path="/index.html";
                try{
                    String mime=(path.endsWith(".js")||path.endsWith(".mjs"))?"text/javascript":path.endsWith(".css")?"text/css":path.endsWith(".png")?"image/png":path.endsWith(".txt")?"text/plain":"text/html";
                    // 调试包优先读 files/hot/ 下的同名文件：改完资源 adb push 进这个目录再刷新页面即生效，不必重装
                    File hot=new File(new File(getFilesDir(),"hot"),path.substring(1));
                    if(BuildConfig.DEBUG&&hot.isFile())return new WebResourceResponse(mime,"UTF-8",new FileInputStream(hot));
                    return new WebResourceResponse(mime,"UTF-8",getAssets().open(path.substring(1)));
                }catch(Exception e){return empty(404);}
            }
            @Override public void onPageFinished(WebView view,String url){
                applySafeAreaInsets(null);
                if(safeNoBlur&&web!=null){
                    web.evaluateJavascript("document.documentElement.classList.add('safe-no-blur');",null);
                }
                emitState();
            }
            @Override public boolean onRenderProcessGone(WebView view,RenderProcessGoneDetail detail){
                Log.e("Antunes","Main WebView render process gone, didCrash="+(detail!=null&&detail.didCrash()));
                if(destroyed)return true;
                renderCrashCount++;
                safeNoBlur=true;
                getSharedPreferences("ui_guard",MODE_PRIVATE).edit().putBoolean("no_blur",true).apply();
                if(web==view){
                    try{
                        if(rootContainer!=null)rootContainer.removeView(view);
                        view.removeJavascriptInterface("KumoneNative");
                        view.destroy();
                    }catch(Exception ignored){}
                    web=null;
                }else{
                    try{view.destroy();}catch(Exception ignored){}
                }
                closeQQWebView();
                if(qishuiPassport!=null)qishuiPassport.close();
                if(renderCrashCount<=3){
                    ui.post(()->{
                        if(destroyed)return;
                        initMainWebView();
                        if(web!=null)web.loadUrl("https://app.kumone.local/");
                    });
                }else{
                    ui.post(()->{
                        if(destroyed||isFinishing())return;
                        new AlertDialog.Builder(MainActivity.this)
                            .setMessage("页面渲染异常，请尝试重新加载。")
                            .setPositiveButton("重新加载",(d,which)->{
                                if(destroyed)return;
                                renderCrashCount=0;
                                initMainWebView();
                                if(web!=null)web.loadUrl("https://app.kumone.local/");
                            })
                            .setNegativeButton("关闭",(d,which)->finish())
                            .show();
                    });
                }
                return true;
            }
        });
        web=w;
        rootContainer.addView(w,new android.widget.FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,ViewGroup.LayoutParams.MATCH_PARENT));
    }
    private void applySafeAreaInsets(WindowInsets wi){
        if(destroyed||web==null)return;
        WindowInsets insets=wi;
        if(insets==null){
            View decor=getWindow().getDecorView();
            if(decor!=null)insets=decor.getRootWindowInsets();
        }
        if(insets==null)return;
        final int top;
        final int bottom;
        if(Build.VERSION.SDK_INT>=Build.VERSION_CODES.R){
            android.graphics.Insets sys=insets.getInsets(WindowInsets.Type.systemBars());
            top=sys.top;
            bottom=sys.bottom;
        }else{
            top=insets.getSystemWindowInsetTop();
            bottom=insets.getSystemWindowInsetBottom();
        }
        float density=getResources().getDisplayMetrics().density;
        if(density<=0f)density=1f;
        web.evaluateJavascript("document.documentElement.style.setProperty('--safe-top','"+(top/density)+"px');document.documentElement.style.setProperty('--safe-bottom','"+(bottom/density)+"px');",null);
    }
    private WebResourceResponse empty(int status){return new WebResourceResponse("text/plain","UTF-8",status,status==404?"Not Found":"Forbidden",Map.of(),new ByteArrayInputStream(new byte[0]));}
    private void reply(String id,Object data,String error){
        try{JSONObject result=new JSONObject().put("id",id).put("data",data==null?JSONObject.NULL:data).put("error",error==null?JSONObject.NULL:error);evaluate("window.dispatchEvent(new CustomEvent('native-reply',{detail:"+result+"}));");}catch(JSONException ignored){}
    }
    void evaluate(String js){ui.post(()->{if(!destroyed&&web!=null)web.evaluateJavascript(js,null);});}
    void emitState(){PlaybackService s=PlaybackService.current;if(s!=null)evaluate("window.dispatchEvent(new CustomEvent('playback',{detail:"+s.state()+"}));");}
    final Runnable tick=new Runnable(){public void run(){if(destroyed)return;emitState();ui.postDelayed(this,500);}};
    class Bridge{
        @JavascriptInterface public void call(String id,String operation,String raw){
            if(destroyed||id==null||operation==null||raw==null||id.length()>100||raw.length()>2*1024*1024)return;
            final long requestSession=api.sessionEpoch();
            if ("beginAccountLogin".equals(operation) || "cancelAccountLogin".equals(operation)) {
                try {
                    String attempt = new JSONObject(raw).getString("attempt");
                    if ("beginAccountLogin".equals(operation)) api.beginLogin(attempt, requestSession);
                    else api.cancelLogin(attempt);
                    reply(id, new JSONObject(), null);
                } catch (Exception e) { reply(id, null, "登录状态已改变，请重试"); }
                return;
            }
            if(network.isShutdown())return;
            try{
            network.execute(()->{try{
                JSONObject a=new JSONObject(raw);Object result=new JSONObject();
                switch(operation){
                    case "status":result=api.status();break;
                    case "playbackSources":result=playbackSources.settings();break;
                    case "playbackSourceOptions":{
                        playbackSources.setOptions(a);result=playbackSources.settings();break;
                    }
                    case "customSourcesList":
                        customSources.loadEnabledAsync();
                        result=customSources.snapshot();
                        break;
                    case "customSourceImportUrl":
                        result=customSources.importOnline(a.getString("url"));
                        break;
                    case "customSourcePickFile":
                        ui.post(()->pickCustomSourceFiles(id));
                        return;
                    case "customSourceToggle":
                        customSources.setEnabled(a.getString("id"),a.getBoolean("enabled"));
                        result=customSources.snapshot();
                        break;
                    case "customSourceMove":
                        customSources.move(a.getString("id"),a.getInt("delta"));
                        result=customSources.snapshot();
                        break;
                    case "customSourceRemove":
                        customSources.remove(a.getString("id"));
                        result=customSources.snapshot();
                        break;
                    case "customSourceReload":
                        customSources.reload(a.getString("id"));
                        result=customSources.snapshot();
                        break;
                    case "customSourceMeasureLatency":
                        result=customSources.measureLatency(a.getString("id"));
                        break;
                    case "customSourceMeasureAll":
                        result=customSources.measureAllLatencies();
                        break;
                    case "request":result=api.request(a.getString("path"),a.optJSONObject("payload")==null?new JSONObject():a.getJSONObject("payload"),requestSession);break;
                    case "pickPlaylistCover":ui.post(()->pickPlaylistCover(id,requestSession));return;
                    case "updatePlaylistCover":result=api.updatePlaylistCover(a.getLong("id"),a.getString("jpeg"),requestSession);break;
                    case "cookieLogin":api.cookieLogin(a.getString("cookie"),a.getString("attempt"),requestSession,qqAuth.savedCount()+extraAuth.savedCount());qqAuth.deactivateForSwitch();extraAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "finishAccountLogin":api.finishLogin(a.getString("attempt"),requestSession,qqAuth.savedCount()+extraAuth.savedCount());qqAuth.deactivateForSwitch();extraAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "accountLogin": {
                        String path=a.getString("path");
                        JSONObject login=api.loginRequest(path,a.getJSONObject("payload"),a.getString("attempt"),requestSession);
                        // A login result may include account details or credentials; the WebView only needs its status.
                        result=new JSONObject().put("code",login.optInt("code"));
                        if(path.equals("/login/qrcode/unikey"))((JSONObject)result).put("unikey",login.getString("unikey"));
                        break;
                    }
                    case "listAccounts": {
                        JSONArray combined=new JSONArray();
                        JSONArray ne=api.listAccounts();
                        for(int i=0;i<ne.length();i++)combined.put(ne.getJSONObject(i));
                        JSONArray qq=qqAuth.listAccounts();
                        for(int i=0;i<qq.length();i++)combined.put(qq.getJSONObject(i));
                        JSONArray extra=extraAuth.listAccounts();
                        for(int i=0;i<extra.length();i++)combined.put(extra.getJSONObject(i));
                        result=combined;
                        break;
                    }
                    case "switchAccount":api.switchAccount(a.getLong("id"),requestSession);qqAuth.deactivateForSwitch();extraAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "removeAccount":api.removeAccount(a.getLong("id"),requestSession);break;
                    case "logout":api.logout(requestSession);ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "qqStatus":result=qqAuth.status();break;
                    case "qqRefreshNickname":result=qqAuth.refreshActiveNickname(a.optString("uin"));break;
                    case "qqWebEmbed":ui.post(()->embedQQWebView(id,a));return;
                    case "qqWebSync":ui.post(()->syncQQWebView(id));return;
                    case "qqWebClose":ui.post(()->{closeQQWebView();reply(id,new JSONObject(),null);});return;
                    case "qqQrStart":result=qqAuth.qrStart(a.optString("channel","qq"));break;
                    case "qqQrPoll": {
                        JSONObject qrRes=qqAuth.qrPoll(a.optString("channel","qq"),api.savedAccountCount()+extraAuth.savedCount());
                        result=qrRes;
                        if("success".equals(qrRes.optString("status",""))){
                            api.deactivateForSwitch();extraAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());
                        }
                        break;
                    }
                    case "qqQrCancel":qqAuth.cancelQrLogin();result=new JSONObject();break;
                    case "qqCookieLogin":result=qqAuth.loginWithCookieHeader(a.getString("cookie"),api.savedAccountCount()+extraAuth.savedCount());api.deactivateForSwitch();extraAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "qqSwitchAccount":result=qqAuth.switchAccount(a.getString("uin"));api.deactivateForSwitch();extraAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "qqRemoveAccount":qqAuth.removeAccount(a.getString("uin"));break;
                    case "qqLogout":result=qqAuth.logout();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "extraStatus":result=extraAuth.status();break;
                    case "extraRefreshProfile":result=extraAuth.refreshActiveProfile(a.optString("id"));break;
                    case "extraRefreshMembership":result=extraAuth.refreshMembership();break;
                    case "extraQrStart": {
                        String p=a.getString("platform");
                        if("qishui".equals(p)){
                            if(qishuiPassport==null)qishuiPassport=new QishuiPassportWeb(MainActivity.this,rootContainer);
                            result=qishuiPassport.startQR();
                        }else{
                            result=extraAuth.qrStart(p);
                        }
                        break;
                    }
                    case "extraQrCancel": {
                        if(qishuiPassport!=null)qishuiPassport.close();
                        break;
                    }
                    case "extraQrPoll": {
                        String p=a.getString("platform");
                        JSONObject polled;
                        if("qishui".equals(p)){
                            if(qishuiPassport==null)qishuiPassport=new QishuiPassportWeb(MainActivity.this,rootContainer);
                            polled=qishuiPassport.pollQR(a.getString("key"),extraAuth,api.savedAccountCount()+qqAuth.savedCount());
                        }else{
                            polled=extraAuth.qrPoll(p,a.getString("key"),api.savedAccountCount()+qqAuth.savedCount());
                        }
                        if("success".equals(polled.optString("state"))){
                            api.deactivateForSwitch();qqAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());
                        }
                        result=polled;
                        break;
                    }
                    case "extraCookieLogin":result=extraAuth.cookieLogin(a.getString("platform"),a.getString("cookie"),api.savedAccountCount()+qqAuth.savedCount());api.deactivateForSwitch();qqAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "extraSwitchAccount":result=extraAuth.switchAccount(a.getString("id"));api.deactivateForSwitch();qqAuth.deactivateForSwitch();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "extraRemoveAccount":extraAuth.removeAccount(a.getString("id"));break;
                    case "extraLogout":result=extraAuth.logout();ui.post(()->resetPlaybackAfterAccountChange());break;
                    case "extraHome":result=extraAuth.fetchHome();break;
                    case "extraExplore":result=extraAuth.fetchExplore(a.optString("category","推荐歌单"),a.optInt("offset",0),a.optJSONArray("exposureIds"));break;
                    case "extraQishuiSceneFeed":result=extraAuth.fetchQishuiSceneFeed(a.optString("mode","default"),a.optInt("sceneId",-1));break;
                    case "extraDaily":result=extraAuth.fetchDaily();break;
                    case "extraFm":result=extraAuth.fetchFM();break;
                    case "extraRank":result=extraAuth.fetchRank(a.optBoolean("week",true));break;
                    case "extraCloud":result=extraAuth.fetchCloud();break;
                    case "extraLibrary":result=extraAuth.fetchLibrary();break;
                    case "extraSearch":result=extraAuth.search(a.getString("query"),a.optInt("type",1),a.optInt("limit",30),a.optString("platform",""));break;
                    case "extraQishuiRadioTracks":result=extraAuth.fetchQishuiRadioTracks(a.optString("id",""));break;
                    case "imageSamples":result=MusicApi.imageSamples(a.optString("url",""),a.optInt("size",16));break;
                    case "extraPlaylistDetail":result=extraAuth.fetchPlaylistDetail(a.getString("id"),a.optBoolean("isToplist",false),a.optString("listId",""),a.optString("specialId",""),a.optInt("sourceType",0),a.optString("platform",""));break;
                    case "extraLyric":result=extraAuth.fetchLyrics(a.optJSONObject("track"));break;
                    case "fallbackLyric":result=extraAuth.fetchFallbackLyrics(a.optJSONObject("track"),a.optString("source","auto"));break;
                    case "extraComments":result=extraAuth.fetchComments(a.optJSONObject("track"));break;
                    case "extraCreatePlaylist":result=extraAuth.createPlaylist(a.optString("name",""),a.optBoolean("isPrivate",false));break;
                    case "extraDeletePlaylist":result=extraAuth.deletePlaylist(a.optJSONObject("playlist"));break;
                    case "extraRenamePlaylist":result=extraAuth.renamePlaylist(a.optJSONObject("playlist"),a.optString("name",""));break;
                    case "extraPlaylistTracks":result=extraAuth.playlistTracks(a.optJSONObject("playlist"),a.optJSONArray("tracks"),a.optBoolean("add",true));break;
                    case "extraUpdatePlaylistCover":result=extraAuth.updatePlaylistCover(a.getString("id"),a.getString("jpeg"));break;
                    case "qqLibrary":result=qqAuth.fetchLibrary();break;
                    case "qqPlaylistDetail":result=qqAuth.fetchPlaylistDetail(a.getString("id"));break;
                    case "qqLyric":result=qqAuth.fetchLyrics(a.getString("mid"));break;
                    case "qqHome":result=qqAuth.fetchHome();break;
                    case "qqExplore":result=qqAuth.fetchExplore(a.optString("category","推荐歌单"),a.optInt("offset",0));break;
                    case "qqToplistDetail":result=qqAuth.fetchToplistDetail(Integer.parseInt(a.getString("id")));break;
                    case "qqFm":result=qqAuth.fetchFM();break;
                    case "qqListenRank":result=qqAuth.fetchListeningRank(a.optBoolean("week",true));break;
                    case "qqSearch":result=qqAuth.search(a.getString("query"),a.optInt("type",1),a.optInt("limit",30));break;
                    case "qqAlbumDetail":result=qqAuth.fetchAlbumDetail(a.getString("mid"));break;
                    case "qqArtistDetail":result=qqAuth.fetchArtistDetail(a.getString("mid"));break;
                    case "qqComments":result=qqAuth.fetchComments(a.getLong("id"),a.optInt("page",0));break;
                    case "qqPrivateSessions":result=qqAuth.fetchPrivateSessions(a.optInt("size",30));break;
                    case "qqPrivateMessages":result=qqAuth.fetchPrivateMessages(a.optString("sessionId",""),a.optString("userId",""),a.optInt("size",50));break;
                    case "qqSendPrivateMessage":result=qqAuth.sendPrivateMessage(a.optString("sessionId",""),a.optString("userId",""),a.optString("text",""));break;
                    case "qqCreatePlaylist":result=qqAuth.createPlaylist(a.getString("name"));break;
                    case "qqDeletePlaylist":result=qqAuth.deletePlaylist(a.getInt("dirid"));break;
                    case "qqUpdatePlaylist":result=qqAuth.updatePlaylistInfo(a.getInt("dirid"),a.optString("name",""),a.optString("desc",""));break;
                    case "qqUpdatePlaylistCover":result=qqAuth.updatePlaylistCover(a.getString("id"),a.getInt("dirid"),a.getString("jpeg"));break;
                    case "qqPlaylistSongs":result=qqAuth.modifyPlaylistSongs(a.getInt("dirid"),a.optLong("tid",0L),a.getJSONArray("songIds"),a.optBoolean("add",true));break;
                    case "qqSubscribePlaylist":result=qqAuth.subscribePlaylist(a.getString("id"),a.optBoolean("subscribe",true));break;
                    case "qqCollections":result=qqAuth.fetchCollections();break;
                    case "qqLikeComment":result=qqAuth.likeComment(a.getLong("songId"),a.getString("commentId"),a.optBoolean("like",true));break;
                    case "state":
                        if(PlaybackService.current!=null)result=PlaybackService.current.state();
                        else {android.content.SharedPreferences p=getSharedPreferences("player",MODE_PRIVATE);result=new JSONObject().put("queue",new JSONArray(p.getString("queue","[]"))).put("index",p.getInt("index",0)).put("mode",p.getString("mode","list")).put("playing",false).put("position",p.getInt("position",0)).put("duration",0);}
                        break;
                    case "control":ui.post(()->{if(requestSession==api.sessionEpoch())control(a);});break;
                    // 音质七档（与 MeloX 一致）：写进偏好，播放时按档位请求，
                    // 拿不到会自动往下降。
                    case "quality":getSharedPreferences("player",MODE_PRIVATE).edit().putString("quality",MusicApi.normalizeQuality(a.optString("value"))).apply();break;
                    case "downloadQuality":getSharedPreferences("player",MODE_PRIVATE).edit().putString("download_quality",MusicApi.normalizeQuality(a.optString("value"))).apply();break;
                    case "eq":
                        JSONArray bands=a.getJSONArray("bands");if(bands.length()!=10)throw new Exception("音效参数无效");for(int n=0;n<10;n++)if(Math.abs(bands.getInt(n))>12)throw new Exception("音效参数无效");
                        getSharedPreferences("player",MODE_PRIVATE).edit().putString("eq",bands.toString()).putBoolean("eqEnabled",a.optBoolean("enabled")).apply();ui.post(()->{if(PlaybackService.current!=null)PlaybackService.current.applyEQ();});break;
                    case "downloads":result=downloads();break;
                    case "saveLyric":saveLyric(a.getString("id"),a.getString("text"));break;
                    case "lyric":result=readLyric(a.getString("id"));break;
                    case "lyricStats":result=lyricStats();break;
                    case "clearLyrics":clearLyrics();break;
                    case "download":result=download(a.getJSONObject("track"),requestSession);break;
                    case "deleteDownload":
                        long songId=a.getLong("id");if(songId<=0)throw new Exception("歌曲无效");
                        String delPlatform=a.optString("platform","");
                        if(delPlatform.isEmpty()&&extraAuth!=null&&extraAuth.isLoggedIn())delPlatform=extraAuth.activePlatform();
                        boolean qqDel="qq".equals(delPlatform)||(qqAuth!=null&&qqAuth.isLoggedIn());
                        boolean extraDel="kugou".equals(delPlatform)||"qishui".equals(delPlatform)||"bodian".equals(delPlatform);
                        String delKey=extraDel&&new File(getFilesDir(),"audio/"+delPlatform+"_"+songId+".audio").exists()?(delPlatform+"_"+songId):(qqDel&&new File(getFilesDir(),"audio/qq_"+songId+".audio").exists()?("qq_"+songId):String.valueOf(songId));
                        File audio=new File(getFilesDir(),"audio/"+delKey+".audio");if(audio.exists()&&!audio.delete())throw new IOException("文件删除失败");
                        File meta=new File(getFilesDir(),"audio/"+delKey+".json");if(meta.exists()&&!meta.delete())throw new IOException("元数据删除失败");
                        File merged=new File(getFilesDir(),"audio/"+delKey+".txt");if(merged.exists())merged.delete();
                        File stray=new File(lyricsDir(),delKey+".txt");if(stray.exists())stray.delete();
                        break;
                    case "openUrl":
                        String href=a.optString("url","");
                        if(href.startsWith("https://")||href.startsWith("http://")){
                            ui.post(()->{ try{ startActivity(new Intent(Intent.ACTION_VIEW,android.net.Uri.parse(href))); }catch(Exception ignored){} });
                        }
                        break;
                    case "theme":ui.post(()->{if(destroyed||web==null)return;boolean dark=a.optBoolean("dark");getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LAYOUT_STABLE|View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN|View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION|(dark?0:View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR));web.setBackgroundColor(dark?Color.rgb(18,18,20):Color.WHITE);});break;
                    case "moveToBack":ui.post(()->moveTaskToBack(true));break;
                    default:throw new Exception("未识别的操作");
                }
                reply(id,result,null);
            }catch(Throwable e){String message=(operation.equals("cookieLogin"))?"Cookie 登录验证失败，请检查后重试":e instanceof SocketTimeoutException?"网络连接超时，请重试":e.getMessage();reply(id,null,message==null?"操作失败，请重试":message);}});
            }catch(RejectedExecutionException ignored){}
        }
    }
    private void pickPlaylistCover(String request, long session){
        if(coverPickerRequest!=null){reply(request,null,"正在选择封面");return;}
        if(session!=api.sessionEpoch()||(!api.loggedIn()&&!qqAuth.isLoggedIn())){reply(request,null,"登录状态已改变，请重试");return;}
        Intent picker=new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("image/*");
        try{
            coverPickerRequest=request;coverPickerSession=session;
            startActivityForResult(picker,PLAYLIST_COVER_REQUEST);
        }catch(ActivityNotFoundException e){coverPickerRequest=null;reply(request,null,"找不到照片选择器");}
    }

    private void pickCustomSourceFiles(String request){
        if(customSourcePickerRequest!=null){reply(request,null,"正在选择脚本文件");return;}
        Intent picker=new Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true);
        try{
            customSourcePickerRequest=request;
            startActivityForResult(picker,CUSTOM_SOURCE_PICK_REQUEST);
        }catch(ActivityNotFoundException e){customSourcePickerRequest=null;reply(request,null,"找不到文件选择器");}
    }

    @Override protected void onActivityResult(int code,int result,Intent data){
        super.onActivityResult(code,result,data);
        if(code==CUSTOM_SOURCE_PICK_REQUEST&&customSourcePickerRequest!=null){
            String request=customSourcePickerRequest;customSourcePickerRequest=null;
            if(result!=RESULT_OK||data==null){reply(request,null,null);return;}
            network.execute(()->{
                try{
                    java.util.List<android.net.Uri> uris=new java.util.ArrayList<>();
                    if(data.getClipData()!=null){
                        for(int i=0;i<data.getClipData().getItemCount();i++) uris.add(data.getClipData().getItemAt(i).getUri());
                    }else if(data.getData()!=null){
                        uris.add(data.getData());
                    }
                    int ok=0;
                    StringBuilder errs=new StringBuilder();
                    for(android.net.Uri u:uris){
                        String name="script.js";
                        try(android.database.Cursor c=getContentResolver().query(u,new String[]{android.provider.OpenableColumns.DISPLAY_NAME},null,null,null)){
                            if(c!=null&&c.moveToFirst()){String n=c.getString(0);if(n!=null&&!n.isEmpty())name=n;}
                        }catch(Exception ignored){}
                        try(InputStream in=getContentResolver().openInputStream(u)){
                            if(in==null)throw new IOException("无法读取文件");
                            byte[] bytes=CustomSourceManager.readBytes(in,5*1024*1024+1);
                            customSources.importScriptBytes(bytes,name,"");
                            ok++;
                        }catch(Throwable ex){
                            if(errs.length()>0)errs.append("\n");
                            errs.append(name).append("：").append(ex.getMessage()!=null?ex.getMessage():ex.getClass().getSimpleName());
                        }
                    }
                    if(ok==0&&errs.length()>0)throw new IOException(errs.toString());
                    reply(request,new JSONObject().put("count",ok).put("errors",errs.toString()).put("sources",customSources.snapshot()),null);
                }catch(Exception e){reply(request,null,e.getMessage()!=null?e.getMessage():"导入失败");}
            });
            return;
        }
        if(code!=PLAYLIST_COVER_REQUEST||coverPickerRequest==null)return;
        String request=coverPickerRequest;long session=coverPickerSession;coverPickerRequest=null;
        if(result!=RESULT_OK||data==null||data.getData()==null){reply(request,null,null);return;}
        network.execute(()->{
            try{
                if(session!=api.sessionEpoch())throw new IOException("登录状态已改变，请重试");
                Bitmap bitmap=ImageDecoder.decodeBitmap(ImageDecoder.createSource(getContentResolver(),data.getData()),(decoder,info,source)->{
                    int width=info.getSize().getWidth(),height=info.getSize().getHeight();
                    double scale=Math.min(1,1280.0/Math.max(width,height));
                    decoder.setTargetSize(Math.max(1,(int)(width*scale)),Math.max(1,(int)(height*scale)));
                    decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
                });
                int side=Math.min(bitmap.getWidth(),bitmap.getHeight());
                Bitmap square=Bitmap.createBitmap(bitmap,(bitmap.getWidth()-side)/2,(bitmap.getHeight()-side)/2,side,side);
                if(side>640)square=Bitmap.createScaledBitmap(square,640,640,true);
                ByteArrayOutputStream out=new ByteArrayOutputStream();
                if(!square.compress(Bitmap.CompressFormat.JPEG,86,out)||out.size()>MusicApi.MAX_COVER_BYTES)throw new IOException("图片过大");
                if(session!=api.sessionEpoch())throw new IOException("登录状态已改变，请重试");
                reply(request,android.util.Base64.encodeToString(out.toByteArray(),android.util.Base64.NO_WRAP),null);
            }catch(Exception e){reply(request,null,session!=api.sessionEpoch()?"登录状态已改变，请重试":"读取图片失败，请换一张照片");}
        });
    }

    /// 播放来源跟着账号走：scope = "平台:账号id"（网易云用数字 uid）。
    private String currentPlaybackScope(){
        String id = extraAuth.activeScope();
        if (!id.isEmpty()) return extraAuth.activePlatform() + ":" + id;
        long uid = api.activeAccountId();
        return "netease:" + (uid > 0 ? uid : 0);
    }

    private void resetPlaybackAfterAccountChange() {
        playbackSources.setScope(currentPlaybackScope());
        PlaybackService playback = PlaybackService.current;
        if (playback != null) playback.clearForAccountChange();
        else getSharedPreferences("player", MODE_PRIVATE).edit().remove("queue").remove("index").remove("position").apply();
    }

    void control(JSONObject a){
        String action=a.optString("action");
        if(!Set.of("queue","replaceQueue","toggle","pause","next","previous","seek","mode","sleep","remove","reload").contains(action))return;
        Intent intent=new Intent(this,PlaybackService.class).putExtra("action",action).putExtra("value",a.optLong("value",0)).putExtra("mode",a.optString("mode","list"));
        if(action.equals("queue")||action.equals("replaceQueue")){JSONArray q=a.optJSONArray("queue");if(q==null||q.length()==0)return;intent.putExtra("queue",q.toString()).putExtra("index",a.optInt("index",0));}
        // 手动换档位：这一次跳过本地文件，按新档位重新取网络地址。
        if(action.equals("reload"))intent.putExtra("force",a.optBoolean("force",true));
        if(PlaybackService.current==null&&!action.equals("queue"))return;
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)!=android.content.pm.PackageManager.PERMISSION_GRANTED)requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS},11);
        try{startForegroundService(intent);}catch(Exception e){evaluate("window.dispatchEvent(new CustomEvent('native-error',{detail:'播放服务启动失败'}));");}
    }
    File lyricsDir(){File dir=new File(getFilesDir(),"lyrics");if(!dir.isDirectory())dir.mkdirs();return dir;}
    File audioDir(){File dir=new File(getFilesDir(),"audio");if(!dir.isDirectory())dir.mkdirs();return dir;}
    // 已下载歌曲的歌词合并进下载（audio 目录），只有「听过但没下载」的歌词才算歌词缓存。
    boolean isDownloaded(String id){return id!=null&&new File(audioDir(),id+".audio").isFile();}
    File lyricFile(String id){return new File(isDownloaded(id)?audioDir():lyricsDir(),id+".txt");}
    synchronized void saveLyric(String id,String text)throws Exception{
        if(id==null||text==null||text.isEmpty())return;
        File f=lyricFile(id);
        try(FileOutputStream out=new FileOutputStream(f)){out.write(text.getBytes(java.nio.charset.StandardCharsets.UTF_8));}
        if(isDownloaded(id)){File stray=new File(lyricsDir(),id+".txt");if(stray.isFile()&&!stray.equals(f))stray.delete();}
    }
    synchronized String readLyric(String id)throws Exception{
        if(id==null)return null;
        File f=isDownloaded(id)?new File(audioDir(),id+".txt"):new File(lyricsDir(),id+".txt");
        if(!f.isFile())f=new File(lyricsDir(),id+".txt");
        if(!f.isFile())return null;
        try(InputStream in=new FileInputStream(f)){return new String(in.readAllBytes(),java.nio.charset.StandardCharsets.UTF_8);}
    }
    synchronized JSONObject lyricStats()throws Exception{
        File[] files=lyricsDir().listFiles((d,name)->name.endsWith(".txt"));long bytes=0;int count=0;
        if(files!=null)for(File f:files){
            String id=f.getName().substring(0,f.getName().length()-4);
            if(!f.isFile()||isDownloaded(id))continue;
            bytes+=f.length();count++;
        }
        return new JSONObject().put("count",count).put("bytes",bytes);
    }
    synchronized void clearLyrics(){
        File[] files=lyricsDir().listFiles();
        if(files!=null)for(File f:files){
            String id=f.getName().endsWith(".txt")?f.getName().substring(0,f.getName().length()-4):"";
            if(isDownloaded(id))continue;
            f.delete();
        }
    }
    private String currentDownloadOwner(){
        try{
            if(extraAuth!=null&&extraAuth.isLoggedIn()){
                String scope=extraAuth.activeScope();
                if(!scope.isEmpty())return scope;
            }
            if(qqAuth!=null&&qqAuth.isLoggedIn()){
                String uin=qqAuth.status().optString("uin","").trim();
                if(!uin.isEmpty())return "qq:"+uin;
            }
            if(api!=null&&api.loggedIn()){
                long aid=api.activeAccountId();
                if(aid>0)return "ne:"+aid;
            }
        }catch(Exception ignored){}
        return "guest";
    }
    private static boolean isExtraPlatform(String p) {
        return "kugou".equals(p) || "qishui".equals(p) || "bodian".equals(p);
    }

    synchronized JSONArray downloads() throws Exception{
        String owner=currentDownloadOwner();
        JSONArray list=new JSONArray();File dir=audioDir();File[] files=dir.listFiles((d,name)->name.endsWith(".json"));if(files!=null)for(File f:files){
            if(!new File(dir,f.getName().replace(".json",".audio")).exists())continue;
            try(InputStream in=new FileInputStream(f)){JSONObject item=new JSONObject(new String(in.readAllBytes(),java.nio.charset.StandardCharsets.UTF_8));File audioFile=new File(dir,f.getName().replace(".json",".audio"));
                String itemOwner=item.optString("owner","").trim();
                if(!itemOwner.isEmpty()){
                    if(!itemOwner.equals(owner))continue;
                }else{
                    boolean isQQItem="qq".equals(item.optString("platform",""))||!item.optString("mid","").isEmpty();
                    if(owner.startsWith("qq:")&&!isQQItem)continue;
                    if(owner.startsWith("ne:")&&isQQItem)continue;
                }
                item.put("bytes",audioFile.length());
                if(item.optLong("downloadedAt",0L)<=0L)item.put("downloadedAt",audioFile.lastModified());
                list.put(item);}
        }return list;
    }
    synchronized JSONObject download(JSONObject track,long submittedSession)throws Exception{
        long id=track.getLong("id");if(id<=0)throw new Exception("歌曲无效");
        // 下载走单独的「下载音质」，与播放音质解耦。
        String quality=getSharedPreferences("player",MODE_PRIVATE).getString("download_quality",getSharedPreferences("player",MODE_PRIVATE).getString("quality","exhigh"));
        String platform=track.optString("platform","");
        boolean isQQ="qq".equals(platform)||!track.optString("mid").isEmpty();
        boolean isExtra=isExtraPlatform(platform);
        String url;
        String actualQuality=quality;
        java.util.Map<String,String> extraHeaders=null;
        if(isExtra){
            if("kugou".equals(platform)&&!track.optString("kugouCloudAudioId","").isEmpty()){
                throw new IOException("酷狗云盘歌曲暂不支持离线下载");
            }
            ExtraPlatformAuth.ResolvedAudio ra=extraAuth.resolveAudio(track,quality);
            url=ra.url;
            actualQuality=ra.quality;
            extraHeaders=ra.headers;
        }else if(isQQ){
            QQMusicAuth.ResolvedAudio ra=qqAuth.resolveAudio(track.optString("mid"),track.optString("mediaMid"),quality);
            url=ra.url;
            actualQuality=ra.level;
        }else{
            url=api.audioURL(id,quality,submittedSession);
            String resolvedLevel=api.lastResolvedLevel();
            if(resolvedLevel!=null&&!resolvedLevel.isEmpty())actualQuality=resolvedLevel;
        }
        String fileKey=isExtra?(platform+"_"+id):(isQQ?("qq_"+id):String.valueOf(id));
        String cachePrefix=isExtra?(platform+"_"+id):(isQQ?("qq_"+id):("ne_"+id));
        String cacheKey=cachePrefix+"_"+(actualQuality==null||actualQuality.isEmpty()?"lossless":actualQuality);
        File dir=audioDir();if(!dir.isDirectory()&&!dir.mkdirs())throw new IOException("下载目录创建失败");
        File tmp=new File(dir,fileKey+".part");
        HttpURLConnection con=null;
        try{
            // 若该曲同档位已在在线播放缓存（SimpleCache）中完整落盘，直接导出转正，免重复下载并清掉缓存副本。
            if(!PlaybackService.exportFromCacheIfComplete(this,cacheKey,tmp)){
                con=(HttpURLConnection)new URL(url).openConnection();con.setInstanceFollowRedirects(true);con.setConnectTimeout(15000);con.setReadTimeout(30000);
                if(isQQ)con.setRequestProperty("Referer","https://y.qq.com/");
                if(extraHeaders!=null){for(java.util.Map.Entry<String,String> h:extraHeaders.entrySet())con.setRequestProperty(h.getKey(),h.getValue());}
                int code=con.getResponseCode();if(code!=200&&code!=206)throw new IOException("音频下载失败");
                String type=con.getContentType();if(type!=null&&(type.contains("text")||type.contains("json")))throw new IOException("下载的内容不是音频");
                long expected=con.getContentLengthLong();long total=0;
                try(InputStream in=con.getInputStream();FileOutputStream out=new FileOutputStream(tmp)){byte[] buffer=new byte[32768];int n;while((n=in.read(buffer))!=-1){total+=n;if(total>600L*1024*1024)throw new IOException("音频文件过大");out.write(buffer,0,n);}out.getFD().sync();}
                if(total<4096||(expected>1024&&total<(long)(expected*0.98)))throw new IOException("音频下载不完整");
            }
            File audio=new File(dir,fileKey+".audio");if(!tmp.renameTo(audio))throw new IOException("音频保存失败");
            PlaybackService.evictTrackCache(this,cachePrefix);
            track.put("quality",actualQuality);
            track.put("downloadedAt",System.currentTimeMillis());
            track.put("owner",currentDownloadOwner());
            android.util.AtomicFile metadata=new android.util.AtomicFile(new File(dir,fileKey+".json"));FileOutputStream out=metadata.startWrite();
            try{out.write(track.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8));metadata.finishWrite(out);}catch(Exception e){metadata.failWrite(out);throw e;}
            return track;
        }finally{if(con!=null)con.disconnect();if(tmp.exists())tmp.delete();}
    }
    private void embedQQWebView(String requestId, JSONObject bounds){
        if(destroyed||rootContainer==null||web==null){reply(requestId,null,"页面已关闭");return;}
        double rx=bounds.optDouble("rx",0),ry=bounds.optDouble("ry",0),rw=bounds.optDouble("rw",1),rh=bounds.optDouble("rh",0.6);
        int baseW=web.getWidth()>0?web.getWidth():getResources().getDisplayMetrics().widthPixels;
        int baseH=web.getHeight()>0?web.getHeight():getResources().getDisplayMetrics().heightPixels;
        int left=Math.max(0,(int)Math.round(rx*baseW));
        int top=Math.max(0,(int)Math.round(ry*baseH));
        int width=Math.max(1,(int)Math.round(rw*baseW));
        int height=Math.max(1,(int)Math.round(rh*baseH));

        android.widget.FrameLayout.LayoutParams lp=new android.widget.FrameLayout.LayoutParams(width,height);
        lp.leftMargin=left;
        lp.topMargin=top;

        if(qqEmbeddedWeb==null){
            WebView wv=new WebView(this);
            wv.setBackgroundColor(Color.WHITE);
            WebSettings ws=wv.getSettings();
            ws.setJavaScriptEnabled(true);
            ws.setDomStorageEnabled(true);
            ws.setDatabaseEnabled(true);
            ws.setUserAgentString(QQMusicAuth.WEB_LOGIN_UA);
            ws.setUseWideViewPort(true);
            ws.setLoadWithOverviewMode(true);
            ws.setSupportZoom(true);
            ws.setBuiltInZoomControls(true);
            ws.setDisplayZoomControls(false);
            android.webkit.CookieManager cm=android.webkit.CookieManager.getInstance();
            cm.setAcceptCookie(true);
            cm.setAcceptThirdPartyCookies(wv,true);
            wv.setWebViewClient(new WebViewClient(){
                @Override public boolean shouldOverrideUrlLoading(WebView view,WebResourceRequest req){
                    String scheme=req.getUrl().getScheme();
                    if("http".equalsIgnoreCase(scheme)||"https".equalsIgnoreCase(scheme))return false;
                    try{startActivity(new Intent(Intent.ACTION_VIEW,req.getUrl()));}catch(Exception ignored){}
                    return true;
                }
                @Override public boolean onRenderProcessGone(WebView view,RenderProcessGoneDetail detail){
                    Log.w("Antunes","QQ embedded WebView render process gone, didCrash="+(detail!=null&&detail.didCrash()));
                    closeQQWebView();
                    return true;
                }
            });
            qqEmbeddedWeb=wv;
            rootContainer.addView(wv,lp);
            wv.loadUrl(bounds.optString("url",QQMusicAuth.WEB_LOGIN_URL));
        }else{
            qqEmbeddedWeb.setLayoutParams(lp);
            qqEmbeddedWeb.setVisibility(View.VISIBLE);
            String targetUrl=bounds.optString("url","");
            if(!targetUrl.isEmpty()&&!targetUrl.equals(qqEmbeddedWeb.getUrl()))qqEmbeddedWeb.loadUrl(targetUrl);
        }
        reply(requestId,new JSONObject(),null);
    }

    private void syncQQWebView(String requestId){
        android.webkit.CookieManager cm=android.webkit.CookieManager.getInstance();
        cm.flush();
        Map<String,String> merged=new LinkedHashMap<>();
        for(String domain:new String[]{"https://y.qq.com/","https://c.y.qq.com/","https://u.y.qq.com/","https://qq.com/","https://ptlogin2.qq.com/"}){
            merged.putAll(QQMusicAuth.parseCookieString(cm.getCookie(domain)));
        }
        network.execute(()->{
            try{
                JSONObject status=qqAuth.loginWithMergedCookies(merged,api.savedAccountCount()+extraAuth.savedCount());
                api.deactivateForSwitch();extraAuth.deactivateForSwitch();
                ui.post(()->{
                    closeQQWebView();
                    resetPlaybackAfterAccountChange();
                    reply(requestId,status,null);
                });
            }catch(Exception e){
                reply(requestId,null,e.getMessage()==null?"读取登录状态失败，请重试":e.getMessage());
            }
        });
    }

    private void closeQQWebView(){
        if(qqEmbeddedWeb!=null){
            try{
                if(rootContainer!=null)rootContainer.removeView(qqEmbeddedWeb);
                qqEmbeddedWeb.stopLoading();
                qqEmbeddedWeb.destroy();
            }catch(Exception ignored){}
            qqEmbeddedWeb=null;
        }
    }

    private void handleSystemBack(){
        if(qqEmbeddedWeb!=null&&qqEmbeddedWeb.canGoBack()){qqEmbeddedWeb.goBack();return;}
        if(web!=null)evaluate("window.dispatchEvent(new Event('android-back'));");
        else moveTaskToBack(true);
    }

    @Override public void onBackPressed(){
        handleSystemBack();
    }
    @Override protected void onResume(){
        super.onResume();
        if(qishuiPassport!=null)qishuiPassport.onHostResume();
        evaluate("window.dispatchEvent(new Event('app-foreground'))");
    }
    @Override protected void onDestroy(){
        destroyed=true;
        if(Build.VERSION.SDK_INT>=Build.VERSION_CODES.TIRAMISU&&backInvokedCallback!=null){
            try{getOnBackInvokedDispatcher().unregisterOnBackInvokedCallback((android.window.OnBackInvokedCallback)backInvokedCallback);}catch(Exception ignored){}
            backInvokedCallback=null;
        }
        ui.removeCallbacksAndMessages(null);network.shutdownNow();try{unregisterReceiver(playback);}catch(Exception ignored){}closeQQWebView();if(qishuiPassport!=null){qishuiPassport.close();qishuiPassport=null;}if(web!=null){web.removeJavascriptInterface("KumoneNative");web.destroy();}super.onDestroy();
    }
}
