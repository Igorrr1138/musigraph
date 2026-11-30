import { useMemo, useState } from 'react';
import { Popover, PopoverContent, PopoverTrigger } from '@/components/ui/popover';
import { Checkbox } from '@/components/ui/checkbox';
import {
  CaretDown,
  CaretRight,
  Check,
  FadersHorizontal,
  MagnifyingGlass,
  Rows,
  SquaresFour,
  X,
} from '@/components/icons';
import {
  RATED_OPTIONS,
  SORT_OPTIONS,
  countryName,
  type GenreFacets,
  type GenreSort,
  type RatedFilter,
} from '@/lib/genreCatalog';
import { cn } from '@/lib/utils';

export type ResultsView = 'grid' | 'list';
type FilterKey = 'country' | 'era' | 'rated';

export interface GenreFilterState {
  countries: string[];
  era: number | null;
  rated: RatedFilter | null;
}

interface ToolbarProps {
  total: number | null;
  filters: GenreFilterState;
  facets: GenreFacets | undefined;
  sort: GenreSort;
  view: ResultsView;
  signedIn: boolean;
  onCountries: (codes: string[]) => void;
  onEra: (era: number | null) => void;
  onRated: (rated: RatedFilter | null) => void;
  onSort: (sort: GenreSort) => void;
  onView: (view: ResultsView) => void;
}

const triggerCls =
  'inline-flex h-8 items-center gap-1.5 border px-2.5 font-display text-[11px] uppercase tracking-[0.1em] transition-colors';

function countrySummary(codes: string[]): string {
  if (codes.length === 0) return 'Any';
  const first = countryName(codes[0]);
  return codes.length === 1 ? first : `${first} +${codes.length - 1}`;
}

const ratedLabel = (r: RatedFilter | null) => RATED_OPTIONS.find((o) => o.value === r)?.label ?? 'All artists';

export function GenreToolbar(props: ToolbarProps) {
  const { total, filters, sort, view, onSort, onView } = props;
  const activeCount = filters.countries.length + (filters.era !== null ? 1 : 0) + (filters.rated ? 1 : 0);
  const sortLabel = SORT_OPTIONS.find((s) => s.value === sort)?.label ?? 'Popular';

  return (
    <div className="flex flex-wrap items-end justify-between gap-4">
      <h1 className="font-display text-[28px] uppercase leading-none md:text-[32px]">
        Artists <span className="numeric">({total === null ? '…' : total.toLocaleString('en-US').replace(/,/g, ' ')})</span>
      </h1>

      <div className="flex flex-wrap items-center gap-2">
        <FiltersMenu {...props} activeCount={activeCount} />

        <Popover>
          <PopoverTrigger
            className={cn(triggerCls, sort !== 'popular' ? 'border-primary text-foreground' : 'border-border text-muted-foreground hover:border-ink hover:text-foreground')}
            aria-label={`Sort: ${sortLabel}`}
          >
            Sort{sort !== 'popular' && <span className="normal-case text-foreground">: {sortLabel}</span>}
            <CaretDown className="h-3 w-3" />
          </PopoverTrigger>
          <PopoverContent align="end" className="w-56 rounded-none border-ink p-0">
            <p className="caption-tech px-3 pb-1 pt-3">Sort by</p>
            <ul className="pb-2">
              {SORT_OPTIONS.map((o) => {
                const disabled = !!o.needsUser && !props.signedIn;
                return (
                  <li key={o.value}>
                    <button
                      type="button"
                      disabled={disabled}
                      onClick={() => onSort(o.value)}
                      className="flex w-full items-center justify-between px-3 py-2 text-left text-sm hover:bg-secondary disabled:cursor-not-allowed disabled:opacity-40"
                      title={disabled ? 'Sign in to sort by your ratings' : undefined}
                    >
                      {o.label}
                      {sort === o.value && <Check className="h-4 w-4 text-primary" />}
                    </button>
                  </li>
                );
              })}
            </ul>
          </PopoverContent>
        </Popover>

        <div className="ml-1 flex items-center gap-1" role="group" aria-label="View">
          <span className="caption-tech mr-1">View</span>
          <button
            type="button"
            onClick={() => onView('grid')}
            aria-pressed={view === 'grid'}
            aria-label="Grid view"
            className={cn('p-1', view === 'grid' ? 'text-primary' : 'text-muted-foreground hover:text-foreground')}
          >
            <SquaresFour className="h-5 w-5" weight={view === 'grid' ? 'fill' : 'regular'} />
          </button>
          <button
            type="button"
            onClick={() => onView('list')}
            aria-pressed={view === 'list'}
            aria-label="List view"
            className={cn('p-1', view === 'list' ? 'text-primary' : 'text-muted-foreground hover:text-foreground')}
          >
            <Rows className="h-5 w-5" weight={view === 'list' ? 'bold' : 'regular'} />
          </button>
        </div>
      </div>
    </div>
  );
}

