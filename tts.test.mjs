// SPDX-License-Identifier: MIT
import test from 'node:test';
import assert from 'node:assert/strict';
import {existsSync} from 'node:fs';
import {createVoice} from './tts.mjs';

test('rejects unknown languages before starting the worker',async()=>{
  await assert.rejects(createVoice('en'),/ko or nl/);
});

const skip=!existsSync(new URL('.voices/vector_estimator.onnx',import.meta.url)) && 'Run node tts-setup.mjs first.';
for(const [lang,text] of [
  ['ko','안녕하세요. 내일 몇 시에 문을 여시나요?'],
  ['nl','Goedendag, hoe laat gaat u morgen open?']
]) {
  test(`${lang}: cancels stale speech and generates a new PCM WAV offline`,{skip},async t=>{
    const voice=await createVoice(lang);
    try {
      await assert.rejects(voice.synthesize(text,AbortSignal.abort()),{name:'AbortError'});
      await assert.rejects(voice.synthesize('  '),/characters/);
      const controller=new AbortController();
      const stale=voice.synthesize(text.repeat(5),controller.signal);
      setTimeout(()=>controller.abort(),10);
      await assert.rejects(stale,{name:'AbortError'});
      const start=performance.now();
      const wav=await voice.synthesize(text);
      assert(Buffer.isBuffer(wav));
      assert.equal(wav.toString('ascii',0,4),'RIFF');
      assert.equal(wav.toString('ascii',8,16),'WAVEfmt ');
      assert.equal(wav.readUInt32LE(4),wav.length-8);
      assert.equal(wav.readUInt16LE(20),1);
      assert.equal(wav.readUInt16LE(22),1);
      assert.equal(wav.readUInt32LE(24),44100);
      assert.equal(wav.readUInt16LE(34),16);
      assert.equal(wav.toString('ascii',36,40),'data');
      assert.equal(wav.readUInt32LE(40),wav.length-44);
      const seconds=(wav.length-44)/88200;
      assert(seconds>1 && seconds<8);
      let energy=0;
      for(let i=44;i<wav.length;i+=2) energy+=wav.readInt16LE(i)**2;
      const rms=Math.sqrt(energy/(seconds*44100));
      assert(rms>100);
      t.diagnostic(`${lang}: ${seconds.toFixed(2)} s, RMS ${Math.round(rms)}, ${Math.round(performance.now()-start)} ms`);
    } finally {await voice.close();}
    await assert.rejects(voice.synthesize(text),/closed/);
  });
}

test('closing during inference cancels the request and lets the worker exit',{skip},async()=>{
  const voice=await createVoice('ko');
  const rejected=assert.rejects(voice.synthesize('안녕하세요. 내일 몇 시에 문을 여시나요?'),/closed/);
  await new Promise(resolve=>setTimeout(resolve,50));
  await Promise.all([voice.close(),rejected]);
});
