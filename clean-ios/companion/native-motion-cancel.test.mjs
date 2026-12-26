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
  const steps=()=>events.filter(e=>e.key===key).map(e=>e.step);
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
