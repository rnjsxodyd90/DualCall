// Run locally with installed models. Does not open a device, play audio, or call a provider.
import {loadVad,utterances} from './stream.mjs';
import {createVoice} from './tts.mjs';
import {createWhisper} from './whisper.mjs';
import {execFileSync} from 'node:child_process';
import {Readable} from 'node:stream';
import {writeFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const v=await loadVad();
for(const lang of ['ko','nl']) {
  const t=await createVoice(lang), w=await createWhisper(lang);
  try {
    const start=Date.now();
    const wav=await t.synthesize(lang==='ko'?'안녕하세요. 저는 문의를 대신 드리는 인공지능 비서입니다. 내일 몇 시에 문을 여시나요?':'Goedendag, ik ben een digitale AI-assistent. Hoe laat gaat u morgen open?');
    console.log('TTS',lang,Date.now()-start,'ms',wav.length,'bytes',w.backend);
    if(process.argv.includes('--save'))writeFileSync(`DualCall-AI-${lang}.wav`,wav);
    const p=execFileSync('sox',['-t','wav','-','-r','16000','-c','1','-b','16','-e','signed-integer','-t','raw','-','pad','0.3','1'],{input:wav});
    let starts=0, transcript='';
    for await(const seg of utterances(v,Readable.from([p]),AbortSignal.timeout(15000),()=>starts++)){
      const q=Date.now();const text=await w.transcribe(seg); transcript+=text;
      console.log(lang,'VAD',seg.length/32000,'s',text,Date.now()-q,'ms');
    }
    assert(starts>0);assert.match(transcript,lang==='ko'?/내일|안녕/:/morgen|open/i);
  }finally{await w.close();await t.close();}
}
await v.close();
