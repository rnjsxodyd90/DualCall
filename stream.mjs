// SPDX-License-Identifier: MIT
import {initializeLogger, VADEventType as Event, llm} from '@livekit/agents';
import {VAD} from '@livekit/agents-plugin-silero';
import {AudioFrame} from '@livekit/rtc-node';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {setTimeout as wait} from 'node:timers/promises';
initializeLogger({pretty:false,level:'error'});

export const loadVad = () => VAD.load({sampleRate:16000,forceCPU:true,minSpeechDuration:96,
  minSilenceDuration:416,prefixPaddingDuration:256,maxBufferedSpeech:24000});
export const incoming = 'BlackHole 16ch', outgoing = 'BlackHole 2ch';
const pcm = f => Buffer.from(f.data.buffer,f.data.byteOffset,f.data.byteLength);

// Keep one capture stream running during recognition, generation and playback.
export async function* utterances(vad, source, signal, interrupt, preview) {
  const stream=vad.stream();
  let remainder=Buffer.alloc(0), partial=[], error, ended=false, pushed=0, seen=0, closed=false;
  const push=chunk=>{
    if(closed)return;
    const data=Buffer.concat([remainder,chunk]);
    let i=0;
    for(;i+1024<=data.length;i+=1024) {
      const frame=new Int16Array(data.buffer,data.byteOffset+i,512);
      pushed++;stream.pushFrame(new AudioFrame(frame,16000,1,512));
    }
    remainder=data.subarray(i);
  };
  const end=()=>{ended=true;if(seen>=pushed)stop();};
  const fail=e=>{error=e;end();};
  // Silero 1.12 does not end its event stream after endInput. Drain frames, close once.
  const stop=()=>{if(!closed){closed=true;stream.endInput();stream.close();}};
  signal.throwIfAborted();
  signal.addEventListener('abort',stop,{once:true});
  source.on('data',push).once('error',fail).once('end',end);
  try {
    for await(const ev of stream) {
      signal.throwIfAborted();
      if(ev.type===Event.INFERENCE_DONE && ++seen>=pushed && ended) setImmediate(stop);
      if(ev.type===Event.START_OF_SPEECH) {
        interrupt();
        partial=[pcm(ev.frames[0])];
      } else if(ev.type===Event.INFERENCE_DONE && ev.speaking) {
        if(ev.speechDuration>22000) throw Error('한 발화가 너무 깁니다. 직접 이어받으세요.');
        partial.push(pcm(ev.frames[0]));
        if(partial.length%64===0) preview?.(Buffer.concat(partial.slice(-192)));
      } else if(ev.type===Event.END_OF_SPEECH) {
        partial=[];
        yield pcm(ev.frames[0]);
      }
    }
    if(error) throw error;
  } finally {
    source.off('data',push).off('error',fail).off('end',end);
    signal.removeEventListener('abort',stop);stop();
  }
}

export function capture(device=incoming) {
  const args=device ? ['-t','coreaudio',device] : ['-d'];
  const child=spawn('sox',['-q','--buffer','4096',...args,'-r','16000','-c','1','-b','16','-e','signed-integer','-L','-t','raw','-',...(device?['remix','1,2']:[])],{stdio:['ignore','pipe','inherit']});
  child.on('error',e=>child.stdout.destroy(e));
  return {source:child.stdout,stop:()=>child.kill('SIGKILL')};
}
export async function play(wav,signal,device=outgoing) {
  signal.throwIfAborted();
  const out=device ? ['-t','coreaudio',device] : ['-d'];
  const child=spawn('sox',['-q','--buffer','4096','-t','wav','-',...out],{stdio:['pipe','ignore','inherit'],signal,killSignal:'SIGKILL',timeout:30000});
  child.stdin.on('error',e=>{if(e.code!=='EPIPE')child.kill('SIGKILL');});
  child.stdin.end(wav);
  const [code]=await once(child,'close');
  signal.throwIfAborted();
  if(code!==0) throw Error('음성 출력에 실패했습니다.');
}

