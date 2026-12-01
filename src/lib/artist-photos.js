import { readFile, stat } from 'node:fs/promises';
import { join } from 'node:path';

export class ArtistPhotos {
  constructor(dir) {
    this.path = join(dir, 'index.json');
    this.version = null;
    this.photos = {};
  }

  async current() {
    const version = await stat(this.path).then((stats) => `${stats.mtimeMs}:${stats.size}`, () => null);
    if (version === this.version) return this.photos;
    let raw = {};
    try {
      if (version) raw = JSON.parse(await readFile(this.path, 'utf8'));
    } catch (error) {
      console.error(`Ignoring unreadable artist photos: ${error.message}`);
      return this.photos;
    }
    this.version = version;
    this.photos = Object.fromEntries(Object.entries(raw)
      .filter(([, file]) => typeof file === 'string' && /^[\w.-]+\.jpg$/.test(file))
      .map(([name, file]) => [name, `/artists/${file}`]));
    return this.photos;
  }
}
