import { createHash } from 'node:crypto';
import { spawn } from 'node:child_process';
import { createReadStream, existsSync } from 'node:fs';
import { lstat, mkdir, open, readdir, readFile, realpath, rename, rm, stat, statfs, unlink, writeFile } from 'node:fs/promises';
import { basename, dirname, extname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import http from 'node:http';
import { setTimeout as delay } from 'node:timers/promises';
import { homedir } from 'node:os';
import { gzipSync } from 'node:zlib';
import { DrivePower } from './src/lib/drive-power.js';
import { SharedProfile } from './src/lib/shared-profile.js';
import { BrowserPlayback, vodPlaylist } from './src/lib/browser-playback.js';
import { enrichMoviesWithArtists } from './src/lib/artists.js';
import { embeddedDescription } from './src/lib/descriptions.js';
import { readFinderMetadata } from './src/lib/finder-metadata.js';
import { readReleaseDate } from './src/lib/release-date.js';
import { MediaQueue } from './src/lib/media-queue.js';
import { mp4Faststart } from './src/lib/mp4-faststart.js';
import { streamFile } from './src/lib/stream-file.js';
import { PlaybackSubtitles } from './src/lib/playback-subtitles.js';
import { previewStart } from './src/lib/gallery.js';
import { readCategories } from './src/lib/categories.js';
import { movieTitle } from './src/lib/titles.js';
import { contentId } from './src/lib/content-id.js';
import { CatalogMetadata, applyMetadata } from './src/lib/catalog-metadata.js';
import { ArtistPhotos } from './src/lib/artist-photos.js';
import { Posters, applyPosters } from './src/lib/posters.js';
import { applySeries } from './src/lib/series.js';
import { spriteFfmpegArgs } from './src/lib/sprites.js';
import {
  ENGLISH_SUB_COLLECTIONS,
  isEnglishSubtitleFile,
  movieHasEnglishSub,
  normalizedSubtitleKey,
  subtitleCatalogKey
} from './src/lib/english-subs.js';

const __dirname = dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT || 3000);
const HOST = process.env.HOST || '127.0.0.1';
const REMOTE_PLAYBACK = process.env.REMOTE_PLAYBACK === '1';
const PREPARE_MEDIA = process.env.PREPARE_MEDIA === '1';
const LIBRARY_ROOT = process.env.LIBRARY_ROOT || '/Volumes/Ultra Touch';
const CACHE_DIR = process.env.CACHE_DIR || join(LIBRARY_ROOT, '.better-watch-cache');
const THUMB_DIR = join(CACHE_DIR, 'thumbs');
const PREVIEW_DIR = join(CACHE_DIR, 'previews');
const SPRITE_DIR = join(CACHE_DIR, 'sprites');
const INDEX_PATH = join(CACHE_DIR, 'index.json');
const ARTIST_DIR = join(CACHE_DIR, 'artists');
const artistPhotos = new ArtistPhotos(ARTIST_DIR);
const POSTER_DIR = join(CACHE_DIR, 'posters');
const posters = new Posters(POSTER_DIR);
const catalogMetadata = new CatalogMetadata(process.env.METADATA_PATH || join(LIBRARY_ROOT, '.better-watch-metadata.json'));
const playbackSubtitles = new PlaybackSubtitles(LIBRARY_ROOT);
const browserPlayback = new BrowserPlayback(LIBRARY_ROOT, playbackSubtitles);
const profile = new SharedProfile(join(process.env.STATE_DIR || join(homedir(), '.local/share/better-watch'), 'profile.json'));
profile.setMaxListeners(50);
const PUBLIC_DIR = join(__dirname, 'public');
const PREVIEW_DURATION_SECONDS = 6;

const VIDEO_EXTENSIONS = new Set(['.mp4', '.mkv', '.mov', '.avi', '.m4v', '.webm']);
const APPLEDOUBLE_MAGIC = Buffer.from([0x00, 0x05, 0x16, 0x07]);
const SIDECAR_CLEANUP_CONFIRMATION = 'remove-appledouble-sidecars';
const IGNORED_DIRS = new Set([
  '.Spotlight-V100',
  '.TemporaryItems',
  '.Trashes',
  '.fseventsd',
  'System Volume Information',
  'Start_Here_Mac.app',
  'Seagate'
]);

let deletingMovie = false;
const drivePower = new DrivePower({
  scanning: () => library.scanning || deletingMovie,
  verifyMount: async () => {
    const info = await stat(CACHE_DIR);
    if (!info.isDirectory()) throw new Error('Library cache is unavailable');
  }
});

let library = {
  root: LIBRARY_ROOT,
  generatedAt: null,
  scanning: false,
  movies: [],
  directories: [],
  errors: []
};
let moviesById = new Map();
let moviesByThumbnail = new Map();
let libraryResponseCache = null;

const SMALL_FILE_CACHE_MAX_BYTES = 32 * 1024 * 1024;
const SMALL_FILE_CACHE_MAX_ENTRY = 256 * 1024;
const SMALL_FILE_CACHE_MAX_ENTRIES = 1024;
const smallFileCache = new Map();
let smallFileCacheBytes = 0;

function reindexMovies(movies) {
  const byId = new Map();
  const byThumb = new Map();
  for (const movie of movies) {
    byId.set(movie.id, movie);
    if (movie.thumbnail) byThumb.set(movie.thumbnail, movie);
  }
  moviesById = byId;
  moviesByThumbnail = byThumb;
  libraryResponseCache = null;
}

function acceptsGzip(request) {
  const encoding = request?.headers?.['accept-encoding'];
  return typeof encoding === 'string' && /\bgzip\b/i.test(encoding);
}

function getCachedLibrary(metadata, photos, posterIds) {
  if (
    libraryResponseCache &&
    libraryResponseCache.posterIds === posterIds &&
    libraryResponseCache.movies === library.movies &&
    libraryResponseCache.generatedAt === library.generatedAt &&
    libraryResponseCache.scanning === library.scanning &&
    libraryResponseCache.metadata === metadata &&
    libraryResponseCache.photos === photos
  ) {
    return libraryResponseCache;
  }
  const raw = Buffer.from(JSON.stringify({
    ...library,
    movies: applyPosters(applySeries(applyMetadata(library.movies, metadata.movies)), posterIds),
    folderTitles: metadata.folders,
    artistPhotos: photos
  }));
  const gz = gzipSync(raw, { level: 4 });
  libraryResponseCache = {
    movies: library.movies,
    generatedAt: library.generatedAt,
    scanning: library.scanning,
    metadata,
    photos,
    posterIds,
    raw,
    gz
  };
  return libraryResponseCache;
}

function evictSmallFileCache(filePath) {
  const entry = smallFileCache.get(filePath);
  if (!entry) return;
  smallFileCacheBytes -= entry.data.length;
  smallFileCache.delete(filePath);
}

