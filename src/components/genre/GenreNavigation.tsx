import { Fragment, memo } from 'react';
import { Link } from 'react-router-dom';
import {
  Guitar,
  Flame,
  Cpu,
  Mic2,
  Sparkles,
  Piano,
  Disc3,
  Music2,
  Radio,
  Headphones,
  Activity,
  Drum,
  SquaresFour,
  CaretRight,
} from '@/components/icons';
import type { GenreChip, GenreNav } from '@/lib/genreCatalog';
import { cn } from '@/lib/utils';

const ROOT_ICONS: Record<string, typeof Guitar> = {
  rock: Guitar,
  metal: Flame,
  electronic: Cpu,
  'hip-hop': Mic2,
  pop: Sparkles,
  jazz: Piano,
  'rnb-soul': Disc3,
  'folk-acoustic': Music2,
  country: Radio,
  reggae: Headphones,
  classical: Activity,
  experimental: Drum,
};

const fmt = (n: number) => n.toLocaleString('en-US').replace(/,/g, ' ');

/* ------------------------------------------------------------------ */
/* Level 1: "All genres" + the 12 genres                               */
/* ------------------------------------------------------------------ */

interface GenreTilesProps {
  nav: GenreNav | undefined;
  /** slug of the top-level genre the current page belongs to; null = all genres */
  activeRoot: string | null;
}

function GenreTilesImpl({ nav, activeRoot }: GenreTilesProps) {
  const tiles = [
    { slug: null as string | null, name: 'All genres', count: nav?.total_artists ?? null },
    ...(nav?.top ?? []).map((t) => ({ slug: t.slug as string | null, name: t.name, count: t.artist_count })),
  ];

  return (
    <div className="flex gap-3 overflow-x-auto pb-1" role="tablist" aria-label="Genres">
      {tiles.map((t) => {
        const isActive = t.slug === activeRoot;
        const Icon = t.slug ? ROOT_ICONS[t.slug] ?? Music2 : SquaresFour;
        return (
          <Link
            key={t.slug ?? 'all'}
            to={t.slug ? `/genre/${t.slug}` : '/genre'}
            role="tab"
            aria-selected={isActive}
            className={cn(
              'group relative flex aspect-square w-[132px] shrink-0 flex-col justify-between border p-3 transition-colors',
              isActive
                ? 'border-primary bg-primary/10'
                : 'border-border bg-secondary hover:border-ink',
            )}
          >
            <span className={cn('label-tech', isActive ? 'text-foreground' : 'text-muted-foreground group-hover:text-foreground')}>
              {t.name}
            </span>
            <Icon className={cn('h-7 w-7 self-center', isActive ? 'text-primary' : 'text-muted-foreground')} />
            <span className="caption-tech numeric">
              {t.count === null ? '—' : `${fmt(t.count)} artists`}
            </span>
          </Link>
        );
      })}
    </div>
  );
}

export const GenreTiles = memo(GenreTilesImpl);

/* ------------------------------------------------------------------ */
/* Levels 2–3: breadcrumb title + chip row                             */
/* ------------------------------------------------------------------ */

interface SubgenreRowProps {
  nav: GenreNav | undefined;
  isLoading: boolean;
}

function Chip({ chip, active }: { chip: GenreChip; active: boolean }) {
  return (
    <Link
      to={`/genre/${chip.slug}`}
      aria-current={active ? 'page' : undefined}
      title={chip.artist_count !== undefined ? `${chip.name} · ${chip.artist_count} artists` : chip.name}
      className={cn(
        'inline-flex h-7 items-center gap-1 border px-2.5 font-display text-[11px] uppercase tracking-[0.08em] transition-colors',
        active
          ? 'border-primary bg-primary text-primary-foreground'
          : 'border-border text-muted-foreground hover:border-ink hover:text-foreground',
      )}
    >
      {chip.name}
      {chip.has_children && <CaretRight className="h-3 w-3" aria-label="has subgenres" />}
    </Link>
  );
}

function SubgenreRowImpl({ nav, isLoading }: SubgenreRowProps) {
  const node = nav?.node ?? null;
  const rowParent = nav?.row_parent ?? null;
  // Breadcrumbs for the row: ancestors of the row's parent + the parent itself.
  const trail: GenreChip[] = node
    ? [...(nav?.ancestors ?? []).filter((a) => !rowParent || a.depth < rowParent.depth), ...(rowParent ? [rowParent] : [])]
    : [];

  return (
    <section className="border-y border-border px-6 py-4" aria-label="Subgenres">
      <div className="mb-3 flex items-center justify-between gap-4">
        <nav className="flex min-w-0 items-center gap-2 font-display text-[11px] uppercase tracking-[0.12em]" aria-label="Genre path">
          {!node ? (
            <span className="text-foreground">Popular subgenres</span>
          ) : (
            trail.map((c, i) => {
              const last = i === trail.length - 1;
              return (
                <Fragment key={c.slug}>
                  {i > 0 && <span className="text-muted-foreground">/</span>}
                  {last && node.slug === c.slug ? (
                    <span className="truncate text-foreground">{c.name}</span>
                  ) : (
                    <Link
                      to={`/genre/${c.slug}`}
                      className={cn('truncate underline-offset-4 hover:underline', last ? 'text-foreground' : 'text-muted-foreground')}
                    >
                      {c.name}
                    </Link>
                  )}
                </Fragment>
              );
            })
          )}
        </nav>
        <span className="caption-tech shrink-0 numeric">
          Total: {nav ? nav.row_total : '—'} subgenres
        </span>
      </div>

      <div className="flex flex-wrap gap-1.5">
        {isLoading && !nav
          ? Array.from({ length: 10 }).map((_, i) => <span key={i} className="h-7 w-24 animate-pulse bg-secondary" />)
          : (
            <>
              {node && rowParent && (
                <Chip
                  chip={{ slug: rowParent.slug, name: `All ${rowParent.name}`, depth: rowParent.depth }}
                  active={node.slug === rowParent.slug}
                />
              )}
              {(nav?.row ?? []).map((c) => (
                <Chip key={c.slug} chip={c} active={node?.slug === c.slug} />
              ))}
            </>
          )}
      </div>
    </section>
  );
}

export const SubgenreRow = memo(SubgenreRowImpl);

/* ------------------------------------------------------------------ */
/* Bottom: neighbouring subgenres                                      */
/* ------------------------------------------------------------------ */

export function NeighbourGenres({ nav }: { nav: GenreNav | undefined }) {
  const items = nav?.neighbours ?? [];
  if (!nav?.node || items.length === 0) return null;
  const roots = items.every((c) => c.depth === 1);
  return (
    <section className="mt-10 border-t border-border pt-6">
      <p className="caption-tech mb-3">
        {roots ? `Fans of ${nav.node.name} also explore` : 'Neighbouring subgenres'}
      </p>
      <div className="flex flex-wrap gap-1.5">
        {items.map((c) => (
          <Chip key={c.slug} chip={c} active={false} />
        ))}
      </div>
    </section>
  );
}
