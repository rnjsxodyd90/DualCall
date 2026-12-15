// SPDX-License-Identifier: MIT
import {createInterface} from 'node:readline/promises';
import {Readable} from 'node:stream';
import {existsSync, readFileSync} from 'node:fs';
import {parseEnv} from 'node:util';
import {execFileSync} from 'node:child_process';
import {automate,destination,preflight} from './auto.mjs';
import {capture,play,loadVad,conversation,policy,utterances} from './stream.mjs';
import {createLLM} from './llm.mjs';
import {createVoice} from './tts.mjs';
import {createWhisper} from './whisper.mjs';
import {twilioCall,twilioConfig} from './twilio.mjs';
import {phoneAudio,decoder} from './twilio-media.mjs';

const [mode,flag,...extra]=process.argv.slice(2);
const twilio=flag==='--twilio',loopback=flag==='--twilio-check';
const diagnostic=['--test','--check','--twilio-check'].includes(flag);
const kr=mode==='KR';
const lang=kr?'ko':'nl', language=kr?'polite Korean':'Dutch (Netherlands). Use formal u. Ask a single direct question in everyday Dutch. Use correct Dutch conjugation (u bent, u gaat). For opening times prefer Hoe laat gaat u ... open';
const intro=kr?'안녕하세요. 저는 문의를 대신 드리는 인공지능 음성 비서입니다.':'Goedendag, ik ben een digitale spraakassistent met een kunstmatige stem.';
const config=existsSync('.env')?parseEnv(readFileSync('.env','utf8')):{};
// Never let .env inject options into subprocesses. Diagnostics never use a paid model.
const env={...config,...process.env};
// Never pass a Twilio secret to SoX, Whisper or the speech worker.
delete process.env.TWILIO_AUTH_TOKEN;
const llm=createLLM(diagnostic?{}:env);
const confirmText=kr?' 음성 인식으로 대화해도 될까요? 동의하시면 네라고 말씀해 주세요.':' Mag ik spraakherkenning gebruiken? Zeg ja als u akkoord gaat.';
const cloudNotice=kr?' 답변을 위해 대화 텍스트를 외부 AI 업체에 보냅니다.':' Ik stuur de tekst van dit gesprek naar een externe AI-dienst voor antwoorden.';
const twilioConsent=kr?'안녕하세요. AI 음성 비서입니다. 트윌리오를 거쳐 맥에서 음성을 인식해도 될까요? 동의하시면 네라고 답해 주세요.'
  :'Goedendag. U spreekt met een AI-assistent, een computerstem. Ik heb een korte vraag. Vindt u het goed dat een computer via internet uw antwoord verwerkt? Zegt u dan even ja.';
const consent=twilio||loopback?twilioConsent:intro+(llm.remote?cloudNotice:'')+confirmText;
const io=createInterface({input:process.stdin,output:process.stdout});
const ask=async q=>(await io.question(q,{signal:ctrl.signal})).trim();
const ctrl=new AbortController();
const cancel=()=>ctrl.abort();
io.on('SIGINT',()=>{cancel();io.close();});process.once('SIGINT',cancel);process.once('SIGTERM',cancel);
let goal,voice,whisper,vad,history=[];

