import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';
import vm from 'node:vm';

const root=process.argv[2]??resolve(import.meta.dirname,'../..');
const read=p=>readFileSync(resolve(root,p),'utf8');
const js=read('android/app/src/main/assets/app.js');
const render=js.slice(js.indexOf('function renderChrome(){'),js.indexOf('async function control('));
const callbacks=new Map();
const fake=()=>({innerHTML:'',classList:{toggle(){}},querySelector(){return null;},querySelectorAll(){return [];}});
const chrome=fake(),page=fake(),player={queue:[{id:1,name:'歌曲',artist:'作者'}],index:0},calls=[];
const ctx={
  $:id=>id==='#chrome'?chrome:page,prefs:{},document:{body:fake()},navigationTabs:()=>[],player,tab:'library',
  route:{kind:'library'},chromeKey:'',lyricsBar:false,tabsExpanded:false,picked:new Set(),selecting:false,account:null,history:[],
  bind:()=>'',
  e:String,cover:()=>'',icon:()=>'',button:()=>'<button></button>',syncPlayerEdge(){},
  round:(icon,fn,label)=>{callbacks.set(label,fn);return '<button aria-label="'+label+'"></button>';},
  openQueue:()=>calls.push('queue'),openNowPlaying:()=>calls.push('now-playing'),control:x=>calls.push(x)
};
vm.createContext(ctx);vm.runInContext(render,ctx);
ctx.renderChrome();
assert.match(chrome.innerHTML,/aria-label="下一首"><\/button><button aria-label="播放列表"><\/button><\/div>/,
  'mini player queue button must be immediately after Next');
callbacks.get('播放列表')();
assert.deepEqual(calls,['queue']);
callbacks.get('下一首')();
assert.deepEqual(calls,['queue','next']);
player.queue=[];
ctx.renderChrome();
assert.doesNotMatch(chrome.innerHTML,/播放列表/);
const androidBack=js.slice(js.indexOf("window.addEventListener('android-back'"),js.indexOf('async function boot()'));
let onBack;calls.length=0;
vm.runInNewContext(androidBack,{window:{addEventListener:(_,fn)=>onBack=fn},playPanelKind:'queue',
  closePlayPanel:()=>calls.push('close'),route:{kind:'library'},tab:'library',history:[],overlayKind:'',toast:()=>calls.push('toast')});
onBack();assert.deepEqual(calls,['close']);
console.log('ANDROID: Next → queue, reused openQueue; Android Back closes queue; empty queue has no mini controls; PASS');

const swift=read('Sources/Kumone/Features/IOSMainWindow.swift');
const mini=swift.slice(swift.indexOf('struct IOSMiniPlayerBar: View'),swift.indexOf('// MARK: - iOS Library View'));
assert.match(mini,/\.accessibilityLabel\("下一首"\)\s*Button \{\s*showPlaybackQueue = true[\s\S]*?\.accessibilityLabel\("播放列表"\)/);
assert.match(mini,/\.sheet\(isPresented: \$showPlaybackQueue\) \{\s*IOSPlaybackQueueView/);
assert.match(mini,/\.frame\(width: 44, height: 44\)[\s\S]*?\.accessibilityIdentifier\("mini-player-queue"\)/);
assert.match(swift,/let playerWidth = min\(316, max\(256,/);
console.log('IOS_STATIC: adjacent queue button and existing queue sheet, 44pt controls, widened narrow landscape player; PASS');
