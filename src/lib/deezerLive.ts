/**
 * Deezer as a live storefront — read-only, in the browser, nothing persisted.
 *
 * Deezer's API terms allow personal, non-commercial use and the official
 * widget, but no local copies of Deezer content (metadata included). So:
 *  - every call goes straight from the browser to api.deezer.com (JSONP,
 *    the API sends no CORS headers);
 *  - responses live only in this tab's memory; the only thing written to
 *    sessionStorage is a resolved Deezer ID, for 30 minutes;
 *  - audio plays exclusively through the official Deezer widget.
 *
 * Nothing from Deezer is ever written to our database.
 */

const API = 'https://api.deezer.com';
const ID_TTL_MS = 30 * 60 * 1000;
const MEMO_LIMIT = 300;

type Params = Record<string, string | number>;

let callbackSeq = 0;
const memo = new Map<string, Promise<unknown>>();

function rawJsonp<T>(path: string, params: Params, timeoutMs: number): Promise<T | null> {
  return new Promise((resolve) => {
    if (typeof window === 'undefined' || typeof document === 'undefined') {
      resolve(null);
      return;
    }
    const cb = `__dz_${Date.now().toString(36)}_${(callbackSeq++).toString(36)}`;
    const w = window as unknown as Record<string, unknown>;
    const qs = new URLSearchParams();
    for (const [k, v] of Object.entries(params)) qs.set(k, String(v));
    qs.set('output', 'jsonp');
    qs.set('callback', cb);

    const script = document.createElement('script');
    let settled = false;
    const finish = (value: T | null) => {
      if (settled) return;
      settled = true;
      window.clearTimeout(timer);
      // A late response must still find a function to call.
      w[cb] = () => undefined;
      window.setTimeout(() => {
        delete w[cb];
      }, 60_000);
      script.remove();
      resolve(value);
    };
    const timer = window.setTimeout(() => finish(null), timeoutMs);
    w[cb] = (data: unknown) => {
      const failed = !data || typeof data !== 'object' || 'error' in (data as Record<string, unknown>);
      finish(failed ? null : (data as T));
    };
    script.onerror = () => finish(null);
    script.async = true;
    script.src = `${API}/${path.replace(/^\//, '')}?${qs.toString()}`;
    document.body.appendChild(script);
  });
}

/** GET a Deezer API path via JSONP. Null on error/timeout. Memoised per tab. */
export function deezerJsonp<T>(path: string, params: Params = {}, timeoutMs = 8000): Promise<T | null> {
  const key = `${path}?${JSON.stringify(params)}`;
  const hit = memo.get(key) as Promise<T | null> | undefined;
  if (hit) return hit;
  const p = rawJsonp<T>(path, params, timeoutMs).then((value) => {
    if (value === null) memo.delete(key); // do not keep failures
    return value;
  });
  memo.set(key, p);
  if (memo.size > MEMO_LIMIT) {
    const oldest = memo.keys().next().value;
    if (oldest !== undefined) memo.delete(oldest);
  }
  return p;
}

/* ------------------------------------------------------------------ */
/* Short ID cache (sessionStorage, IDs only)                           */
/* ------------------------------------------------------------------ */

function readId(key: string): number | null | undefined {
  try {
    const raw = window.sessionStorage.getItem(`dz:${key}`);
    if (!raw) return undefined;
    const parsed = JSON.parse(raw) as { v: number | null; t: number };
    if (Date.now() - parsed.t > ID_TTL_MS) {
      window.sessionStorage.removeItem(`dz:${key}`);
      return undefined;
    }
    return parsed.v;
  } catch {
    return undefined;
  }
}

function writeId(key: string, v: number | null) {
  try {
    window.sessionStorage.setItem(`dz:${key}`, JSON.stringify({ v, t: Date.now() }));
  } catch {
    /* storage full or disabled — the memory memo still helps */
  }
}

/* ------------------------------------------------------------------ */
/* Matching                                                            */
/* ------------------------------------------------------------------ */

export function normTitle(s: string | null | undefined): string {
  return (s ?? '')
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/\s*[([][^)\]]*(remaster|version|edit|mono|stereo|demo|mix|deluxe|bonus|explicit|single)[^)\]]*[)\]]/g, ' ')
    .replace(/\s+-\s+(\d{4}\s+)?(digital\s+)?remaster(ed)?.*$/, '')
    .replace(/&/g, ' and ')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

