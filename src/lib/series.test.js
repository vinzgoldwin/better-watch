import assert from 'node:assert/strict';
import test from 'node:test';
import { applySeries } from './series.js';

const next = (movies) => Object.fromEntries(applySeries(movies).map((movie) => [movie.id, movie.nextPart ?? null]));

test('films whose titles share a name and differ by part number link to the next part in order', () => {
  assert.deepEqual(next([
    { id: 'siren-2', title: 'Siren, Part 2' },
    { id: 'siren-1', title: 'Siren, Part 1' },
    { id: 'siren-4', title: 'Siren, Part 4' },
    { id: 'slide-12', title: 'Slide, Parts 1-2' },
    { id: 'slide-3', title: 'Slide: Part 3' },
    { id: 'priest-1', title: 'Beauty And The Priest Volume 2, Episode 1' },
    { id: 'priest-2', title: 'Beauty and the Priest Volume 2, Episode 2' },
    { id: 'boss-12', title: 'Mean Bitch Boss 12' },
    { id: 'boss-7', title: 'Mean Bitch Boss 7' },
    { id: 'lone', title: 'Brat Domme 2' },
    { id: 'volume-2', title: 'Visiting My In-Laws 2' },
    { id: 'in-laws-4', title: 'Visiting My In-Laws, Scene 4' },
    { id: 'in-laws-5', title: 'Visiting My In-Laws, Scene 5' },
    { id: 'year-a', title: 'Goontober 2023' },
    { id: 'year-b', title: 'Goontober 2024' },
    { id: 'code-a', title: 'GHKQ-06' },
    { id: 'code-b', title: 'GHKQ-15' }
  ]), {
    'siren-2': 'siren-4', 'siren-1': 'siren-2', 'siren-4': null,
    'slide-12': 'slide-3', 'slide-3': null,
    'priest-1': 'priest-2', 'priest-2': null,
    'boss-12': null, 'boss-7': 'boss-12',
    lone: null, 'volume-2': null, 'in-laws-4': 'in-laws-5', 'in-laws-5': null, 'year-a': null, 'year-b': null, 'code-a': null, 'code-b': null
  });
});

test('curated series and part override the title, and an empty series leaves a film out', () => {
  const movies = applySeries([
    { id: 'a', title: 'The Cure, Part 1' },
    { id: 'b', title: 'Healing', series: 'The Cure', part: 2 },
    { id: 'c', title: 'The Cure, Part 3', series: '' },
    { id: 'd', title: 'The Cure, Part 4', part: 3 }
  ]);
  assert.deepEqual(movies.map((movie) => movie.nextPart ?? null), ['b', 'd', null, null]);
  assert.deepEqual(movies.map((movie) => movie.prevPart ?? null), [null, 'a', null, 'b']);
  assert.deepEqual(movies.map((movie) => movie.seriesParts ?? null), [['a', 'b', 'd'], ['a', 'b', 'd'], null, ['a', 'b', 'd']]);
  assert.ok(movies.every((movie) => !('series' in movie) && !('part' in movie)));
});
