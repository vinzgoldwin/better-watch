import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { buildCompactPlan, buildFaststartPlan, Mp4FaststartCache, patchMoovOffsets } from './mp4-faststart.js';
import { streamFile } from './stream-file.js';

function box(type, payload) {
  const out = Buffer.alloc(8 + payload.length);
  out.writeUInt32BE(out.length, 0);
  out.write(type, 4, 4, 'ascii');
  payload.copy(out, 8);
  return out;
}

function stcoBox(offsets) {
  const body = Buffer.alloc(8 + offsets.length * 4);
  body.writeUInt32BE(offsets.length, 4);
  offsets.forEach((value, index) => body.writeUInt32BE(value, 8 + index * 4));
  return box('stco', body);
}

function co64Box(offsets) {
  const body = Buffer.alloc(8 + offsets.length * 8);
  body.writeUInt32BE(offsets.length, 4);
  offsets.forEach((value, index) => body.writeBigUInt64BE(BigInt(value), 8 + index * 8));
  return box('co64', body);
}

function wrapMoov(stblChild, extraMoovChild) {
  const stbl = box('stbl', stblChild);
  const minf = box('minf', stbl);
  const mdia = box('mdia', minf);
  const trak = box('trak', mdia);
  return box('moov', extraMoovChild ? Buffer.concat([trak, extraMoovChild]) : trak);
}

test('virtual faststart reorders moov ahead of mdat with bit-exact decoded output and ranges', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'bw-faststart-'));
  let server;
  try {
    const source = join(dir, 'moov-end.mp4');
    const virtualCopy = join(dir, 'virtual.mp4');
    execFileSync('ffmpeg', [
      '-v', 'error',
      '-f', 'lavfi', '-i', 'testsrc=size=320x180:rate=24:duration=4',
      '-f', 'lavfi', '-i', 'sine=frequency=440:duration=4',
      '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p',
      '-c:a', 'aac',
      source
    ]);

    const info = await stat(source);
    const plan = await buildFaststartPlan(source, info.size);
    assert.ok(plan, 'expected moov-at-end fixture to produce a faststart plan');
    assert.equal(plan.size, info.size);

    server = http.createServer((req, res) => streamFile(req, res, source, { contentType: 'video/mp4', faststart: true }).catch(() => res.destroy()));
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    const url = `http://127.0.0.1:${server.address().port}`;

    const fullResponse = await fetch(url);
    assert.equal(fullResponse.status, 200);
    assert.equal(Number(fullResponse.headers.get('content-length')), info.size);
    const virtualBytes = Buffer.from(await fullResponse.arrayBuffer());
    assert.equal(virtualBytes.length, info.size);

    const firstBoxSize = virtualBytes.readUInt32BE(0);
    assert.equal(virtualBytes.toString('ascii', 4, 8), 'ftyp');
    let offset = firstBoxSize;
    const seen = ['ftyp'];
    while (offset < virtualBytes.length) {
      const boxSize = virtualBytes.readUInt32BE(offset);
      seen.push(virtualBytes.toString('ascii', offset + 4, offset + 8));
      offset += boxSize;
    }
    assert.ok(seen.indexOf('moov') > 0 && seen.indexOf('moov') < seen.indexOf('mdat'), `expected moov before mdat, got ${seen.join(',')}`);

    await writeFile(virtualCopy, virtualBytes);
    const originalFrames = execFileSync('ffmpeg', ['-v', 'error', '-i', source, '-f', 'framemd5', '-'], { encoding: 'utf8' });
    const virtualFrames = execFileSync('ffmpeg', ['-v', 'error', '-i', virtualCopy, '-f', 'framemd5', '-'], { encoding: 'utf8' });
    assert.equal(virtualFrames, originalFrames);

    const moovBoundary = plan.segments[1].start;
    const mdatBoundary = plan.segments[2].start;
    for (const [start, end] of [
      [0, 31],
      [Math.max(0, moovBoundary - 12), Math.min(info.size - 1, moovBoundary + 64)],
      [Math.max(0, mdatBoundary - 64), Math.min(info.size - 1, mdatBoundary + 128)],
      [info.size - 64, info.size - 1]
    ]) {
      const ranged = await fetch(url, { headers: { Range: `bytes=${start}-${end}` } });
      assert.equal(ranged.status, 206);
      assert.equal(ranged.headers.get('content-range'), `bytes ${start}-${end}/${info.size}`);
      assert.deepEqual(Buffer.from(await ranged.arrayBuffer()), virtualBytes.subarray(start, end + 1));
    }

    const head = await fetch(url, { method: 'HEAD' });
    assert.equal(head.status, 200);
    assert.equal(Number(head.headers.get('content-length')), info.size);
    assert.equal((await head.arrayBuffer()).byteLength, 0);

    const faststartSource = join(dir, 'already-faststart.mp4');
    execFileSync('ffmpeg', ['-v', 'error', '-i', source, '-c', 'copy', '-movflags', '+faststart', faststartSource]);
    const fastInfo = await stat(faststartSource);
    assert.equal(await buildFaststartPlan(faststartSource, fastInfo.size), null);
  } finally {
    if (server) {
      server.closeAllConnections();
      await new Promise((resolve) => server.close(resolve));
    }
    await rm(dir, { recursive: true, force: true });
  }
});

