import { useEffect, useMemo, useRef, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import { useQuery } from '@tanstack/react-query';
import { MagnifyingGlass, X, Clock } from '@/components/icons';
import { searchGenres, type GenreSearchHit } from '@/lib/genreCatalog';
import { cn } from '@/lib/utils';

const RECENT_KEY = 'deepcut-recent-genres';

interface RecentGenre {
  slug: string;
  name: string;
  trail: string | null;
}

function readRecent(): RecentGenre[] {
  try {
    const raw = window.localStorage.getItem(RECENT_KEY);
    return raw ? (JSON.parse(raw) as RecentGenre[]).slice(0, 6) : [];
  } catch {
    return [];
  }
}

function pushRecent(item: RecentGenre) {
  try {
    const next = [item, ...readRecent().filter((r) => r.slug !== item.slug)].slice(0, 6);
    window.localStorage.setItem(RECENT_KEY, JSON.stringify(next));
  } catch {
    /* ignore */
  }
}

/** "Find a genre or subgenre…" — matches names and aliases (goth, dnb, post punk…). */
export function GenreSearchField() {
  const navigate = useNavigate();
  const [value, setValue] = useState('');
  const [debounced, setDebounced] = useState('');
  const [open, setOpen] = useState(false);
  const [active, setActive] = useState(0);
  const [recent, setRecent] = useState<RecentGenre[]>(() => readRecent());
  const boxRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    const t = window.setTimeout(() => setDebounced(value.trim()), 180);
    return () => window.clearTimeout(t);
  }, [value]);

  const { data: hits = [], isFetching } = useQuery({
    queryKey: ['genre-search', debounced],
    queryFn: () => searchGenres(debounced, 8),
    enabled: debounced.length >= 2,
    staleTime: 5 * 60_000,
  });

  useEffect(() => setActive(0), [debounced]);

  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => {
      if (boxRef.current && !boxRef.current.contains(e.target as Node)) setOpen(false);
    };
    document.addEventListener('mousedown', onDown);
    return () => document.removeEventListener('mousedown', onDown);
  }, [open]);

  const showingRecent = debounced.length < 2;
  const items: Array<GenreSearchHit | RecentGenre> = useMemo(
    () => (showingRecent ? recent : hits),
    [showingRecent, recent, hits],
  );

  const go = (item: GenreSearchHit | RecentGenre) => {
    pushRecent({ slug: item.slug, name: item.name, trail: item.trail ?? null });
    setRecent(readRecent());
    setValue('');
    setOpen(false);
    navigate(`/genre/${item.slug}`);
  };

  return (
    <div ref={boxRef} className="relative w-full">
      <div className="flex h-10 items-center gap-2 border border-border bg-secondary px-3 focus-within:border-ink">
        <input
          value={value}
          onChange={(e) => {
            setValue(e.target.value);
            setOpen(true);
          }}
          onFocus={() => setOpen(true)}
          onKeyDown={(e) => {
            if (e.key === 'ArrowDown') {
              e.preventDefault();
              setActive((i) => Math.min(i + 1, Math.max(items.length - 1, 0)));
            } else if (e.key === 'ArrowUp') {
              e.preventDefault();
              setActive((i) => Math.max(i - 1, 0));
            } else if (e.key === 'Enter' && items[active]) {
              e.preventDefault();
              go(items[active]);
            } else if (e.key === 'Escape') {
              setOpen(false);
            }
          }}
          placeholder="Find a genre or subgenre…"
          aria-label="Find a genre or subgenre"
          className="min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-muted-foreground"
        />
        {value ? (
          <button type="button" onClick={() => setValue('')} aria-label="Clear search" className="text-muted-foreground hover:text-foreground">
            <X className="h-4 w-4" />
          </button>
        ) : (
          <MagnifyingGlass className="h-4 w-4 text-muted-foreground" />
        )}
      </div>

      {open && (items.length > 0 || (!showingRecent && !isFetching)) && (
        <div className="absolute left-0 right-0 top-full z-40 mt-1 border border-ink bg-popover">
          {showingRecent && <p className="caption-tech px-3 pb-1 pt-3">Recent searches</p>}
          {items.length === 0 ? (
            <p className="px-3 py-3 text-sm text-muted-foreground">No genre matches “{debounced}”.</p>
          ) : (
            <ul role="listbox">
              {items.map((item, i) => (
                <li key={item.slug}>
                  <button
                    type="button"
                    role="option"
                    aria-selected={i === active}
                    onMouseEnter={() => setActive(i)}
                    onClick={() => go(item)}
                    className={cn(
                      'flex w-full items-center justify-between gap-3 px-3 py-2 text-left',
                      i === active ? 'bg-secondary' : 'hover:bg-secondary',
                    )}
                  >
                    <span className="flex min-w-0 items-center gap-2">
                      {showingRecent && <Clock className="h-3.5 w-3.5 shrink-0 text-muted-foreground" />}
                      <span className="truncate text-sm">{item.name}</span>
                      {item.trail && <span className="caption-tech truncate">{item.trail}</span>}
                    </span>
                    {'artist_count' in item && (
                      <span className="numeric shrink-0 text-[11px] text-muted-foreground">{item.artist_count}</span>
                    )}
                  </button>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
    </div>
  );
}
