import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {request} from 'node:https';
import {mkdtemp,readFile,rm} from 'node:fs/promises';
import {join,resolve} from 'node:path';
import {tmpdir} from 'node:os';
import {pathToFileURL} from 'node:url';
import {execFileSync} from 'node:child_process';
import {randomBytes} from 'node:crypto';
import {makeCompanion} from './https.mjs';

test('real pinned Harness behind the mobile TLS companion',async t=>{
 const dir=await mkdtemp(join(tmpdir(),'omh-mobile-test-'));
 t.after(()=>rm(dir,{recursive:true,force:true}));
 const harness=resolve(process.env.HARNESS_DIR);
 const {startDashboardServer}=await import(pathToFileURL(join(harness,'scripts/omh-dashboard.mjs')));
 const key=join(dir,'key.pem'), cert=join(dir,'cert.pem');
 execFileSync('openssl',['req','-newkey','rsa:2048','-x509','-sha256','-days','1','-noenc','-subj','/CN=localhost','-addext','subjectAltName=DNS:localhost','-keyout',key,'-out',cert],{stdio:'ignore'});
 const token=randomBytes(32).toString('base64url');
 const credentials='Basic '+Buffer.from('omh:'+token).toString('base64');
 const {server:dashboard}=await startDashboardServer(join(dir,'state'),{port:0,workspace:dir,chatEnv:{}});
 t.after(()=>new Promise(r=>dashboard.close(r)));
 const ca=await readFile(cert);
 const companion=makeCompanion({key:await readFile(key),cert:ca,token,upstreamPort:dashboard.address().port});
 companion.listen(0,'127.0.0.1');await once(companion,'listening');
 t.after(()=>new Promise(r=>companion.close(r)));
 const port=companion.address().port;
 function call(path,{auth=credentials,method='GET',headers={},body}={}){
  return new Promise((resolve,reject)=>{
   const req=request({host:'127.0.0.1',port,servername:'localhost',path,method,ca,
    headers:{host:'localhost:'+port,...(auth?{authorization:auth}:{}),...headers}},res=>{
    const chunks=[];res.on('data',c=>chunks.push(c));res.on('end',()=>resolve({status:res.statusCode,body:Buffer.concat(chunks).toString(),headers:res.headers}));
   });
   req.on('error',reject);req.end(body);
  });
 }
 await t.test('401 without valid credentials',async()=>{
  assert.equal((await call('/',{auth:null})).status,401);
  assert.equal((await call('/',{auth:'Basic invalid'})).status,401);
  for (const auth of [null, 'Basic '+Buffer.from('omh:'+randomBytes(32).toString('base64url')).toString('base64')]) {
   const state = await call('/api/state',{auth});
   assert.equal(state.status,401);
   assert.match(state.headers['www-authenticate'],/^Basic realm="OpenMind Harness"/);
   assert.equal(state.headers['set-cookie'],undefined);
   assert.equal(state.headers.location,undefined);
   assert.equal(state.body,'');
  }
 });
 await t.test('serves the exact canonical OpenUI and a real API session over trusted TLS',async()=>{
  const page=await call('/');assert.equal(page.status,200);
  assert.equal(page.body,await readFile(join(harness,'frontend-next/dist/index.html'),'utf8'));
  const asset=page.body.match(/src="(\/assets\/[^"]+)"/)?.[1];
  assert.ok(asset);assert.equal((await call(asset)).status,200);
  assert.ok(JSON.parse((await call('/api/session')).body).csrf);
  const state=await call('/api/state');
  assert.equal(state.status,200);
  assert.equal(state.headers['set-cookie'],undefined);
  assert.equal(state.headers.location,undefined);
  assert.ok(Array.isArray(JSON.parse(state.body).workspaces));
  assert.equal((await call('/api/chat')).status,200);
 });
 await t.test('rejects cross-origin, missing CSRF and privileged desktop writes',async()=>{
  const origin='https://localhost:'+port;
  const csrf=JSON.parse((await call('/api/session')).body).csrf;
  const endpoint={method:'POST',headers:{origin,'x-omh-csrf':csrf,'content-type':'application/json'},body:'{}'};
  assert.equal((await call('/api/chat',{...endpoint,headers:{...endpoint.headers,origin:'https://different.test'}})).status,403);
  assert.equal((await call('/api/chat',{...endpoint,headers:{...endpoint.headers,'x-omh-csrf':'wrong'}})).status,403);
  assert.equal((await call('/api/plugins/omjb/enable',endpoint)).status,403);
  assert.equal((await call('/api/chat',endpoint)).status,400);
 });
});
