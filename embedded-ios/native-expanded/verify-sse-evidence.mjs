import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {join} from 'node:path';

const dir=process.argv[2];
if(!dir || process.argv.length!==3) throw new Error('Usage: node verify-evidence.mjs <fixture directory>');
const entries=readFileSync(join(dir,'sse-observed.jsonl'),'utf8').trim().split('\n').map(line=>JSON.parse(line));
const accepted=scenario=>({synthetic:true,kind:'authenticated-custom-sse',scenario,bearer:true,model:'fixture/sse-own'});
const phase=(scenario,p)=>({synthetic:true,kind:'sse-phase',scenario,phase:p});
assert.deepEqual(entries,[
  accepted('reply'), phase('reply','first'), phase('reply','finished'),
  accepted('stop'), phase('stop','first'), phase('stop','closed'),
  accepted('downgrade'), accepted('redirect'),
  accepted('reduced'), phase('reduced','first'), phase('reduced','finished'),
], 'Expected exactly five authorized POSTs, three genuine held streams, one connection cancellation, and no retries or redirect follows');
console.log('Custom SSE TLS request and cancellation journal passed.');
