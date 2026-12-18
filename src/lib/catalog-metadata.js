import { mkdir, readFile, rename, stat, writeFile } from 'node:fs/promises';
import { dirname } from 'node:path';
import { readReleaseDate } from './release-date.js';

const strings = (value) => Array.isArray(value) && value.every((item) => typeof item === 'string' && item.trim());
const EDITABLE_KEYS = new Set(['title', 'description', 'artists', 'categories', 'releaseDate', 'studio', 'series', 'part', 'folder']);

function entry(value) {
  if (!value || typeof value !== 'object') return null;
  const result = {};
  if (typeof value.title === 'string' && value.title.trim()) result.title = value.title.trim();
  if (typeof value.description === 'string' && value.description.trim()) result.description = value.description.trim();
  if (strings(value.artists)) result.artists = value.artists.map((item) => item.trim());
  if (strings(value.categories)) result.categories = value.categories.map((item) => item.trim());
  const releaseDate = typeof value.releaseDate === 'string' ? readReleaseDate({ release_date: value.releaseDate }) : null;
  if (releaseDate) result.releaseDate = releaseDate;
  if (typeof value.studio === 'string' && value.studio.trim()) result.studio = value.studio.trim();
  if (typeof value.series === 'string') result.series = value.series.trim();
  if (Number.isInteger(value.part) && value.part > 0) result.part = value.part;
  if (typeof value.folder === 'string' && value.folder.trim()) result.folder = value.folder.trim().replace(/\/+$/, '');
  return Object.keys(result).length ? result : null;
}

const EMPTY = { movies: new Map(), folders: {} };

export class CatalogMetadata {
  constructor(path) {
    this.path = path;
    this.version = null;
    this.data = EMPTY;
    this.pending = Promise.resolve();
  }

  async current() {
    let version = null;
    try {
      const stats = await stat(this.path);
      version = `${stats.mtimeMs}:${stats.size}`;
    } catch (error) {
      if (error.code !== 'ENOENT') throw error;
    }
    if (version === this.version) return this.data;
    let raw = {};
    if (version) {
      try {
        raw = JSON.parse(await readFile(this.path, 'utf8'));
      } catch (error) {
        console.error(`Ignoring unreadable catalog metadata: ${error.message}`);
        this.version = version;
        return this.data;
      }
    }
    const movies = new Map();
    for (const [id, value] of Object.entries(raw.movies ?? {})) {
      const parsed = entry(value);
      if (parsed) movies.set(id, parsed);
    }
    const folders = Object.fromEntries(Object.entries(raw.folders ?? {}).filter(([, title]) => typeof title === 'string' && title.trim()));
    this.version = version;
    this.data = { movies, folders };
    return this.data;
  }

  updateMovie(id, patch) {
    if (typeof id !== 'string' || !id.trim()) throw new Error('Invalid movie ID');
    if (!patch || typeof patch !== 'object' || Array.isArray(patch)) throw new Error('Invalid metadata update');
    const job = this.pending.then(async () => {
      let raw = {};
      try {
        raw = JSON.parse(await readFile(this.path, 'utf8'));
      } catch (error) {
        if (error.code !== 'ENOENT') throw error;
      }
      const rawMovies = raw.movies && typeof raw.movies === 'object' ? { ...raw.movies } : {};
      const next = rawMovies[id] && typeof rawMovies[id] === 'object' ? { ...rawMovies[id] } : {};
      for (const [key, value] of Object.entries(patch)) {
        if (!EDITABLE_KEYS.has(key)) continue;
        if (value === null) {
          delete next[key];
          continue;
        }
        if (key === 'artists' || key === 'categories') {
          if (!Array.isArray(value)) throw new Error(`Invalid ${key}`);
          const cleaned = [...new Set(value.map((item) => (typeof item === 'string' ? item.trim() : '')).filter(Boolean))];
          if (cleaned.length) next[key] = cleaned;
          else delete next[key];
        } else if (key === 'part') {
          if (value === '' || value === 0) delete next.part;
          else if (Number.isInteger(value) && value > 0) next.part = value;
          else throw new Error('Invalid part number');
        } else if (key === 'series') {
          if (typeof value !== 'string') throw new Error('Invalid series');
          next.series = value.trim();
        } else if (key === 'releaseDate') {
          if (typeof value !== 'string') throw new Error('Invalid release date');
          const trimmed = value.trim();
          if (!trimmed) delete next.releaseDate;
          else {
            const parsedDate = readReleaseDate({ release_date: trimmed });
            if (!parsedDate) throw new Error('Use YYYY-MM-DD for release date');
            next.releaseDate = parsedDate;
          }
        } else {
          if (typeof value !== 'string') throw new Error(`Invalid ${key}`);
          const trimmed = value.trim();
          if (trimmed) next[key] = key === 'folder' ? trimmed.replace(/\/+$/, '') : trimmed;
          else delete next[key];
        }
      }
      const validated = entry(next);
      if (validated) rawMovies[id] = validated;
      else delete rawMovies[id];
      const output = { ...raw, movies: rawMovies };
      await mkdir(dirname(this.path), { recursive: true });
      await writeFile(this.path + '.tmp', JSON.stringify(output, null, 2));
      await rename(this.path + '.tmp', this.path);
      this.version = null;
      return this.current();
    });
    this.pending = job.catch(() => {});
    return job;
  }
}

export function applyMetadata(movies, entries) {
  if (!entries.size) return movies;
  return movies.map((movie) => {
    const override = entries.get(movie.id);
    if (!override) return movie;
    const { folder, ...rest } = override;
    return { ...movie, ...rest, ...(folder?.startsWith(`${movie.folder}/`) ? { folder } : {}) };
  });
}
