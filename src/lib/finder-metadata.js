import { readFile } from 'node:fs/promises';
import { basename, dirname, join } from 'node:path';

const APPLE_DOUBLE_MAGIC = 0x00051607;
const FINDER_INFO_ENTRY = 9;
const ATTR_MAGIC = 0x41545452;

export async function readFinderMetadata(filePath) {
  let sidecar;
  try {
    sidecar = await readFile(join(dirname(filePath), `._${basename(filePath)}`));
  } catch {
    return { comment: null, tags: [] };
  }
  return finderMetadata(appleDoubleAttributes(sidecar));
}

export function finderMetadata(attributes) {
  const comment = plistValue(attributes.get('com.apple.metadata:kMDItemFinderComment'));
  const tags = plistValue(attributes.get('com.apple.metadata:_kMDItemUserTags'));
  return {
    comment: typeof comment === 'string' && comment.trim() ? comment.trim().replace(/\r\n/g, '\n') : null,
    tags: Array.isArray(tags) ? tags.filter((tag) => typeof tag === 'string').map((tag) => tag.replace(/\n\d+$/, '')) : []
  };
}

export function appleDoubleAttributes(buffer) {
  const attributes = new Map();
  if (buffer.length < 26 || buffer.readUInt32BE(0) !== APPLE_DOUBLE_MAGIC) return attributes;

  const entries = buffer.readUInt16BE(24);
  for (let index = 0; index < entries; index += 1) {
    const at = 26 + index * 12;
    if (at + 12 > buffer.length || buffer.readUInt32BE(at) !== FINDER_INFO_ENTRY) continue;
    const header = buffer.readUInt32BE(at + 4) + 34;
    if (header + 36 > buffer.length || buffer.readUInt32BE(header) !== ATTR_MAGIC) return attributes;

    const count = buffer.readUInt16BE(header + 34);
    let cursor = header + 36;
    for (let attr = 0; attr < count && cursor + 11 <= buffer.length; attr += 1) {
      const offset = buffer.readUInt32BE(cursor);
      const length = buffer.readUInt32BE(cursor + 4);
      const nameLength = buffer.readUInt8(cursor + 10);
      const name = buffer.toString('utf8', cursor + 11, cursor + 11 + nameLength).replace(/\0+$/, '');
      if (offset + length <= buffer.length) attributes.set(name, buffer.subarray(offset, offset + length));
      cursor = (cursor + 11 + nameLength + 3) & ~3;
    }
  }
  return attributes;
}

export function plistValue(buffer) {
  if (!buffer || buffer.length < 40 || buffer.toString('latin1', 0, 8) !== 'bplist00') return undefined;
  const trailer = buffer.length - 32;
  const offsetSize = buffer.readUInt8(trailer + 6);
  const refSize = buffer.readUInt8(trailer + 7);
  const objectCount = Number(buffer.readBigUInt64BE(trailer + 8));
  const top = Number(buffer.readBigUInt64BE(trailer + 16));
  const table = Number(buffer.readBigUInt64BE(trailer + 24));
  const uint = (at, size) => buffer.readUIntBE(at, size);

  const object = (ref, depth = 0) => {
    if (ref >= objectCount || depth > 8) return undefined;
    let at = uint(table + ref * offsetSize, offsetSize);
    const marker = buffer.readUInt8(at);
    const type = marker >> 4;
    let count = marker & 0xf;
    at += 1;
    if (type === 0x0) return { 0x8: false, 0x9: true }[count] ?? null;
    if (type === 0x1) return uint(at, Math.min(1 << count, 6));
    if (count === 0xf && [0x5, 0x6, 0xa].includes(type)) {
      const size = 1 << (buffer.readUInt8(at) & 0xf);
      count = uint(at + 1, Math.min(size, 6));
      at += 1 + size;
    }
    if (type === 0x5) return buffer.toString('latin1', at, at + count);
    if (type === 0x6) return Buffer.from(buffer.subarray(at, at + count * 2)).swap16().toString('utf16le');
    if (type === 0xa) return Array.from({ length: count }, (_, index) => object(uint(at + index * refSize, refSize), depth + 1));
    return undefined;
  };

  try {
    return object(top);
  } catch {
    return undefined;
  }
}