const stripQuotes = (s: string) => s.replace(/"/g, ' ').trim();

export interface TrackQuery {
  title: string;
  artist?: string | null;
  album?: string | null;
  durationSec?: number | null;
  isrc?: string | null;
}

interface DzTrack {
  id: number;
  title: string;
  title_short?: string;
  duration?: number;
  readable?: boolean;
  artist?: { name?: string };
  album?: { title?: string };
}

interface DzArtist {
  id: number;
  name: string;
  nb_fan?: number;
}

function scoreTrack(c: DzTrack, q: TrackQuery): number {
  const qt = normTitle(q.title);
  const ct = normTitle(c.title_short ?? c.title);
  if (!qt || !ct) return -1;
  let s: number;
  if (ct === qt) s = 50;
  else if (ct.startsWith(qt) || qt.startsWith(ct)) s = 30;
  else if (ct.includes(qt) || qt.includes(ct)) s = 15;
  else return -1;

  if (q.artist) {
    const qa = normTitle(q.artist);
    const ca = normTitle(c.artist?.name);
    if (ca === qa) s += 30;
    else if (ca && (ca.includes(qa) || qa.includes(ca))) s += 15;
    else s -= 25;
  }
  if (q.durationSec && c.duration) {
    const d = Math.abs(c.duration - q.durationSec);
    if (d <= 3) s += 20;
    else if (d <= 10) s += 10;
    else if (d > 30) s -= 25;
  }
  if (q.album && c.album?.title) {
    const qa = normTitle(q.album);
    const ca = normTitle(c.album.title);
    if (qa === ca) s += 10;
    else if (ca.includes(qa) || qa.includes(ca)) s += 5;
  }
  if (c.readable === false) s -= 40;
  return s;
}

/** Find the Deezer track for a MusicBrainz track: ISRC first, then search. */
export async function resolveDeezerTrackId(q: TrackQuery): Promise<number | null> {
  const key = `t:${q.isrc ?? ''}:${normTitle(q.artist)}:${normTitle(q.title)}`;
  const cached = readId(key);
  if (cached !== undefined) return cached;

  let id: number | null = null;
  if (q.isrc && /^[A-Z0-9]{12}$/i.test(q.isrc)) {
    const byIsrc = await deezerJsonp<DzTrack>(`track/isrc:${q.isrc.toUpperCase()}`);
    if (byIsrc?.id && byIsrc.readable !== false) id = byIsrc.id;
  }
  if (!id) {
    const title = stripQuotes(q.title);
    const artist = q.artist ? stripQuotes(q.artist) : '';
    const queries = artist ? [`artist:"${artist}" track:"${title}"`, `${artist} ${title}`] : [`track:"${title}"`];
    for (const query of queries) {
      const res = await deezerJsonp<{ data?: DzTrack[] }>('search/track', { q: query, limit: 15 });
      const best = (res?.data ?? [])
        .map((c) => ({ c, s: scoreTrack(c, q) }))
        .filter((x) => x.s >= 45)
        .sort((a, b) => b.s - a.s)[0];
      if (best) {
        id = best.c.id;
        break;
      }
    }
  }
  writeId(key, id);
  return id;
}

/** Find a Deezer artist by name. A known ID (from MusicBrainz URL relations) wins. */
export async function resolveDeezerArtistId(
  name: string,
  knownId?: string | number | null,
): Promise<number | null> {
  if (knownId !== null && knownId !== undefined && /^\d+$/.test(String(knownId))) return Number(knownId);
  const target = normTitle(name);
  if (!target) return null;
  const key = `a:${target}`;
  const cached = readId(key);
  if (cached !== undefined) return cached;

  const res = await deezerJsonp<{ data?: DzArtist[] }>('search/artist', { q: stripQuotes(name), limit: 8 });
  const list = res?.data ?? [];
  const exact = list
    .filter((a) => normTitle(a.name) === target)
    .sort((a, b) => (b.nb_fan ?? 0) - (a.nb_fan ?? 0))[0];
  const id = exact?.id ?? null;
  writeId(key, id);
  return id;
}

/* ------------------------------------------------------------------ */
/* Widget                                                              */
/* ------------------------------------------------------------------ */

export type DeezerTarget =
  | { kind: 'track'; id: number }
  | { kind: 'album'; id: number }
  | { kind: 'artist'; id: number };

/** Official Deezer widget URL (artist = the artist's top tracks). */
export function deezerWidgetSrc(target: DeezerTarget, theme: 'dark' | 'light', autoplay = true): string {
  const path = target.kind === 'artist' ? `artist/${target.id}/top_tracks` : `${target.kind}/${target.id}`;
  const params = new URLSearchParams({
    autoplay: autoplay ? 'true' : 'false',
    tracklist: 'false',
    radius: 'false',
  });
  return `https://widget.deezer.com/widget/${theme}/${path}?${params.toString()}`;
}

/** Link to the same item on deezer.com. */
export function deezerWebUrl(target: DeezerTarget): string {
  return `https://www.deezer.com/${target.kind}/${target.id}`;
}

/** Live artist picture by Deezer ID — a redirect to Deezer's CDN, never stored. */
export function deezerArtistImageUrl(id: string | number, size: 'medium' | 'big' | 'xl' = 'big'): string {
  return `${API}/artist/${id}/image?size=${size}`;
}
