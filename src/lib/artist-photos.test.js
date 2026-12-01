import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { ArtistPhotos } from './artist-photos.js';

test('artist photos map names to served files, skip misses and unsafe names, and reload when the index changes', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'better-watch-artists-'));
  try {
    const photos = new ArtistPhotos(dir);
    assert.deepEqual(await photos.current(), {});
    await writeFile(join(dir, 'index.json'), JSON.stringify({ 'Lena Paul': 'lenapaul-1a2b3c4d.jpg', 'Seth Gamble': null, Sneaky: '../profile.json' }));
    assert.deepEqual(await photos.current(), { 'Lena Paul': '/artists/lenapaul-1a2b3c4d.jpg' });
    await writeFile(join(dir, 'index.json'), JSON.stringify({ 'Lena Paul': 'lenapaul-99999999.jpg', 'Seth Gamble': 'sethgamble-00000000.jpg' }));
    assert.deepEqual(await photos.current(), { 'Lena Paul': '/artists/lenapaul-99999999.jpg', 'Seth Gamble': '/artists/sethgamble-00000000.jpg' });
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
