import { readdir, stat } from 'node:fs/promises';

export class Posters {
  constructor(dir) {
    this.dir = dir;
    this.version = null;
    this.ids = new Set();
  }

  invalidate() {
    this.version = null;
  }

  async current() {
    const version = await stat(this.dir).then((stats) => `${stats.mtimeMs}`, () => null);
    if (version === this.version) return this.ids;
    const files = version ? await readdir(this.dir).catch(() => []) : [];
    this.version = version;
    this.ids = new Set(files.filter((file) => /^[\w-]+\.jpg$/.test(file)).map((file) => file.slice(0, -4)));
    return this.ids;
  }
}

export function applyPosters(movies, ids) {
  if (!ids.size) return movies;
  return movies.map((movie) => (ids.has(movie.id) ? { ...movie, thumbnail: `/posters/${movie.id}.jpg` } : movie));
}
