export const SPRITE_COLS = 4;
export const SPRITE_ROWS = 4;
export const SPRITE_COUNT = SPRITE_COLS * SPRITE_ROWS;
export const SPRITE_TILE_WIDTH = 320;
export const SPRITE_TILE_HEIGHT = 180;

export function spriteTimestamps(duration, count = SPRITE_COUNT) {
  const safe = Number.isFinite(duration) && duration > 0 ? duration : 0;
  const maxTime = Math.max(0, safe - 1);
  return Array.from({ length: count }, (_, index) => {
    if (maxTime <= 0) return 0;
    return Math.min(maxTime, Math.max(0, Math.floor((safe * (index + 0.5)) / count)));
  });
}

export function spriteFfmpegArgs(filePath, duration, outputPath) {
  const timestamps = spriteTimestamps(duration, SPRITE_COUNT);
  const args = ['-hide_banner', '-loglevel', 'error', '-y'];
  for (const seconds of timestamps) {
    args.push('-ss', String(seconds), '-i', filePath);
  }
  const scaleFilters = timestamps.map(
    (_, index) => `[${index}:v]scale=${SPRITE_TILE_WIDTH}:${SPRITE_TILE_HEIGHT}:force_original_aspect_ratio=increase,crop=${SPRITE_TILE_WIDTH}:${SPRITE_TILE_HEIGHT},setsar=1[v${index}]`
  );
  const layout = timestamps
    .map((_, index) => `${(index % SPRITE_COLS) * SPRITE_TILE_WIDTH}_${Math.floor(index / SPRITE_COLS) * SPRITE_TILE_HEIGHT}`)
    .join('|');
  const inputs = timestamps.map((_, index) => `[v${index}]`).join('');
  args.push(
    '-filter_complex',
    `${scaleFilters.join(';')};${inputs}xstack=inputs=${SPRITE_COUNT}:layout=${layout}[grid]`,
    '-map',
    '[grid]',
    '-frames:v',
    '1',
    '-q:v',
    '4',
    outputPath
  );
  return args;
}
