// SPDX-License-Identifier: MIT
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {once,on} from 'node:events';
import {execFileSync} from 'node:child_process';
import {WebSocket} from 'ws';
import {twilioCall,twilioConfig} from './twilio.mjs';
import {decoder,phoneAudio} from './twilio-media.mjs';

const env={TWILIO_ACCOUNT_SID:'AC'+'a'.repeat(32),TWILIO_AUTH_TOKEN:'b'.repeat(32),
  TWILIO_FROM:'+31612345678',TWILIO_STREAM_ORIGIN:'wss://voice.example.org'};
const config=twilioConfig(env),sid='CA'+'c'.repeat(32),streamSid='MZ'+'d'.repeat(32);
const mediaFormat={encoding:'audio/x-mulaw',sampleRate:8000,channels:1};
const number='+31201234567';

test('credentials and stream origin fail closed without exposing values',()=>{
  assert.equal(config.origin,env.TWILIO_STREAM_ORIGIN);
  for(const name of Object.keys(env))assert.throws(()=>twilioConfig({...env,[name]:''}));
  for(const origin of ['wss://user:secret@example.com','ws://voice.example.org','wss://localhost','wss://example.com/p','wss://example.com?q','wss://example.com#','wss://example.com:443']) {
    assert.throws(()=>twilioConfig({...env,TWILIO_STREAM_ORIGIN:origin}),e=>!e.message.includes('secret'));
  }
});

test('all 256 G.711 values match SoX; 16 kHz interpolation spans packets; no RIFF in output',()=>{
  const bytes=Buffer.from(Array.from({length:256},(_,i)=>i));
  const expected=execFileSync('sox',['-r','8000','-c','1','-t','ul','-','-b','16','-e','signed-integer','-L','-t','raw','-'],{input:bytes});
  const decode=decoder(),pcm=Buffer.concat([decode(bytes.subarray(0,128)),decode(bytes.subarray(128))]);
  assert.deepEqual(pcm,decoder()(bytes));assert.equal(pcm.length,1024);
  for(let i=0;i<256;i++)assert.equal(pcm.readInt16LE(4*i+2),expected.readInt16LE(2*i));
  const wav=execFileSync('sox',['-V0','-n','-r','44100','-c','1','-b','16','-t','wav','-','synth','0.2','sine','440','vol','0.2']);
  const raw=phoneAudio(wav);assert.equal(raw.length,1600);assert.notEqual(raw.toString('ascii',0,4),'RIFF');
});

// Only the public leg and REST are simulated. The production server receives real local WebSocket frames.
function mock(t) {
  const ctrl=new AbortController(),requests=[];
  const opts={mode:'NL',number,approval:`TWILIO ${number}`,config,signal:AbortSignal.any([ctrl.signal,AbortSignal.timeout(5000)]),
    session:async()=>{throw Error('unexpected session');}};
  const f={ctrl,requests,opts,account:{sid:config.account,type:'Full',status:'active'},call:{sid,account_sid:config.account},
    start:{accountSid:config.account,callSid:sid,streamSid,mediaFormat},
    send:(event,fields={})=>f.ws.send(JSON.stringify({event,streamSid,...fields})),
    async read(){const {value}=await f.messages.next();return JSON.parse(value[0].toString());},
    socket(signature){return new WebSocket(f.local+new URL(f.url).pathname,{headers:{'X-Twilio-Signature':signature}});},
    async link(){
      const signature=createHmac('sha1',config.token).update(f.url).digest('base64');
      f.ws=f.socket(signature);f.messages=on(f.ws,'message');await once(f.ws,'open');
      f.send('connected');f.send('start',{start:f.start});
    },
    connect(url,port){f.local=`ws://127.0.0.1:${port}`;return new WebSocket(f.local+new URL(url).pathname);},
    async request(url,{method,body,redirect}){
      assert.equal(redirect,'error');const path=url.replace(`https://api.twilio.com/2010-04-01/Accounts/${config.account}`,'');
      requests.push({path,method,body});
      if(path==='.json')return Response.json(f.account);
      if(path==='/Calls.json') {
        f.url=body.get('Twiml').match(/url="([^"]+)"/)[1];await f.link();return Response.json(f.call);
      }
      if(path===`/Calls/${sid}.json`)return f.end?.(method)??Response.json({sid,status:'completed'});
      throw Error('unexpected endpoint');
    },
    run:()=>twilioCall(opts,{request:f.request,connect:f.connect,port:0})};
  t.after(()=>{ctrl.abort();f.ws?.terminate();});return f;
}

test('no network for missing approval, wrong number, invalid destination or prior cancellation',async t=>{
  const f=mock(t);
  for(const a of ['','CALL '+number,'TWILIO +31111111111']){f.opts.approval=a;assert.equal(await f.run(),'cancelled');}
  f.opts.number='112';await assert.rejects(f.run(),/일반/);
  f.opts.number=number;f.opts.approval=`TWILIO ${number}`;f.ctrl.abort();await assert.rejects(f.run(),{name:'AbortError'});
  assert.equal(f.requests.length,0);
});