async function sendSmallFile(response, filePath, contentType, cacheControl) {
  const info = await stat(filePath);
  if (!info.isFile()) {
    response.writeHead(404);
    response.end('Not found');
    return;
  }
  response.socket?.setNoDelay(true);
  if (info.size <= SMALL_FILE_CACHE_MAX_ENTRY) {
    const stamp = `${info.mtimeMs}:${info.size}`;
    let entry = smallFileCache.get(filePath);
    if (entry && entry.stamp === stamp) {
      smallFileCache.delete(filePath);
      smallFileCache.set(filePath, entry);
    } else {
      const data = await readFile(filePath);
      if (entry) {
        smallFileCacheBytes -= entry.data.length;
        smallFileCache.delete(filePath);
      }
      while ((smallFileCacheBytes + data.length > SMALL_FILE_CACHE_MAX_BYTES || smallFileCache.size >= SMALL_FILE_CACHE_MAX_ENTRIES) && smallFileCache.size > 0) {
        const oldestKey = smallFileCache.keys().next().value;
        smallFileCacheBytes -= smallFileCache.get(oldestKey).data.length;
        smallFileCache.delete(oldestKey);
      }
      entry = { stamp, data };
      smallFileCache.set(filePath, entry);
      smallFileCacheBytes += data.length;
    }
    response.writeHead(200, { 'content-type': contentType, 'content-length': entry.data.length, 'cache-control': cacheControl });
    response.end(entry.data);
    return;
  }
  response.writeHead(200, { 'content-type': contentType, 'content-length': info.size, 'cache-control': cacheControl });
  createReadStream(filePath).pipe(response);
}

function run(command, args) {
  return new Promise((resolvePromise, rejectPromise) => {
    const child = spawn(command, args, { stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '';
    let stderr = '';

    child.stdout.on('data', (chunk) => {
      stdout += chunk;
    });
    child.stderr.on('data', (chunk) => {
      stderr += chunk;
    });
    child.on('error', rejectPromise);
    child.on('close', (code) => {
      if (code === 0) {
        resolvePromise(stdout);
        return;
      }

      rejectPromise(new Error(stderr || `${command} exited with ${code}`));
    });
  });
}

function sendJson(response, statusCode, payload, request) {
  const raw = Buffer.from(JSON.stringify(payload));
  if (raw.length >= 2048 && acceptsGzip(request)) {
    const gz = gzipSync(raw, { level: 4 });
    response.writeHead(statusCode, {
      'content-type': 'application/json; charset=utf-8',
      'content-encoding': 'gzip',
      'content-length': gz.length,
      vary: 'Accept-Encoding',
      'cache-control': 'no-store'
    });
    response.end(gz);
    return;
  }
  response.writeHead(statusCode, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': raw.length,
    'cache-control': 'no-store'
  });
  response.end(raw);
}

function readJsonBody(request) {
  return new Promise((resolvePromise, rejectPromise) => {
    let body = '';
    request.on('data', (chunk) => {
      body += chunk;
      if (body.length > 2 * 1024 * 1024) {
        request.destroy();
        rejectPromise(new Error('Request body too large'));
      }
    });
    request.on('end', () => {
      try {
        resolvePromise(JSON.parse(body || '{}'));
      } catch (error) {
        rejectPromise(error);
      }
    });
    request.on('error', rejectPromise);
  });
}

function describeMovies(movies) {
  return enrichMoviesWithArtists(movies.map((movie) => ({ ...movie, title: movieTitle(movie.relativePath) })));
}

function formatFolder(relativePath) {
  const parts = relativePath.split('/');
  parts.pop();
  return parts.join('/') || 'Root';
}

function parseDuration(value) {
  const duration = Number(value);
  return Number.isFinite(duration) && duration > 0 ? Math.round(duration) : null;
}

async function collectEnglishSubtitleKeys(dir, collection, found) {
  let entries = [];
  try {
    entries = await readdir(dir, { withFileTypes: true });
  } catch {
    return;
  }

  for (const entry of entries) {
    if (entry.name.startsWith('._')) continue;
    const fullPath = join(dir, entry.name);

    if (entry.isDirectory()) {
      await collectEnglishSubtitleKeys(fullPath, collection, found);
    } else if (entry.isFile() && isEnglishSubtitleFile(fullPath)) {
      const key = normalizedSubtitleKey(fullPath);
      if (key) found.add(subtitleCatalogKey(collection, key));
    }
  }
}

async function buildEnglishSubtitleCatalog(scope = '') {
  const keys = new Set();
  let topEntries = [];
  try {
    topEntries = await readdir(LIBRARY_ROOT, { withFileTypes: true });
  } catch {
    return keys;
  }

  for (const top of topEntries) {
    const collection = top.name.toLowerCase();
    if (!top.isDirectory() || !ENGLISH_SUB_COLLECTIONS.has(collection)) continue;
    if (scope && scope.split('/')[0].toLowerCase() !== collection) continue;
    const collectionPath = join(LIBRARY_ROOT, top.name);
    let entries = [];
    try {
      entries = await readdir(collectionPath, { withFileTypes: true });
    } catch {
      continue;
    }

    for (const entry of entries) {
      if (!entry.isDirectory() || !/^sub(?:$|[-_ ])/i.test(entry.name)) continue;
      await collectEnglishSubtitleKeys(join(collectionPath, entry.name), collection, keys);
    }
  }

  return keys;
}

async function refreshEnglishSubtitleStatus(movies) {
  const subtitleKeys = await buildEnglishSubtitleCatalog();

  for (const movie of movies) {
    const collection = movie.relativePath.split('/')[0]?.toLowerCase();
    const finderTags = ENGLISH_SUB_COLLECTIONS.has(collection) ? (await readFinderMetadata(movie.path)).tags : [];
    movie.hasEnglishSub = movieHasEnglishSub({
      relativePath: movie.relativePath,
      finderTags,
      subtitleKeys
    });
  }
}

function shouldSkipDirectory(name) {
  return name.startsWith('.') || IGNORED_DIRS.has(name);
}

function isInsideLibraryRoot(filePath) {
  const root = resolve(LIBRARY_ROOT);
  const resolvedPath = resolve(filePath);
  return resolvedPath === root || resolvedPath.startsWith(`${root}/`);
}

function isAppleDoubleName(name) {
  return name.startsWith('._') && name.length > 2;
}

async function isAppleDoubleFile(filePath) {
  let handle;
  try {
    handle = await open(filePath, 'r');
    const header = Buffer.alloc(APPLEDOUBLE_MAGIC.length);
    const { bytesRead } = await handle.read(header, 0, header.length, 0);
    return bytesRead === APPLEDOUBLE_MAGIC.length && header.equals(APPLEDOUBLE_MAGIC);
  } catch {
    return false;
  } finally {
    await handle?.close();
  }
}

async function walkAppleDoubleSidecars(dir, found = []) {
  let entries = [];
  try {
    entries = await readdir(dir, { withFileTypes: true });
  } catch (error) {
    return found;
  }

  for (const entry of entries) {
    const fullPath = join(dir, entry.name);

    if (entry.isDirectory()) {
      if (!shouldSkipDirectory(entry.name)) {
        await walkAppleDoubleSidecars(fullPath, found);
      }
      continue;
    }

    if (!entry.isFile() || !isAppleDoubleName(entry.name)) continue;

    const stats = await lstat(fullPath);
    if (!stats.isFile() || !isInsideLibraryRoot(fullPath)) continue;
    if (await isAppleDoubleFile(fullPath)) found.push(fullPath);
  }

  return found;
}

async function cleanupAppleDoubleSidecars() {
  const sidecars = await walkAppleDoubleSidecars(LIBRARY_ROOT, []);
  const removed = [];
  const failed = [];

  for (const filePath of sidecars) {
    const name = basename(filePath);
    if (!isAppleDoubleName(name) || !isInsideLibraryRoot(filePath)) continue;

    try {
      const stats = await lstat(filePath);
      if (!stats.isFile() || !(await isAppleDoubleFile(filePath))) continue;
      await rm(filePath);
      removed.push(relative(LIBRARY_ROOT, filePath));
    } catch (error) {
      failed.push({ path: relative(LIBRARY_ROOT, filePath), message: error.message });
    }
  }

  return {
    root: LIBRARY_ROOT,
    removedCount: removed.length,
    removed,
    failed
  };
}

async function walkDirectories(dir, found = []) {
  let entries = [];
  try {
    entries = await readdir(dir, { withFileTypes: true });
  } catch (error) {
    library.errors.push({ path: dir, message: error.message });
    return found;
  }

  for (const entry of entries) {
    if (!entry.isDirectory() || shouldSkipDirectory(entry.name)) continue;

    const fullPath = join(dir, entry.name);
    const relativePath = relative(LIBRARY_ROOT, fullPath);
    if (relativePath) found.push(relativePath);
    await walkDirectories(fullPath, found);
  }

  return found;
}

async function listLibraryDirectories() {
  const directories = await walkDirectories(LIBRARY_ROOT, []);
  return directories.sort((a, b) => a.localeCompare(b));
}

async function walkVideos(dir, found = []) {
  let entries = [];
  try {
    entries = await readdir(dir, { withFileTypes: true });
  } catch (error) {
    library.errors.push({ path: dir, message: error.message });
    return found;
  }

  for (const entry of entries) {
    if (entry.name.startsWith('._')) continue;
    const fullPath = join(dir, entry.name);

    if (entry.isDirectory()) {
      if (!shouldSkipDirectory(entry.name)) {
        await walkVideos(fullPath, found);
      }
      continue;
    }

    if (entry.isFile() && VIDEO_EXTENSIONS.has(extname(entry.name).toLowerCase())) {
      found.push(fullPath);
    }
  }

  return found;
}

async function probeVideo(filePath) {
  const output = await run('ffprobe', [
    '-v',
    'error',
    '-select_streams',
    'v:0',
    '-show_entries',
    'stream=width,height:format=duration:format_tags=description,comment,date,release_date,year,genre',
    '-of',
    'json',
    filePath
  ]);
  const parsed = JSON.parse(output);
  const stream = parsed.streams?.[0] || {};
  return {
    duration: parseDuration(parsed.format?.duration),
    width: stream.width || null,
    height: stream.height || null,
    embeddedDescription: embeddedDescription(parsed.format?.tags),
    releaseDate: readReleaseDate(parsed.format?.tags),
    categories: readCategories(parsed.format?.tags)
  };
}

async function cachedMedia(path) {
  try { return (await stat(path)).isFile(); }
  catch (error) { if (error.code === 'ENOENT') return false; throw error; }
}

async function generateThumb(filePath, id, duration, options) {
  const filename = `${id}-hd-v3.jpg`;
  if (await cachedMedia(join(THUMB_DIR, filename))) return `/thumbs/${filename}`;
  return mediaQueue.enqueue(`thumb:${id}`, () => buildThumb(filePath, id, duration), options);
}

async function generateCover(movie, width, options) {
  const filename = `${movie.id}-cover-${width}-v1.jpg`;
  const path = join(THUMB_DIR, filename);
  if (await cachedMedia(path)) return path;
  return mediaQueue.enqueue(`cover:${movie.id}:${width}`, async () => {
    await mkdir(THUMB_DIR, { recursive: true });
    const strip = join(THUMB_DIR, `${movie.id}-hd-v3.jpg`);
    const hasStrip = await cachedMedia(strip);
    const input = hasStrip ? ['-i', strip] : ['-ss', String(Math.floor((movie.duration || 0) * 0.5)), '-i', movie.path];
    const crop = hasStrip ? 'crop=iw/3:ih:iw/3:0' : "crop=w='trunc(min(iw,ih*16/9)/2)*2':h='trunc(min(ih,iw*9/16)/2)*2'";
    try {
      await run('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', ...input, '-frames:v', '1', '-vf', `${crop},scale=w='min(${width},iw)':h=-2`, '-q:v', '3', `${path}.partial.jpg`]);
      await rename(`${path}.partial.jpg`, path);
    } finally { await rm(`${path}.partial.jpg`, { force: true }); }
    return path;
  }, options);
}

