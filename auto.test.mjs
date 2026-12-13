import {test} from 'node:test';
import assert from 'node:assert/strict';
import {automate,destination} from './auto.mjs';

test('domestic and international formats; reject special numbers and extensions',()=>{
  assert.equal(destination('KR','02-1234-5678'),'+82212345678');
  assert.equal(destination('NL','020 123 4567'),'+31201234567');
  for(const s of ['112','119','+31201234567','02-1234-5678,1','*123#','tel:123','001234567890']) assert.throws(()=>destination('KR',s));
});
import {turns,policy} from './stream.mjs';
function fake(mode='KR') {
  const number=mode==='KR'?'+82212345678':'+31201234567';
  const log=[], control=new AbortController();
  const answers=mode==='KR'?['네.','내일 열어요.']:['Ja.','Morgen open.'];
  const opts={mode,number,approval:`CALL ${number}`,signal:control.signal,first:'question',consent:'disclosure',
    listen:()=>answers.shift()??'',voice:async text=>log.push(text),reply:async()=> 'DONE'};
  opts.session=async connected=>{
    await connected();log.push(opts.consent);
    const t=turns({...opts,...policy(mode),onHistory:()=>{},speak:async text=>{await connected();await opts.voice(text);},transcribe:async()=>opts.listen()});
    try {
      for(let i=0;i<2;i++) {await t.handle();await connected();}
      return await t.done;
    } catch(e) {t.stop('cancelled');await t.done;throw e;}
  };
  const mock={wait:async()=>{},dial:n=>{assert.equal(n,number); log.push('dial');},
    phone(action,n){assert.equal(n,number);log.push(action);return action==='confirm'?'pressed':'connected';}};
  return {log,opts,mock,answers,control,run:()=>automate(opts,mock)};
}
for(const mode of ['KR','NL']) test(mode+' one call, one confirmation, then hang up',async()=>{
  const f=fake(mode);assert.equal(await f.run(),'done');
  for(const e of ['dial','confirm','disclosure','question','end'])assert.equal(f.log.filter(v=>v===e).length,1);
  assert.equal(f.log.at(-1),'end');
});
test('no approval means no dial',async()=>{
  const f=fake();f.opts.approval='CALL +31201234567';assert.equal(await f.run(),'cancelled');assert.deepEqual(f.log,[]);
});
test('no speech, refusal or ambiguous consent stops before question',async()=>{
  for(const text of ['','아니요','네, 하지 마세요']) {
    const f=fake(); f.answers[0]=text;assert.equal(await f.run(),'no-consent');assert(!f.log.includes('question'));assert.equal(f.log.at(-1),'end');
  }
});
test('missed connection never speaks or redials',async()=>{
  const f=fake();f.mock.phone=a=>{f.log.push(a);return 'unknown';};await assert.rejects(f.run(),/45초/);
  assert(!f.log.includes('disclosure'));assert.equal(f.log.filter(x=>x==='dial').length,1);assert.equal(f.log.at(-1),'end');
});
test('connection lost mid-call',async()=>{
  const f=fake();f.opts.listen=()=>{f.mock.phone=a=>{f.log.push(a);return 'unknown';};return '네';};
  await assert.rejects(f.run(),/통화 연결/);assert(!f.log.includes('question'));assert.equal(f.log.at(-1),'end');
});
test('abort invalidates late LLM response',async()=>{
  const f=fake();f.opts.reply=async()=>{f.control.abort();return 'stale';};
  await assert.rejects(f.run(),{name:'AbortError'});assert(!f.log.includes('stale'));assert.equal(f.log.at(-1),'end');
});
test('abort before dialing',async()=>{
  const f=fake();f.control.abort();await assert.rejects(f.run(),{name:'AbortError'});assert.deepEqual(f.log,[]);
});
test('refuse existing call',async()=>{
  const f=fake();f.mock.phone=()=>{throw Error('busy');};await assert.rejects(f.run(),/busy/);assert.deepEqual(f.log,[]);
});
