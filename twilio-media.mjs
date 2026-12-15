// SPDX-License-Identifier: MIT
import {execFileSync} from 'node:child_process';
import {createHmac,randomUUID,timingSafeEqual} from 'node:crypto';
import {EventEmitter,once} from 'node:events';
import {PassThrough} from 'node:stream';
import {WebSocket,WebSocketServer} from 'ws';

// SoX filters the 44.1 kHz voice before downsampling. Twilio expects raw G.711, not WAV.
export function phoneAudio(wav) {
  const data=execFileSync('sox',['-q','-t','wav','-','-r','8000','-c','1','-t','ul','-','rate','-v','8000'],{input:wav,timeout:5000});
  if(!data.length || data.length>8000*30) throw Error('전화 음성 길이를 확인하세요. 한 문장은 최대 30초입니다.');
  return data;
}

// Invert G.711 mu-law and interpolate across packet boundaries without buffering another frame.
const samples=Int16Array.from({length:256},(_,byte)=>{
  const u=byte^255, magnitude=((132+((u&15)<<3))<<((u>>4)&7))-132;
  return u&128 ? -magnitude : magnitude;
});
export function decoder() {
  let previous=0;
  return bytes=>{
    const pcm=Buffer.alloc(bytes.length*4);
    for(let i=0;i<bytes.length;i++) {
      const sample=samples[bytes[i]];
      pcm.writeInt16LE((previous+sample)>>1,4*i);
      pcm.writeInt16LE(sample,4*i+2);previous=sample;
    }
    return pcm;
  };
}

function signed(url,token,header) {
  if(typeof header!=='string')return false;
  const supplied=Buffer.from(header);
  // Voice upgrades have no form fields. Never use a proxy's Host header to build this URL.
  return [url,url.replace(/^wss:/,'https:')].some(target=>{
    const expected=Buffer.from(createHmac('sha1',token).update(target).digest('base64'));
    return supplied.length===expected.length && timingSafeEqual(supplied,expected);
  });
}

export async function openBridge({origin,account,token},stop,{port=8765,connect=url=>new WebSocket(url,{handshakeTimeout:5000,maxPayload:128})}={}) {
  const path=`/dualcall/${randomUUID()}/`,url=origin+path;
  const probePath=`/dualcall/check/${randomUUID()}/`,answer=randomUUID();
  const events=new EventEmitter(),lost=new AbortController(),source=new PassThrough(),decode=decoder();
  const signal=AbortSignal.any([stop,lost.signal]);
  let socket,start,input=false,sequence=0,probing=true;
  const fail=()=>lost.abort(Error('Twilio 음성 연결이 끊겼거나 메시지 형식이 잘못됐습니다.'));
  const server=new WebSocketServer({host:'127.0.0.1',port,maxPayload:16384,perMessageDeflate:false,
    verifyClient:({req})=>!signal.aborted && (probing ? req.url===probePath :
      !socket && req.url===path && signed(url,token,req.headers['x-twilio-signature']))});
  const close=()=>{
    lost.abort();source.destroy();
    for(const ws of server.clients) {
      ws.close(1000);setTimeout(()=>ws.terminate(),1000).unref();
    }
    server.close();
  };
  server.on('connection',(ws,req)=>{
    if(req.url===probePath) {ws.on('error',()=>{});ws.send(answer);ws.close();return;}
    socket=ws;
    ws.on('error',fail).on('close',fail).on('message',(data,binary)=>{
      try {
        if(binary || signal.aborted)return fail();
        const m=JSON.parse(data.toString());
        if(!start && m.event==='connected')return;
        if(!start && m.event==='start') {
          const s=m.start,format=s.mediaFormat;
          if(s.accountSid!==account || !/^CA[\da-f]{32}$/i.test(s.callSid) || !/^MZ[\da-f]{32}$/i.test(s.streamSid) ||
            s.streamSid!==m.streamSid || format.encoding!=='audio/x-mulaw' || format.sampleRate!==8000 || format.channels!==1)return fail();
          start=s;events.emit('started');return;
        }
        if(!start || m.streamSid!==start.streamSid)return fail();
        if(m.event==='mark')events.emit('mark:'+m.mark.name);
        else if(m.event==='media') {
          if(m.media.track!=='inbound' || typeof m.media.payload!=='string')return fail();
          if(!input)return; // Discard all speech before the disclosure finishes playing.
          const bytes=Buffer.from(m.media.payload,'base64');
          if(!bytes.length || bytes.toString('base64')!==m.media.payload || !source.write(decode(bytes)))return fail();
        } else if(m.event!=='dtmf')fail(); // Includes stop, duplicate start and unknown messages.
      } catch {fail();}
    });
  });
  try {
    await once(server,'listening',{signal});server.on('error',fail);
    // Prove the public TLS route reaches this process before requesting a paid call.
    const probe=connect(origin+probePath,server.address().port);
    probe.on('error',()=>{});
    try {
      const [reply]=await once(probe,'message',{signal:AbortSignal.any([signal,AbortSignal.timeout(6000)])});
      if(reply.toString()!==answer)throw Error();
    } finally {probe.terminate();}
    probing=false;
  } catch {
    close();stop.throwIfAborted();throw Error('Twilio 연결 검사 실패. 공개 WSS 주소와 로컬 포트 8765를 확인하세요. 발신하지 않았습니다.');
  }
  const connected=()=>{
    signal.throwIfAborted();
    if(!start || socket?.readyState!==WebSocket.OPEN)throw Error('Twilio 음성 연결을 확인할 수 없습니다.');
  };
  const send=(event,fields)=>socket.send(JSON.stringify({event,streamSid:start.streamSid,...fields}));
  async function playback(audio,turn) {
    connected();turn.throwIfAborted();
    const name=String(++sequence);
    const limit=AbortSignal.timeout(5000+Math.ceil(audio.length/8));
    const active=AbortSignal.any([signal,turn,limit]);
    for(let i=0;i<audio.length;i+=1600)send('media',{media:{payload:audio.subarray(i,i+1600).toString('base64')}});
    send('mark',{mark:{name}});
    try {await once(events,'mark:'+name,{signal:active});active.throwIfAborted();}
    catch {
      // Twilio also echoes marks for cleared audio. Never commit that line or unblock a later turn.
      if(socket.readyState===WebSocket.OPEN)send('clear');
      active.throwIfAborted();throw Error('Twilio 재생 확인 실패.');
    }
  }
  return {url,signal,close,async ready(callSid) {
    if(!start) {
      try {await once(events,'started',{signal:AbortSignal.any([signal,AbortSignal.timeout(45000)])});}
      catch {signal.throwIfAborted();throw Error('45초 안에 Twilio 음성이 연결되지 않았습니다. 통화 기록과 WSS 설정을 확인하세요.');}
    }
    connected();
    if(start.callSid!==callSid)throw Error('Twilio 통화 ID가 다릅니다.');
    return {signal,connected,playback,openInput(){connected();input=true;return {source,stop(){input=false;source.destroy();}};}};
  }};
}