test('no call on trial, suspended account or failed public route',async t=>{
  const f=mock(t);f.account.type='Trial';await assert.rejects(f.run(),/Full/);
  f.account.type='Full';f.account.status='suspended';await assert.rejects(f.run(),/Full/);
  f.account.status='active';f.connect=()=>{throw Error('TLS');};await assert.rejects(f.run(),/WSS/);
  assert.deepEqual(f.requests.map(r=>r.method),['GET','GET','GET']);
});

test('one mock dial, signed stream only, drop pre-consent audio and wait for playback mark',async t=>{
  const f=mock(t),link=f.link;
  let rejected=false;
  f.link=async()=>{
    const bad=f.socket('bogus');bad.on('error',()=>{});
    const [,res]=await once(bad,'unexpected-response');rejected=res.statusCode===401;res.resume();bad.terminate();
    await link();f.send('media',{media:{track:'inbound',payload:'AAAA'}});
  };
  f.opts.session=async a=>{
    let played=false;const audio=Buffer.alloc(1630,255);
    const play=a.playback(audio,a.signal).then(()=>{played=true;});
    const frames=[await f.read(),await f.read()],mark=await f.read();
    assert.deepEqual(Buffer.concat(frames.map(m=>Buffer.from(m.media.payload,'base64'))),audio);
    assert.equal(mark.event,'mark');assert.equal(mark.streamSid,streamSid);assert(!played);
    f.send('mark',{mark:mark.mark});await play;
    const mic=a.openInput();const received=once(mic.source,'data');f.send('media',{media:{track:'inbound',payload:'/w=='}});
    assert.deepEqual((await received)[0],Buffer.alloc(4));mic.stop();return 'done';
  };
  assert.equal(await f.run(),'done');assert(rejected);
  assert.deepEqual(f.requests.map(r=>r.method),['GET','POST','POST']);
  const {body}=f.requests[1];assert.equal(body.get('To'),number);assert.equal(body.get('From'),config.from);
  assert.equal(body.get('Record'),'false');assert.equal(body.get('TimeLimit'),'300');assert.equal(body.get('Timeout'),'30');
  assert.match(body.get('Twiml'),/^<Response><Connect><Stream url="wss:\/\/voice\.example\.org\/dualcall\/[a-f0-9-]+\/"\/><\/Connect><Hangup\/><\/Response>$/);
  assert.equal(f.requests[2].body.get('Status'),'completed');
});

test('barge-in clears Twilio buffer; stale mark cannot complete the next line',async t=>{
  const f=mock(t);
  f.opts.session=async a=>{
    const turn=new AbortController(),audio=Buffer.alloc(160,255);
    const first=a.playback(audio,turn.signal);await f.read();const old=await f.read();
    turn.abort();await assert.rejects(first,{name:'AbortError'});assert.equal((await f.read()).event,'clear');
    let played=false;const second=a.playback(audio,a.signal).then(()=>{played=true;});
    f.send('mark',{mark:old.mark});await f.read();const next=await f.read();
    assert.notEqual(next.mark.name,old.mark.name);assert(!played);f.send('mark',{mark:next.mark});await second;assert(played);
  };
  await f.run();
});

test('mismatched call, account or audio format fails before speech and ends only the requested call',async t=>{
  for(const change of [{callSid:'CA'+'9'.repeat(32)},{accountSid:'AC'+'8'.repeat(32)},{mediaFormat:{...mediaFormat,sampleRate:16000}}]) {
    const f=mock(t);Object.assign(f.start,change);await assert.rejects(f.run(),/Twilio|aborted/);
    assert.equal(f.requests.at(-1).path,`/Calls/${sid}.json`);
  }
});

test('stop while playing aborts immediately and a remote hang-up is confirmed by GET',async t=>{
  const f=mock(t);f.end=method=>method==='POST'?new Response(null,{status:409}):Response.json({sid,status:'completed'});
  f.opts.session=async a=>{const op=a.playback(Buffer.alloc(160),a.signal);await f.read();f.send('stop');return op;};
  await assert.rejects(f.run(),/Twilio|aborted/);assert.equal(f.requests.at(-1).method,'GET');
});

test('Ctrl+C during create still ends the returned call and never redials',async t=>{
  const f=mock(t);f.link=async()=>f.ctrl.abort();await assert.rejects(f.run(),{name:'AbortError'});
  assert.equal(f.requests.filter(r=>r.path==='/Calls.json').length,1);assert.equal(f.requests.at(-1).body.get('Status'),'completed');
});

test('unknown create outcome is not retried or logged with credentials',async t=>{
  const f=mock(t);f.link=async()=>{throw Error(config.token);};
  await assert.rejects(f.run(),e=>e.message.includes('콘솔')&&!e.message.includes(config.token));assert.equal(f.requests.length,2);
});

test('never report success if neither hang-up nor status check confirms termination',async t=>{
  const f=mock(t);f.opts.session=async()=>'done';f.end=()=>Response.json({sid,status:'in-progress'});
  await assert.rejects(f.run(),/종료 미확인/);
  assert.deepEqual(f.requests.map(r=>r.method),['GET','POST','POST','GET']);
});
