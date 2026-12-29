// Local-only contract tests. Native UI acceptance still has to tap the actual Stop button.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {request} from 'node:http';
import {once} from 'node:events';
import {startNativeMotionFixture} from './native-motion-fixture.mjs';

function clock() {
  let t=0;
  const tasks = new Map();
  return {
    now: () => t,
    after(ms, fire) { tasks.set(fire, t+ms); return () => tasks.delete(fire); },
    elapseWithoutCallbacks(ms) { t+=ms; },
    advance(ms) {
      t+=ms;
      for (const [fire, due] of tasks) if (due <= t) { tasks.delete(fire); fire(); }
    },
    next() { return Math.min(...tasks.values()); }
  };
}

async function setup(t, mode='full') {
  const ticks=clock(), events=[];
  const key=mode+'-stop';
  const fixture=await startNativeMotionFixture(async e=>{ events.push(e); },ticks);
  let closed=false;
  const close=async()=>{ if (!closed) { closed=true; await fixture.close(); } };
  t.after(close);
  const req=request(fixture.url,{method:'POST',agent:false});
  req.on('error',()=>{});
  const response=once(req,'response');
  req.end(JSON.stringify({model:'native-motion-fixture', messages:[{content:'Stop proof '+mode}], stream:true}));
  const [res]=await response;
  res.on('error',()=>{});
  t.after(()=>{res.destroy();req.destroy();});
  assert.equal(res.statusCode,200);
  const ctrl=op=>fixture.control(key,op);
  const steps=()=>events.filter(e=>e.kind==='motion'&&e.key===key).map(e=>e.step);
  const waitFor=async step=>{
    for(let i=0;i<1000 && !steps().includes(step);i++) await new Promise(r=>setImmediate(r));
    assert.ok(steps().includes(step),'expected '+step+', saw '+steps().join(','));
  };
  const first=async()=>{
    const chunk=once(res,'data');
    assert.equal(await ctrl('first'),204);
    assert.match(String((await chunk)[0]),/ORBIT/);
  };
  return {ticks,req,res,ctrl,steps,waitFor,first,close,fixture};
}

for (const mode of ['full','reduced']) {
  test(mode+': only a real armed stream disconnect is acknowledged', async t=>{
    const x=await setup(t,mode);
    assert.equal(await x.ctrl('arm'),409);
    assert.equal(await x.ctrl('waiting'),204);
    await x.first();
    x.ticks.advance(64_500);
    assert.equal(await x.ctrl('arm'),204);
    assert.equal(await x.ctrl('arm'),409);
    assert.equal(await x.ctrl('finish'),409);
    assert.equal(await x.ctrl('cancelled'),409);
    // Replay two slow XCTest idle periods without waiting or releasing the stream.
    x.ticks.advance(60_000);
    assert.equal(await x.ctrl('cancelled'),409);
    x.res.destroy();
    await x.waitFor('cancelled');
    assert.equal(await x.ctrl('cancelled'),204);
    assert.deepEqual(x.steps(),['accepted','first','armed','cancelled']);
  });
}

test('unarmed premature socket close after first token is never cancellation', async t=>{
  const x=await setup(t);
  await x.first();
  x.res.destroy();
  await x.waitFor('unarmed-close');
  assert.equal(await x.ctrl('cancelled'),409);
  assert.deepEqual(x.steps(),['accepted','first','unarmed-close']);
});

test('unarmed watchdog expiry is never cancellation', async t=>{
  const x=await setup(t);
  await x.first();
  x.ticks.advance(90_000);
  await x.waitFor('expired');
  assert.equal(await x.ctrl('arm'),409);
  assert.equal(await x.ctrl('cancelled'),409);
  assert.deepEqual(x.steps(),['accepted','first','expired']);
});

test('armed watchdog is capped below app/provider deadlines; it fails closed', async t=>{
  const x=await setup(t);
  await x.first();
  x.ticks.advance(85_000);
  assert.equal(await x.ctrl('arm'),204);
  assert.equal(x.ticks.next(),165_000);
  x.ticks.advance(80_000);
  await x.waitFor('expired');
  assert.equal(await x.ctrl('cancelled'),409);
  assert.deepEqual(x.steps(),['accepted','first','armed','expired']);
});