async function generatePosterCover(id, width, options) {
  const path = join(THUMB_DIR, `${id}-poster-${width}.jpg`);
  if (await cachedMedia(path)) return path;
  return mediaQueue.enqueue(`poster:${id}:${width}`, async () => {
    await mkdir(THUMB_DIR, { recursive: true });
    try {
      await run('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', '-i', join(POSTER_DIR, `${id}.jpg`), '-frames:v', '1', '-vf', `scale=w='min(${width},iw)':h=-2`, '-q:v', '3', `${path}.partial.jpg`]);
      await rename(`${path}.partial.jpg`, path);
    } finally { await rm(`${path}.partial.jpg`, { force: true }); }
    return path;
  }, options);
}

async function generateSprite(movie, options) {
  const path = join(SPRITE_DIR, `${movie.id}-v1.jpg`);
  if (await cachedMedia(path)) return path;
  return spriteQueue.enqueue(`sprite:${movie.id}`, async () => {
    await mkdir(SPRITE_DIR, { recursive: true });
    if (await cachedMedia(path)) return path;
    const partial = `${path}.partial.jpg`;
    try {
      await run('ffmpeg', spriteFfmpegArgs(movie.path, movie.duration, partial));
      await rename(partial, path);
    } finally { await rm(partial, { force: true }); }
    return path;
  }, options);
}

