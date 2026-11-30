import { useCallback, useEffect, useMemo, useState } from 'react';
import { Link, useParams, useSearchParams } from 'react-router-dom';
import { useInfiniteQuery, useQuery } from '@tanstack/react-query';
import { GenreSearchField } from '@/components/genre/GenreSearchField';
import { GenreTiles, NeighbourGenres, SubgenreRow } from '@/components/genre/GenreNavigation';
import { AppliedFilters, GenreToolbar, type GenreFilterState, type ResultsView } from '@/components/genre/GenreToolbar';
import { ArtistGrid, ArtistTable, SelectedArtistPanel, usePanelVisible } from '@/components/genre/ArtistResults';
import { useAuth } from '@/hooks/useAuth';
import {
  SORT_OPTIONS,
  RATED_OPTIONS,
  countryName,
  fetchCatalogStats,
  fetchGenreFacets,
  fetchGenreNav,
  fetchGenrePage,
  type GenreQuery,
  type GenreSort,
  type RatedFilter,
} from '@/lib/genreCatalog';
import { useSeoMeta, genrePageSeo } from '@/lib/seo';

/**
 * Genre search — three levels (genre › subgenre › micro-genre).
 *
 * URL contract:
 *   /genre                      all genres (popular subgenres in the chip row)
 *   /genre/:slug                any level; aliases resolve too (/genre/goth)
 *   ?country=GB,IS              one or more countries
 *   ?era=1990                   artists active in that decade
 *   ?rated=rated|unrated|high|mid|low   (the signed-in user's album ratings)
 *   ?sort=popular|my_rating|most_rated|newest|recent|name
 *   ?view=list                  table instead of the grid
 */

const PAGE_SIZE = 24;
const SORTS = new Set<GenreSort>(SORT_OPTIONS.map((s) => s.value));
const RATEDS = new Set<RatedFilter>(RATED_OPTIONS.map((r) => r.value).filter((v): v is RatedFilter => v !== null));

const fmt = (n: number) => n.toLocaleString('en-US').replace(/,/g, ' ');

