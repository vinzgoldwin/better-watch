import { createReadStream } from 'node:fs';
import { stat } from 'node:fs/promises';
import { mp4Faststart, sliceFaststartPlan } from './mp4-faststart.js';

const READ_CHUNK_BYTES = 1024 * 1024;

function waitForDrain(response) {
  return new Promise((resolve) => {
    const done = () => {
      response.off('drain', done);
      response.off('close', done);
      response.off('error', done);
      resolve();
    };
    response.once('drain', done);
    response.once('close', done);
    response.once('error', done);
  });
}

async function writeChunk(response, chunk) {
  if (response.destroyed || response.writableEnded) return false;
  if (!response.write(chunk)) {
    await waitForDrain(response);
  }
  return !response.destroyed && !response.writableEnded;
}

async function streamFaststartSlices(response, path, slices) {
  if (slices.length === 1 && slices[0].kind === 'file') {
    const stream = createReadStream(path, { start: slices[0].start, end: slices[0].end, highWaterMark: READ_CHUNK_BYTES });
    response.once('close', () => stream.destroy());
    stream.once('error', (error) => response.destroy(error));
    stream.pipe(response);
    return;
  }

  let closed = false;
  let activeStream = null;
  const onClose = () => {
    closed = true;
    activeStream?.destroy();
  };
  response.once('close', onClose);

  try {
    for (const slice of slices) {
      if (closed || response.destroyed) return;
      if (slice.kind === 'buffer') {
        for (let offset = 0; offset < slice.data.length; offset += READ_CHUNK_BYTES) {
          const piece = slice.data.subarray(offset, Math.min(slice.data.length, offset + READ_CHUNK_BYTES));
          if (!(await writeChunk(response, piece))) return;
        }
      } else {
        activeStream = createReadStream(path, { start: slice.start, end: slice.end, highWaterMark: READ_CHUNK_BYTES });
        try {
          for await (const chunk of activeStream) {
            if (closed || !(await writeChunk(response, chunk))) {
              activeStream.destroy();
              return;
            }
          }
        } finally {
          activeStream = null;
        }
      }
    }
    if (!closed && !response.destroyed) response.end();
  } catch (error) {
    if (!closed && !response.destroyed) response.destroy(error);
  } finally {
    response.off('close', onClose);
  }
}

// Single byte ranges let native players seek without downloading the whole film.
export function byteRange(header, size) {
  const match = /^bytes=(\d*)-(\d*)$/.exec(header);
  if (!match || (!match[1] && !match[2]) || size === 0) return null;
  let start, end;
  if (!match[1]) {
    const suffix = Number(match[2]);
    if (!Number.isSafeInteger(suffix) || suffix <= 0) return null;
    start = Math.max(0, size - suffix);
    end = size - 1;
  } else {
    start = Number(match[1]);
    end = match[2] ? Number(match[2]) : size - 1;
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start >= size || end < start) return null;
    end = Math.min(end, size - 1);
  }
  return { start, end };
}

export async function streamFile(request, response, path, options = {}) {
  const info = await stat(path);
  if (!info.isFile()) throw new Error('Video is not a regular file');
  const plan = options.faststart && info.size > 0
    ? (options.compact && await mp4Faststart.get(path, info, { compact: true })) || await mp4Faststart.get(path, info)
    : null;
  const size = plan?.size ?? info.size;
  const range = request.headers.range ? byteRange(request.headers.range, size) : undefined;
  const headers = { 'accept-ranges': 'bytes', 'content-type': options.contentType || 'application/octet-stream', 'cache-control': options.cacheControl || 'private, no-store' };
  if (range === null) {
    response.writeHead(416, { ...headers, 'content-range': `bytes */${size}` });
    response.end();
    return;
  }
  headers['content-length'] = range ? range.end - range.start + 1 : size;
  if (range) headers['content-range'] = `bytes ${range.start}-${range.end}/${size}`;
  response.socket?.setNoDelay(true);
  response.writeHead(range ? 206 : 200, headers);
  if (request.method === 'HEAD') { response.end(); return; }
  if (plan) {
    const start = range ? range.start : 0;
    const end = range ? range.end : size - 1;
    await streamFaststartSlices(response, path, sliceFaststartPlan(plan, start, end));
    return;
  }
  const stream = createReadStream(path, { ...(range || {}), highWaterMark: READ_CHUNK_BYTES });
  response.once('close', () => stream.destroy());
  stream.once('error', (error) => response.destroy(error));
  stream.pipe(response);
}
