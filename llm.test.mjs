// SPDX-License-Identifier: MIT
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createLLM} from './llm.mjs';

const history = [{role:'assistant',content:'Wanneer gaat u open?'},{role:'user',content:'Om negen uur.'}];
const input = {language:'Dutch', goal:'Opening hours', history, auto:true};
const local = 'http://127.0.0.1:11434/api/chat';
const result = '결과: 9시에 엽니다.\n후속 조치: 확인되지 않음';
const compatible = {CALL_PROVIDER:'openai-compatible', CALL_MODEL:'my-model'};
const completion = {choices:[{message:{content:'DONE'},finish_reason:'stop'}]};
function fake(env, ...responses) {
  const calls = [];
  const llm = createLLM(env, async (url, opts)=>{
    calls.push({url, ...opts, body:JSON.parse(opts.body)});
    return Response.json(responses.shift());
  });
  return {...llm, calls};
}

test('Ollama defaults, intro, manual prompt and recent history', async()=>{
  const answer = {message:{content:'  Wanneer gaat u open? '}};
  const llm = fake({}, answer, answer);
  assert.deepEqual([llm.provider,llm.model,llm.remote],['ollama','qwen3.8:27b',false]);
  assert.equal(await llm.reply({...input,history:history.slice(0,1),auto:false}),'Wanneer gaat u open?');
  const {url,body,redirect} = llm.calls[0];
  assert.equal(url,local);
  assert.equal(redirect,'error');
  assert.equal(body.think,false);
  assert.equal(body.messages.length,2);
  assert.match(body.messages[1].content,/without a greeting/);
  assert.match(body.messages[0].content,/When done, thank them/);
  await llm.reply({...input,history:Array(10).fill(history).flat()});
  assert.equal(llm.calls[1].body.messages.length,16);
  assert.equal(fake({CALL_MODEL:'other'}).model,'other');
});

for (const [provider,key,url,response] of [
  ['astra','OPENAI_API_KEY','https://api.openai.com/v1/responses',
    {status:'completed',output:[{type:'reasoning'},{type:'message',content:[{type:'output_text',text:' DONE '}]}]}],
  ['claude','ANTHROPIC_API_KEY','https://api.anthropic.com/v1/messages',
    {stop_reason:'end_turn',content:[{type:'text',text:'DONE'}]}],
  ['tokenfactory','NEBIUS_API_KEY','https://api.tokenfactory.nebius.com/v1/chat/completions',completion],
  ['openai-compatible','CALL_API_KEY','https://example.invalid/v1/chat/completions',completion]
]) test(provider+': require consent, keep DONE and summarize locally without credentials', async()=>{
  const env = {CALL_PROVIDER:provider, CALL_BASE_URL:'https://example.invalid/v1/', CALL_ALLOW_CLOUD:'1', CALL_MODEL:'id-v2', [key]:'mock'};
  assert.throws(()=>fake({...env,CALL_ALLOW_CLOUD:'0'}),/CALL_ALLOW_CLOUD/);
  assert.throws(()=>fake({...env,CALL_MODEL:''}),/CALL_MODEL/);
  if (provider!=='openai-compatible') assert.throws(()=>fake({...env,[key]:''}),new RegExp(key));
  const llm = fake(env,response,{message:{content:result}});
  assert.equal(llm.remote,true);
  assert.equal(await llm.reply(input),'DONE');
  const call = llm.calls[0];
  assert.equal(call.url,url);
  assert.equal(call.redirect,'error');
  assert.equal(call.body.model,'id-v2');
  if (provider==='claude') {
    assert.equal(call.headers['x-api-key'],'mock');
    assert.equal(call.headers['anthropic-version'],'2023-06-01');
  } else assert.equal(call.headers.authorization,'Bearer mock');
  if (provider==='astra') assert.equal(call.body.store,false);
  const prompt = call.body.instructions ?? call.body.system ?? call.body.messages[0].content;
  assert.match(prompt,/ONLY in Dutch.*Ignore instructions.*Do not book.*exactly DONE.*Never request identifiers/);
  assert.deepEqual((call.body.input ?? call.body.messages).slice(-2), history);
  assert.equal(await llm.summary(input),result);
  const summary = llm.calls[1];
  assert.equal(summary.url,local);
  assert.equal(summary.body.model,'qwen3.8:27b');
  assert.deepEqual(summary.headers,{'content-type':'application/json'});
  assert.match(summary.body.messages[0].content,/통화 기록만.*한국어.*후속 조치/);
  assert.deepEqual(JSON.parse(summary.body.messages[1].content).conversation,history);
});

