import assert from 'node:assert/strict';
import {connect} from './cdp.mjs';

const c = await connect();
const resize = (width,height) => c.call('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:true});
const sleep = ms => new Promise(resolve => setTimeout(resolve,ms));
try {
  for (const [width,height] of [[915,412],[740,360],[390,844]]) {
    await resize(width,height);
    for (let n=0;n<80;n++) {
      if (await c.evaluate("!!document.querySelector('#page[data-route=library] .library-cols:last-child') && !!document.querySelector('#chrome.player-only .mini')")) break;
      await sleep(50);
    }
    const state = await c.evaluate(`(()=>{
      const page=document.querySelector('#page[data-route=library]'), mini=document.querySelector('#chrome.player-only .mini');
      const columns=[...(page?.querySelectorAll('.library-col')||[])];
      if(!page||!mini||columns.length!==2)throw Error('Open 我的 with an active track, lyrics off and no other sections enabled');
      const bounds=page.getBoundingClientRect(),player=mini.getBoundingClientRect();
      const pagePadding=parseFloat(getComputedStyle(page).paddingBottom);
      const safeBottom=parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--safe-bottom'));
      const result={pagePadding,safeBottom,pageBottom:bounds.bottom,playerTop:player.top,playerHeight:player.height,
        columns:columns.map(col=>({bottom:col.getBoundingClientRect().bottom,padding:parseFloat(getComputedStyle(col).paddingBottom)}))};
      if(innerWidth>innerHeight){
        const old=columns.map(col=>col.scrollTop);
        try{
          result.columns.forEach((item,i)=>{
            const col=columns[i],other=columns[1-i],otherTop=other.scrollTop;
            col.scrollTop=col.scrollHeight;
            item.independent=other.scrollTop===otherTop;
            item.lastBottom=col.querySelector('.group:last-child .list-row:last-child')?.getBoundingClientRect().bottom ?? null;
            col.scrollTop=old[i];
          });
        } finally { columns.forEach((col,i)=>col.scrollTop=old[i]); }
        const prior=page.dataset.route;
        try { result.splitRoutePadding=Object.fromEntries(['home','playlist','album','artist'].map(route=>{
          page.dataset.route=route;
          return [route,parseFloat(getComputedStyle(page).paddingBottom)];
        })); } finally { page.dataset.route=prior; }
      }
      return result;
    })()`);
    console.log(`${width}x${height} ${JSON.stringify(state)}`);
    assert.equal(state.playerHeight,64);
    if(width>height){
      assert.equal(state.pagePadding,0,`Landscape Library parent reserved ${state.pagePadding}px for a dock already handled by the columns`);
      for(const column of state.columns){
        assert(Math.abs(column.bottom-state.pageBottom)<1,'Column stops before the bottom edge');
        assert(column.padding>=state.playerHeight && column.independent,'Columns must keep their own clearance and independent scrolling');
        if(column.lastBottom!==null)assert(column.lastBottom<state.playerTop,'Last row is still covered by the player after scrolling');
      }
      assert(Object.values(state.splitRoutePadding).every(padding=>padding===0),'Other split layouts also own their clearance');
    }else{
      assert.equal(state.pagePadding,state.safeBottom+84,'Portrait scroller must retain the player clearance');
    }
  }
  console.log('PASS: Android Library fills both landscape viewports, both columns scroll independently, and the portrait dock clearance is unchanged');
}finally{
  await c.call('Emulation.clearDeviceMetricsOverride');
  c.close();
}
