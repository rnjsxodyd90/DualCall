// SPDX-License-Identifier: MIT
import {execFile,execFileSync} from 'node:child_process';
import {setTimeout as wait} from 'node:timers/promises';
import {promisify} from 'node:util';
import {incoming as rx,outgoing as tx} from './stream.mjs';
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
const phone=async(action,number)=>{
  const {stdout}=await promisify(execFile)('./.dualcall-phone',[action,number],{encoding:'utf8',timeout:4500});
  return stdout.trim();
};
export async function preflight(number) {
  for(const path of ['.dualcall-phone','ggml-small.bin','.voices/vector_estimator.onnx']) {
    if (!existsSync(path)) throw Error('먼저 ./Setup.command --auto 를 실행하세요.');
  }
  execFileSync('/usr/bin/which',['sox','whisper-cli']);
  await phone('check',number);
  const raw=execFileSync('sox',['-t','coreaudio',rx,'-r','16000','-c','1','-b','16','-e','signed-integer','-L','-t','raw','-','remix','1,2','trim','0','0.25'],{timeout:5000});
  if(raw.length<5000) throw Error('BlackHole 16ch 입력 및 마이크 권한을 확인하세요.');
  execFileSync('sox',['-n','-r','48000','-c','2','-t','coreaudio',tx,'trim','0','0.1'],{timeout:5000});
}
export const mac = {
  phone, wait,
  dial: number => execFileSync('/usr/bin/open',[`tel:${number}`],{timeout:5000}),
};
export async function automate({mode,number,approval,session,signal}, device=mac) {
  if (destination(mode,number)!==number || approval!==`CALL ${number}`) return 'cancelled';
  const state=async action=>{
    signal.throwIfAborted();
    const value=await device.phone(action,number);
    signal.throwIfAborted();return value;
  };
  const connected=async()=>{if(await state('status')!=='connected')throw Error('통화 연결을 확인할 수 없습니다.');};
  await state('check');
  try {
    signal.throwIfAborted();device.dial(number);
    let confirm=true, active=false;
    const deadline=Date.now()+45000;
    for(let i=0;i<90 && Date.now()<deadline;i++) {
      await device.wait(500,undefined,{signal});
      const s=await state(confirm?'confirm':'status');
      if(s==='connected') {active=true; break;}
      if(s==='pressed'||s==='ringing'||i>=10) confirm=false;
    }
    if(!active) throw Error('45초 안에 번호, 종료 버튼과 통화 시간을 확인하지 못했습니다.');
    await connected();
    return await session(connected);
  } finally {
    try { await device.phone('end',number); }
    catch {console.error('자동 종료를 확인할 수 없습니다. 전화 앱에서 직접 끊으세요.');}
    console.log('전화 앱에서 통화 종료를 확인하세요. FaceTime 오디오 설정을 복원하세요.');
  }
}
