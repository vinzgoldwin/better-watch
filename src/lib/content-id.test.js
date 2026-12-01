import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rename, rm, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { contentId } from './content-id.js';

test('a film keeps its ID when moved or touched and gets a new one when its bytes change', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'better-watch-id-'));
  try {
    const film = Buffer.alloc(512 * 1024, 7);
    const original = join(dir, 'a.mp4');
    await writeFile(original, film);
    const id = await contentId(original);
    await mkdir(join(dir, 'Series'));
    const moved = join(dir, 'Series/renamed.mp4');
    await rename(original, moved);
    await utimes(moved, new Date(0), new Date(0));
    assert.equal(await contentId(moved), id);
    film[film.length - 1] = 8;
    await writeFile(moved, film);
    assert.notEqual(await contentId(moved), id);
    await writeFile(join(dir, 'small.mp4'), 'one');
    await writeFile(join(dir, 'other.mp4'), 'two');
    assert.notEqual(await contentId(join(dir, 'small.mp4')), await contentId(join(dir, 'other.mp4')));
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