const GenrePage = () => {
  const { slug: rawSlug } = useParams<{ slug?: string }>();
  const slug = rawSlug ? decodeURIComponent(rawSlug).toLowerCase() : null;
  const [searchParams, setSearchParams] = useSearchParams();
  const { user } = useAuth();
  const panelVisible = usePanelVisible();

  /* ---------- URL state ---------- */
  const filters: GenreFilterState = useMemo(() => {
    const countries = (searchParams.get('country') ?? '')
      .split(',')
      .map((c) => c.trim().toUpperCase())
      .filter((c) => /^[A-Z]{2}$/.test(c));
    const eraRaw = Number.parseInt(searchParams.get('era') ?? '', 10);
    const ratedRaw = searchParams.get('rated') as RatedFilter | null;
    return {
      countries: Array.from(new Set(countries)),
      era: Number.isFinite(eraRaw) && eraRaw >= 1900 && eraRaw <= 2100 ? Math.floor(eraRaw / 10) * 10 : null,
      rated: ratedRaw && RATEDS.has(ratedRaw) ? ratedRaw : null,
    };
  }, [searchParams]);
  const sortRaw = searchParams.get('sort') as GenreSort | null;
  const sort: GenreSort = sortRaw && SORTS.has(sortRaw) ? sortRaw : 'popular';
  const view: ResultsView = searchParams.get('view') === 'list' ? 'list' : 'grid';

  const patchParams = useCallback(
    (patch: Record<string, string | null>) => {
      const next = new URLSearchParams(searchParams);
      for (const [k, v] of Object.entries(patch)) {
        if (v === null || v === '') next.delete(k);
        else next.set(k, v);
      }
      setSearchParams(next, { replace: true });
    },
    [searchParams, setSearchParams],
  );

  const setCountries = (codes: string[]) => patchParams({ country: codes.length ? codes.join(',') : null });
  const setEra = (era: number | null) => patchParams({ era: era === null ? null : String(era) });
  const setRated = (rated: RatedFilter | null) => patchParams({ rated });
  const setSort = (s: GenreSort) => patchParams({ sort: s === 'popular' ? null : s });
  const setView = (v: ResultsView) => patchParams({ view: v === 'grid' ? null : v });
  const clearFilters = () => patchParams({ country: null, era: null, rated: null });

  /* ---------- data ---------- */
  const navQuery = useQuery({
    queryKey: ['genre-nav', slug],
    queryFn: () => fetchGenreNav(slug),
    staleTime: 60_000,
    placeholderData: (prev) => prev,
  });
  const nav = navQuery.data;

  const facetsQuery = useQuery({
    queryKey: ['genre-facets', slug],
    queryFn: () => fetchGenreFacets(slug),
    staleTime: 5 * 60_000,
  });

  const statsQuery = useQuery({
    queryKey: ['catalog-stats'],
    queryFn: fetchCatalogStats,
    refetchInterval: 60_000,
  });

  const q: GenreQuery = { slug, countries: filters.countries, era: filters.era, rated: filters.rated, sort };
  const pages = useInfiniteQuery({
    queryKey: ['genre-page', q, user?.id ?? null],
    queryFn: ({ pageParam }) => fetchGenrePage(q, pageParam, PAGE_SIZE),
    initialPageParam: 0,
    getNextPageParam: (last, all) => {
      const loaded = all.reduce((n, p) => n + p.length, 0);
      const total = last[0]?.total_count ?? 0;
      return last.length === PAGE_SIZE && loaded < total ? loaded : undefined;
    },
    staleTime: 60_000,
  });

  const artists = useMemo(() => (pages.data?.pages ?? []).flat(), [pages.data]);
  const total = pages.isLoading ? null : artists[0]?.total_count ?? 0;

  const [selectedId, setSelectedId] = useState<number | null>(null);
  useEffect(() => {
    if (!artists.length) setSelectedId(null);
    else if (selectedId === null || !artists.some((a) => a.id === selectedId)) setSelectedId(artists[0].id);
  }, [artists, selectedId]);

  /* ---------- labels ---------- */
  const node = nav?.node ?? null;
  const activeRoot = node ? (nav?.ancestors.find((a) => a.depth === 1)?.slug ?? (node.depth === 1 ? node.slug : null)) : null;
  const pathLabel = node ? [...(nav?.ancestors ?? []).map((a) => a.name), node.name].join(' / ') : 'All genres';
  const unknownGenre = !!slug && navQuery.isSuccess && !node;

  useSeoMeta(genrePageSeo(node?.name ?? 'All genres'));

  const emptyText = useMemo(() => {
    const parts = [
      ...filters.countries.map((c) => `Country: ${countryName(c)}`),
      ...(filters.era !== null ? [`Era: ${filters.era}s`] : []),
      ...(filters.rated ? [`My ratings: ${RATED_OPTIONS.find((r) => r.value === filters.rated)?.label}`] : []),
    ];
    return parts.length
      ? `Nothing in ${node?.name ?? 'the catalog'} fits ${parts.join(' and ')}.`
      : `No artists in ${node?.name ?? 'the catalog'} yet — the catalog is still being filled.`;
  }, [filters, node]);

  return (
    <div className="bg-background">
      {/* Top: breadcrumbs + genre search */}
      <div className="flex flex-col gap-3 border-b border-border px-6 py-4 md:flex-row md:items-center md:gap-6">
        <nav className="flex shrink-0 items-center gap-2 font-display text-[11px] uppercase tracking-[0.12em]" aria-label="Breadcrumb">
          <Link to="/" className="text-muted-foreground hover:text-foreground">Home</Link>
          <span className="text-muted-foreground">/</span>
          {node ? (
            <Link to="/genre" className="text-muted-foreground hover:text-foreground">Genres</Link>
          ) : (
            <span className="text-primary">Genres</span>
          )}
          {node && (
            <>
              <span className="text-muted-foreground">/</span>
              <span className="text-primary">{node.name}</span>
            </>
          )}
        </nav>
        <div className="w-full md:max-w-[640px] md:flex-1">
          <GenreSearchField />
        </div>
      </div>

      {/* Level 1 */}
      <div className="px-6 py-5">
        <GenreTiles nav={nav} activeRoot={activeRoot} />
      </div>

      {/* Levels 2–3 */}
      <SubgenreRow nav={nav} isLoading={navQuery.isLoading} />

      {unknownGenre ? (
        <div className="px-6 py-16">
          <p className="font-display text-2xl uppercase">Unknown genre “{slug}”</p>
          <p className="mt-2 text-muted-foreground">
            Try the search above or <Link to="/genre" className="underline">browse all genres</Link>.
          </p>
        </div>
      ) : (
        <div className="grid grid-cols-1 xl:grid-cols-[minmax(0,1fr)_340px]">
          {/* Results */}
          <section className="min-w-0 px-6 py-6 xl:border-r xl:border-border">
            <GenreToolbar
              total={total}
              filters={filters}
              facets={facetsQuery.data}
              sort={sort}
              view={view}
              signedIn={!!user}
              onCountries={setCountries}
              onEra={setEra}
              onRated={setRated}
              onSort={setSort}
              onView={setView}
            />
            <AppliedFilters
              filters={filters}
              onCountries={setCountries}
              onEra={setEra}
              onRated={setRated}
              onClear={clearFilters}
            />

            <div className="mt-6">
              {pages.isLoading ? (
                <ul className="grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-4" aria-busy="true">
                  {Array.from({ length: 8 }).map((_, i) => (
                    <li key={i}>
                      <div className="aspect-square animate-pulse bg-secondary" />
                      <div className="mt-2 h-3 w-2/3 animate-pulse bg-secondary" />
                    </li>
                  ))}
                </ul>
              ) : pages.isError ? (
                <p className="py-12 text-muted-foreground">Could not load artists. Please try again.</p>
              ) : artists.length === 0 ? (
                <div className="border border-dashed border-border px-6 py-14 text-center">
                  <p className="caption-tech">Results</p>
                  <p className="mt-2 font-display text-xl uppercase">No artists match these filters</p>
                  <p className="mt-2 text-sm text-muted-foreground">{emptyText}</p>
                  {(filters.countries.length > 0 || filters.era !== null || filters.rated) && (
                    <button
                      type="button"
                      onClick={clearFilters}
                      className="mt-4 inline-flex h-8 items-center border border-ink px-3 font-display text-[11px] uppercase tracking-[0.1em] hover:bg-secondary"
                    >
                      Clear all filters
                    </button>
                  )}
                </div>
              ) : view === 'grid' ? (
                <ArtistGrid artists={artists} selectedId={selectedId} onSelect={setSelectedId} panelVisible={panelVisible} />
              ) : (
                <ArtistTable artists={artists} selectedId={selectedId} onSelect={setSelectedId} panelVisible={panelVisible} />
              )}
            </div>

            {artists.length > 0 && total !== null && (
              <div className="mt-8">
                <div className="flex items-center justify-between">
                  <span className="caption-tech numeric">Showing {fmt(artists.length)} of {fmt(total)}</span>
                  <span className="caption-tech numeric">{Math.round((artists.length / Math.max(total, 1)) * 100)}%</span>
                </div>
                <div className="mt-2 h-px w-full bg-border">
                  <div className="h-px bg-primary" style={{ width: `${(artists.length / Math.max(total, 1)) * 100}%` }} />
                </div>
                {pages.hasNextPage && (
                  <button
                    type="button"
                    onClick={() => pages.fetchNextPage()}
                    disabled={pages.isFetchingNextPage}
                    className="mt-4 flex h-11 w-full items-center justify-center border border-border bg-secondary font-display text-[11px] uppercase tracking-[0.12em] hover:border-ink disabled:opacity-50"
                  >
                    {pages.isFetchingNextPage ? 'Loading…' : `Load ${Math.min(PAGE_SIZE, total - artists.length)} more artists`}
                  </button>
                )}
              </div>
            )}

            <NeighbourGenres nav={nav} />
          </section>

          {/* Selected artist */}
          {panelVisible && (
            <div className="px-6 py-6">
              <SelectedArtistPanel artists={artists} selectedId={selectedId} onSelect={setSelectedId} />
            </div>
          )}
        </div>
      )}

      {/* Index status */}
      <div className="flex flex-wrap items-center justify-between gap-3 border-t border-border px-6 py-3">
        <span className="caption-tech">
          <span className={statsQuery.data?.active ? 'text-primary' : undefined}>●</span>{' '}
          <span className="text-foreground">SoundVault</span> archive system
        </span>
        <span className="caption-tech">
          Genre: <span className="text-foreground">{pathLabel}</span>
        </span>
        <span className="caption-tech numeric">
          <span className="text-foreground">{node ? fmt(node.artist_count) : fmt(nav?.total_artists ?? 0)}</span> artists indexed
        </span>
        <span className="caption-tech">
          Index status:{' '}
          <span className={statsQuery.data?.active ? 'border border-primary px-1 text-foreground' : 'border border-border px-1'}>
            {statsQuery.data?.active ? 'Active' : 'Idle'}
          </span>
        </span>
      </div>
    </div>
  );
};

export default GenrePage;