/* ------------------------------------------------------------------ */
/* Filters dropdown: categories on the left, options on the right       */
/* ------------------------------------------------------------------ */

function FiltersMenu({
  filters,
  facets,
  signedIn,
  onCountries,
  onEra,
  onRated,
  activeCount,
}: ToolbarProps & { activeCount: number }) {
  const [section, setSection] = useState<FilterKey>('country');
  const [countryQuery, setCountryQuery] = useState('');

  const countries = useMemo(() => {
    const q = countryQuery.trim().toLowerCase();
    const list = (facets?.countries ?? []).map((c) => ({ ...c, name: countryName(c.code) }));
    // keep selected countries visible even if the facet list does not contain them
    for (const code of filters.countries) {
      if (!list.some((c) => c.code === code)) list.push({ code, artists: 0, name: countryName(code) });
    }
    return list
      .filter((c) => !q || c.name.toLowerCase().includes(q) || c.code.toLowerCase() === q)
      .sort((a, b) => b.artists - a.artists || a.name.localeCompare(b.name));
  }, [facets, countryQuery, filters.countries]);

  const rows: Array<{ key: FilterKey; label: string; value: string }> = [
    { key: 'country', label: 'Country', value: countrySummary(filters.countries) },
    { key: 'era', label: 'Era', value: filters.era !== null ? `${filters.era}s` : 'Any' },
    { key: 'rated', label: 'My ratings', value: ratedLabel(filters.rated) },
  ];

  const toggleCountry = (code: string, on: boolean) => {
    const next = on ? [...filters.countries, code] : filters.countries.filter((c) => c !== code);
    onCountries(Array.from(new Set(next)));
  };

  return (
    <Popover>
      <PopoverTrigger
        className={cn(
          triggerCls,
          activeCount > 0 ? 'border-primary text-foreground' : 'border-border text-muted-foreground hover:border-ink hover:text-foreground',
        )}
      >
        <FadersHorizontal className="h-3.5 w-3.5" />
        Filters{activeCount > 0 && <span className="numeric">({activeCount})</span>}
        <CaretDown className="h-3 w-3" />
      </PopoverTrigger>
      <PopoverContent align="end" className="flex w-[min(92vw,520px)] rounded-none border-ink p-0">
        <ul className="w-[210px] shrink-0 border-r border-border py-2">
          {rows.map((r) => (
            <li key={r.key}>
              <button
                type="button"
                onClick={() => setSection(r.key)}
                className={cn(
                  'flex w-full items-center justify-between gap-2 px-3 py-2.5 text-left',
                  section === r.key ? 'bg-secondary' : 'hover:bg-secondary',
                )}
              >
                <span className="min-w-0">
                  <span className="caption-tech block">{r.label}</span>
                  <span className="block truncate text-sm">{r.value}</span>
                </span>
                <CaretRight className="h-3.5 w-3.5 shrink-0 text-muted-foreground" />
              </button>
            </li>
          ))}
        </ul>

        <div className="min-w-0 flex-1 py-2">
          {section === 'country' && (
            <>
              <p className="caption-tech px-3 pb-2 pt-1">Country</p>
              <div className="mx-3 mb-2 flex h-8 items-center gap-2 border border-border px-2">
                <MagnifyingGlass className="h-3.5 w-3.5 text-muted-foreground" />
                <input
                  value={countryQuery}
                  onChange={(e) => setCountryQuery(e.target.value)}
                  placeholder="Search country"
                  className="min-w-0 flex-1 bg-transparent text-sm outline-none placeholder:text-muted-foreground"
                />
              </div>
              <ul className="max-h-64 overflow-y-auto">
                {countries.length === 0 && (
                  <li className="px-3 py-2 text-sm text-muted-foreground">No countries yet for this genre.</li>
                )}
                {countries.map((c) => {
                  const checked = filters.countries.includes(c.code);
                  return (
                    <li key={c.code}>
                      <label className="flex cursor-pointer items-center gap-2.5 px-3 py-1.5 hover:bg-secondary">
                        <Checkbox
                          checked={checked}
                          onCheckedChange={(v) => toggleCountry(c.code, v === true)}
                          className="rounded-none"
                        />
                        <span className="min-w-0 flex-1 truncate text-sm">{c.name}</span>
                        <span className="numeric text-[11px] text-muted-foreground">{c.artists || ''}</span>
                      </label>
                    </li>
                  );
                })}
              </ul>
              {filters.countries.length > 0 && (
                <button
                  type="button"
                  onClick={() => onCountries([])}
                  className="caption-tech mx-3 mt-2 underline-offset-4 hover:text-foreground hover:underline"
                >
                  Clear countries
                </button>
              )}
            </>
          )}

          {section === 'era' && (
            <>
              <p className="caption-tech px-3 pb-1 pt-1">Active in</p>
              <ul>
                <OptionRow label="Any" selected={filters.era === null} onClick={() => onEra(null)} />
                {(facets?.decades ?? []).map((d) => (
                  <OptionRow
                    key={d.decade}
                    label={`${d.decade}s`}
                    count={d.artists}
                    selected={filters.era === d.decade}
                    onClick={() => onEra(d.decade)}
                  />
                ))}
              </ul>
            </>
          )}

          {section === 'rated' && (
            <>
              <p className="caption-tech px-3 pb-1 pt-1">My ratings</p>
              {!signedIn && <p className="px-3 pb-2 text-xs text-muted-foreground">Sign in to filter by your ratings.</p>}
              <ul>
                {RATED_OPTIONS.map((o) => (
                  <OptionRow
                    key={o.label}
                    label={o.label}
                    selected={filters.rated === o.value}
                    disabled={!signedIn && o.value !== null}
                    onClick={() => onRated(o.value)}
                  />
                ))}
              </ul>
            </>
          )}
        </div>
      </PopoverContent>
    </Popover>
  );
}

