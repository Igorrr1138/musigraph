/**
 * Genre catalog — reads the 3-level genre tree and the artist catalog that
 * the database worker builds from MusicBrainz (CC0), Last.fm, Wikidata and
 * (optionally) Discogs. All reads go through SQL functions:
 *   genre_nav · genre_page · genre_facets · genre_search · catalog_stats
 * No Deezer content lives in these tables — only Deezer artist IDs taken
 * from MusicBrainz URL relations, used as link keys.
 */
import { supabase } from '@/integrations/supabase/client';

export interface GenreChip {
  slug: string;
  name: string;
  depth: number;
  has_children?: boolean;
  artist_count?: number;
}

export interface GenreNav {
  node: (GenreChip & { has_children: boolean; artist_count: number }) | null;
  ancestors: GenreChip[];
  row_parent: GenreChip | null;
  row: GenreChip[];
  row_total: number;
  neighbours: GenreChip[];
  top: Array<{ slug: string; name: string; artist_count: number }>;
  total_artists: number;
}

export interface CatalogArtist {
  id: number;
  mbid: string;
  name: string;
  country: string | null;
  begin_area: string | null;
  begin_year: number | null;
  end_year: number | null;
  album_count: number | null;
  latest_release_year: number | null;
  popularity: number;
  deezer_id: string | null;
  primary_genre_slug: string | null;
  primary_genre_name: string | null;
  genres: Array<{ slug: string; name: string; primary: boolean }>;
  my_rating: number | null;
  raters: number;
  total_count: number;
}

export type GenreSort = 'popular' | 'my_rating' | 'most_rated' | 'newest' | 'recent' | 'name';
export type RatedFilter = 'rated' | 'unrated' | 'high' | 'mid' | 'low';

export interface GenreQuery {
  slug: string | null;
  countries: string[];
  era: number | null; // first year of the decade
  rated: RatedFilter | null;
  sort: GenreSort;
}

export const SORT_OPTIONS: ReadonlyArray<{ value: GenreSort; label: string; needsUser?: boolean }> = [
  { value: 'popular', label: 'Popular' },
  { value: 'my_rating', label: 'Your top rated', needsUser: true },
  { value: 'most_rated', label: 'Most rated' },
  { value: 'newest', label: 'Newest release' },
  { value: 'recent', label: 'Recently added' },
  { value: 'name', label: 'Name A–Z' },
];

export const RATED_OPTIONS: ReadonlyArray<{ value: RatedFilter | null; label: string }> = [
  { value: null, label: 'All artists' },
  { value: 'rated', label: 'Rated by me' },
  { value: 'unrated', label: 'Not rated yet' },
  { value: 'high', label: 'Rated 8–10' },
  { value: 'mid', label: 'Rated 5–7' },
  { value: 'low', label: 'Rated 1–4' },
];

// The generated Supabase types do not know these functions yet, so the RPC
// helper is typed loosely here and the results are typed by the interfaces above.
type LooseRpc = (fn: string, args?: Record<string, unknown>) => Promise<{ data: unknown; error: { message: string } | null }>;
const rpc = supabase.rpc.bind(supabase) as unknown as LooseRpc;

export async function fetchGenreNav(slug: string | null): Promise<GenreNav> {
  const { data, error } = await rpc('genre_nav', { p_slug: slug });
  if (error) throw new Error(error.message);
  return data as GenreNav;
}

export async function fetchGenrePage(q: GenreQuery, offset: number, limit: number): Promise<CatalogArtist[]> {
  const { data, error } = await rpc('genre_page', {
    p_slug: q.slug,
    p_countries: q.countries.length ? q.countries : null,
    p_from: q.era,
    p_to: q.era !== null ? q.era + 9 : null,
    p_rated: q.rated,
    p_sort: q.sort,
    p_limit: limit,
    p_offset: offset,
  });
  if (error) throw new Error(error.message);
  return (data ?? []) as CatalogArtist[];
}

export interface GenreFacets {
  countries: Array<{ code: string; artists: number }>;
  decades: Array<{ decade: number; artists: number }>;
}

export async function fetchGenreFacets(slug: string | null): Promise<GenreFacets> {
  const { data, error } = await rpc('genre_facets', { p_slug: slug });
  if (error) throw new Error(error.message);
  const rows = (data ?? []) as Array<{ facet: string; value: string; artists: number }>;
  return {
    countries: rows.filter((r) => r.facet === 'country').map((r) => ({ code: r.value, artists: Number(r.artists) })),
    decades: rows
      .filter((r) => r.facet === 'decade')
      .map((r) => ({ decade: Number(r.value), artists: Number(r.artists) }))
      .sort((a, b) => b.decade - a.decade),
  };
}

export interface GenreSearchHit {
  slug: string;
  name: string;
  depth: number;
  trail: string | null;
  artist_count: number;
}

export async function searchGenres(q: string, limit = 8): Promise<GenreSearchHit[]> {
  const { data, error } = await rpc('genre_search', { p_q: q, p_limit: limit });
  if (error) throw new Error(error.message);
  return (data ?? []) as GenreSearchHit[];
}

export interface CatalogStats {
  artists: number;
  enriched: number;
  last_tick_at: string | null;
  active: boolean;
}

export async function fetchCatalogStats(): Promise<CatalogStats> {
  const { data, error } = await rpc('catalog_stats');
  if (error) throw new Error(error.message);
  return data as CatalogStats;
}

/* ------------------------------------------------------------------ */
/* Display helpers                                                     */
/* ------------------------------------------------------------------ */

let regionNames: Intl.DisplayNames | null = null;
export function countryName(code: string | null | undefined): string {
  if (!code) return '';
  try {
    regionNames ??= new Intl.DisplayNames(['en'], { type: 'region' });
    return regionNames.of(code) ?? code;
  } catch {
    return code;
  }
}

export function activeYears(a: Pick<CatalogArtist, 'begin_year' | 'end_year'>): string {
  if (!a.begin_year) return '';
  return `${a.begin_year} — ${a.end_year ?? 'present'}`;
}

export function origin(a: Pick<CatalogArtist, 'begin_area' | 'country'>): string {
  return [a.begin_area, a.country].filter(Boolean).join(', ');
}