async function savePosterFromFrame(movie, seconds) {
  await mkdir(POSTER_DIR, { recursive: true });
  const safeDuration = Number.isFinite(movie.duration) && movie.duration > 0 ? movie.duration : 0;
  const target = Math.max(0, Math.min(seconds, Math.max(0, safeDuration - 0.5)));
  const outPath = join(POSTER_DIR, `${movie.id}.jpg`);
  const partial = `${outPath}.partial.jpg`;
  try {
    await run('ffmpeg', [
      '-hide_banner', '-loglevel', 'error', '-y',
      '-ss', String(target), '-i', movie.path,
      '-frames:v', '1',
      '-vf', "crop=w='trunc(min(iw,ih*16/9)/2)*2':h='trunc(min(ih,iw*9/16)/2)*2',scale=w='min(1280,iw)':h='min(720,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2",
      '-q:v', '2',
      partial
    ]);
    await rename(partial, outPath);
  } finally { await rm(partial, { force: true }); }
  const variants = [outPath, join(THUMB_DIR, `${movie.id}-poster-480.jpg`), join(THUMB_DIR, `${movie.id}-poster-960.jpg`)];
  await Promise.all(variants.slice(1).map((file) => rm(file, { force: true })));
  variants.forEach(evictSmallFileCache);
  posters.invalidate();
  libraryResponseCache = null;
}

async function buildThumb(filePath, id, duration) {
  await mkdir(THUMB_DIR, { recursive: true });
  const outPath = join(THUMB_DIR, `${id}-hd-v3.jpg`);
  if (existsSync(outPath)) return `/thumbs/${id}-hd-v3.jpg`;

  const safeDuration = duration > 0 ? duration : 1;
  const start = Math.floor(safeDuration * 0.12);
  const middle = Math.floor(safeDuration * 0.5);
  const late = Math.floor(safeDuration * 0.78);
  const frames = [start, middle, late].map((time, index) => join(THUMB_DIR, `${id}-hd-v3-${index}.jpg`));

  for (const [index, time] of [start, middle, late].entries()) {
    await run('ffmpeg', [
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-ss',
      String(time),
      '-i',
      filePath,
      '-frames:v',
      '1',
      '-vf',
      "crop=w='trunc(min(iw,ih*16/9)/2)*2':h='trunc(min(ih,iw*9/16)/2)*2',scale=w='min(1280,iw)':h='min(720,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2",
      '-q:v',
      '3',
      frames[index]
    ]);
  }

  await run('ffmpeg', [
    '-hide_banner',
    '-loglevel',
    'error',
    '-y',
    '-i',
    frames[0],
    '-i',
    frames[1],
    '-i',
    frames[2],
    '-filter_complex',
    '[0:v][1:v][2:v]hstack=inputs=3',
    '-q:v',
    '3',
    `${outPath}.partial.jpg`
  ]);

  await rename(`${outPath}.partial.jpg`, outPath);
  await Promise.all(frames.map((frame) => rm(frame, { force: true })));

  return `/thumbs/${id}-hd-v3.jpg`;
}

const mediaQueue = new MediaQueue();
const previewQueue = new MediaQueue();
const spriteQueue = new MediaQueue();

async function generatePreview(filePath, id, duration, moment, options) {
  const filename = moment === undefined ? `${id}-hd-v3.mp4` : `${id}-moment-${moment}-hd-v3.mp4`;
  if (await cachedMedia(join(PREVIEW_DIR, filename))) return `/previews/${filename}`;
  return previewQueue.enqueue(`preview:${id}:${moment ?? 'legacy'}`, () => buildPreview(filePath, id, duration, moment), options);
}

async function buildPreview(filePath, id, duration, moment) {
  await mkdir(PREVIEW_DIR, { recursive: true });
  // Version the cache so older low-resolution clips are regenerated on demand.
  const filename = moment === undefined ? `${id}-hd-v3.mp4` : `${id}-moment-${moment}-hd-v3.mp4`;
  const outPath = join(PREVIEW_DIR, filename);
  if (existsSync(outPath)) return `/previews/${filename}`;

  const tempPath = join(PREVIEW_DIR, `${filename}.partial.mp4`);
  const safeDuration = duration && duration > PREVIEW_DURATION_SECONDS + 4 ? duration : null;
  const latestStart = safeDuration ? Math.max(0, safeDuration - PREVIEW_DURATION_SECONDS - 1) : 0;
  const start = moment === undefined ? (safeDuration ? Math.min(Math.max(2, Math.floor(safeDuration * 0.22)), latestStart) : 0) : previewStart(duration, moment, PREVIEW_DURATION_SECONDS);

  try {
    await run('ffmpeg', [
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-ss',
      String(start),
      '-i',
      filePath,
      '-t',
      String(PREVIEW_DURATION_SECONDS),
      '-map',
      '0:v:0',
      '-map',
      '0:a:0?',
      '-c:a',
      'aac',
      '-b:a',
      '96k',
      '-ac',
      '2',
      '-vf',
      "scale=w='min(1280,iw)':h='min(720,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,fps=24,format=yuv420p",
      '-c:v',
      'libx264',
      '-preset',
      'veryfast',
      '-crf',
      '23',
      '-movflags',
      '+faststart',
      tempPath
    ]);
    await rename(tempPath, outPath);
  } catch (error) {
    await rm(tempPath, { force: true });
    throw error;
  }

  return `/previews/${filename}`;
}

let preparedLibrary = null;

async function prepareMedia(posterIds) {
  const { movies } = library;
  if (!PREPARE_MEDIA || library.scanning || (preparedLibrary?.movies === movies && preparedLibrary.posterIds === posterIds)) return;
  const current = preparedLibrary = { movies, posterIds };
  const background = { priority: -1 };
  const steps = [
    (movie) => (posterIds.has(movie.id) ? generatePosterCover(movie.id, 960, background) : generateCover(movie, 960, background)),
    (movie) => generatePreview(movie.path, movie.id, movie.duration, 0, background),
    (movie) => generateSprite(movie, background)
  ];
  for (const step of steps) {
    for (const movie of movies) {
      while (drivePower.active) await delay(1000);
      if (preparedLibrary !== current || library.movies !== movies) return;
      try {
        await step(movie);
      } catch (error) {
        if (!existsSync(CACHE_DIR)) {
          preparedLibrary = null;
          return;
        }
        console.error(`Could not prepare ${movie.relativePath}: ${error.message}`);
      }
    }
  }
}

async function loadCachedIndex() {
  try {
    const text = await readFile(INDEX_PATH, 'utf8');
    library = JSON.parse(text);
    library.directories = Array.isArray(library.directories) ? library.directories : await listLibraryDirectories();
    library.movies = Array.isArray(library.movies) ? describeMovies(library.movies) : [];
    if (library.movies.some((movie) => movie.hasEnglishSub === undefined)) await refreshEnglishSubtitleStatus(library.movies);
    reindexMovies(library.movies);
  } catch {
    library = {
      root: LIBRARY_ROOT,
      generatedAt: null,
      scanning: false,
      movies: [],
      directories: await listLibraryDirectories(),
      errors: []
    };
    reindexMovies(library.movies);
  }
}

function pathWithin(path, scope) {
  return !scope || path === scope || path.startsWith(`${scope}/`);
}

