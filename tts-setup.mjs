// SPDX-License-Identifier: MIT
import {createHash} from 'node:crypto';
import {createReadStream,createWriteStream} from 'node:fs';
import {mkdir,rename,rm} from 'node:fs/promises';
import {pipeline} from 'node:stream/promises';
import {basename} from 'node:path';

const source='https://huggingface.co/Supertone/supertonic-3/resolve/3cadd1ee6394adea1bd021217a0e650ede09a323/';
const files={
  'LICENSE':'0d944a9110fed9a9602d60e0423a272903e7bd21ab060490774efc77c2275e9f',
  'voice_styles/F1.json':'bbdec6ee00231c2c742ad05483df5334cab3b52fda3ba38e6a07059c4563dbc2',
  'onnx/unicode_indexer.json':'9bf7346e43883a81f8645c81224f786d43c5b57f3641f6e7671a7d6c493cb24f',
  'onnx/duration_predictor.onnx':'c3eb91414d5ff8a7a239b7fe9e34e7e2bf8a8140d8375ffb14718b1c639325db',
  'onnx/text_encoder.onnx':'c7befd5ea8c3119769e8a6c1486c4edc6a3bc8365c67621c881bbb774b9902ff',
  'onnx/vector_estimator.onnx':'883ac868ea0275ef0e991524dc64f16b3c0376efd7c320af6b53f5b780d7c61c',
  'onnx/vocoder.onnx':'085de76dd8e8d5836d6ca66826601f615939218f90e519f70ee8a36ed2a4c4ba'
};
async function hash(path) {
  const h=createHash('sha256');
  try {for await (const chunk of createReadStream(path)) h.update(chunk);}
  catch(e) {if(e.code==='ENOENT') return; throw e;}
  return h.digest('hex');
}
const dir=new URL('.voices/',import.meta.url);
await mkdir(dir,{recursive:true});
console.log('Supertonic 3 (OpenRAIL): https://huggingface.co/Supertone/supertonic-3/blob/main/LICENSE');
await Promise.all(Object.entries(files).map(async ([name,digest])=>{
  const dest=new URL(basename(name),dir);
  if(await hash(dest)===digest) return;
  const temp=new URL(`${dest}.${process.pid}.part`);
  console.log('Downloading',name);
  try {
    const response=await fetch(source+name,{signal:AbortSignal.timeout(600000)});
    if(!response.ok) throw Error(`${name}: HTTP ${response.status}`);
    await pipeline(response.body,createWriteStream(temp,{flags:'wx'}));
    if(await hash(temp)!==digest) throw Error(`${name}: SHA-256 mismatch. Run setup again.`);
    await rename(temp,dest);
  } finally {await rm(temp,{force:true});}
}));
console.log('Supertonic 3: SHA-256 checks passed.');
