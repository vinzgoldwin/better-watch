import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { CatalogMetadata, applyMetadata } from './catalog-metadata.js';
import { enrichMoviesWithArtists } from './artists.js';

test('curated metadata overrides titles, artists, categories and folder names by film ID and reloads when edited', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'better-watch-metadata-'));
  try {
    const path = join(dir, 'metadata.json');
    const metadata = new CatalogMetadata(path);
    const movies = [
      { id: 'a', relativePath: 't7/A/a.mp4', title: 'a', artists: [], categories: [] },
      { id: 'b', relativePath: 't7/B/b.mp4', title: 'b', artists: ['B'], categories: ['Old'] }
    ];
    assert.deepEqual(applyMetadata(movies, (await metadata.current()).movies), movies);

    await writeFile(path, JSON.stringify({ movies: {
      a: { title: 'Clean A', description: ' A short synopsis. ', categories: ['Office'], releaseDate: '2021-02-03', studio: ' MissaX ', series: ' The Cure ', part: 2, ignored: true },
      b: { title: '', description: '  ', artists: 'nobody', categories: [1], releaseDate: '2021-02-30', studio: ' ', series: 3, part: 0 }
    }, folders: { 't7/Im Here': "I'm Here", 't7/Blank': ' ' } }));
    const current = await metadata.current();
    assert.deepEqual(current.folders, { 't7/Im Here': "I'm Here" });
    const [a, b] = applyMetadata(movies, current.movies);
    assert.deepEqual(a, { id: 'a', relativePath: 't7/A/a.mp4', title: 'Clean A', description: 'A short synopsis.', artists: [], categories: ['Office'], releaseDate: '2021-02-03', studio: 'MissaX', series: 'The Cure', part: 2 });
    assert.equal(b, movies[1]);

    await writeFile(path, '{ broken');
    assert.equal(applyMetadata(movies, (await metadata.current()).movies)[0].title, 'Clean A');

    await rm(path);
    assert.equal(applyMetadata(movies, (await metadata.current()).movies)[0].title, 'a');
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('curated folders group films only below their real folder, wherever the file has moved', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'better-watch-metadata-'));
  try {
    const path = join(dir, 'metadata.json');
    await writeFile(path, JSON.stringify({ movies: {
      a: { folder: 'megasite/Beta Boss/' },
      b: { folder: 'taboo/Beta Boss', title: 'Alpha Boss' },
      c: { folder: 'megasite/Beta Boss', title: 'Beta Boss 3' }
    } }));
    const movies = [
      { id: 'a', relativePath: 'megasite/betaboss2.mp4', folder: 'megasite', title: 'betaboss2' },
      { id: 'b', relativePath: 'megasite/alphaboss.mp4', folder: 'megasite', title: 'alphaboss' },
      { id: 'c', relativePath: 'megasite/Boss/betaboss3.mp4', folder: 'megasite/Boss', title: 'betaboss3' }
    ];
    const [grouped, outside, moved] = applyMetadata(movies, (await new CatalogMetadata(path).current()).movies);
    assert.equal(grouped.folder, 'megasite/Beta Boss');
    assert.deepEqual(outside, { ...movies[1], title: 'Alpha Boss' });
    assert.deepEqual(moved, { ...movies[2], title: 'Beta Boss 3' });
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('t7 performer folders are artists alongside scene cast', () => {
  const [scene, prefixed, group] = enrichMoviesWithArtists([
    { relativePath: 't7/Katrina Colt/VisitingMyAnalIn-Laws_s04_SethGamble_NicoleDoshi_1080p_h264.mp4', folder: 't7/Katrina Colt', title: '' },
    { relativePath: 't7/Lily LaBeau/Lily Labeau - Wife Turned Into A Complete Whore.mp4', folder: 't7/Lily LaBeau', title: '' },
    { relativePath: 't7/Ensemble Cast/Feed Me/FeedMeEpisode1_s01_LilyLarimar_DonnySins_1080p_h264.mp4', folder: 't7/Ensemble Cast/Feed Me', title: '' }
  ]);
  assert.deepEqual(scene.artists, ['Katrina Colt', 'Nicole Doshi', 'Seth Gamble']);
  assert.deepEqual(prefixed.artists, ['Lily LaBeau']);
  assert.deepEqual(group.artists, ['Donny Sins', 'Lily Larimar']);
});

test('updateMovie saves metadata overrides atomically and clears removed fields', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'better-watch-meta-edit-'));
  try {
    const path = join(dir, 'metadata.json');
    const metadata = new CatalogMetadata(path);
    await metadata.updateMovie('film1', {
      title: 'Edited Title',
      studio: 'MissaX',
      releaseDate: '2024-05-01',
      artists: ['Jane Doe', 'Jane Doe'],
      categories: ['Drama', 'Office'],
      description: 'Updated synopsis',
      series: 'Night Shift',
      part: 2
    });
    const saved = (await new CatalogMetadata(path).current()).movies.get('film1');
    assert.deepEqual(saved, {
      title: 'Edited Title',
      studio: 'MissaX',
      releaseDate: '2024-05-01',
      artists: ['Jane Doe'],
      categories: ['Drama', 'Office'],
      description: 'Updated synopsis',
      series: 'Night Shift',
      part: 2
    });
    await metadata.updateMovie('film1', { description: null, part: null, series: '' });
    const cleared = (await metadata.current()).movies.get('film1');
    assert.equal(cleared.description, undefined);
    assert.equal(cleared.part, undefined);
    assert.equal(cleared.series, '');
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
