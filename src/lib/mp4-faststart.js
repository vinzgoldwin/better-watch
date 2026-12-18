import { open } from 'node:fs/promises';

const MAX_MOOV_BYTES = 32 * 1024 * 1024;
const MAX_CACHE_BYTES = 64 * 1024 * 1024;
const MAX_CACHE_ENTRIES = 24;
const MAX_SKIP_ENTRIES = 256;
const MAX_TOP_BOXES = 64;
const CHILD_CONTAINERS = {
  moov: 'trak',
  trak: 'mdia',
  mdia: 'minf',
  minf: 'stbl'
};

function parseHeader(buffer, offset, limit) {
  if (offset + 8 > limit) return null;
  const size32 = buffer.readUInt32BE(offset);
  const type = buffer.toString('ascii', offset + 4, offset + 8);
  let size = size32;
  let headerSize = 8;
  if (size32 === 1) {
    if (offset + 16 > limit) return null;
    size = Number(buffer.readBigUInt64BE(offset + 8));
    headerSize = 16;
    if (!Number.isSafeInteger(size) || size < 16) return null;
  } else if (size32 === 0) {
    size = limit - offset;
  }
  if (size < headerSize || offset + size > limit) return null;
  return { type, offset, size, headerSize };
}

async function readBoxHeader(handle, offset, fileSize, scratch) {
  const toRead = Math.min(16, fileSize - offset);
  if (toRead < 8) return null;
  const { bytesRead } = await handle.read(scratch, 0, toRead, offset);
  if (bytesRead < 8) return null;
  const size32 = scratch.readUInt32BE(0);
  const type = scratch.toString('ascii', 4, 8);
  let size = size32;
  let headerSize = 8;
  if (size32 === 1) {
    if (bytesRead < 16) return null;
    size = Number(scratch.readBigUInt64BE(8));
    headerSize = 16;
    if (!Number.isSafeInteger(size) || size < 16) return null;
  } else if (size32 === 0) {
    size = fileSize - offset;
  }
  if (size < headerSize || offset + size > fileSize) return null;
  return { type, offset, size, headerSize };
}

async function readExact(handle, buffer, fileOffset) {
  let filled = 0;
  while (filled < buffer.length) {
    const { bytesRead } = await handle.read(buffer, filled, buffer.length - filled, fileOffset + filled);
    if (bytesRead <= 0) return false;
    filled += bytesRead;
  }
  return true;
}

export function patchMoovOffsets(buffer, shiftedStart, shiftedEnd, delta) {
  const outer = parseHeader(buffer, 0, buffer.length);
  if (!outer || outer.type !== 'moov' || outer.size !== buffer.length) return null;

  const shiftedStartBig = BigInt(shiftedStart);
  const shiftedEndBig = BigInt(shiftedEnd);
  const deltaBig = BigInt(delta);
  let patchedTables = 0;

  function visitStbl(start, end) {
    let pos = start;
    while (pos < end) {
      const box = parseHeader(buffer, pos, end);
      if (!box) return false;
      const body = box.offset + box.headerSize;
      const boxEnd = box.offset + box.size;
      if (box.type === 'stco') {
        if (body + 8 > boxEnd) return false;
        const count = buffer.readUInt32BE(body + 4);
        if (body + 8 + count * 4 > boxEnd) return false;
        for (let i = 0; i < count; i++) {
          const entryPos = body + 8 + i * 4;
          const value = buffer.readUInt32BE(entryPos);
          if (value >= shiftedStart && value < shiftedEnd) {
            const next = value + delta;
            if (next > 0xFFFFFFFF) return false;
            buffer.writeUInt32BE(next, entryPos);
          }
        }
        patchedTables++;
      } else if (box.type === 'co64') {
        if (body + 8 > boxEnd) return false;
        const count = buffer.readUInt32BE(body + 4);
        if (body + 8 + count * 8 > boxEnd) return false;
        for (let i = 0; i < count; i++) {
          const entryPos = body + 8 + i * 8;
          const value = buffer.readBigUInt64BE(entryPos);
          if (value >= shiftedStartBig && value < shiftedEndBig) {
            buffer.writeBigUInt64BE(value + deltaBig, entryPos);
          }
        }
        patchedTables++;
      }
      pos = boxEnd;
    }
    return true;
  }

  function visitContainer(parentType, start, end) {
    const targetChild = CHILD_CONTAINERS[parentType];
    let pos = start;
    while (pos < end) {
      const box = parseHeader(buffer, pos, end);
      if (!box) return false;
      const body = box.offset + box.headerSize;
      const boxEnd = box.offset + box.size;
      if (parentType === 'moov' && box.type === 'mvex') return false;
      if (box.type === targetChild) {
        const ok = targetChild === 'stbl' ? visitStbl(body, boxEnd) : visitContainer(targetChild, body, boxEnd);
        if (!ok) return false;
      }
      pos = boxEnd;
    }
    return true;
  }

  if (!visitContainer('moov', outer.headerSize, outer.size)) return null;
  return patchedTables > 0 ? buffer : null;
}

