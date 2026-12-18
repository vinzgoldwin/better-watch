import { readFile, stat } from 'node:fs/promises';
import { readReleaseDate } from './release-date.js';

const strings = (value) => Array.isArray(value) && value.every((item) => typeof item === 'string' && item.trim());

function entry(value) {
  if (!value || typeof value !== 'object') return null;
  const result = {};
  if (typeof value.title === 'string' && value.title.trim()) result.title = value.title.trim();
  if (strings(value.artists)) result.artists = value.artists;
  if (strings(value.categories)) result.categories = value.categories;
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
