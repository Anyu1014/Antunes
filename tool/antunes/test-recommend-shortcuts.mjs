import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';
import vm from 'node:vm';

const root=process.argv[2]||resolve(import.meta.dirname,'../..');
const app=readFileSync(resolve(root,'android/app/src/main/assets/app.js'),'utf8');
if (!app.includes('async function recommendationTracks(')) {
  console.log('FAIL: 旧版入口会切账号或跳登录，没有按平台读取的歌曲列表');
  process.exit(1);
}
const section=(a,b)=>app.slice(app.indexOf(a),app.indexOf(b));
const platforms=['netease','qq','kugou','qishui','bodian'];
const rows=[], calls=[], entries={};
let active='qq', savedNetease=0, disabled=null;
const mock=(op,args)=>{
  calls.push([op,args?.platform,args?.category]);
  if(op==='extraExplore')return {playlists:[{id:1,name:args.platform+'-fixture'}]};
  if(op==='qqExplore')return {playlists:[{id:1,name:'qq-fixture'}]};
  if(op==='extraDaily'||op==='extraFm'||op==='extraQishuiSceneFeed')return [{id:1}];
  if(op==='qqFm')return {data:[{id:1}]};
  throw new Error('Unexpected '+op);
};
const api=(path)=>{calls.push([path]);return path==='/v6/playlist/detail'?{playlist:{tracks:[{id:2}]}}:
  path==='/playlist/list'?{code:200,playlists:[{id:1,name:'netease-fixture'}]}:{code:301};};
const ctx=vm.createContext({
  PLATFORM_IDS:platforms, HOME_CARD_TITLES:{daily:'每日推荐',privateFM:'私人漫游',heartbeat:'心动模式'},
  activePlatform:()=>active, loggedIn:false,isQQMode:()=>active==='qq',isExtraMode:()=>['kugou','qishui','bodian'].includes(active),
  accountSlots:[{id:'q-a',platform:'qishui'}],qqAccount:{uin:'q-q'},extraAccount:{},homeAccountSlot:id=>id==='qishui'?{id:'q-a'}:null,
  neteaseSavedAccount:()=>savedNetease?{id:savedNetease}:null,api,apiAs:async(uid,path)=>{calls.push(['apiAs',uid,path]);return {data:[{id:5}]};},
  native:async (op,args)=>mock(op,args),
  homeSectionEnabled:id=>id!==disabled,renderID:1,sessionGeneration:1,route:{kind:'explore'},categories:['全部','排行榜'],
  icon:()=>'',button:(label,fn)=>{rows.push(fn);return label;},navigate:r=>calls.push([r.kind,r.platform]),
  startHeart(){},startFM:p=>calls.push(['radio',p]),header:(title,_,tabs)=>title+(tabs||''),empty:()=>'',e:String,
  discoveryPlatformTabs:(ids,selected)=>`${ids.join('/')}:${selected}`,cache:new Map(),
  cached:async(key,loader)=>{const value=await loader();return value;},
  card:item=>item.name,extraDiscoveryCard:item=>item.name,
  read:key=>entries[key],write:(key,value)=>{entries[key]=value;},
  localStorage:{removeItem:key=>delete entries[key]},uniqueTracks:list=>[...new Map(list.map(t=>[t.id,t])).values()],
});
vm.runInContext(section('async function neteaseDiscoveryRequest(','function card(')+section('function homeShortcutCards(', 'function homeBodyHTML(')+section('const EXTRA_EXPLORE_CATEGORIES=', 'function trackRow('),ctx);
for(const platform of platforms){
  rows.length=0;
  if(platform==='qishui'){
    assert.equal(ctx.homeShortcutCards(platform),'');
    assert.equal(rows.length,0);
  }else{
    assert.match(ctx.homeShortcutCards(platform),/每日推荐.*私人漫游/,platform);
    assert.equal(rows.length,2);
    rows[0]();rows[1]();
    assert.deepEqual(calls.splice(-2),[['daily',platform],['radio',platform]]);
  }
  vm.runInContext(`explorePlatform=${JSON.stringify(platform)}`,ctx);
  assert.match(await ctx.explorePage(),new RegExp(platform+'-fixture'),platform);
}
assert.equal(active,'qq','platform picker and links leave active account unchanged');
disabled='privateFM';
assert.doesNotMatch(ctx.homeShortcutCards('qishui'),/私人漫游/);
assert.equal((await ctx.recommendationTracks('netease',false)).tracks[0].id,2);
savedNetease=99;
assert.equal((await ctx.recommendationTracks('netease',true)).tracks[0].id,5);
assert.deepEqual(calls.at(-1),['apiAs',99,'/v1/radio/get']);
for(const p of ['kugou','bodian']){
  assert.equal((await ctx.recommendationTracks(p,false)).tracks.length,1);
  assert.deepEqual(calls.at(-1),['extraDaily',p,undefined]);
  assert.equal((await ctx.recommendationTracks(p,true)).tracks.length,1);
  assert.deepEqual(calls.at(-1),['extraFm',p,undefined]);
}
assert.equal((await ctx.recommendationTracks('qishui',false)).tracks.length,1);
assert(Object.keys(entries).some(k=>k.startsWith('qishuiDailyCache:q-a:')));
console.log('PASS: 五平台精选/探索沿用对应数据源；每日推荐进入列表、私人漫游启动指定平台电台，汽水保留听歌模式；活跃账号不变；保存会话、游客公开榜单及汽水缓存分开');
