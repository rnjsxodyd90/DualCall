// SPDX-License-Identifier: MIT
import {destination} from './auto.mjs';
import {openBridge} from './twilio-media.mjs';

export function twilioConfig(env) {
  const {TWILIO_ACCOUNT_SID:account,TWILIO_AUTH_TOKEN:token,TWILIO_FROM:from,TWILIO_STREAM_ORIGIN:origin}=env;
  if(!/^AC[\da-f]{32}$/i.test(account) || !/^[a-zA-Z0-9]{32}$/.test(token))throw Error('TWILIO_ACCOUNT_SID와 TWILIO_AUTH_TOKEN을 확인하세요.');
  if(!/^\+[1-9]\d{7,14}$/.test(from))throw Error('TWILIO_FROM에 인증한 발신 번호를 국제 형식으로 입력하세요.');
  if(!/^wss:\/\/(?:[a-z0-9][a-z0-9-]*\.)+[a-z]{2,}$/i.test(origin) || !URL.canParse(origin))throw Error('TWILIO_STREAM_ORIGIN에 경로 없이 wss://공개도메인을 입력하세요.');
  return {account,token,from,origin:new URL(origin).origin};
}

const terminal=['completed','failed','busy','canceled','no-answer'];
export async function twilioCall({mode,number,approval,signal,session,config},{request=fetch,...bridgeOptions}={}) {
  if(!['KR','NL'].includes(mode) || destination(mode,number)!==number || approval!==`TWILIO ${number}`)return 'cancelled';
  signal.throwIfAborted();
  const {account,token,from}=config;
  if(number===from)throw Error('발신 번호와 수신 번호가 같습니다.');
  const base=`https://api.twilio.com/2010-04-01/Accounts/${account}`;
  const headers={authorization:'Basic '+Buffer.from(`${account}:${token}`).toString('base64')};
  async function api(path,params) {
    let res,data;
    try {
      res=await request(base+path+'.json',{method:params?'POST':'GET',headers,redirect:'error',
        body:params?new URLSearchParams(params):undefined,signal:AbortSignal.timeout(8000)});
      if(res.ok)data=await res.json();
    } catch {throw Error('Twilio API 응답을 확인할 수 없습니다.');}
    if(!res.ok)throw Error(`Twilio HTTP ${res.status}. 계정, 발신 번호와 발신 국가 권한을 확인하세요.`);
    return data;
  }
  const info=await api('');
  signal.throwIfAborted();
  if(info?.sid!==account || info.status!=='active' || info.type!=='Full')throw Error('활성 Full 계정이 필요합니다. 체험 계정은 Media Streams를 지원하지 않습니다. 발신하지 않았습니다.');
  const bridge=await openBridge(config,signal,bridgeOptions);
  let sid;
  try {
    bridge.signal.throwIfAborted();
    const Twiml=`<Response><Connect><Stream url="${bridge.url}"/></Connect><Hangup/></Response>`;
    // Do not cancel or retry an in-flight create: we need the SID to hang up even after Ctrl+C.
    try {
      const call=await api('/Calls',{To:number,From:from,Twiml,Timeout:30,TimeLimit:300,Record:false});
      if(!/^CA[\da-f]{32}$/i.test(call?.sid) || call.account_sid!==account)throw Error('Twilio 통화 ID를 확인할 수 없습니다.');
      sid=call.sid;
    } catch(e) {throw Error(`${e.message} 재발신 전에 Twilio 콘솔에서 통화 여부를 확인하세요.`);}
    bridge.signal.throwIfAborted();
    const audio=await bridge.ready(sid);
    return await session(audio);
  } finally {
    bridge.close();
    if(sid) {
      const path='/Calls/'+sid;
      const ended=record=>record?.sid===sid && terminal.includes(record.status);
      // A peer hang-up or <Hangup/> can win the race with this update.
      if(!ended(await api(path,{Status:'completed'}).catch(()=>null)) && !ended(await api(path).catch(()=>null))) {
        throw Error('Twilio 종료 미확인. 지금 콘솔에서 통화를 확인하고 필요하면 직접 끊으세요.');
      }
    }
  }
}
