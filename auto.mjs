// SPDX-License-Identifier: MIT
import {execFileSync} from 'node:child_process';
import {setTimeout as wait} from 'node:timers/promises';
import {existsSync} from 'node:fs';

// Only ordinary geographic and mobile numbers. No service codes or extensions.
export function destination(mode, input) {
  const digits = input.trim().replace(/[ ()-]/g, '');
  const cc = mode === 'KR' ? '+82' : '+31';
  const number = digits.replace(/^0/, cc);
  const valid = mode === 'KR' ? /^\+82(?:10\d{8}|(?:2|3[1-3]|4[1-4]|5[1-5]|6[1-4])\d{7,8})$/
    : /^\+31[1-7]\d{8}$/;
  if (!valid.test(number)) throw Error(`${mode}: 일반 유선 또는 휴대전화 번호를 입력하세요. 내선, 특수번호, 타 국가는 지원하지 않습니다.`);
  return number;
}
const phone = (action, number) => execFileSync('./.dualcall-phone',[action,number],{encoding:'utf8',timeout:4500}).trim();
const rx='BlackHole 16ch', tx='BlackHole 2ch';
function audio(args, input) {
  return execFileSync('sox',['--buffer','65536',...args],{input,timeout:25000,maxBuffer:2**21});
}
export function receive(probe=false) {
  return audio(['-t','coreaudio',rx,'-r','16000','-c','1','-b','16','-e','signed-integer','-L','-t','raw','-',
    'remix','1,2','trim','0',...(probe ? ['0.25'] : ['20','silence','1','0.06','0.5%','1','0.9','0.5%'])]);
}
export function transmit(wav) {
  audio(['-t','wav','-','-t','coreaudio',tx],wav);
}
export function preflight(number) {
  for(const path of ['.dualcall-phone','ggml-small.bin','package/dist/espeak-ng.wasm']) {
    if (!existsSync(path)) throw Error('먼저 ./Setup.command --auto 를 실행하세요.');
  }
  execFileSync('/usr/bin/which',['sox','whisper-cli']);
  phone('check',number);
  if(receive(true).length<5000) throw Error('BlackHole 16ch 입력 및 마이크 권한을 확인하세요.');
  audio(['-n','-r','48000','-c','2','-t','coreaudio',tx,'trim','0','0.1']);
}
export const mac = {
  phone, wait,
  dial: number => execFileSync('/usr/bin/open',[`tel:${number}`],{timeout:5000}),
};
export async function automate({mode,number,approval,voice,listen,reply,first,consent,signal}, device=mac) {
  if (destination(mode,number)!==number || approval!==`CALL ${number}`) return 'cancelled';
  const check = () => {signal.throwIfAborted();};
  const state = action => {check();return device.phone(action,number);};
  const connected = () => {if(state('status')!=='connected') throw Error('통화 연결을 확인할 수 없습니다.');};
  const say = async text => {connected(); console.log('AI:',text); await voice(text,connected);};
  const hear = () => {connected(); const text=listen(); connected(); console.log('상대:',text);return text;};
  state('check');
  try {
    device.dial(number);
    let confirm=true, active=false;
    const deadline=Date.now()+45000;
    for(let i=0;i<90 && Date.now()<deadline;i++) {
      await device.wait(500,undefined,{signal});
      const s=state(confirm?'confirm':'status');
      if(s==='connected') {active=true; break;}
      if(s==='pressed'||s==='ringing'||i>=10) confirm=false;
    }
    if(!active) throw Error('45초 안에 번호, 종료 버튼과 통화 시간을 확인하지 못했습니다.');
    await say(consent);
    const ok=hear().toLowerCase().trim().replace(/[.!?,。]+$/u,'');
    if(!(mode==='KR'? /^(네|예|네 맞습니다|괜찮습니다|네,? 괜찮습니다|네,? 말씀하세요)$/ : /^(ja|ja hoor|ja,? dat is goed|prima|akkoord)$/).test(ok)) return 'no-consent';
    const history=[];
    let next=first;
    for(let i=0;i<10;i++) {
      await say(next);
      const answer=hear();
      if(!answer || /그만|거절|끊어|싫어|안 됩니다|전화하지|주민등록|비밀번호|인증번호|\b(stop|geen interesse|niet bellen|wachtwoord|bsn|pincode)\b/i.test(answer)) return 'stopped';
      history.push({role:'assistant',content:next},{role:'user',content:answer.slice(0,1000)});
      if(i===9) break;
      next=await reply(history,signal);
      check();
      if(next==='DONE') {
        await say(mode==='KR'?'감사합니다. 좋은 하루 보내세요.':'Dank u wel. Fijne dag.');
        return 'done';
      }
    }
    return 'turn-limit';
  } finally {
    try { device.phone('end',number); }
    catch {console.error('자동 종료를 확인할 수 없습니다. 전화 앱에서 직접 끊으세요.');}
    console.log('전화 앱에서 통화 종료를 확인하세요. FaceTime 오디오 설정을 복원하세요.');
  }
}
