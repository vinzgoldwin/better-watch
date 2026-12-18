const MARKED = /^(.+?)[\s,:-]*\b(?:parts?|pt\.?|episode|ep\.?|scene|chapter)\s*(\d{1,3})(?:\s*-\s*\d{1,3})?$/i;
const NUMBERED = /^(.*\D)\s+(\d{1,3})$/;

const normalize = (name) => name.normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();

function seriesOf(movie) {
  if (movie.series === '') return null;
  const marked = MARKED.exec(movie.title);
  const match = marked ?? NUMBERED.exec(movie.title);
  const curated = typeof movie.series === 'string';
  const name = normalize(curated ? movie.series : match?.[1] ?? '');
  const part = movie.part ?? (match ? Number(match[2]) : null);
  if (!name || !part) return null;
  return { key: curated || marked ? name : `${name} #`, part };
}

export function applySeries(movies) {
  const groups = new Map();
  for (const movie of movies) {
    const series = seriesOf(movie);
    if (!series) continue;
    if (!groups.has(series.key)) groups.set(series.key, []);
    groups.get(series.key).push({ id: movie.id, part: series.part });
  }
  const next = new Map();
  const prev = new Map();
  const seriesParts = new Map();
  for (const parts of groups.values()) {
    parts.sort((a, b) => a.part - b.part || a.id.localeCompare(b.id));
    const orderedIds = parts.map((item) => item.id);
    for (const { id, part } of parts) {
      if (orderedIds.length > 1) seriesParts.set(id, orderedIds);
      const following = parts.find((item) => item.part > part);
      if (following) next.set(id, following.id);
      for (let i = parts.length - 1; i >= 0; i -= 1) {
        if (parts[i].part < part) {
          prev.set(id, parts[i].id);
          break;
        }
      }
    }
  }
  return movies.map(({ series, part, ...movie }) => {
    const extra = {};
    if (prev.has(movie.id)) extra.prevPart = prev.get(movie.id);
    if (next.has(movie.id)) extra.nextPart = next.get(movie.id);
    if (seriesParts.has(movie.id)) extra.seriesParts = seriesParts.get(movie.id);
    return Object.keys(extra).length ? { ...movie, ...extra } : movie;
  });
}
