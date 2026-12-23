import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync } from 'node:fs';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';

test('opening the library prepares the cover size, first preview, and storyboard the apps request', async () => {
  const temp = await mkdtemp(join(tmpdir(), 'better-watch-prepare-'));
  let child;
  try {
    const root = join(temp, 'library'), cache = join(root, '.better-watch-cache');
    await mkdir(join(cache, 'posters'), { recursive: true });
    const movies = ['poster', 'frame'].map((id) => ({ id, path: join(root, `${id}.mp4`), duration: 20, title: id, relativePath: `${id}.mp4`, folder: '', topFolder: '', thumbnail: `/thumbs/${id}.jpg`, hasEnglishSub: false }));
    for (const movie of movies) execFileSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc=size=320x180:rate=24:duration=20', '-c:v', 'libx264', '-preset', 'ultrafast', movie.path]);
    execFileSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'color=size=1280x720', '-frames:v', '1', join(cache, 'posters/poster.jpg')]);
    await writeFile(join(cache, 'index.json'), JSON.stringify({ generatedAt: 'fixture', root, movies, directories: [], scanning: false, errors: [] }));
    child = spawn(process.execPath, ['server.js'], { cwd: new URL('..', import.meta.url), env: { ...process.env, LIBRARY_ROOT: root, STATE_DIR: join(temp, 'state'), PORT: '0', PREPARE_MEDIA: '1', DRIVE_ACTIVITY_PATH: '', LISTEN_FDS: '' }, stdio: ['ignore', 'pipe', 'inherit'] });
    const [output] = await once(child.stdout, 'data');
    await fetch(`${String(output).match(/http:\S+/)[0]}/api/library`);
    const expected = ['thumbs/poster-poster-960.jpg', 'thumbs/frame-cover-960-v1.jpg', ...movies.flatMap(({ id }) => [`previews/${id}-moment-0-hd-v3.mp4`, `sprites/${id}-v1.jpg`])].map((file) => join(cache, file));
    for (let attempt = 0; attempt < 200 && !expected.every(existsSync); attempt++) await delay(100);
    assert.deepEqual(expected.filter((file) => !existsSync(file)), []);
  } finally {
    if (child && child.exitCode === null) { child.kill(); await once(child, 'exit'); }
    await rm(temp, { recursive: true, force: true });
  }
});
