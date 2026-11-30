import { useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { CaretLeft, CaretRight, Play, Star, User, ArrowRight } from '@/components/icons';
import { useArtistImage } from '@/hooks/useArtistImage';
import { usePlayer } from '@/hooks/usePlayer';
import { deezerArtistImageUrl } from '@/lib/deezerLive';
import { getArtistBio } from '@/lib/bio';
import { activeYears, origin, type CatalogArtist } from '@/lib/genreCatalog';
import { cn } from '@/lib/utils';

/** true when the "Selected artist" side panel is on screen (xl and up) */
// eslint-disable-next-line react-refresh/only-export-components
export function usePanelVisible(): boolean {
  const query = '(min-width: 1280px)';
  const [visible, setVisible] = useState(() =>
    typeof window !== 'undefined' && typeof window.matchMedia === 'function' ? window.matchMedia(query).matches : false,
  );
  useEffect(() => {
    if (typeof window.matchMedia !== 'function') return;
    const mq = window.matchMedia(query);
    const onChange = () => setVisible(mq.matches);
    mq.addEventListener('change', onChange);
    return () => mq.removeEventListener('change', onChange);
  }, []);
  return visible;
}

/**
 * Artist picture, shown live and never stored: Deezer's image link when
 * MusicBrainz gave us the Deezer artist ID, otherwise a live Deezer search
 * by name (cached in memory for this tab only).
 */
export function ArtistImage({ artist, className }: { artist: CatalogArtist; className?: string }) {
  const direct = artist.deezer_id ? deezerArtistImageUrl(artist.deezer_id, 'big') : null;
  const { imageUrl } = useArtistImage(direct ? null : artist.name, {
    musicBrainzId: artist.mbid,
    genreHint: artist.primary_genre_name,
  });
  const [failed, setFailed] = useState(false);
  const [loaded, setLoaded] = useState(false);
  const src = failed ? null : direct ?? imageUrl;
  useEffect(() => {
    setFailed(false);
    setLoaded(false);
  }, [src]);

  return (
    <div className={cn('relative overflow-hidden bg-secondary', className)}>
      {src ? (
        <img
          src={src}
          alt={artist.name}
          loading="lazy"
          onLoad={() => setLoaded(true)}
          onError={() => setFailed(true)}
          className={cn('h-full w-full object-cover transition-opacity duration-300', loaded ? 'opacity-100' : 'opacity-0')}
        />
      ) : (
        <div className="flex h-full w-full items-center justify-center">
          <User className="h-10 w-10 text-muted-foreground/50" />
        </div>
      )}
    </div>
  );
}

function RatingBadge({ value }: { value: number | null }) {
  if (value === null || value === undefined) return null;
  return (
    <span className="numeric absolute right-2 top-2 inline-flex items-center gap-1 border border-ink bg-background/90 px-1.5 py-0.5 text-[11px]">
      <Star className="h-3 w-3 text-primary" weight="fill" />
      {Number(value).toFixed(1)}
    </span>
  );
}

interface ResultsProps {
  artists: CatalogArtist[];
  selectedId: number | null;
  onSelect: (id: number) => void;
  panelVisible: boolean;
}

/* ------------------------------------------------------------------ */
/* Grid                                                                 */
/* ------------------------------------------------------------------ */

export function ArtistGrid({ artists, selectedId, onSelect, panelVisible }: ResultsProps) {
  return (
    <ul className="grid grid-cols-2 gap-x-4 gap-y-6 sm:grid-cols-3 lg:grid-cols-4">
      {artists.map((a) => {
        const selected = panelVisible && a.id === selectedId;
        const card = (
          <>
            <div className="relative">
              <ArtistImage
                artist={a}
                className={cn(
                  'aspect-square border transition-colors',
                  selected ? 'border-primary' : 'border-border group-hover:border-ink',
                )}
              />
              <RatingBadge value={a.my_rating} />
            </div>
            <p className={cn('mt-2 truncate text-sm font-semibold', selected && 'text-primary')}>{a.name}</p>
            <p className="caption-tech truncate">{a.primary_genre_name ?? '—'}</p>
          </>
        );
        return (
          <li key={a.id}>
            {panelVisible ? (
              <button type="button" onClick={() => onSelect(a.id)} className="group block w-full text-left" aria-pressed={selected}>
                {card}
              </button>
            ) : (
              <Link to={`/artist/${a.mbid}`} className="group block">
                {card}
              </Link>
            )}
          </li>
        );
      })}
    </ul>
  );
}

/* ------------------------------------------------------------------ */
/* List                                                                 */
/* ------------------------------------------------------------------ */

export function ArtistTable({ artists, selectedId, onSelect, panelVisible }: ResultsProps) {
  return (
    <div className="overflow-x-auto">
      <table className="w-full min-w-[640px] border-collapse text-sm">
        <thead>
          <tr className="border-b border-ink text-left">
            {['#', 'Artist', 'Origin', 'Active', 'Albums', 'Your score'].map((h) => (
              <th key={h} className="caption-tech px-2 py-2 font-normal">
                {h}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {artists.map((a, i) => {
            const selected = panelVisible && a.id === selectedId;
            return (
              <tr
                key={a.id}
                onClick={() => panelVisible && onSelect(a.id)}
                className={cn(
                  'border-b border-border transition-colors',
                  panelVisible && 'cursor-pointer',
                  selected ? 'bg-primary/10' : 'hover:bg-secondary',
                )}
              >
                <td className="numeric px-2 py-2.5 text-muted-foreground">{String(i + 1).padStart(2, '0')}</td>
                <td className="px-2 py-2.5">
                  <div className="flex items-center gap-3">
                    <ArtistImage artist={a} className="h-9 w-9 shrink-0 border border-border" />
                    <div className="min-w-0">
                      <Link
                        to={`/artist/${a.mbid}`}
                        onClick={(e) => e.stopPropagation()}
                        className={cn('block truncate font-semibold hover:underline', selected && 'text-primary')}
                      >
                        {a.name}
                      </Link>
                      <span className="caption-tech block truncate">{a.primary_genre_name ?? '—'}</span>
                    </div>
                  </div>
                </td>
                <td className="px-2 py-2.5 text-muted-foreground">{origin(a) || '—'}</td>
                <td className="numeric px-2 py-2.5 text-muted-foreground">
                  {a.begin_year ? `${a.begin_year} — ${a.end_year ?? 'now'}` : '—'}
                </td>
                <td className="numeric px-2 py-2.5 text-muted-foreground">{a.album_count ?? '—'}</td>
                <td className="numeric px-2 py-2.5">{a.my_rating !== null ? Number(a.my_rating).toFixed(1) : '—'}</td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}

/* ------------------------------------------------------------------ */
/* Selected artist                                                      */
/* ------------------------------------------------------------------ */

export function SelectedArtistPanel({
  artists,
  selectedId,
  onSelect,
}: {
  artists: CatalogArtist[];
  selectedId: number | null;
  onSelect: (id: number) => void;
}) {
  const idx = Math.max(0, artists.findIndex((a) => a.id === selectedId));
  const artist = artists[idx] ?? null;
  const { playArtist, artistMbid: playingMbid, status } = usePlayer();

  const { data: bio, isLoading: bioLoading } = useQuery({
    queryKey: ['artist-bio', artist?.name],
    queryFn: () => getArtistBio(artist!.name),
    enabled: !!artist,
    staleTime: 30 * 60_000,
  });
  const bioText = useMemo(() => (bio?.text ?? '').split(/\n{2,}/)[0]?.trim() ?? '', [bio]);

  const step = (d: 1 | -1) => {
    const next = artists[idx + d];
    if (next) onSelect(next.id);
  };

  return (
    <aside className="sticky top-[80px] flex flex-col gap-4" aria-label="Selected artist">
      <div className="flex items-center justify-between">
        <span className="caption-tech">Selected artist</span>
        <div className="flex items-center gap-2">
          <span className="caption-tech numeric">
            {artists.length ? `${String(idx + 1).padStart(2, '0')} / ${String(artists.length).padStart(2, '0')}` : '— / —'}
          </span>
          <button type="button" onClick={() => step(-1)} disabled={idx <= 0} aria-label="Previous artist"
            className="flex h-8 w-8 items-center justify-center border border-border hover:border-ink disabled:opacity-30">
            <CaretLeft className="h-4 w-4" />
          </button>
          <button type="button" onClick={() => step(1)} disabled={idx >= artists.length - 1} aria-label="Next artist"
            className="flex h-8 w-8 items-center justify-center border border-border hover:border-ink disabled:opacity-30">
            <CaretRight className="h-4 w-4" />
          </button>
        </div>
      </div>

      {!artist ? (
        <div className="aspect-square animate-pulse bg-secondary" />
      ) : (
        <>
          <div className="relative">
            <ArtistImage artist={artist} className="aspect-square border border-border" />
            {artist.begin_year && (
              <span className={cn(
                'caption-tech absolute left-2 top-2 border bg-background/90 px-1.5 py-0.5',
                artist.end_year ? 'border-border' : 'border-primary text-foreground',
              )}>
                Artist status: {artist.end_year ? 'inactive' : 'active'}
              </span>
            )}
          </div>

          <div>
            <h2 className="font-display text-[28px] uppercase leading-[0.95]">{artist.name}</h2>
            <p className="caption-tech mt-2">
              {[origin(artist), activeYears(artist), artist.album_count ? `${artist.album_count} albums` : null]
                .filter(Boolean)
                .join(' · ') || '—'}
            </p>
          </div>

          {artist.genres.length > 0 && (
            <div className="flex flex-wrap gap-1.5">
              {artist.genres.map((g) => (
                <Link
                  key={g.slug}
                  to={`/genre/${g.slug}`}
                  className={cn(
                    'inline-flex h-6 items-center border px-2 font-display text-[10px] uppercase tracking-[0.08em]',
                    g.primary ? 'border-primary text-foreground' : 'border-border text-muted-foreground hover:border-ink hover:text-foreground',
                  )}
                >
                  {g.name}
                </Link>
              ))}
            </div>
          )}

          <div className="flex flex-wrap gap-2">
            <button
              type="button"
              onClick={() => playArtist({ name: artist.name, mbid: artist.mbid, deezerId: artist.deezer_id })}
              className="inline-flex h-9 items-center gap-2 border border-ink bg-primary px-3 font-display text-[11px] uppercase tracking-[0.1em] text-primary-foreground hover:opacity-90"
            >
              <Play className="h-3.5 w-3.5" weight="fill" />
              {playingMbid === artist.mbid && status === 'resolving' ? 'Finding…' : 'Play top tracks'}
            </button>
            <Link
              to={`/artist/${artist.mbid}`}
              className="inline-flex h-9 items-center gap-2 border border-border px-3 font-display text-[11px] uppercase tracking-[0.1em] hover:border-ink"
            >
              Artist page <ArrowRight className="h-3.5 w-3.5" />
            </Link>
          </div>

          <div className="border-t border-border pt-4">
            {bioLoading ? (
              <div className="space-y-2">
                {Array.from({ length: 4 }).map((_, i) => <div key={i} className="h-3 animate-pulse bg-secondary" />)}
              </div>
            ) : bioText ? (
              <>
                <p className="line-clamp-[8] text-[15px] leading-relaxed text-muted-foreground">{bioText}</p>
                {bio?.url && (
                  <a href={bio.url} target="_blank" rel="noreferrer" className="caption-tech mt-2 inline-block hover:text-foreground">
                    Biography: Last.fm ↗
                  </a>
                )}
              </>
            ) : (
              <p className="caption-tech">No biography yet.</p>
            )}
          </div>
        </>
      )}
    </aside>
  );
}