function OptionRow({
  label,
  count,
  selected,
  disabled,
  onClick,
}: {
  label: string;
  count?: number;
  selected: boolean;
  disabled?: boolean;
  onClick: () => void;
}) {
  return (
    <li>
      <button
        type="button"
        disabled={disabled}
        onClick={onClick}
        className="flex w-full items-center gap-2.5 px-3 py-1.5 text-left text-sm hover:bg-secondary disabled:cursor-not-allowed disabled:opacity-40"
      >
        <span
          className={cn(
            'flex h-3.5 w-3.5 shrink-0 items-center justify-center rounded-full border',
            selected ? 'border-primary' : 'border-muted-foreground',
          )}
        >
          {selected && <span className="h-1.5 w-1.5 rounded-full bg-primary" />}
        </span>
        <span className="flex-1">{label}</span>
        {count !== undefined && <span className="numeric text-[11px] text-muted-foreground">{count}</span>}
      </button>
    </li>
  );
}

/* ------------------------------------------------------------------ */
/* Applied filters row                                                 */
/* ------------------------------------------------------------------ */

export function AppliedFilters({
  filters,
  onCountries,
  onEra,
  onRated,
  onClear,
}: {
  filters: GenreFilterState;
  onCountries: (codes: string[]) => void;
  onEra: (era: number | null) => void;
  onRated: (rated: RatedFilter | null) => void;
  onClear: () => void;
}) {
  const chips: Array<{ key: string; label: string; remove: () => void }> = [
    ...filters.countries.map((code) => ({
      key: `c-${code}`,
      label: `Country: ${countryName(code)}`,
      remove: () => onCountries(filters.countries.filter((c) => c !== code)),
    })),
    ...(filters.era !== null ? [{ key: 'era', label: `Era: ${filters.era}s`, remove: () => onEra(null) }] : []),
    ...(filters.rated ? [{ key: 'rated', label: `My ratings: ${ratedLabel(filters.rated)}`, remove: () => onRated(null) }] : []),
  ];
  if (chips.length === 0) return null;

  return (
    <div className="mt-4 flex flex-wrap items-center gap-2">
      <span className="caption-tech mr-1">Applied</span>
      {chips.map((c) => (
        <span key={c.key} className="inline-flex h-7 items-center gap-1.5 border border-ink pl-2.5 pr-1.5 text-xs">
          {c.label}
          <button type="button" onClick={c.remove} aria-label={`Remove ${c.label}`} className="text-muted-foreground hover:text-foreground">
            <X className="h-3.5 w-3.5" />
          </button>
        </span>
      ))}
      <button
        type="button"
        onClick={onClear}
        className="inline-flex h-7 items-center border border-border px-2.5 font-display text-[11px] uppercase tracking-[0.1em] text-muted-foreground hover:border-ink hover:text-foreground"
      >
        Clear all
      </button>
    </div>
  );
}
