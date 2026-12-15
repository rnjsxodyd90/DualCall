import {test} from 'node:test';
import assert from 'node:assert/strict';
import {PassThrough} from 'node:stream';
import {turns,policy,conversation,loadVad} from './stream.mjs';
import {setTimeout as wait} from 'node:timers/promises';

function session(opts) {
  return turns({...policy('NL'),signal:AbortSignal.timeout(3000),first:'hello',
    transcribe:async x=>x,reply:async()=>'DONE',speak:async()=>{},onHistory:()=>{},...opts});
}
test('interrupt playback without committing an unfinished line',async()=>{
  const started=Promise.withResolvers();let audio,history=[];
  const t=session({speak:(line,signal)=>{audio=signal;started.resolve();return wait(1000,null,{signal});},onHistory:h=>{history=h;}});
  const op=t.handle('ja');await started.promise;
  t.interrupt();assert(audio.aborted);await op;assert.deepEqual(history,[]);
  await t.handle('stop');assert.equal(await t.done,'stopped');
});
test('ignore a response that arrives after speech resumes',async()=>{
  const started=Promise.withResolvers(),late=Promise.withResolvers(),lines=[];
  const t=session({speak:async line=>lines.push(line),reply:async()=>{started.resolve();return late.promise;}});
  await t.handle('ja');const op=t.handle('morgen');await started.promise;
  t.interrupt();late.resolve('stale');await op;assert.deepEqual(lines,['hello']);t.stop('done');await t.done;
});
test('cancelled preview never becomes an answer or a permanent transcript',async()=>{
  const signals=[],history=[];
  const t=session({onHistory:h=>history.push(h),transcribe:async(x,s)=>{signals.push(s);return x;}});
  await t.handle('ja');t.preview('preview');t.interrupt();assert(signals.at(-1).aborted);
  await t.handle('morgen');assert.equal(await t.done,'done');assert.deepEqual(history.at(-1).map(m=>m.content),['hello','morgen']);
});
test('end during active capture frees the input and stops monitoring', {timeout:5000}, async()=>{
  const controller=new AbortController(),source=new PassThrough(),vad=await loadVad();let closed=false;
  const op=conversation({signal:controller.signal,connected:async()=>{},consent:'disclosure',vad,
    playback:async()=>{},synthesize:async()=>Buffer.alloc(10),openInput:()=>({source,stop(){closed=true;source.destroy();}})});
  await wait(50);controller.abort();await assert.rejects(op,{name:'AbortError'});assert.equal(closed,true);
  assert.equal(source.listenerCount('data'),0);await vad.close();
});

import {existsSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import {createVoice} from './tts.mjs';

test('real Silero interrupts simulated playback on synthetic Dutch audio',{
  skip:!existsSync('.voices/vector_estimator.onnx'),timeout:15000
}, async t=>{
  const voice=await createVoice('nl');t.after(()=>voice.close());
  const wav=await voice.synthesize('Goedendag, ik wil iets vragen.');
  const pcm=execFileSync('sox',['-t','wav','-','-r','16000','-c','1','-b','16','-e','signed-integer','-t','raw','-','pad','0.25','1'],{input:wav});
  const source=new PassThrough(),vad=await loadVad();t.after(()=>vad.close());
  let turns=0, interrupted=false,closed=false;
  const output=await conversation({...policy('NL'),signal:AbortSignal.timeout(7000),vad,
    consent:'disclosure',first:'question',connected:async()=>{},onHistory:()=>{},
    openInput:()=>{setImmediate(()=>source.write(pcm));return {source,stop(){closed=true;source.destroy();}};},
    transcribe:async()=>++turns===1?'ja':'stop',synthesize:async text=>text,
    playback:async(text,signal)=>{
      if(text!=='question')return;
      setImmediate(()=>source.write(pcm));
      try {await wait(3000,undefined,{signal});}finally{interrupted=signal.aborted;}
    }});
  assert.equal(output,'stopped');assert(interrupted);assert(closed);
});

test('standalone thanks ends a call, but a follow-up question does not',async()=>{
  for(const [text,done] of [['네, 감사합니다.',true],['Bedankt voor de informatie.',true],['Dank u wel, dat is duidelijk.',true],['감사합니다. 언제 닫으세요?',false],['Bedankt. En zaterdag?',false]]) {
    const lines=[];
    const t=session({reply:async()=>text,speak:async line=>lines.push(line)});
    await t.handle('ja');await t.handle('Om negen uur.');
    t.stop('waiting');assert.equal(await t.done,done?'done':'waiting');
    assert.equal(lines.at(-1),done?policy('NL').closing:text);
  }
});
