import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {resolve} from 'node:path';

if (process.argv[2] !== '--live') {
  const root = process.argv[2] || resolve(import.meta.dirname, '../..');
  const read = path => readFileSync(resolve(root, path), 'utf8');
  const swift = read('Sources/Kumone/Features/IOSMainWindow.swift');
  const css = read('android/app/src/main/assets/app.css');
  const js = read('android/app/src/main/assets/app.js');
  assert.ok(swift.includes('!settings.onlyLibrarySection && (lyricsOpen || !settings.otherSectionsAllOff)'),
    'Only My should use the same iOS dock as no enabled sections when lyrics are off');
  assert.ok(swift.includes('let playerOnly = hasTrack && !showsBottomBar'));
  assert.ok(swift.includes('overlayHeight: horizontal || playerOnly ? barHeight : nil'));
  assert.match(swift, /if showsBottomBar \{\s*GeometryReader[\s\S]*?\.frame\(width: equalWidth \? playerWidth : nil, height: barHeight\)/);
  assert.ok(swift.includes('let equalWidth = horizontal && !lyricsOpen'));
  assert.ok(swift.includes('(size.width - sideInset * 2 - gap) / 2'));
  assert.ok(swift.includes('!horizontal && hasTrack && showsBottomBar'));
  assert.ok(js.includes("const showNavigation=tabs.length>0&&(lyricsBar||tabs.some(([id])=>id!=='library'));"));
  assert.ok(css.includes('#chrome:not(.has-bar) > .bar-row{display:none}'));
  assert.ok(css.includes('#chrome.detail.has-bar .mini{transform:translateY(72px)}'));
  console.log('PASS: iOS/Android single-player and equal-width dock rules');
} else {
  const {connect} = await import('./cdp.mjs');
  const c = await connect();
  let breakpoint;
  try {
    const scripts = [];
    c.onEvent(event => { if (event.method === 'Debugger.scriptParsed') scripts.push(event.params); });
    await c.call('Debugger.enable');
    const app = scripts.find(s => s.url === 'https://app.kumone.local/app.js');
    assert(app, 'WebView app script not loaded');
    const {scriptSource} = await c.call('Debugger.getScriptSource', {scriptId: app.scriptId});
    const lineNumber = scriptSource.split('\n').findIndex(line => line.startsWith('function layoutLandscapeDock(){')) + 1;
    assert(lineNumber > 0);
    const ready = Promise.withResolvers();
    c.onEvent(async event => {
      if (event.method !== 'Debugger.paused') return;
      try {
        await c.call('Debugger.removeBreakpoint', {breakpointId: breakpoint});
        breakpoint = null;
        const result = await c.call('Debugger.evaluateOnCallFrame', {
          callFrameId: event.params.callFrames[0].callFrameId, returnByValue: true,
          expression: `window.__sampleBottomDock = () => {
            const keys=['showHome','showExplore','showFM','showSearch','showLibrary'];
            const saved={prefs,lyricsBar,route,history,player,tab,selecting,tabsExpanded};
            const style=document.createElement('style');style.textContent='#chrome *{transition:none!important}';document.head.append(style);
            const rect=(selector)=>{
              const el=document.querySelector(selector),r=el?.getBoundingClientRect(),s=el&&getComputedStyle(el);
              return r?.height&&s.opacity!=='0'?{x:r.x,w:r.width,h:r.height,y:r.y,bottom:r.bottom}:null;
            };
            const sample=(name,enabled,{lyrics=false,detail=false,track=true}={})=>{
              prefs={...saved.prefs,...Object.fromEntries(keys.map(key=>[key,enabled.includes(key)]))};
              lyricsBar=lyrics;history=detail?[{}]:[];route={kind:'library'};tab='library';selecting=false;tabsExpanded=saved.tabsExpanded;
              player={...saved.player,queue:track?[saved.player.queue[saved.player.index]||{id:-1,name:'Fixture',artist:'Fixture',cover:''}]:[],index:0,playing:false};
              renderChrome();
              return {name,mini:rect('#chrome .mini'),nav:rect('#chrome .tabs'),row:rect('#chrome .bar-row'),lyrics:rect('#chrome .lyric-bar')};
            };
            try { return [
              sample('both',keys),sample('singleElse',['showHome']),
              sample('none',[]),sample('onlyMy',['showLibrary']),
              sample('noneDetail',[],{detail:true}),sample('onlyMyDetail',['showLibrary'],{detail:true}),
              sample('onlyMyIdle',['showLibrary'],{track:false}),sample('multiIdle',keys,{track:false}),
              sample('lyricsOn',['showLibrary'],{lyrics:true}),
            ]; }
            finally { ({prefs,lyricsBar,route,history,player,tab,selecting,tabsExpanded}=saved);renderChrome();style.remove(); }
          }`
        });
        if (result.exceptionDetails) throw Error(JSON.stringify(result.exceptionDetails));
        ready.resolve();
      } catch (error) { ready.reject(error); }
      finally { await c.call('Debugger.resume'); }
    });
    breakpoint = (await c.call('Debugger.setBreakpointByUrl',{url:app.url,lineNumber})).breakpointId;
    await c.call('Runtime.evaluate',{expression:"window.dispatchEvent(new Event('resize'))"});
    await ready.promise;

    for (const [width,height] of [[390,844],[844,390],[740,360]]) {
      await c.call('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:true});
      const samples = await c.evaluate('__sampleBottomDock()');
      console.log(`${width}x${height} ${JSON.stringify(samples)}`);
      const near = (a,b,label) => assert(Math.abs(a-b)<1,`${width}x${height} ${label}: ${a} vs ${b}`);
      const [both,single,...rest] = samples;
      const landscape = width > height;
      for (const {nav,mini} of [both,single]) {
        assert(nav && mini);
        near(nav.w,mini.w,'navigation and player widths');
        if (landscape) near(nav.y,mini.y,'same row');
        else { near(nav.x,mini.x,'same left edge'); assert(mini.bottom<nav.y); }
      }
      for (const {name,mini,nav,row} of rest.slice(0,4)) {
        assert(!nav && !row && mini,`${name}: only the player may occupy the dock`);
        near(mini.h,both.nav.h,name+' height');
        near(mini.bottom,both.nav.bottom,name+' bottom');
      }
      assert(!rest[4].mini && !rest[4].nav && !rest[4].row);
      assert(rest[5].nav && !rest[5].mini);
      assert(rest[6].mini && rest[6].lyrics);
    }
    console.log('PASS: Android WebView dock geometry, 27 cases; preferences and playback unchanged');
  } finally {
    if (breakpoint) await c.call('Debugger.removeBreakpoint',{breakpointId:breakpoint});
    await c.call('Emulation.clearDeviceMetricsOverride');
    await c.evaluate('delete window.__sampleBottomDock');
    await c.call('Debugger.disable');
    c.close();
  }
}
