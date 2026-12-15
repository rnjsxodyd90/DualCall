// SPDX-License-Identifier: MIT
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {existsSync} from 'node:fs';
import {setTimeout as delay} from 'node:timers/promises';
import {createVoice} from './tts.mjs';
import {createWhisper} from './whisper.mjs';

const local = name=>existsSync(new URL(name,import.meta.url));
const sox = ['/opt/homebrew/bin/sox','/usr/local/bin/sox'].find(p=>existsSync(p));
const skip = !sox || !local('ggml-small.bin') || !local('.voices/vector_estimator.onnx');
const aborted = {name:'AbortError'};

test('Whisper rejects other languages',async()=>{
  await assert.rejects(createWhisper('en'),RangeError);
});

for (const [lang,phrase,expected] of [
  ['nl','Goedemorgen. Hoe gaat het met u vandaag?',/vandaag/i],
  ['ko','안녕하세요. 오늘 날씨가 좋습니다.',/안녕|오늘|날씨/]
]) test(`Whisper ${lang} ignores cancelled windows and closes`,{skip,timeout:45000},async t=>{
  const voice=await createVoice(lang);
  t.after(()=>voice.close());
  const pcm=execFileSync(sox,['-D','-t','wav','-','-r','16000','-c','1','-b','16','-e','signed-integer','-t','raw','-'],{input:await voice.synthesize(phrase)});
  const w = await createWhisper(lang);
  t.after(()=>w.close());
  assert.match(w.backend,local('.whisper-worker') ? /^whisper-worker \((GPU|CPU)\)$/ : /^whisper-cli$/);
  await assert.rejects(w.transcribe(Buffer.alloc(1)),TypeError);
  await assert.rejects(w.transcribe(pcm,AbortSignal.abort()),aborted);
  const controller = new AbortController();
  const pending = w.transcribe(Buffer.alloc(32000),controller.signal);
  const next = w.transcribe(pcm);
  await delay(50);
  controller.abort();
  await assert.rejects(pending,aborted);
  const text = await next;
  t.diagnostic(`${w.backend}: ${text}`);
  assert.match(text,expected);
  const interrupted = assert.rejects(w.transcribe(pcm),aborted);
  await delay(30);
  await w.close();
  await interrupted;
  await assert.rejects(w.transcribe(pcm),aborted);
});
