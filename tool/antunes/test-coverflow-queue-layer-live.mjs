import assert from 'node:assert/strict';
import {connect} from './cdp.mjs';

const c=await connect();
const title=process.env.COLLECTION_TITLE || '跑十万里找你喜欢的音乐';
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
async function wait(expression){
  for(let n=0;n<100;n++){if(await c.evaluate(expression))return;await sleep(60);}
  throw Error('Expected Cover Flow playlist or playback queue did not appear: '+expression);
}
const resize=(width,height)=>c.call('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:true});
const closeQueue=()=>c.evaluate("document.querySelector('#np-float .queue-panel .pp-done')?.click()");
try {
  await resize(915,412);
  await wait(`!!document.querySelector('#page .has-cover-flow .cf-center') || [...document.querySelectorAll('#page .list-row strong')].some(e=>e.textContent===${JSON.stringify(title)})`);
  await c.evaluate(`(()=>{if(!document.querySelector('#page .has-cover-flow .cf-center'))[...document.querySelectorAll('#page .list-row strong')].find(e=>e.textContent===${JSON.stringify(title)})?.closest('button')?.click()})()`);
  for(const [width,height] of [[915,412],[660,360]]){
    await resize(width,height);
    await wait("!!document.querySelector('#page .has-cover-flow .cf-center') && !!document.querySelector('#chrome .mini [aria-label=播放列表]')");
    await closeQueue();
    await c.evaluate("document.querySelector('#chrome .mini [aria-label=播放列表]').click()");
    await wait("!!document.querySelector('#np-float .queue-panel .track-row')");
    // Wait for the queue's entry transform to settle before sampling hit targets.
    await sleep(400);
    const measured=await c.evaluate(`(()=>{
      const rect=s=>document.querySelector(s).getBoundingClientRect();
      const deck=rect('#page .has-cover-flow .cf-center'), body=rect('#np-float .queue-panel .pp-body');
      const left=Math.max(deck.left,body.left), right=Math.min(deck.right,body.right);
      const top=Math.max(deck.top,body.top+18), bottom=Math.min(deck.bottom,body.bottom);
      if(right<=left || bottom<=top)throw Error('Cover and queue must overlap at the sampled coordinate');
      const point=[(left+right)/2,(top+bottom)/2];
      const hit=document.elementFromPoint(...point);
      const controls=['.mode-chip','.queue-locate','.pp-done'].map(selector=>{
        const button=document.querySelector('#np-float '+selector),r=button.getBoundingClientRect();
        return !!document.elementFromPoint(r.left+r.width/2,r.top+r.height/2)?.closest(selector);
      });
      return {point,hit:hit?.className?.baseVal??hit?.className,inQueue:!!hit?.closest('#np-float .queue-panel'),controls};
    })()`);
    console.log(`${width}x${height} ${JSON.stringify(measured)}`);
    assert(measured.inQueue,'Cover Flow cover must not paint or intercept touches over the playback queue');
    assert.deepEqual(measured.controls,[true,true,true],'queue mode, locate and close must remain reachable');
    await closeQueue();
    await wait("!document.querySelector('#np-float')");
    assert(await c.evaluate(`(()=>{const cover=document.querySelector('.has-cover-flow .cf-cell.cf-center'),r=cover.getBoundingClientRect();return document.elementFromPoint(r.left+r.width/2,r.top+r.height/2)?.closest('.cf-cell')===cover;})()`),
      'Cover Flow must remain interactive after the queue closes');
  }
  console.log('PASS: queue contents and controls stay above Cover Flow at both landscape sizes; covers remain interactive after closing');
}finally{
  await closeQueue();
  await c.call('Emulation.clearDeviceMetricsOverride');
  c.close();
}