async function scanLibrary(scope = '') {
  if (library.scanning || deletingMovie) return library;

  const scanRoot = resolve(LIBRARY_ROOT, scope);
  library.scanning = true;
  libraryResponseCache = null;
  try {
    await readdir(scanRoot);
  } catch (error) {
    library.scanning = false;
    libraryResponseCache = null;
    throw error;
  }
  const previous = new Map(library.movies.map((movie) => [movie.path, movie]));
  const previousById = new Map(library.movies.map((movie) => [movie.id, movie]));
  const retained = library.movies.filter((movie) => !pathWithin(movie.relativePath, scope));
  const previousDirectories = library.directories || [];
  library.generatedAt = new Date().toISOString();
  library.movies = retained;
  library.errors = [];
  reindexMovies(library.movies);

  await mkdir(THUMB_DIR, { recursive: true });
  const [paths, scannedDirectories] = await Promise.all([
    walkVideos(scanRoot),
    walkDirectories(scanRoot)
  ]);
  const directories = previousDirectories.filter((directory) => !pathWithin(directory, scope));
  if (scope) directories.push(scope);
  directories.push(...scannedDirectories);
  const subtitleKeys = await buildEnglishSubtitleCatalog(scope);
  const movies = [...retained];
  const ids = new Set(retained.map((movie) => movie.id));

  for (const filePath of paths) {
    try {
      const stats = await stat(filePath);
      const relativePath = relative(LIBRARY_ROOT, filePath);
      const known = previous.get(filePath);
      const content = known?.size === stats.size && known.modified === stats.mtimeMs ? known.id.slice(0, 40) : await contentId(filePath);
      let id = content;
      if (ids.has(content)) {
        const holder = movies.findIndex((movie) => movie.id === content);
        if (holder >= 0 && !existsSync(movies[holder].path)) movies.splice(holder, 1);
        else id = `${content}-${createHash('sha1').update(relativePath).digest('hex').slice(0, 8)}`;
      }
      ids.add(id);
      const cached = known?.id === id ? known : previousById.get(id);
      const collection = relativePath.split('/')[0]?.toLowerCase();
      const { comment: finderComment, tags } = await readFinderMetadata(filePath);
      const finderTags = ENGLISH_SUB_COLLECTIONS.has(collection) ? tags : [];
      const hasEnglishSub = movieHasEnglishSub({ relativePath, finderTags, subtitleKeys });

      const unchanged = cached?.id === id;
      let probe = { duration: null, width: null, height: null };
      let failed = null;

      // Reuse embedded metadata only while the file is unchanged. Older indexes
      // are probed once; a successful empty result is cached too.
      if (!unchanged || !cached.thumbnail || !Object.hasOwn(cached, 'categories') || !Object.hasOwn(cached, 'releaseDate') || (!finderComment && !Object.hasOwn(cached, 'embeddedDescription'))) {
        try {
          probe = await probeVideo(filePath);
        } catch (error) {
          failed = `Probe failed: ${error.message}`;
        }
      }
      const embedded = Object.hasOwn(probe, 'embeddedDescription')
        ? probe.embeddedDescription
        : unchanged ? cached.embeddedDescription : undefined;
      const releaseDate = Object.hasOwn(probe, 'releaseDate')
        ? probe.releaseDate
        : unchanged ? cached.releaseDate : undefined;
      const description = finderComment || embedded || null;
      const categories = probe.categories ?? (unchanged ? cached.categories : undefined);

      if (unchanged && cached.thumbnail) {
        movies.push({
          ...cached,
          path: filePath,
          relativePath,
          folder: formatFolder(relativePath),
          topFolder: relativePath.split('/')[0] || 'Root',
          size: stats.size,
          modified: stats.mtimeMs,
          preview: existsSync(join(PREVIEW_DIR, `${id}.mp4`)) ? `/previews/${id}.mp4` : null,
          embeddedDescription: embedded,
          description,
          releaseDate,
          categories,
          hasEnglishSub
        });
        if (movies.length % 8 === 0) {
          library.movies = [...movies];
          reindexMovies(library.movies);
        }
        continue;
      }

      let thumbnail = null;

      try {
        thumbnail = await generateThumb(filePath, id, probe.duration);
      } catch (error) {
        failed = failed || `Thumbnail failed: ${error.message}`;
      }

      movies.push({
        id,
        path: filePath,
        relativePath,
        title: movieTitle(relativePath),
        folder: formatFolder(relativePath),
        topFolder: relativePath.split('/')[0] || 'Root',
        extension: extname(filePath).slice(1).toUpperCase(),
        size: stats.size,
        modified: stats.mtimeMs,
        description,
        releaseDate,
        categories,
        embeddedDescription: embedded,
        hasEnglishSub,
        duration: probe.duration,
        width: probe.width,
        height: probe.height,
        thumbnail,
        preview: existsSync(join(PREVIEW_DIR, `${id}.mp4`)) ? `/previews/${id}.mp4` : null,
        failed
      });
      if (movies.length % 4 === 0) {
        library.movies = [...movies];
        reindexMovies(library.movies);
      }
    } catch (error) {
      library.errors.push({ path: filePath, message: error.message });
    }
  }

  // An unreadable subtree is not evidence that its cached files were deleted.
  const indexedPaths = new Set(movies.map((movie) => movie.path));
  for (const movie of previous.values()) {
    if (!indexedPaths.has(movie.path) && library.errors.some((error) => pathWithin(movie.path, error.path))) {
      movies.push(movie);
    }
  }
  for (const directory of previousDirectories) {
    if (library.errors.some((error) => pathWithin(join(LIBRARY_ROOT, directory), error.path))) directories.push(directory);
  }
  movies.sort((a, b) => a.relativePath.localeCompare(b.relativePath));
  library = {
    root: LIBRARY_ROOT,
    generatedAt: new Date().toISOString(),
    scanning: false,
    movies: describeMovies(movies),
    directories: [...new Set(directories)].sort((a, b) => a.localeCompare(b)),
    errors: library.errors
  };
  reindexMovies(library.movies);

  await writeFile(INDEX_PATH, JSON.stringify(library, null, 2));
  return library;
}

