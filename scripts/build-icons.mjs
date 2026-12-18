import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const mark = readFileSync(join(root, 'assets/branding/progress-ring.svg'), 'utf8')
  .replace(/^[\s\S]*?<svg[^>]*>/, '').replace(/<\/svg>\s*$/, '');
const ink = '<linearGradient id="ink" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#1c1c20"/><stop offset="1" stop-color="#0d0d0f"/></linearGradient>';

const svg = (width, height, body) =>
  `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}"><defs>${ink}</defs>${body}</svg>`;
const place = (x, y, size) => `<g transform="translate(${x} ${y}) scale(${size / 100})">${mark}</g>`;
const render = (source, size) => execFileSync('rsvg-convert', ['--format', 'png', ...(size ? ['-w', size, '-h', size] : [])], { input: source });
const write = (path, data) => { mkdirSync(join(path, '..'), { recursive: true }); writeFileSync(path, data); };
const opaque = (path, data) => {
  write(`${path}.rgba.png`, data);
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', `${path}.rgba.png`, '-pix_fmt', 'rgb24', '-frames:v', '1', '-update', '1', path]);
  unlinkSync(`${path}.rgba.png`);
};

const mac = svg(1024, 1024, `<filter id="shadow" x="-10%" y="-10%" width="120%" height="130%"><feGaussianBlur stdDeviation="12"/></filter>`
  + '<rect x="100" y="110" width="824" height="824" rx="185" fill="#000000" fill-opacity=".35" filter="url(#shadow)"/>'
  + `<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#ink)" stroke="#ffffff" stroke-opacity=".08" stroke-width="4"/>${place(100, 100, 824)}`);
const entries = [[128, 'ic07'], [256, 'ic08'], [512, 'ic09'], [1024, 'ic10']].map(([size, type]) => {
  const data = render(mac, String(size)), header = Buffer.alloc(8);
  header.write(type); header.writeUInt32BE(data.length + 8, 4);
  return Buffer.concat([header, data]);
});
const icns = Buffer.alloc(8); icns.write('icns');
icns.writeUInt32BE(8 + entries.reduce((size, entry) => size + entry.length, 0), 4);
write(join(root, 'apps/mac/Resources/AppIcon.icns'), Buffer.concat([icns, ...entries]));

opaque(join(root, 'apps/ipad/Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png'),
  render(svg(1024, 1024, `<rect width="1024" height="1024" fill="url(#ink)"/>${place(0, 0, 1024)}`)));

write(join(root, 'apps/android/app/src/main/res/drawable-nodpi/ic_launcher.png'), render(svg(432, 432, place(56, 56, 320))));

opaque(join(root, 'apps/tv/src/main/res/drawable-xhdpi/tv_banner.png'), render(svg(320, 180,
  `<rect width="320" height="180" fill="url(#ink)"/>${place(10, 30, 120)}`
  + '<g font-family="Inter, sans-serif" font-weight="600" font-size="32" fill="#ffffff"><text x="134" y="84">Better</text><text x="134" y="124">Watch</text></g>')));

write(join(root, 'public/favicon.svg'), `${svg(64, 64, `<rect width="64" height="64" rx="14" fill="url(#ink)"/>${place(0, 0, 64)}`)}\n`);
