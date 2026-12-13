// SPDX-License-Identifier: MIT
import {on} from 'node:events';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {Worker,parentPort,workerData} from 'node:worker_threads';

export async function createVoice(lang) {
  if(!['ko','nl'].includes(lang)) throw Error('Use ko or nl for speech.');
  const worker=new Worker(new URL(import.meta.url),{workerData:{dualcallLang:lang},execArgv:[]});
  const pending=new Map();
  let sequence=0, closed;
  function stop(error) {
    closed=error;
    for(const finish of pending.values()) finish({error});
  }
  worker.on('error',stop);
  const exited=new Promise(resolve=>worker.once('exit',()=>{
    stop(Error('Voice worker closed.'));
    resolve();
  }));
  worker.on('message',message=>pending.get(message.id)?.(message));
  await new Promise((resolve,reject)=>{
    pending.set(0,({error})=>{
      pending.delete(0);
      if(error) reject(Error(`Cannot load Supertonic 3. Run node tts-setup.mjs. ${error.message}`));
      else resolve();
    });
  });
  return {
    async synthesize(text,signal) {
      signal?.throwIfAborted();
      if(closed) throw closed;
      if(typeof text!=='string' || !text.trim() || text.length>512) throw Error('Use 1 to 512 characters for speech.');
      const id=++sequence;
      const cancelled=new Int32Array(new SharedArrayBuffer(4));
      return new Promise((resolve,reject)=>{
        function finish({error,wav}) {
          pending.delete(id);
          signal?.removeEventListener('abort',abort);
          if(!wav) {Atomics.store(cancelled,0,1); reject(error);}
          else resolve(Buffer.from(wav.buffer,wav.byteOffset,wav.byteLength));
        }
        function abort() {
          finish({error:signal.reason});
        }
        pending.set(id,finish);
        signal?.addEventListener('abort',abort,{once:true});
        worker.postMessage({id,text,cancelled});
      });
    },
    async close() {
      if(!closed) {
        stop(Error('Voice worker closed.'));
        // Terminating a worker during native ONNX inference can abort the process.
        worker.postMessage({close:true});
      }
      await exited;
    }
  };
}

// Supertonic 3: 44.1 kHz mono, 512 samples per frame, six frames per latent.
const rate=44100;
function encode(chunks) {
  const size=chunks.reduce((n,chunk)=>n+2*chunk.length,0);
  const wav=Buffer.alloc(44+size);
  wav.write('RIFF'); wav.writeUInt32LE(36+size,4); wav.write('WAVEfmt ',8);
  wav.writeUInt32LE(16,16); wav.writeUInt16LE(1,20); wav.writeUInt16LE(1,22);
  wav.writeUInt32LE(rate,24); wav.writeUInt32LE(2*rate,28);
  wav.writeUInt16LE(2,32); wav.writeUInt16LE(16,34);
  wav.write('data',36); wav.writeUInt32LE(size,40);
  let offset=44,peak=0;
  for(const chunk of chunks) for(const sample of chunk) {
    peak=Math.max(peak,Math.abs(sample));
    wav.writeInt16LE(Math.round(32767*Math.max(-1,Math.min(1,sample))),offset);
    offset+=2;
  }
  if(!Number.isFinite(peak) || peak<0.001) throw Error('Supertonic produced no usable speech.');
  return wav;
}

function* split(text,limit) {
  text=text.replace(/[<>\s]+/g,' ').trim();
  while(text.length>limit) {
    const space=text.lastIndexOf(' ',limit);
    const cut=space>0 ? space : limit;
    yield text.slice(0,cut);
    text=text.slice(cut).trimStart();
  }
  if(text) yield text;
}

async function run(lang) {
  const {InferenceSession,Tensor}=await import('onnxruntime-node');
  const path=name=>fileURLToPath(new URL(`.voices/${name}`,import.meta.url));
  const ids=JSON.parse(readFileSync(path('unicode_indexer.json'),'utf8'));
  const style=JSON.parse(readFileSync(path('F1.json'),'utf8'));
  const tensor=({data,dims})=>new Tensor('float32',data.flat(Infinity),dims);
  const style_dp=tensor(style.style_dp), style_ttl=tensor(style.style_ttl);
  const [predict,encoder,estimator,vocoder]=await Promise.all(
    ['duration_predictor','text_encoder','vector_estimator','vocoder'].map(name=>
      InferenceSession.create(path(name+'.onnx'),{intraOpNumThreads:4})));
  const mask=n=>new Tensor('float32',new Float32Array(n).fill(1),[1,1,n]);
  const scalar=n=>new Tensor('float32',[n],[1]);
  const steps=5;
  async function infer(text,check) {
    text=text.normalize('NFKD').replace(/[‘’]/g,"'").replace(/[“”]/g,'"').replace(/[–‑—]/g,'-');
    if(!/[.!?;:]$/.test(text)) text+='.';
    const tokens=Array.from(`<${lang}>${text}</${lang}>`,c=>ids[c.codePointAt(0)]);
    if(tokens.some(n=>!(n>=0))) throw Error('The voice does not support a character in this text.');
    const text_ids=new Tensor('int64',BigInt64Array.from(tokens,BigInt),[1,tokens.length]);
    const text_mask=mask(tokens.length);
    const {duration}=await predict.run({text_ids,text_mask,style_dp});
    const samples=Math.floor(duration.data[0]*rate/1.05);
    if(!(samples>0 && samples<=60*rate)) throw Error('Invalid speech duration.');
    check();
    const {text_emb}=await encoder.run({text_ids,text_mask,style_ttl});
    const length=Math.ceil(samples/(512*6));
    const noise=new Float32Array(24*6*length);
    for(let i=0;i<noise.length;i++) noise[i]=Math.sqrt(-2*Math.log(1-Math.random()))*Math.cos(2*Math.PI*Math.random());
    let latent=new Tensor('float32',noise,[1,24*6,length]);
    const inputs={text_emb,style_ttl,text_mask,latent_mask:mask(length),total_step:scalar(steps)};
    for(let i=0;i<steps;i++) {
      check();
      const result=await estimator.run({...inputs,noisy_latent:latent,current_step:scalar(i)});
      latent=result.denoised_latent;
    }
    check();
    const {wav_tts}=await vocoder.run({latent});
    return wav_tts.data.subarray(0,samples);
  }
  parentPort.postMessage({id:0});
  for await(const [{id,text,cancelled,close}] of on(parentPort,'message')) {
    if(close) break;
    const check=()=>{if(Atomics.load(cancelled,0)) throw Error('Speech cancelled.');};
    try {
      const chunks=[];
      for(const part of split(text,lang==='ko'?120:300)) {
        check();
        chunks.push(await infer(part,check));
      }
      check();
      if(!chunks.length) throw Error('Speech requires text.');
      const wav=encode(chunks);
      parentPort.postMessage({id,wav},[wav.buffer]);
    } catch(error) {parentPort.postMessage({id,error});}
  }
  await Promise.all([predict,encoder,estimator,vocoder].map(session=>session.release()));
  parentPort.close();
}
if(workerData?.dualcallLang) await run(workerData.dualcallLang);