async function serveStatic(request, response) {
  const url = new URL(request.url, `http://${request.headers.host}`);
  const requestPath = url.pathname === '/' ? '/index.html' : decodeURIComponent(url.pathname);

  if (requestPath.startsWith('/thumbs/')) {
    let thumbPath = resolve(THUMB_DIR, requestPath.replace('/thumbs/', ''));
    const quality = url.searchParams.get('quality');
    if (quality === 'hd' || quality === 'cover') {
      const movie = moviesByThumbnail.get(requestPath);
      if (movie) {
        try {
          const controller = new AbortController();
          response.once('close', () => controller.abort());
          if (quality === 'cover') {
            const width = url.searchParams.get('width') === '960' ? 960 : 480;
            thumbPath = await generateCover(movie, width, { signal: controller.signal });
          } else {
            const upgraded = await generateThumb(movie.path, movie.id, movie.duration, { priority: 1, signal: controller.signal });
            thumbPath = join(THUMB_DIR, basename(upgraded));
          }
          if (response.destroyed) return;
        } catch {
          if (response.destroyed) return;
          response.writeHead(503, { 'cache-control': 'no-store' });
          response.end('Thumbnail generation failed');
          return;
        }
      }
    }
    if (!thumbPath.startsWith(resolve(THUMB_DIR)) || !existsSync(thumbPath)) {
      response.writeHead(404);
      response.end('Not found');
      return;
    }

    await sendSmallFile(response, thumbPath, 'image/jpeg', 'public, max-age=31536000');
    return;
  }

  if (requestPath.startsWith('/sprites/')) {
    const id = requestPath.slice('/sprites/'.length).replace(/\.jpg$/, '');
    if (!/^[\w-]+$/.test(id)) {
      response.writeHead(404);
      response.end('Not found');
      return;
    }
    let spritePath = join(SPRITE_DIR, `${id}-v1.jpg`);
    if (!existsSync(spritePath)) {
      const movie = moviesById.get(id);
      if (!movie) {
        response.writeHead(404);
        response.end('Not found');
        return;
      }
      await drivePower.hold(response);
      try {
        const controller = new AbortController();
        response.once('close', () => controller.abort());
        spritePath = await generateSprite(movie, { priority: 1, signal: controller.signal });
        if (response.destroyed) return;
      } catch {
        if (response.destroyed) return;
        response.writeHead(503, { 'cache-control': 'no-store' });
        response.end('Storyboard generation failed');
        return;
      }
    }
    await sendSmallFile(response, spritePath, 'image/jpeg', 'public, max-age=31536000');
    return;
  }

  if (requestPath.startsWith('/posters/')) {
    const id = requestPath.slice('/posters/'.length).replace(/\.jpg$/, '');
    let posterPath = join(POSTER_DIR, `${id}.jpg`);
    if (!/^[\w-]+$/.test(id) || !existsSync(posterPath)) {
      response.writeHead(404);
      response.end('Not found');
      return;
    }
    if (url.searchParams.get('quality') === 'cover') {
      try {
        const controller = new AbortController();
        response.once('close', () => controller.abort());
        posterPath = await generatePosterCover(id, url.searchParams.get('width') === '960' ? 960 : 480, { signal: controller.signal });
        if (response.destroyed) return;
      } catch {
        if (response.destroyed) return;
        response.writeHead(503, { 'cache-control': 'no-store' });
        response.end('Cover generation failed');
        return;
      }
    }
    await sendSmallFile(response, posterPath, 'image/jpeg', 'public, max-age=31536000');
    return;
  }

  if (requestPath.startsWith('/artists/')) {
    const photoPath = resolve(ARTIST_DIR, requestPath.replace('/artists/', ''));
    if (!photoPath.startsWith(`${resolve(ARTIST_DIR)}/`) || !photoPath.endsWith('.jpg') || !existsSync(photoPath)) {
      response.writeHead(404);
      response.end('Not found');
      return;
    }
    await sendSmallFile(response, photoPath, 'image/jpeg', 'public, max-age=31536000');
    return;
  }

  if (requestPath.startsWith('/previews/')) {
    const previewPath = resolve(PREVIEW_DIR, requestPath.replace('/previews/', ''));
    if (!previewPath.startsWith(resolve(PREVIEW_DIR)) || !existsSync(previewPath)) {
      response.writeHead(404);
      response.end('Not found');
      return;
    }

    await streamFile(request, response, previewPath, { contentType: 'video/mp4', cacheControl: 'public, max-age=31536000' });
    return;
  }

  const filePath = resolve(PUBLIC_DIR, `.${requestPath}`);
  if (!filePath.startsWith(resolve(PUBLIC_DIR)) || !existsSync(filePath)) {
    response.writeHead(404);
    response.end('Not found');
    return;
  }

  const types = {
    '.html': 'text/html; charset=utf-8',
    '.css': 'text/css; charset=utf-8',
    '.js': 'text/javascript; charset=utf-8',
    '.webmanifest': 'application/manifest+json',
    '.svg': 'image/svg+xml'
  };
  response.writeHead(200, { 'content-type': types[extname(filePath)] || 'application/octet-stream', 'cache-control': 'no-cache' });
  createReadStream(filePath).pipe(response);
}

function warmMoviePlayback(movie) {
  if (!movie) return;
  if (['.mp4', '.m4v', '.mov'].includes(extname(movie.path).toLowerCase())) {
    Promise.all([realpath(movie.path), realpath(LIBRARY_ROOT)])
      .then(async ([path, root]) => {
        if (!path.startsWith(root + '/')) return;
        const info = await stat(path);
        if (info.isFile() && info.size > 0) await Promise.all([mp4Faststart.get(path, info), mp4Faststart.get(path, info, { compact: true })]);
      })
      .catch(() => {});
  }
  playbackSubtitles.tracks(movie).catch(() => {});
}

