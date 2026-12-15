// SPDX-License-Identifier: MIT
import {execFile,spawn} from 'node:child_process';
import {access} from 'node:fs/promises';
import {existsSync} from 'node:fs';
import {createInterface} from 'node:readline';
import {fileURLToPath} from 'node:url';

const model = fileURLToPath(new URL('ggml-small.bin',import.meta.url));
const binary = fileURLToPath(new URL('.whisper-worker',import.meta.url));
const cli = ['/opt/homebrew/bin/whisper-cli','/usr/local/bin/whisper-cli'].find(p=>existsSync(p)) || 'whisper-cli';

async function resident(lang, gpu) {
  if (!existsSync(binary)) return;
  const child = spawn(binary,gpu ? [model,lang,'gpu'] : [model,lang],{stdio:['pipe','pipe','ignore']});
  const exited = new Promise(resolve=>child.once('close',resolve));
  const stop = ()=>child.kill('SIGKILL');
  child.stdin.on('error',stop);
  const output = createInterface({input:child.stdout});
  child.on('error',()=>output.close());
  const lines = output[Symbol.asyncIterator]();
  const timer = setTimeout(stop,15000);
  const ready = await lines.next();
  clearTimeout(timer);
  if (ready.value !== 'ready') {
    stop();
    await exited;
    return;
  }
  return {
    gpu,
    async run(pcm) {
      const header = Buffer.alloc(4);
      header.writeUInt32LE(pcm.length);
      child.stdin.write(Buffer.concat([header,pcm]));
      const deadline = setTimeout(stop,30000);
      const {value,done} = await lines.next().finally(()=>clearTimeout(deadline));
      if (done) throw Error('The Whisper worker stopped.');
      return value.trim();
    },
    cancel:()=>child.stdin.write(Buffer.alloc(4)),
    close() { stop(); return exited; }
  };
}

function fallback(lang) {
  let child;
  const stop = ()=>child?.kill('SIGKILL');
  return {
    run(pcm) {
      const header = Buffer.from('524946460000000057415645666d74201000000001000100803e0000007d0000020010006461746100000000','hex');
      header.writeUInt32LE(36+pcm.length,4);
      header.writeUInt32LE(pcm.length,40);
      const args = ['-m',model,'-l',lang,'-ng','-nt','-np','-nf','-bs','1','-bo','1','-ac',String(Math.min(1500,Math.max(512,Math.floor(pcm.length/640)+128))),
        '-otxt','-of','-','-f','-'];
      return new Promise((resolve,reject)=>{
        child = execFile(cli,args,{timeout:30000},(error,text)=>{
          child = null;
          if (error) reject(error);
          else resolve(text.trim());
        });
        child.stdin.on('error',stop);
        child.stdin.end(Buffer.concat([header,pcm]));
      });
    },
    cancel:stop,
    close:stop
  };
}

export async function createWhisper(lang) {
  if (lang !== 'ko' && lang !== 'nl') throw RangeError('Use ko or nl for Whisper.');
  await access(model);
  const worker = await resident(lang,true) || await resident(lang,false);
  const engine = worker || fallback(lang);
  const closed = new AbortController();
  let queue = Promise.resolve();

  async function transcribe(pcm,signal) {
    const request = signal ? AbortSignal.any([signal,closed.signal]) : closed.signal;
    request.throwIfAborted();
    if (!Buffer.isBuffer(pcm) || pcm.length % 2) throw TypeError('Supply signed 16-bit PCM in a Buffer.');
    if (pcm.length > 30*32000) throw RangeError('Supply at most 30 seconds of PCM.');
    if (!pcm.length) return '';
    return new Promise((resolve,reject)=>{
      let active = false;
      function abort() {
        reject(request.reason);
        if (active && !closed.signal.aborted) engine.cancel();
      }
      request.addEventListener('abort',abort,{once:true});
      // Consume the reply even after cancellation. Only then can the next window start.
      queue = queue.then(async()=>{
        if (request.aborted) return;
        active = true;
        try { resolve(await engine.run(pcm)); }
        catch (error) { reject(error); }
        finally { request.removeEventListener('abort',abort); }
      });
    });
  }
  async function close() {
    closed.abort();
    await engine.close();
    await queue;
  }
  return {transcribe,close,backend:worker ? `whisper-worker (${worker.gpu ? 'GPU' : 'CPU'})` : 'whisper-cli'};
}