test('compact streams shrink the index and decode identically whether it leads or trails the film', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'bw-compact-'));
  let source;
  const server = http.createServer((req, res) => {
    streamFile(req, res, source, { contentType: 'video/mp4', faststart: true, compact: true }).catch(() => res.destroy());
  });
  try {
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    const url = `http://127.0.0.1:${server.address().port}`;
    const trailing = join(dir, 'trailing.mp4');
    const leading = join(dir, 'leading.mp4');
    execFileSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc=size=64x36:rate=60:duration=420', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=420', '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', '-c:a', 'aac', trailing]);
    execFileSync('ffmpeg', ['-v', 'error', '-i', trailing, '-c', 'copy', '-movflags', '+faststart', leading]);
    const decode = (path) => execFileSync('ffmpeg', ['-v', 'error', '-ss', '300', '-i', path, '-t', '2', '-f', 'framemd5', '-'], { encoding: 'utf8' });
    for (source of [trailing, leading]) {
      const info = await stat(source);
      const plan = await buildCompactPlan(source, info.size);
      assert.ok(plan, 'expected a large index to be compacted');
      assert.ok(plan.size < info.size);
      const full = await fetch(url);
      assert.equal(Number(full.headers.get('content-length')), plan.size);
      const bytes = Buffer.from(await full.arrayBuffer());
      assert.equal(bytes.length, plan.size);
      assert.ok(bytes.indexOf('cmov') < bytes.indexOf('mdat'));
      const copy = join(dir, 'copy.mp4');
      await writeFile(copy, bytes);
      assert.equal(decode(copy), decode(source));
      const [, index, media] = plan.segments;
      for (const [start, end] of [[index.start - 4, index.start + 40], [media.start - 40, media.start + 40], [plan.size - 32, plan.size - 1]]) {
        const ranged = await fetch(url, { headers: { Range: `bytes=${start}-${end}` } });
        assert.equal(ranged.headers.get('content-range'), `bytes ${start}-${end}/${plan.size}`);
        assert.deepEqual(Buffer.from(await ranged.arrayBuffer()), bytes.subarray(start, end + 1));
      }
      assert.equal(Number((await fetch(url, { method: 'HEAD' })).headers.get('content-length')), plan.size);
    }
  } finally {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
    await rm(dir, { recursive: true, force: true });
  }
});

test('patchMoovOffsets handles co64, rejects stco 32-bit overflow, and skips fragmented mvex', () => {
  const co64Moov = wrapMoov(co64Box([1000, 2000]));
  const patchedCo64 = patchMoovOffsets(Buffer.from(co64Moov), 500, 3000, 400);
  assert.ok(patchedCo64);
  const co64Index = patchedCo64.indexOf('co64');
  assert.equal(patchedCo64.readBigUInt64BE(co64Index + 12), 1400n);
  assert.equal(patchedCo64.readBigUInt64BE(co64Index + 20), 2400n);

  const overflowMoov = wrapMoov(stcoBox([0xFFFFFFF0]));
  assert.equal(patchMoovOffsets(Buffer.from(overflowMoov), 100, 0xFFFFFFFF, 64), null);

  const fragmentedMoov = wrapMoov(stcoBox([100]), box('mvex', Buffer.alloc(8)));
  assert.equal(patchMoovOffsets(Buffer.from(fragmentedMoov), 50, 500, 200), null);
});

test('Mp4FaststartCache caches plans and evicts LRU entries under byte limit', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'bw-faststart-cache-'));
  try {
    const ftyp = box('ftyp', Buffer.from('isom0000isom'));
    const mdat = box('mdat', Buffer.alloc(64, 0x55));
    const moov = wrapMoov(stcoBox([ftyp.length + 8]));
    const fileA = join(dir, 'a.mp4');
    const fileB = join(dir, 'b.mp4');
    await writeFile(fileA, Buffer.concat([ftyp, mdat, moov]));
    await writeFile(fileB, Buffer.concat([ftyp, mdat, moov]));
    const infoA = await stat(fileA);
    const infoB = await stat(fileB);
    const cache = new Mp4FaststartCache({ maxBytes: moov.length + 16, maxEntries: 4 });
    const planA = await cache.get(fileA, infoA);
    assert.ok(planA);
    assert.equal(await cache.get(fileA, infoA), planA);
    const planB = await cache.get(fileB, infoB);
    assert.ok(planB);
    assert.equal(cache.plans.size, 1);
    assert.ok(cache.totalBytes <= moov.length + 16);
    const raw = await readFile(fileA);
    assert.equal(planA.size, raw.length);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
