const SCENE_CODE = /^(.*?)_s(\d+)_(.+?)_(?:\d{3,4}p|4k)(?:_(?:h26[45]|x26[45]))?$/i;
const SITE_TAIL = /\s+-?\s*Porn(?:Zog\b|\s+V(?:i(?:d(?:eo?)?)?)?\b).*$/i;
const PART_WORDS = { one: 1, two: 2, three: 3, four: 4, five: 5, six: 6 };

function key(value) {
  return value.toLowerCase().normalize('NFD').replace(/[^a-z0-9]+/g, '');
}

function splitCamel(value) {
  return value
    .replace(/([a-z])([A-Z])/g, '$1 $2')
    .replace(/([A-Z]+)([A-Z][a-z])/g, '$1 $2')
    .replace(/([a-z]{2})(\d)/g, '$1 $2')
    .replace(/(\d)([A-Z][a-z])/g, '$1 $2');
}

function tidy(value) {
  return value.replace(/_+/g, ' ').replace(/\s+/g, ' ').replace(/^[\s-]+|[\s-]+$/g, '').trim();
}

const EPISODE_CODE = /^\s*S\d+E\d+\s*$/i;
const NOT_A_NAME = new Set(['and', 'with', 'meet', 'meets', 'the', 'in', 'on', 'at', 'for', 'to', 'of', 'a']);

function marker(value) {
  const match = /^[\s-]*(scene|part|episode|ep|sc|pt)[\s-]*0*(\d+|one|two|three|four|five|six)\b/i.exec(value);
  if (!match) return null;
  const word = match[1].toLowerCase();
  const label = word === 'part' || word === 'pt' ? 'Part' : word === 'scene' || word === 'sc' ? 'Scene' : 'Episode';
  return `${label} ${PART_WORDS[match[2].toLowerCase()] ?? Number(match[2])}`;
}

function withMarker(title, label) {
  return label ? `${title}, ${label}` : title;
}

const RELEASE_CODE = /[_-]5\d{3,}[am]?(?:4k16|1080|720)?[a-z]{0,4}(?:[-_]\d{1,2}|_new\d*)?$|_dvd(?:full)?$/i;

const SOURCE_NOISE = [
  /^YTDown_YouTube_/i, /(?:-HD)?(?:-Clip)?_Media_[\w-]{11}_\d{3}_\d{3,4}p$/i,
  /\.mp4 at Streamtape\.com$/i, /^SpankBang\.com_/i, /_\d{3,4}p$/i, /\s+(?:Jav Guru|Japanese porn)\b.*$/i, /\s+123AV$/i,
  /\s*\[(?:\d{3,4}p|HD|SD|4K)\]/gi,
  /^English Sub\s+/i, /-SUBS?\b/g, /\s*\b(?:English|Eng)\s+(?:subbed|subtitles?|sub)\b\.?/gi, /\s*\bDECENSORED\b/g
];
const JAV_CODE = /^([A-Z]{2,6})-(\d{2,4})(?:\s+4K\b)?/;
const CONTRACTIONS = { ive: "I've", im: "I'm", ill: "I'll", didnt: "didn't", dont: "don't", doesnt: "doesn't", isnt: "isn't", wasnt: "wasn't", cant: "can't", couldnt: "couldn't", wouldnt: "wouldn't", youre: "you're", youve: "you've", weve: "we've", theyre: "they're", theyve: "they've", shes: "she's", thats: "that's", whats: "what's" };

function contract(word) {
  const lower = word.toLowerCase();
  if (!CONTRACTIONS[lower] || (lower === 'ill' && word !== 'Ill')) return word;
  const value = CONTRACTIONS[lower];
  return word[0] === word[0].toUpperCase() ? `${value[0].toUpperCase()}${value.slice(1)}` : value;
}

function legacyTitle(stem) {
  let value = stem.replace(/^missax?[_-]?/i, '').replace(RELEASE_CODE, '');
  for (const noise of SOURCE_NOISE) value = value.replace(noise, '');
  value = value.replace(/-_-/g, ' & ').replace(/\+/g, ' ');
  const code = JAV_CODE.exec(value);
  if (code) value = value.slice(code[0].length);
  value = /\s/.test(stem) ? value.replace(/_+/g, ' ').replace(/^[\s-]+|[\s-]+$/g, '').replace(/\s*-+\s+|\s+-+\s*/g, ': ') : value.replace(/[_-]+/g, ' ');
  value = value.replace(/\bpt(\d+)\b/gi, 'pt $1').replace(/[A-Za-z]+/g, contract).replace(/\s+/g, ' ').trim();
  const title = code ? `${code[1]}-${code[2]} ${value}`.trim() : value;
  return stem.length >= 63 && /\s/.test(stem) && /\w$/.test(title) ? `${title}…` : title;
}

function afterPrefix(value, prefix) {
  const target = key(prefix);
  for (let index = 1; index <= value.length; index += 1) {
    if (key(value.slice(0, index)) === target) return value.slice(index);
  }
  return null;
}

function castSegment(segment, castParts) {
  const segmentKey = key(segment);
  if (!castParts.some((part) => key(part).length >= 5 && segmentKey.includes(key(part)))) return null;
  const words = tidy(splitCamel(segment)).split(' ');
  return NOT_A_NAME.has(words[0].toLowerCase()) ? null : words.slice(0, 2).join(' ');
}