async function handleApi(request, response) {
  const url = new URL(request.url, `http://${request.headers.host}`);

  if (url.pathname === '/api/library' || /^\/api\/(playback|subtitles|preview|rescan|delete|metadata|posters)(?:\/|$)/.test(url.pathname)) {
    await drivePower.hold(response);
  }

  if (url.pathname === '/api/profile/events' && request.method === 'GET') {
    response.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-store', 'x-accel-buffering': 'no' });
    const send = value => {
      if (response.writableLength > 2 * 1024 * 1024) response.destroy();
      else if (!response.destroyed) response.write(`data: ${JSON.stringify(value)}\n\n`);
    };
    send({ type: 'snapshot', ...profile.state });
    profile.on('change', send);
    // Keep the private proxy connection alive without reading the movie drive.
    const heartbeat = setInterval(() => { if (!response.write(': keepalive\n\n')) response.destroy(); }, 30_000);
    response.once('close', () => { clearInterval(heartbeat); profile.off('change', send); });
    return;
  }
  if (url.pathname === '/api/profile' && request.method === 'GET') {
    sendJson(response, 200, profile.state, request); return;
  }
  if (url.pathname === '/api/profile/import' && request.method === 'POST') {
    try {
      const { data, overwrite = false } = await readJsonBody(request);
      sendJson(response, 200, await profile.import(data, overwrite === true));
    } catch (error) { sendJson(response, 400, { error: error.message }); }
    return;
  }
  const profileItem = /^\/api\/profile\/(marks|positions|artistMarks|playlists)\/([^/]+)$/.exec(url.pathname);
  if (profileItem && (request.method === 'POST' || (profileItem[1] === 'playlists' && request.method === 'DELETE'))) {
    try {
      const id = decodeURIComponent(profileItem[2]);
      const previous = profile.state.positions[id]?.seconds;
      const body = request.method === 'DELETE' ? null : await readJsonBody(request);
      await profile.change(profileItem[1], id, body);
      // Advancing playback protects even a fully buffered movie. Repeated paused
      // positions (including older Mac clients) must not keep the motor running.
      if (profileItem[1] === 'positions' && profile.state.positions[id]?.seconds !== previous) await drivePower.touch();
      sendJson(response, 200, { ok: true });
    } catch (error) { sendJson(response, 400, { error: error.message }); }
    return;
  }

  const metadataRoute = /^\/api\/metadata\/([^/]+)$/.exec(url.pathname);
  if (metadataRoute && request.method === 'POST') {
    const id = decodeURIComponent(metadataRoute[1]);
    if (!moviesById.has(id)) { sendJson(response, 404, { error: 'Movie not found' }); return; }
    try {
      await catalogMetadata.updateMovie(id, await readJsonBody(request));
      libraryResponseCache = null;
      sendJson(response, 200, { ok: true });
    } catch (error) { sendJson(response, 400, { error: error.message }); }
    return;
  }

  const posterRoute = /^\/api\/posters\/([^/]+)$/.exec(url.pathname);
  if (posterRoute && (request.method === 'POST' || request.method === 'DELETE')) {
    const id = decodeURIComponent(posterRoute[1]);
    const movie = moviesById.get(id);
    if (!movie) { sendJson(response, 404, { error: 'Movie not found' }); return; }
    try {
      if (request.method === 'DELETE') {
        const variants = [join(POSTER_DIR, `${id}.jpg`), join(THUMB_DIR, `${id}-poster-480.jpg`), join(THUMB_DIR, `${id}-poster-960.jpg`)];
        await Promise.all(variants.map((file) => rm(file, { force: true })));
        variants.forEach(evictSmallFileCache);
        posters.invalidate();
        libraryResponseCache = null;
        sendJson(response, 200, { ok: true });
      } else {
        const { seconds } = await readJsonBody(request);
        if (typeof seconds !== 'number' || !Number.isFinite(seconds) || seconds < 0) {
          sendJson(response, 400, { error: 'Choose a valid timestamp.' });
          return;
        }
        await savePosterFromFrame(movie, seconds);
        sendJson(response, 200, { ok: true, thumbnail: `/posters/${id}.jpg` });
      }
    } catch (error) { sendJson(response, 400, { error: error.message }); }
    return;
  }

  const playbackRoute = /^\/api\/playback\/([^/]+)(?:\/(index\.m3u8|\d+\.ts|subtitles\/[^/]+\.vtt))?$/.exec(url.pathname);
  if (playbackRoute && ['GET', 'HEAD'].includes(request.method)) {
    const movie = moviesById.get(decodeURIComponent(playbackRoute[1]));
    if (!movie) { sendJson(response, 404, { error: 'Movie not found' }); return; }
    const controller = new AbortController();
    response.once('close', () => controller.abort());
    try {
      const asset = playbackRoute[2], audio = url.searchParams.get('audio');
      if (!asset) { sendJson(response, 200, await browserPlayback.descriptor(movie, audio)); return; }
      let data, contentType;
      if (asset === 'index.m3u8') {
        const info = await browserPlayback.inspect(movie), track = browserPlayback.audio(info, audio);
        data = Buffer.from(vodPlaylist(info.duration, index => `${index}.ts${track === null ? '' : `?audio=${track}`}`));
        contentType = 'application/vnd.apple.mpegurl';
      } else if (asset.startsWith('subtitles/')) {
        data = await browserPlayback.subtitle(movie, asset.slice(10, -4), controller.signal);
        contentType = 'text/vtt; charset=utf-8';
      } else {
        data = await browserPlayback.segment(movie, Number(asset.slice(0, -3)), audio, controller.signal);
        contentType = 'video/mp2t';
      }
      if (response.destroyed) return;
      response.writeHead(200, { 'content-type': contentType, 'content-length': data.length, 'cache-control': 'private, no-store' });
      response.end(request.method === 'HEAD' ? undefined : data);
    } catch (error) { if (!response.destroyed) sendJson(response, 400, { error: error.message }); }
    return;
  }

  if (url.pathname.startsWith('/api/subtitles/') && ['GET', 'HEAD'].includes(request.method)) {
    try {
      if (url.pathname.startsWith('/api/subtitles/file/')) {
        const path = await playbackSubtitles.file(url.pathname.slice('/api/subtitles/file/'.length));
        await streamFile(request, response, path);
      } else {
        const movie = moviesById.get(url.pathname.slice('/api/subtitles/'.length));
        if (!movie) throw new Error('Movie not found');
        sendJson(response, 200, { tracks: await playbackSubtitles.tracks(movie) }, request);
      }
    } catch (error) {
      if (!response.headersSent) sendJson(response, 404, { error: error.message });
      else response.destroy(error);
    }
    return;
  }

  if (url.pathname.startsWith('/api/stream/') && ['GET', 'HEAD'].includes(request.method)) {
    const movie = moviesById.get(url.pathname.slice('/api/stream/'.length));
    if (!movie) { sendJson(response, 404, { error: 'Movie not found' }); return; }
    try {
      const path = await realpath(movie.path);
      const root = await realpath(LIBRARY_ROOT);
      if (!path.startsWith(root + '/')) throw new Error('Video is outside the library');
      const isMp4 = ['.mp4', '.m4v', '.mov'].includes(extname(path).toLowerCase());
      await streamFile(request, response, path, { contentType: isMp4 ? 'video/mp4' : 'application/octet-stream', faststart: isMp4, compact: url.searchParams.get('index') === 'compact' });
    } catch (error) {
      if (!response.headersSent) sendJson(response, 404, { error: error.message });
      else response.destroy(error);
    }
    return;
  }

  if (url.pathname === '/api/library/status' && request.method === 'GET') {
    sendJson(response, 200, { scanning: library.scanning, generatedAt: library.generatedAt });
    return;
  }

  if (url.pathname === '/api/storage' && request.method === 'GET') {
    try {
      const { bavail, blocks, bsize } = await statfs(LIBRARY_ROOT);
      sendJson(response, 200, { free: bavail * bsize, total: blocks * bsize });
    } catch (error) {
      sendJson(response, 503, { error: error.message });
    }
    return;
  }

  if (url.pathname === '/api/library' && request.method === 'GET') {
    await drivePower.connect();
    const [metadata, photos, posterIds] = await Promise.all([catalogMetadata.current(), artistPhotos.current(), posters.current()]);
    const cached = getCachedLibrary(metadata, photos, posterIds);
    prepareMedia(posterIds);
    if (acceptsGzip(request)) {
      response.writeHead(200, {
        'content-type': 'application/json; charset=utf-8',
        'content-encoding': 'gzip',
        'content-length': cached.gz.length,
        vary: 'Accept-Encoding',
        'cache-control': 'no-store'
      });
      response.end(cached.gz);
    } else {
      response.writeHead(200, {
        'content-type': 'application/json; charset=utf-8',
        'content-length': cached.raw.length,
        'cache-control': 'no-store'
      });
      response.end(cached.raw);
    }
    return;
  }

  if (url.pathname === '/api/rescan' && request.method === 'POST') {
    try {
      const { folder = '' } = await readJsonBody(request);
      if (typeof folder !== 'string' || !isInsideLibraryRoot(resolve(LIBRARY_ROOT, folder))) {
        sendJson(response, 400, { error: 'Choose a folder within the library.' });
        return;
      }
      let scanRoot = resolve(LIBRARY_ROOT, folder);
      while (scanRoot !== resolve(LIBRARY_ROOT) && !(await stat(scanRoot).then((stats) => stats.isDirectory(), () => false))) scanRoot = dirname(scanRoot);
      if (scanRoot === resolve(LIBRARY_ROOT)) scanRoot = resolve(LIBRARY_ROOT, folder);
      await readdir(scanRoot);
      if (library.scanning || deletingMovie) {
        sendJson(response, 409, { error: 'A scan is already running.' });
        return;
      }
      playbackSubtitles.clear();
      scanLibrary(relative(LIBRARY_ROOT, scanRoot)).catch((error) => {
        library.scanning = false;
        library.errors.push({ path: scanRoot, message: error.message });
      });
      sendJson(response, 202, { scanning: true });
    } catch (error) {
      sendJson(response, 400, { error: error.message });
    }
    return;
  }

  if (url.pathname === '/api/sidecars/cleanup' && request.method === 'POST') {
    try {
      const { confirm } = await readJsonBody(request);
      if (confirm !== SIDECAR_CLEANUP_CONFIRMATION) {
        sendJson(response, 400, { error: 'Cleanup confirmation is required' });
        return;
      }

      sendJson(response, 200, await cleanupAppleDoubleSidecars());
    } catch (error) {
      sendJson(response, 400, { error: error.message });
    }
    return;
  }

  if (url.pathname === '/api/movie' && request.method === 'DELETE') {
    let locked = false;
    try {
      const { id, confirm } = await readJsonBody(request);
      if (confirm !== 'delete-from-disk') {
        sendJson(response, 400, { error: 'Permanent deletion confirmation is required.' });
        return;
      }
      if (library.scanning || deletingMovie) {
        sendJson(response, 409, { error: 'Wait for the current scan or deletion to finish.' });
        return;
      }
      const movie = moviesById.get(id);
      if (!movie) {
        sendJson(response, 404, { error: 'Movie not found.' });
        return;
      }
      // Serialize deletion with scans so a scan cannot restore a deleted entry.
      deletingMovie = locked = true;
      const root = await realpath(LIBRARY_ROOT);
      const path = await realpath(movie.path);
      const withinRoot = relative(root, path);
      const stats = await lstat(movie.path);
      if (!withinRoot || withinRoot === '..' || withinRoot.startsWith('../') || !stats.isFile()) {
        throw new Error('Only video files within the library can be deleted.');
      }
      if (await contentId(movie.path) !== movie.id.slice(0, 40)) {
        throw new Error('The video has changed. Rescan before deleting it.');
      }
      await unlink(movie.path);
      library.movies = library.movies.filter((item) => item.id !== id);
      library.generatedAt = new Date().toISOString();
      reindexMovies(library.movies);
      try {
        await writeFile(INDEX_PATH, JSON.stringify(library, null, 2));
      } catch (error) {
        sendJson(response, 200, { deleted: true, warning: `Video deleted, but the index could not be saved: ${error.message}` });
        return;
      }
      sendJson(response, 200, { deleted: true });
    } catch (error) {
      sendJson(response, 400, { error: error.message });
    } finally {
      if (locked) deletingMovie = false;
    }
    return;
  }

  if (url.pathname === '/api/preview' && request.method === 'POST') {
    try {
      const { id, moment } = await readJsonBody(request);
      if (moment !== undefined) previewStart(0, moment);
      const movie = moviesById.get(id);
      if (!movie) {
        sendJson(response, 404, { error: 'Movie not found' });
        return;
      }

      warmMoviePlayback(movie);
      const controller = new AbortController();
      response.once('close', () => controller.abort());
      const preview = await generatePreview(movie.path, movie.id, movie.duration, moment, { signal: controller.signal });
      if (response.destroyed) return;
      if (moment === undefined) {
        movie.preview = preview;
        libraryResponseCache = null;
        await writeFile(INDEX_PATH, JSON.stringify(library, null, 2));
      }
      sendJson(response, 200, { preview });
    } catch (error) {
      if (response.destroyed) return;
      sendJson(response, 400, { error: error.message });
    }
    return;
  }

  if (url.pathname === '/api/open' && request.method === 'POST') {
    try {
      const { id } = await readJsonBody(request);
      const movie = moviesById.get(id);
      if (!movie) {
        sendJson(response, 404, { error: 'Movie not found' });
        return;
      }

      if (REMOTE_PLAYBACK) {
        sendJson(response, 200, { ok: true, stream: `/api/stream/${movie.id}` });
        return;
      }
      const opener = spawn('open', ['-a', 'IINA', movie.path], { detached: true, stdio: 'ignore' });
      opener.unref();
      sendJson(response, 200, { ok: true });
    } catch (error) {
      sendJson(response, 400, { error: error.message });
    }
    return;
  }

  sendJson(response, 404, { error: 'Not found' });
}

