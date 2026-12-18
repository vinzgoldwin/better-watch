import assert from 'node:assert/strict';
import test from 'node:test';
import { SPRITE_COUNT, spriteFfmpegArgs, spriteTimestamps } from './sprites.js';

test('spriteTimestamps spreads frames evenly across duration without exceeding bounds', () => {
  const stamps = spriteTimestamps(1600);
  assert.equal(stamps.length, SPRITE_COUNT);
  assert.equal(stamps[0], 50);
  assert.equal(stamps[15], 1550);
  assert.deepEqual(spriteTimestamps(0), Array(SPRITE_COUNT).fill(0));
  assert.ok(spriteTimestamps(10).every((s) => s >= 0 && s <= 9));
});

test('spriteFfmpegArgs builds a 4x4 xstack grid command', () => {
  const args = spriteFfmpegArgs('/tmp/movie.mp4', 1000, '/tmp/out.jpg');
  assert.equal(args.filter((item) => item === '-i').length, SPRITE_COUNT);
  const filter = args[args.indexOf('-filter_complex') + 1];
  assert.ok(filter.includes('xstack=inputs=16:layout='));
  assert.equal(args.at(-1), '/tmp/out.jpg');
});