// A fresh controller per utterance prevents even a late, non-cooperative model from speaking.
export function turns({signal,transcribe,reply,speak,first,consent,closing,onHistory,stopWords,accept}) {
  const ctx=new llm.ChatContext();
  const log=(role,content)=>{
    ctx.addMessage({role,content});
    const history=ctx.items.map(m=>({role:m.role,content:m.textContent}));
    onHistory(history);return history;
  };
  let stage='consent',current,partial,round=0,timer,finished=false;
  const done=Promise.withResolvers();
  const stop=(reason,error)=>{
    if(finished) return;
    finished=true;clearTimeout(timer);current?.abort();partial?.abort();
    signal.removeEventListener('abort',abort);
    if(error) done.reject(error);else done.resolve(reason);
  };
  const abort=()=>stop(null,signal.reason);
  const watch=ms=>{clearTimeout(timer);timer=setTimeout(()=>stop('silence'),ms);};
  const interrupt=()=>{
    if(finished) return;
    current?.abort();partial?.abort();watch(30000);
  };
  const preview=pcm=>{
    if(finished || partial || stage==='consent') return;
    const ctrl=new AbortController(); partial=ctrl;
    transcribe(pcm,ctrl.signal).then(text=>{
      if(text && !ctrl.signal.aborted) console.log('인식 중:',text);
    }).catch(()=>{}).finally(()=>{if(partial===ctrl)partial=null;});
  };
  async function handle(pcm) {
    if(finished) return;
    interrupt();
    const op=new AbortController();current=op;
    const turn=AbortSignal.any([signal,op.signal]);
    try {
      const text=(await transcribe(pcm,turn)).trim();turn.throwIfAborted();
      console.log('상대:',text);
      let next;
      if(stage==='consent') {
        if(!accept(text)) return stop('no-consent');
        stage='dialogue';next=first;
      } else {
        if(!text || stopWords.test(text)) return stop('stopped');
        const history=log('user',text.slice(0,1000));
        if(++round>=10) return stop('turn-limit');
        next=await reply(history,turn);turn.throwIfAborted();
      }
      // Local models sometimes produce just a farewell instead of the DONE marker.
      const last=next==='DONE' || /^(?:(?:네[, ]*|예[, ]*)?(?:감사합니다|고맙습니다)|(?:bedankt|dank u wel|dankuwel)(?: voor (?:de informatie|uw hulp)|, dat is duidelijk)?)[.! ]*$/i.test(next);
      const line=last?closing:next;
      clearTimeout(timer);
      await speak(line,turn);turn.throwIfAborted();
      if(last) return stop('done');
      log('assistant',line);watch(20000);
    } catch(e) {if(!turn.aborted)stop(null,e);}
  }
  signal.addEventListener('abort',abort,{once:true});
  if(signal.aborted) abort(); else watch(20000);
  return {handle,interrupt,preview,stop,done:done.promise};
}

export async function conversation(opts) {
  const session=new AbortController();
  const signal=AbortSignal.any([opts.signal,session.signal]);
  const verify=async()=>{await opts.connected();signal.throwIfAborted();};
  const speak=async(text,turn)=>{
    const wav=await opts.synthesize(text,turn);
    turn.throwIfAborted();await verify();turn.throwIfAborted();
    console.log('AI:',text);
    await opts.playback(wav,turn);
  };
  // The disclosure is never cut off. Only then listen for a local consent response.
  await speak(opts.consent,signal);
  const mic=opts.openInput();
  const t=turns({...opts,signal,speak});
  const listen=async()=>{
    for await(const pcm of utterances(opts.vad,mic.source,signal,t.interrupt,t.preview)) {
      // Do not await: the next speech onset must cancel a pending reply or playback.
      void t.handle(pcm);
    }
    if(!signal.aborted)throw Error('오디오 입력이 끊겼습니다.');
  };
  const monitor=async()=>{while(!signal.aborted){await wait(1000,undefined,{signal});await verify();}};
  const jobs=[listen(),monitor()];
  for(const job of jobs) job.catch(e=>t.stop(null,e));
  try {return await t.done;}
  finally {session.abort();mic.stop();await Promise.allSettled(jobs);}
}

export function policy(mode) {
  const yes=mode==='KR'? /^(네|예|네 맞습니다|괜찮습니다|네,? 괜찮습니다|네,? 말씀하세요)$/ : /^(ja|ja hoor|ja,? (?:hoor,? )?(?:dat is |is )?(?:goed|prima)|(?:dat is |is )?goed|prima|akkoord|oké|oke|ok|ja,? zeker|zeker|ja,? oké)$/;
  return {
    accept:text=>yes.test(text.toLowerCase().trim().replace(/[.!?,。]+$/u,'')),
    stopWords:/그만|거절|끊어|싫어|안 됩니다|전화하지|주민등록|비밀번호|인증번호|\b(stop|geen interesse|niet bellen|wachtwoord|bsn|pincode)\b/i,
    closing:mode==='KR'?'감사합니다. 좋은 하루 보내세요.':'Dank u wel. Fijne dag.'
  };
}