export async function buildFaststartPlan(path, fileSize) {
  if (!Number.isSafeInteger(fileSize) || fileSize < 32) return null;
  const handle = await open(path, 'r');
  try {
    const scratch = Buffer.allocUnsafe(16);
    let offset = 0;
    let firstMdat = null;
    let moov = null;

    for (let i = 0; i < MAX_TOP_BOXES && offset < fileSize; i++) {
      const box = await readBoxHeader(handle, offset, fileSize, scratch);
      if (!box) return null;
      if (i === 0 && box.type !== 'ftyp') return null;
      if (box.type === 'moof' || box.type === 'sidx') return null;
      if (box.type === 'mdat' && !firstMdat) firstMdat = box;
      if (box.type === 'moov') {
        if (moov) return null;
        if (!firstMdat) return null;
        moov = box;
      }
      offset += box.size;
    }

    if (offset !== fileSize || !firstMdat || !moov) return null;
    if (moov.offset <= firstMdat.offset || moov.size > MAX_MOOV_BYTES) return null;

    const moovBuffer = Buffer.allocUnsafe(moov.size);
    if (!(await readExact(handle, moovBuffer, moov.offset))) return null;
    if (!patchMoovOffsets(moovBuffer, firstMdat.offset, moov.offset, moov.size)) return null;

    const segments = [];
    if (firstMdat.offset > 0) {
      segments.push({ start: 0, end: firstMdat.offset, kind: 'file', fileOffset: 0 });
    }
    segments.push({ start: firstMdat.offset, end: firstMdat.offset + moov.size, kind: 'buffer', buffer: moovBuffer });
    segments.push({ start: firstMdat.offset + moov.size, end: moov.offset + moov.size, kind: 'file', fileOffset: firstMdat.offset });
    if (moov.offset + moov.size < fileSize) {
      segments.push({ start: moov.offset + moov.size, end: fileSize, kind: 'file', fileOffset: moov.offset + moov.size });
    }

    return { size: fileSize, moovBytes: moov.size, segments };
  } finally {
    await handle.close();
  }
}

export function sliceFaststartPlan(plan, start, end) {
  const slices = [];
  for (const segment of plan.segments) {
    if (segment.end <= start) continue;
    if (segment.start > end) break;
    const sliceStart = Math.max(start, segment.start);
    const sliceEnd = Math.min(end, segment.end - 1);
    const localOffset = sliceStart - segment.start;
    const length = sliceEnd - sliceStart + 1;
    if (segment.kind === 'buffer') {
      slices.push({ kind: 'buffer', data: segment.buffer.subarray(localOffset, localOffset + length) });
    } else {
      slices.push({ kind: 'file', start: segment.fileOffset + localOffset, end: segment.fileOffset + localOffset + length - 1 });
    }
  }
  return slices;
}

export class Mp4FaststartCache {
  constructor({ maxBytes = MAX_CACHE_BYTES, maxEntries = MAX_CACHE_ENTRIES, maxSkipped = MAX_SKIP_ENTRIES } = {}) {
    this.maxBytes = maxBytes;
    this.maxEntries = maxEntries;
    this.maxSkipped = maxSkipped;
    this.plans = new Map();
    this.skipped = new Set();
    this.inFlight = new Map();
    this.totalBytes = 0;
  }

  async get(path, info) {
    const key = `${path}:${info.size}:${info.mtimeMs}`;
    const hit = this.plans.get(key);
    if (hit) {
      this.plans.delete(key);
      this.plans.set(key, hit);
      return hit;
    }
    if (this.skipped.has(key)) {
      this.skipped.delete(key);
      this.skipped.add(key);
      return null;
    }
    let pending = this.inFlight.get(key);
    if (!pending) {
      pending = buildFaststartPlan(path, info.size)
        .then((plan) => {
          if (plan) this.storePlan(key, plan);
          else this.storeSkipped(key);
          return plan;
        })
        .catch(() => null)
        .finally(() => {
          this.inFlight.delete(key);
        });
      this.inFlight.set(key, pending);
    }
    return pending;
  }

  storePlan(key, plan) {
    if (plan.moovBytes > this.maxBytes) return;
    const existing = this.plans.get(key);
    if (existing) {
      this.totalBytes -= existing.moovBytes;
      this.plans.delete(key);
    }
    while ((this.totalBytes + plan.moovBytes > this.maxBytes || this.plans.size >= this.maxEntries) && this.plans.size > 0) {
      const oldestKey = this.plans.keys().next().value;
      const oldest = this.plans.get(oldestKey);
      this.totalBytes -= oldest.moovBytes;
      this.plans.delete(oldestKey);
    }
    this.plans.set(key, plan);
    this.totalBytes += plan.moovBytes;
  }

  storeSkipped(key) {
    this.skipped.delete(key);
    if (this.skipped.size >= this.maxSkipped) {
      this.skipped.delete(this.skipped.values().next().value);
    }
    this.skipped.add(key);
  }
}

export const mp4Faststart = new Mp4FaststartCache();