test('server teardown while armed is never a user cancellation', async t=>{
  const x=await setup(t);
  await x.first();
  assert.equal(await x.ctrl('arm'),204);
  await x.close();
  await x.waitFor('shutdown');
  assert.equal(await x.ctrl('cancelled'),409);
  assert.deepEqual(x.steps(),['accepted','first','armed','shutdown']);
});

test('an overdue first phase cannot arm even before its timer callback runs', async t=>{
  const x=await setup(t);
  await x.first();
  x.ticks.elapseWithoutCallbacks(90_001);
  assert.equal(await x.ctrl('arm'),409);
  x.res.destroy();
  await x.waitFor('expired');
  assert.equal(await x.ctrl('cancelled'),409);
  assert.deepEqual(x.steps(),['accepted','first','expired']);
});

test('a late armed peer close is expiry even if its timer has not fired', async t=>{
  const x=await setup(t);
  await x.first();
  x.ticks.advance(85_000);
  assert.equal(await x.ctrl('arm'),204);
  x.ticks.elapseWithoutCallbacks(105_000);
  x.res.destroy();
  await x.waitFor('expired');
  assert.equal(await x.ctrl('cancelled'),409);
  assert.deepEqual(x.steps(),['accepted','first','armed','expired']);
});

async function setupComplete(t, {holdAccepted=false}={}) {
  const ticks=clock(), events=[];
  let releaseAcceptance, reached;
  const acceptedGate=new Promise(resolve=>releaseAcceptance=resolve);
  const reachedAcceptance=new Promise(resolve=>reached=resolve);
  const fixture=await startNativeMotionFixture(async event=>{
    events.push(event);
    if (event.kind==='motion'&&event.step==='accepted') {
      reached();
      if (holdAccepted) await acceptedGate;
    }
  },ticks);
  t.after(async()=>{ releaseAcceptance(); await fixture.close(); });
  const key='full-complete';
  const receipt=op=>fixture.controlReceipt(key,op);
  function connect() {
    const req=request(fixture.url,{method:'POST',agent:false});
    req.on('error',()=>{});
    const response=once(req,'response').then(([res])=>{res.on('error',()=>{});return res;});
    req.end(JSON.stringify({model:'native-motion-fixture',messages:[{content:'Motion proof full'}],stream:true}));
    return {req,response};
  }
  const steps=()=>events.filter(e=>e.kind==='motion'&&e.key===key).map(e=>e.step);
  const waitFor=async step=>{
    for(let i=0;i<1000&&!steps().includes(step);i++) await new Promise(r=>setImmediate(r));
    assert.ok(steps().includes(step));
  };
  return {ticks,events,fixture,receipt,connect,reachedAcceptance,releaseAcceptance,steps,waitFor};
}

test('waiting acknowledges only a real accepted and flushed SSE stream', async t=>{
  const x=await setupComplete(t,{holdAccepted:true});
  assert.deepEqual(await x.receipt('waiting'),{status:409,reason:'missing'});
  const {response}=x.connect();
  await x.reachedAcceptance;
  // This is the real scheduling gap: old code acknowledged waiting even
  // though journal append was outstanding and not one byte had been sent.
  assert.deepEqual(await x.receipt('waiting'),{status:409,reason:'accepting'});
  assert.deepEqual(await x.receipt('first'),{status:409,reason:'accepting'});
  for(let i=0;i<5;i++)assert.deepEqual(await x.receipt('waiting'),{status:409,reason:'accepting'});
  x.ticks.advance(500);
  x.releaseAcceptance();
  const res=await response;
  assert.equal(res.statusCode,200);
  assert.deepEqual(await x.receipt('waiting'),{status:204,reason:'ok'});
  const partial=once(res,'data');
  assert.deepEqual(await x.receipt('first'),{status:204,reason:'ok'});
  assert.match(String((await partial)[0]),/ORBIT/);
  const remaining=[];
  res.on('data',b=>remaining.push(b));
  const end=once(res,'end');
  assert.deepEqual(await x.receipt('finish'),{status:204,reason:'ok'});
  await end;
  assert.match(Buffer.concat(remaining).toString(),/ landed\./);
  assert.match(Buffer.concat(remaining).toString(),/\[DONE\]/);
  assert.deepEqual(x.steps(),['accepted','first','finish']);
  const trace=x.events.filter(e=>e.kind==='native-motion-trace');
  assert.equal(trace.filter(e=>e.operation==='waiting'&&e.reason==='accepting').length,1);
  assert.deepEqual(trace.find(e=>e.event==='ready').elapsedMs,500);
});