// Require the library to be present; never create a substitute mount directory.
await drivePower.start();
await profile.load();
await stat(LIBRARY_ROOT);
await mkdir(CACHE_DIR, { recursive: true });
await loadCachedIndex();
if (!library.generatedAt) {
  scanLibrary().catch((error) => {
    library.scanning = false;
    library.errors.push({ path: LIBRARY_ROOT, message: error.message });
  });
}

const handleRequest = (request, response) => {
  const pending = request.url?.startsWith('/api/') ? handleApi(request, response) : serveStatic(request, response);
  pending.catch(error => {
    if (response.destroyed) return;
    if (response.headersSent) response.destroy(error);
    else sendJson(response, 500, { error: 'The library could not complete this request.' });
  });
};

const listening = (server) => () => {
  const address = server.address();
  const host = typeof address === 'object' && address?.address ? address.address : HOST;
  const port = typeof address === 'object' && address?.port ? address.port : PORT;
  console.log(`Better Watch: http://${host}:${port}`);
  console.log(`Library root: ${LIBRARY_ROOT}`);
};
// systemd owns the listener so mobile access can start the library independently
// of the Mac launcher, including after an older Mac build stops the service.
const createHttpServer = () => {
  const server = http.createServer(handleRequest);
  server.keepAliveTimeout = 60_000;
  server.headersTimeout = 65_000;
  server.requestTimeout = 0;
  server.on('connection', (socket) => socket.setNoDelay(true));
  return server;
};

const listenFds = process.env.LISTEN_PID === String(process.pid) ? Number(process.env.LISTEN_FDS || 0) : 0;
if (listenFds >= 1) {
  for (let i = 0; i < listenFds; i++) {
    const server = createHttpServer();
    server.listen({ fd: 3 + i }, listening(server));
  }
} else {
  const server = createHttpServer();
  server.listen(PORT, HOST, listening(server));
}