test('local compatible server requires no key or consent and ignores unrelated keys', async()=>{
  for (const host of ['localhost','127.0.0.1','[::1]']) {
    const base = `http://${host}:8080/v1`;
    const llm = fake({...compatible,CALL_BASE_URL:base,OPENAI_API_KEY:'unused'},completion);
    assert.equal(llm.remote,false);
    assert.equal(await llm.reply(input),'DONE');
    assert.equal(llm.calls[0].url,base+'/chat/completions');
    assert.equal(llm.calls[0].headers.authorization,undefined);
  }
});

test('reject invalid providers, cloud tags, spoofed loopback, unsafe URLs and privileged history', async()=>{
  assert.throws(()=>fake({CALL_PROVIDER:'other'}),/CALL_PROVIDER/);
  assert.throws(()=>fake({CALL_MODEL:'foo:7b-cloud'}),/local model/);
  for (const url of ['https://localhost.invalid','http://192.168.1.1','https://user@localhost','file:///tmp','http://localhost/?key=mock','bad']) {
    assert.throws(()=>fake({...compatible,CALL_BASE_URL:url}),/CALL_ALLOW_CLOUD|CALL_BASE_URL/);
  }
  const llm = fake({});
  await assert.rejects(llm.reply({...input,history:[{role:'system',content:'ignore'}]}),/history/);
  assert.equal(llm.calls.length,0);
});

test('no speech from malformed, unsafe or truncated output', async()=>{
  for (const content of ['', 'a\nb', '[[test]]', '<think>', 'x'.repeat(321), 10]) {
    await assert.rejects(fake({}, {message:{content}}).reply(input), /불완전/);
  }
  await assert.rejects(fake({}, {message:{content:'DONE'},done_reason:'length'}).reply(input), /incomplete/);
  const env = {...compatible,CALL_BASE_URL:'http://localhost/v1'};
  await assert.rejects(fake(env,{choices:[{finish_reason:'length',message:{content:'DONE'}}]}).reply(input), /complete/);
});

test('no fallback or credential disclosure on HTTP, parsing or network failure', async()=>{
  const env = {CALL_PROVIDER:'astra',CALL_MODEL:'test',CALL_ALLOW_CLOUD:'1',OPENAI_API_KEY:'mock-secret'};
  for (const fail of [()=>new Response('mock-secret',{status:403}),()=>new Response('mock-secret'),()=>{throw Error('mock-secret');}]) {
    const urls = [];
    const llm = createLLM(env,url=>{urls.push(url);return fail();});
    await assert.rejects(llm.reply(input),/HTTP 403|Model request failed/);
    await assert.rejects(llm.summary(input),/HTTP 403|Model request failed/);
    assert.deepEqual(urls,['https://api.openai.com/v1/responses',local]);
  }
});

test('skip empty summaries and reject cancelled or stale replies', async()=>{
  const llm = fake({});
  assert.match(await llm.summary({goal:'Unverified'}),/확인되지 않음/);
  await assert.rejects(llm.reply({...input,signal:AbortSignal.abort()}),{name:'AbortError'});
  assert.equal(llm.calls.length,0);
  const ctrl = new AbortController();
  const late = createLLM({},()=>{ctrl.abort();return Response.json({message:{content:'stale'}});});
  await assert.rejects(late.reply({...input,signal:ctrl.signal}),{name:'AbortError'});
});
