import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { readFinderMetadata } from './finder-metadata.js';

function plist(value) {
  const objects = [];
  const add = (item) => {
    const index = objects.length;
    objects.push(null);
    if (Array.isArray(item)) {
      const refs = item.map(add);
      objects[index] = Buffer.from([0xa0 | refs.length, ...refs]);
    } else if (/^[\x00-\x7f]*$/.test(item)) {
      const text = Buffer.from(item, 'latin1');
      objects[index] = Buffer.concat([Buffer.from(text.length < 15 ? [0x50 | text.length] : [0x5f, 0x11, text.length >> 8, text.length & 0xff]), text]);
    } else {
      const text = Buffer.from(item, 'utf16le').swap16();
      objects[index] = Buffer.concat([Buffer.from([0x6f, 0x11, (text.length / 2) >> 8, (text.length / 2) & 0xff]), text]);
    }
    return index;
  };
  add(value);
  const body = Buffer.concat([Buffer.from('bplist00'), ...objects]);
  let offset = 8;
  const table = Buffer.alloc(objects.length * 2);
  objects.forEach((object, index) => { table.writeUInt16BE(offset, index * 2); offset += object.length; });
  const trailer = Buffer.alloc(32);
  trailer.writeUInt8(2, 6);
  trailer.writeUInt8(1, 7);
  trailer.writeBigUInt64BE(BigInt(objects.length), 8);
  trailer.writeBigUInt64BE(BigInt(body.length), 24);
  return Buffer.concat([body, table, trailer]);
}

function appleDouble(attributes) {
  const names = Object.keys(attributes);
  const entries = names.map((name) => {
    const encoded = Buffer.from(`${name}\0`);
    const entry = Buffer.alloc((11 + encoded.length + 3) & ~3);
    entry.writeUInt8(encoded.length, 10);
    encoded.copy(entry, 11);
    return entry;
  });
  const header = Buffer.alloc(0x78);
  header.writeUInt32BE(0x00051607, 0);
  header.writeUInt32BE(0x00020000, 4);
  header.writeUInt16BE(1, 24);
  header.writeUInt32BE(9, 26);
  header.writeUInt32BE(0x32, 30);
  header.writeUInt32BE(0x41545452, 0x54);
  header.writeUInt16BE(names.length, 0x54 + 34);
  let offset = header.length + entries.reduce((total, entry) => total + entry.length, 0);
  const values = names.map((name, index) => {
    entries[index].writeUInt32BE(offset, 0);
    entries[index].writeUInt32BE(attributes[name].length, 4);
    offset += attributes[name].length;
    return attributes[name];
  });
  return Buffer.concat([header, ...entries, ...values]);
}

test('reads Finder comments and tags that macOS stored in an AppleDouble sidecar', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'finder-metadata-'));
  try {
    const story = `Sera redecorates the bedroom.\r\n\r\n${'A long scene description. '.repeat(20)}`;
    await writeFile(join(dir, 'film.mp4'), '');
    await writeFile(join(dir, '._film.mp4'), appleDouble({
      'com.apple.quarantine': Buffer.from('0281;6a1beba8;Chrome;'),
      'com.apple.metadata:kMDItemFinderComment': plist(story),
      'com.apple.metadata:_kMDItemUserTags': plist(['Green\n2', 'Café'])
    }));
    assert.deepEqual(await readFinderMetadata(join(dir, 'film.mp4')), {
      comment: story.trim().replace(/\r\n/g, '\n'),
      tags: ['Green', 'Café']
    });
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('films without a usable sidecar have no Finder metadata', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'finder-metadata-'));
  try {
    await writeFile(join(dir, '._broken.mp4'), 'This resource fork intentionally left blank');
    const empty = { comment: null, tags: [] };
    assert.deepEqual(await readFinderMetadata(join(dir, 'missing.mp4')), empty);
    assert.deepEqual(await readFinderMetadata(join(dir, 'broken.mp4')), empty);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