async function check() {
  if(flag==='--check') await preflight(kr?'+82212345678':'+31201234567');
  voice=await createVoice(lang);
  if(flag==='--check'||loopback) {
    vad=await loadVad();whisper=await createWhisper(lang);
    console.log('Silero +',whisper.backend);
  }
  const line=flag==='--test'?await llm.reply({language,goal:'내일 몇 시에 문을 여는지 물어봐.'}):consent;
  const wav=await voice.synthesize(line);
  if(loopback) {
    const pcm=decoder()(Buffer.concat([Buffer.alloc(2400,255),phoneAudio(wav),Buffer.alloc(8000,255)]));
    const words=[];
    for await(const part of utterances(vad,Readable.from([pcm]),ctrl.signal,()=>{}))words.push(await whisper.transcribe(part,ctrl.signal));
    if(!words.join('').trim())throw Error('전화 음성을 인식하지 못했습니다.');
    console.log('로컬 검사 | 8 kHz μ-law → 16 kHz PCM → Silero → Whisper:',words.join(' '));
    console.log('계정과 공개 연결은 검사하지 않았습니다. 발신하지 않았습니다.');return;
  }
  console.log(mode,line,'WAV:',wav.length,'bytes. 발신하지 않았습니다.');
}
async function automatic(number,settings) {
  if(!twilio)await preflight(number);
  console.log('모델 준비 중. 아직 발신하지 않았습니다.');
  voice=await createVoice(lang);
  vad=await loadVad();whisper=await createWhisper(lang);
  const prepared=new Map();
  const render=async(text,turn)=>{
    const wav=await voice.synthesize(text,turn);
    return twilio?phoneAudio(wav):wav;
  };
  const prepare=async text=>prepared.set(text,await render(text,ctrl.signal));
  const [first]=await Promise.all([llm.reply({language,goal,signal:ctrl.signal,auto:false}),prepare(consent)]);
  await prepare(first);
  console.log('수신:',number,'\n목적:',goal,'\n인사:',consent,'\n첫 질문:',first);
  if(twilio) {
    console.log('발신:',settings.from,'| 음성 전송: Twilio 및',settings.origin,'| AI: 로컬 Ollama');
    console.log('유료 발신 1회, 최대 5분. 통화료와 Media Streams 요금이 부과될 수 있습니다. 중단: Ctrl+C.');
    console.log(kr?'https://www.twilio.com/en-us/voice/pricing/kr':'EEA 외 발신 요금은 더 높을 수 있습니다. https://www.twilio.com/en-us/voice/pricing/nl');
  } else console.log('기본 SIM과 통화료를 확인하세요. 한 번 승인하면 AI가 대화합니다. 중단: Ctrl+C.');
  const approval=await ask(`발신: ${twilio?'TWILIO':'CALL'} ${number} 입력 (그 외 취소) > `);
  io.close();
  const signal=AbortSignal.any([ctrl.signal,AbortSignal.timeout(300000)]);
  const session=audio=>conversation({
    ...policy(mode),...audio,first,consent,vad,
    onHistory:items=>{history=items;},
    synthesize:(text,turn)=>prepared.get(text)??render(text,turn),
    transcribe:whisper.transcribe,
    reply:(history,turn)=>llm.reply({language,goal,history,signal:turn,auto:true})
  });
  const opts={mode,number,approval,signal};
  const result=twilio ? await twilioCall({...opts,config:settings,session})
    : await automate({...opts,session:connected=>session({signal,connected,openInput:()=>capture(),playback:play})});
  console.log('처리 결과:',result);
}
async function manual() {
  voice=await createVoice(lang);
  const {signal}=ctrl;
  const mic=flag!=='--text' && existsSync('ggml-small.bin') &&
    (await ask('동의받은 마이크 입력: mic / 직접 입력: Enter > '))==='mic';
  if(mic) whisper=await createWhisper(lang);
  console.log('휴대폰에서 회선을 선택하고 직접 발신하세요. 종료 시 전화도 직접 끊으세요.');
  for(let i=0;i<20;i++) {
    const next=await llm.reply({language,goal,history,signal,auto:false});
    const line=i?next:intro+(llm.remote?cloudNotice:'')+' '+next;
    console.log(line);
    if(await ask('소리 내어 읽기: y / 그 외 중단 > ')!=='y')return;
    await play(await voice.synthesize(line,signal),signal,null);
    history.push({role:'assistant',content:next});
    const answer=mic?await whisper.transcribe(execFileSync('rec',['-q','-r','16000','-c','1','-b','16','-e','signed-integer','-L','-t','raw','-','trim','0','20','silence','1','0.06','1%','1','0.7','1%'],{timeout:25000}),signal):await ask('상대방의 말 (빈칸 종료) > ');
    if(!answer || policy(mode).stopWords.test(answer))return;
    if(mic)console.log('상대:',answer);
    history.push({role:'user',content:answer.slice(0,1000)});
  }
}
async function run(){
  if(extra.length||!['KR','NL'].includes(mode)||![undefined,'--auto','--twilio','--twilio-check','--text','--test','--check'].includes(flag))throw Error('KR|NL [--auto|--twilio|--twilio-check|--text|--test|--check]');
  console.log(`${mode} | ${llm.provider} · ${llm.model} | Supertonic 3`);
  if(diagnostic)return check();
  const auto=twilio||flag==='--auto';
  if(twilio && llm.provider!=='ollama')throw Error('Twilio 모드는 로컬 Ollama만 사용합니다. CALL_PROVIDER=ollama로 설정하세요.');
  const settings=twilio?twilioConfig(env):null;
  if(auto&&!process.stdin.isTTY)throw Error('자동 발신은 대화형 터미널에서만 사용할 수 있습니다.');
  if(llm.remote && await ask('목적과 대화 텍스트가 외부로 전송되며 비용이 발생할 수 있습니다. 허용: CLOUD > ')!=='CLOUD')return;
  const number=auto?destination(mode,await ask('수신 번호: ')):null;
  goal=await ask('문의할 내용 (예약, 결제, 민감정보 제외): ');
  if(!goal||goal.length>600)return;
  if(number)await automatic(number,settings);else await manual();
}
try {await run();}
catch(e) {console.error('중지됨:',e.message);process.exitCode=1;}
finally {
  io.close();await Promise.allSettled([voice?.close(),whisper?.close(),vad?.close()]);
  if(history.some(t=>t.role==='user')) {
    try {console.log('\n로컬 통화 요약 (내용을 직접 확인하세요)\n'+await llm.summary({goal,history,signal:AbortSignal.timeout(30000)}));}
    catch {console.error('로컬 Qwen 요약 실패. 위 대화 내용을 확인하세요.');}
  }
}