test('complete peer close before first payload cannot be a ready or completed receipt', async t=>{
  const x=await setupComplete(t);
  const {response}=x.connect();
  const res=await response;
  res.destroy();
  await x.waitFor('closed');
  assert.deepEqual(await x.receipt('waiting'),{status:409,reason:'closed'});
  assert.deepEqual(await x.receipt('finish'),{status:409,reason:'closed'});
  assert.deepEqual(x.steps(),['accepted','closed']);
});

test('complete case monotonic expiry is terminal even if timer callback is delayed', async t=>{
  const x=await setupComplete(t);
  const {response}=x.connect();
  const res=await response;
  x.ticks.elapseWithoutCallbacks(90_001);
  assert.deepEqual(await x.receipt('waiting'),{status:409,reason:'expired'});
  assert.deepEqual(await x.receipt('first'),{status:409,reason:'expired'});
  res.destroy();
  await x.waitFor('expired');
  assert.deepEqual(x.steps(),['accepted','expired']);
});

test('an arm acknowledgement cannot outlive its durable journal deadline', async t=>{
  const ticks=clock(), events=[];
  let release, reached;
  const pending = new Promise(resolve=>release=resolve);
  const writing = new Promise(resolve=>reached=resolve);
  const fixture=await startNativeMotionFixture(async event=>{
    events.push(event);
    if(event.kind==='motion'&&event.step==='armed') { reached(); await pending; }
  },ticks);
  t.after(async()=>{release();await fixture.close()});
  const req=request(fixture.url,{method:'POST',agent:false});
  req.on('error',()=>{});
  const response=once(req,'response');
  req.end(JSON.stringify({model:'native-motion-fixture',messages:[{content:'Stop proof full'}],stream:true}));
  const [res]=await response;
  res.on('error',()=>{});
  res.resume();
  t.after(()=>res.destroy());
  const receipt=op=>fixture.controlReceipt('full-stop',op);
  assert.deepEqual(await receipt('first'),{status:204,reason:'ok'});
  const arm=receipt('arm');
  await writing;
  ticks.elapseWithoutCallbacks(90_000);
  release();
  assert.deepEqual(await arm,{status:409,reason:'expired'});
  assert.deepEqual(await receipt('cancelled'),{status:409,reason:'expired'});
});

test('arm waits for the actual first payload, not its pending journal append', async t=>{
  const ticks=clock();
  let release, reached;
  const pending=new Promise(r=>release=r), writing=new Promise(r=>reached=r);
  const fixture=await startNativeMotionFixture(async e=>{
    if(e.kind==='motion'&&e.step==='first'){ reached(); await pending; }
  },ticks);
  t.after(async()=>{release();await fixture.close()});
  const req=request(fixture.url,{method:'POST',agent:false});
  req.on('error',()=>{});
  const response=once(req,'response');
  req.end(JSON.stringify({model:'native-motion-fixture',messages:[{content:'Stop proof full'}],stream:true}));
  const [res]=await response;
  res.on('error',()=>{});
  t.after(()=>res.destroy());
  const receipt=op=>fixture.controlReceipt('full-stop',op);
  const first=receipt('first');
  await writing;
  assert.deepEqual(await receipt('arm'),{status:409,reason:'pending'});
  const data=once(res,'data');
  release();
  assert.deepEqual(await first,{status:204,reason:'ok'});
  assert.match(String((await data)[0]),/ORBIT/);
  assert.deepEqual(await receipt('arm'),{status:204,reason:'ok'});
});

