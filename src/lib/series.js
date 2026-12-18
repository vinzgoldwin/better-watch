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
  for (const parts of groups.values()) {
    parts.sort((a, b) => a.part - b.part || a.id.localeCompare(b.id));
    for (const { id, part } of parts) {
      const following = parts.find((item) => item.part > part);
      if (following) next.set(id, following.id);
    }
  }
  return movies.map(({ series, part, ...movie }) => (next.has(movie.id) ? { ...movie, nextPart: next.get(movie.id) } : movie));
}
