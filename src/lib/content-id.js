import { createHash } from 'node:crypto';
import { open } from 'node:fs/promises';

const SAMPLE = 64 * 1024;

export async function contentId(path) {
  const handle = await open(path, 'r');
  try {
    const { size } = await handle.stat();
    const hash = createHash('sha1').update(`${size}:`);
    const offsets = size <= SAMPLE * 3 ? [0] : [0, Math.floor(size / 2), size - SAMPLE];
    const length = size <= SAMPLE * 3 ? size : SAMPLE;
    for (const offset of offsets) {
      const buffer = Buffer.alloc(length);
      const { bytesRead } = await handle.read(buffer, 0, length, offset);
      hash.update(buffer.subarray(0, bytesRead));
    }
    return hash.digest('hex');
  } finally {
    await handle.close();
  }
}