test('repeated waiting observations do not release bytes or renew a complete lease', async t=>{
  const x=await setupComplete(t,{holdAccepted:true});
  const {response}=x.connect();
  await x.reachedAcceptance;
  for(let i=0;i<3;i++) assert.deepEqual(await x.receipt('waiting'),{status:409,reason:'accepting'});
  assert.equal(x.ticks.next(),90_000);
  x.releaseAcceptance();
  const res=await response;
  let bytes=0;
  res.on('data',chunk=>bytes+=chunk.length);
  for(let i=0;i<3;i++) assert.deepEqual(await x.receipt('waiting'),{status:204,reason:'ok'});
  x.ticks.elapseWithoutCallbacks(89_999);
  assert.deepEqual(await x.receipt('waiting'),{status:204,reason:'ok'});
  assert.equal(x.ticks.next(),90_000);
  assert.equal(bytes,0);
  assert.deepEqual(x.steps(),['accepted']);
  x.ticks.elapseWithoutCallbacks(1);
  assert.deepEqual(await x.receipt('waiting'),{status:409,reason:'expired'});
  res.destroy();
  await x.waitFor('expired');
  assert.deepEqual(x.steps(),['accepted','expired']);
});

test('repeated cancelled observations never replace an actual armed and durably recorded close', async t=>{
  const ticks=clock(), events=[];
  let release, reached;
  const pending=new Promise(r=>release=r), writing=new Promise(r=>reached=r);
  const fixture=await startNativeMotionFixture(async event=>{
    if(event.kind==='motion' && event.step==='cancelled') { reached(); await pending; }
    events.push(event);
  },ticks);
  t.after(async()=>{release();await fixture.close()});
  const req=request(fixture.url,{method:'POST',agent:false});
  req.on('error',()=>{});
  const response=once(req,'response');
  req.end(JSON.stringify({model:'native-motion-fixture',messages:[{content:'Stop proof full'}],stream:true}));
  const [res]=await response;
  res.on('error',()=>{});
  res.resume();
  t.after(()=>res.destroy());
  const receipt=op=>fixture.controlReceipt('full-stop',op);
  assert.deepEqual(await receipt('first'),{status:204,reason:'ok'});
  assert.deepEqual(await receipt('arm'),{status:204,reason:'ok'});
  for(let i=0;i<3;i++) assert.deepEqual(await receipt('cancelled'),{status:409,reason:'pending'});
  res.destroy();
  await writing;
  for(let i=0;i<3;i++) assert.deepEqual(await receipt('cancelled'),{status:409,reason:'pending'});
  release();
  for(let i=0;i<1000 && !events.some(e=>e.kind==='motion'&&e.step==='cancelled');i++)
    await new Promise(r=>setImmediate(r));
  // Allow the callback following journal completion to set the durable receipt.
  await new Promise(r=>setImmediate(r));
  for(let i=0;i<3;i++) assert.deepEqual(await receipt('cancelled'),{status:204,reason:'ok'});
  assert.deepEqual(events.filter(e=>e.kind==='motion').map(e=>e.step),['accepted','first','armed','cancelled']);
});

test('a lost waiting observation response can be repeated without another stage transition', async t=>{
  const ticks=clock(), events=[];
  let release, reached;
  const pending=new Promise(r=>release=r), writing=new Promise(r=>reached=r);
  const fixture=await startNativeMotionFixture(async event=>{
    if(event.kind==='native-motion-trace' && event.operation==='waiting' && event.status===204) {
      reached();
      await pending;
    }
    events.push(event);
  },ticks);
  t.after(async()=>{release();await fixture.close()});
  const req=request(fixture.url,{method:'POST',agent:false});
  req.on('error',()=>{});
  const response=once(req,'response');
  req.end(JSON.stringify({model:'native-motion-fixture',messages:[{content:'Motion proof full'}],stream:true}));
  const [res]=await response;
  res.on('error',()=>{});
  let bytes=0;
  res.on('data',chunk=>bytes+=chunk.length);
  t.after(()=>res.destroy());
  const receipt=()=>fixture.controlReceipt('full-complete','waiting');
  const delayed=receipt();
  await writing;
  // The first response is still waiting for its trace append. The second
  // observation may see the same real, already-persisted accepted stage.
  ticks.advance(5_001);
  assert.deepEqual(await receipt(),{status:204,reason:'ok'});
  assert.equal(ticks.next(),90_000);
  assert.equal(bytes,0);
  assert.deepEqual(events.filter(e=>e.kind==='motion').map(e=>e.step),['accepted']);
  release();
  assert.deepEqual(await delayed,{status:204,reason:'ok'});
  assert.equal(events.filter(e=>e.kind==='native-motion-trace'&&e.operation==='waiting'&&e.status===204).length,1);
});