function sceneCodeTitle(stem, parent, folders) {
  const match = SCENE_CODE.exec(stem);
  if (!match) return null;
  const [, head, sceneNumber, cast] = match;
  const castParts = [...cast.split('_'), ...folders];
  const segments = head.split('-');
  let label = null;
  while (segments.length > 1) {
    const last = segments.at(-1);
    if (EPISODE_CODE.test(last) || castSegment(last, castParts)) { segments.pop(); continue; }
    if (label || !marker(last)) break;
    label = marker(last);
    segments.pop();
  }
  const name = segments.join('-');
  const scene = `Scene ${Number(sceneNumber)}`;

  const remainder = parent && key(parent).length >= 4 ? afterPrefix(name, parent) : null;
  if (remainder !== null) {
    const rest = tidy(splitCamel(remainder));
    if (!rest || castSegment(remainder, castParts)) return withMarker(parent, label ?? scene);
    if (marker(rest)) return withMarker(parent, label ?? marker(rest));
    if (/^\d+$/.test(rest)) return withMarker(parent, label ?? `Scene ${Number(rest)}`);
    return withMarker(`${parent} ${rest}`, label);
  }
  return withMarker(tidy(splitCamel(name)), label ?? (Number(sceneNumber) > 1 ? scene : null));
}

function studioEpisodeTitle(stem, parent) {
  const [studio, film] = parent?.split(' - ') ?? [];
  if (!film) return null;
  const stemKey = key(stem);
  const filmKey = key(film);
  const number = /(\d+)$/.exec(stem)?.[1];
  const generic = stemKey.replace(/\d+$/, '');
  if ((generic === key(studio) || generic === 'ep' || generic === 'episode' || generic === '') && /^\D*\d{0,3}$/.test(stem)) {
    return withMarker(film, number ? `Episode ${Number(number)}` : null);
  }
  if (filmKey.length < 4 || !stemKey.includes(filmKey)) return null;
  const label = [...stem.matchAll(/(scene|episode|ep|part|pt)[-\s]*(\d{1,3})(?!\d)/gi)].at(-1);
  return withMarker(film, label ? marker(`${label[1]} ${label[2]}`) : null);
}

const PART_LABELS = { pt: 'Part', part: 'Part', ep: 'Episode', act: 'Act' };

function partLabel(value) {
  const range = /(pt|part|ep|act)?(\d{1,2})(?:and|_|-|pt|part)(\d{1,2})[a-z]?$/.exec(value);
  if (range) return `${PART_LABELS[range[1]] ?? 'Part'}s ${Number(range[2])}-${Number(range[3])}`;
  const marked = [...value.matchAll(/(pt|part|ep|act)(\d{1,2})(?!\d)/g)].at(-1);
  if (marked) return `${PART_LABELS[marked[1]]} ${Number(marked[2])}`;
  const trailing = /(\d{1,2})[a-z]?$/.exec(value);
  return trailing ? `Part ${Number(trailing[1])}` : null;
}

function filmFolderTitle(stem, parts) {
  const parent = parts.at(-1);
  if (parts.length < 3 || !/^[a-z0-9_-]*[a-z]{3}[a-z0-9_-]*$/.test(stem) || parent === 'Unidentified Performers' || /\(First Name Only\)$/.test(parent)) return null;
  const film = parent.replace(/\s*\(\d{4}\)$/, '');
  const code = stem.replace(/^[a-z]+?_(?=[a-z0-9]+_)/i, '').replace(RELEASE_CODE, '').toLowerCase();
  const rest = afterPrefix(code, film) ?? code;
  return withMarker(film, partLabel(rest));
}

function stripFolderNames(title, folders) {
  const keys = folders.map(key);
  let result = title;
  const prefix = /^(.+?)\s+-\s+(.+)$/.exec(result);
  if (prefix && keys.includes(key(prefix[1]))) result = prefix[2];
  const suffix = /^(.+)\s+-\s+(.+?)$/.exec(result);
  if (suffix && keys.includes(key(suffix[2]))) result = suffix[1];
  return result === title ? title : `${result.charAt(0).toUpperCase()}${result.slice(1)}`;
}

export function movieTitle(relativePath) {
  const parts = relativePath.split('/');
  const file = parts.pop() || '';
  const stem = file.replace(/\.[^.]+$/, '');
  const parent = parts.length > 1 ? parts.at(-1) : null;

  const fromSceneCode = sceneCodeTitle(stem, parent, parts.slice(1));
  if (fromSceneCode) return fromSceneCode;
  const fromStudio = studioEpisodeTitle(stem, parent);
  if (fromStudio) return fromStudio;
  const fromFilmFolder = filmFolderTitle(stem, parts);
  if (fromFilmFolder) return fromFilmFolder;

  if (SITE_TAIL.test(stem) && /\s/.test(stem)) {
    const trimmed = tidy(stem.replace(SITE_TAIL, ''));
    if (trimmed) return stripFolderNames(trimmed, parts.slice(1)).replace(/\s+XXX\s*\.?$/, '');
  }
  const folderPrefixed = stripFolderNames(stem, parts.slice(1));
  if (folderPrefixed !== stem) return legacyTitle(folderPrefixed);
  return legacyTitle(stem);
}
