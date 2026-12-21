// This runs only in the disposable simulator fixture, never in the app.
import {execFile, spawn} from 'node:child_process';
import {mkdir, rm} from 'node:fs/promises';
import {join} from 'node:path';
import {promisify} from 'node:util';
import {setTimeout as wait} from 'node:timers/promises';

const exec = promisify(execFile);
const maxSeconds = 27;

export function checkedCrop({x, y, width, height, aspect} = {}) {
  if (![x, y, width, height, aspect].every(Number.isFinite) || x < 0.003 || y < 0.16 ||
      width < 0.10 || height < 0.10 || height > 0.72 || x + width > 0.997 || y + height > 0.89 ||
      aspect < 0.35 || aspect > 2.5) throw new Error('invalid blank-chat crop');
  // Integers entered in ffmpeg later are reduced from normalized geometry only.
  return {x, y, width, height, aspect};
}

export function evenCrop(spec, width, height) {
  if (!Number.isInteger(width) || !Number.isInteger(height) || width < 100 || height < 100 ||
      Math.abs(width / height / spec.aspect - 1) > 0.025) throw new Error('unexpected video geometry');
  // Round inward on all sides to keep status bars/controls outside the crop.
  const x = Math.ceil(spec.x * width / 2) * 2, y = Math.ceil(spec.y * height / 2) * 2;
  const w = Math.floor((spec.x + spec.width) * width / 2) * 2 - x;
  const h = Math.floor((spec.y + spec.height) * height / 2) * 2 - y;
  if (w < 32 || h < 32 || x + w > width || y + h > height) throw new Error('empty video crop');
  return [w, h, x, y];
}

// The MOV may not exist until simctl finalizes it on SIGINT. The CLI
// announces the first processed frame on stderr; don't forward that stream.
export function waitForBackdropStart(child, timeoutMs = 7000) {
  return new Promise(resolve => {
    let tail = '';
    const exit = () => finish('simctl-exited-early');
    const error = () => finish('simctl-spawn-error');
    const timer = setTimeout(() => finish('ready-timeout'), timeoutMs);
    function finish(result) {
      clearTimeout(timer);
      child.stderr.off('data', data);
      child.off('close', exit);
      child.off('error', error);
      resolve(result);
    }
    function data(chunk) {
      tail = (tail + String(chunk)).slice(-512);
      if (/(?:^|[\r\n])Recording started\.?(?:[\r\n]|$)/i.test(tail)) finish('ready');
    }
    child.stderr.on('data', data);
    child.once('close', exit);
    child.once('error', error);
  });
}

function reply(res, status, reason) {
  return res.writeHead(status, {'X-OMH-Backdrop-Status': reason}).end();
}

export function makeBackdropRecorder({sim, dir, out}) {
  let active;
  const used = new Set();
  return async function capture(req, res, mode, step) {
    if (!out || !/^[A-Fa-f0-9-]{36}$/.test(sim ?? '')) return reply(res, 404, 'recording-disabled');
    if (!['full', 'reduced', 'portrait-full', 'portrait-reduced'].includes(mode)) return reply(res, 400, 'invalid-mode');
    if (step === 'begin') {
      if (active || used.has(mode)) return reply(res, 409, 'mode-busy-or-used');
      let spec;
      try {
        const chunks = []; let length = 0;
        for await (const chunk of req) {
          if ((length += chunk.length) > 512) return reply(res, 413, 'crop-request-too-large');
          chunks.push(chunk);
        }
        spec = checkedCrop(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      } catch { return reply(res, 400, 'invalid-crop'); }
      try {
        await Promise.all(['ffmpeg', 'ffprobe'].map(tool => exec(tool, ['-version'], {timeout: 4000})));
      } catch { return reply(res, 503, 'encoder-tools-unavailable'); }
      if (active || used.has(mode)) return reply(res, 409, 'mode-busy-or-used');
      const raw = join(dir, 'private-backdrop-' + mode + '.mov');
      const child = spawn('xcrun', ['simctl', 'io', sim, 'recordVideo', '--codec=h264', raw],
                          {stdio: ['ignore', 'ignore', 'pipe']});
      const done = new Promise(resolve => {
        child.once('error', () => resolve(false));
        child.once('close', () => resolve(true));
      });
      active = {mode, raw, child, done, spec};
      used.add(mode);
      const ready = await waitForBackdropStart(child);
      // Drain any subsequent process output without logging or saving it.
      child.stderr.resume();
      if (ready !== 'ready') {
        child.kill('SIGINT');
        const hard = setTimeout(() => child.kill('SIGKILL'), 3000);
        hard.unref();
        active = undefined;
        return reply(res, 503, ready);
      }
      active.timer = setTimeout(() => {
        child.kill('SIGINT');
        const hard = setTimeout(() => child.kill('SIGKILL'), 4500);
        hard.unref();
        if (active?.child === child) active = undefined;
      }, maxSeconds * 1000);
      active.timer.unref();
      return reply(res, 204, 'ready');
    }
    if (!active || active.mode !== mode || !active.timer) return reply(res, 409, 'recording-lease-missing');
    const {raw, child, done, timer, spec} = active;
    active = undefined;
    clearTimeout(timer);
    child.kill('SIGINT');
    let failure = 'finish-timeout';
    try {
      const closed = await Promise.race([done, wait(4800, false, {ref: false})]);
      if (!closed) { child.kill('SIGKILL'); throw new Error('unfinalized recording'); }
      failure = 'probe-failed';
      const probe = await exec('ffprobe', ['-v','error','-select_streams','v:0',
        '-show_entries','stream=width,height:stream_side_data=rotation:format=duration',
        '-of','json',raw], {timeout: 4000});
      failure = 'invalid-video-geometry';
      const {streams, format} = JSON.parse(probe.stdout);
      const {width, height, side_data_list} = streams[0];
      const rotation = side_data_list?.[0]?.rotation ?? 0;
      if (![0, 90, -90, 180, -180, 270, -270].includes(rotation)) throw new Error('unexpected video rotation');
      const sideways = Math.abs(rotation) % 180 === 90;
      const crop = evenCrop(spec, sideways ? height : width, sideways ? width : height);
      failure = 'invalid-video-duration';
      if (!(Number(format.duration) >= 4 && Number(format.duration) <= maxSeconds + 1))
        throw new Error('unexpected video duration');
      // Only the validated blank-chat crop leaves the fixture's temp folder.
      failure = 'crop-encode-failed';
      const sanitized = join(dir, 'backdrop-' + mode + '.mp4');
      await exec('ffmpeg', ['-nostdin','-v','error','-i',raw,'-map','0:v:0',
        '-map_metadata','-1','-map_chapters','-1','-an','-sn','-dn',
        '-vf','crop=' + crop.join(':') + ',scale=min(960\\,iw):-2:flags=lanczos',
        '-c:v','libx264','-preset','veryfast','-pix_fmt','yuv420p','-movflags','+faststart','-y',sanitized],
        {timeout: 22_000});
      failure = 'clip-write-failed';
      await mkdir(out, {recursive: true});
      const {copyFile} = await import('node:fs/promises');
      await copyFile(sanitized, join(out, 'backdrop-' + mode + '.mp4'));
      return reply(res, 204, 'saved');
    } catch {
      return reply(res, 503, failure);
    } finally {
      await rm(raw, {force: true}).catch(() => {});
    }
  };
}
