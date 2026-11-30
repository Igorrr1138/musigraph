-- =====================================================================
-- Deep cut · genre layer + artist catalog (non-commercial demo)
--
-- * 3-level taxonomy (genre > subgenre > micro-genre) stored as dot paths
--   ("rock.alternative_rock.gothic_rock"), plus optional second parents.
-- * Tag -> genre mapping from 4 signals, weighted
--   manual 5 > Discogs 3 > MusicBrainz 2 > Last.fm 1.
-- * Artist catalog built from MusicBrainz core data (CC0); popularity is
--   the Last.fm listener count.
-- * Read RPCs for the genre page: genre_nav, genre_page, genre_facets,
--   genre_search, catalog_stats.
--
-- No Deezer content is stored here: only Deezer artist IDs as link keys
-- (taken from MusicBrainz URL relations).
-- Idempotent: safe to run more than once.
-- =====================================================================

create extension if not exists pg_trgm  with schema extensions;
create extension if not exists unaccent with schema extensions;

-- ---------------------------------------------------------------------
-- 0. Helpers
-- ---------------------------------------------------------------------
-- "Drum'n'Bass", "drum & bass", "Drum and Bass" -> "drum and bass"
create or replace function public.norm_tag(t text) returns text
language sql immutable parallel safe
set search_path = public, extensions
as $$
  select btrim(regexp_replace(
           regexp_replace(
             regexp_replace(lower(extensions.unaccent('extensions.unaccent'::regdictionary, coalesce(t, ''))),
               '[''’`]', '', 'g'),
             '\s*&\s*|\s+n\s+', ' and ', 'g'),
           '[^a-z0-9]+', ' ', 'g'))
$$;

-- true when `des` is `anc` or lies below it ("rock" contains "rock.post_punk")
create or replace function public.path_contains(anc text, des text) returns boolean
language sql immutable parallel safe
as $$ select des = anc or left(des, length(anc) + 1) = anc || '.' $$;

create or replace function public.year_of(p text) returns smallint
language sql immutable parallel safe
as $$ select case when p ~ '^[0-9]{4}' then substring(p from 1 for 4)::smallint end $$;

-- ISO 3166 alpha-2 only; MusicBrainz pseudo-countries (Worldwide, Europe...) become null
create or replace function public.iso_country(p text) returns text
language sql immutable parallel safe
as $$ select case when p ~ '^[A-Z]{2}$' and p not in ('XW', 'XE', 'XU', 'XG') then p end $$;

-- ---------------------------------------------------------------------
-- 1. Taxonomy
-- ---------------------------------------------------------------------
create table if not exists public.genres (
  id          serial primary key,
  slug        text not null unique,                      -- URL slug: alternative-rock
  name        text not null,                             -- Alternative rock
  path        text not null unique
              check (path ~ '^[a-z0-9_]+(\.[a-z0-9_]+){0,2}$'),   -- rock.alternative_rock
  depth       smallint generated always as ((length(path) - length(replace(path, '.', '')) + 1)::smallint) stored,
  parent_id   int references public.genres(id),
  mb_tag      text,                                      -- MusicBrainz tag used to seed artists
  seeded_at   timestamptz,
  seed_offset int not null default 0,
  seed_total  int                                         -- null = never searched
);
create index if not exists genres_path_prefix on public.genres (path text_pattern_ops);
create index if not exists genres_parent      on public.genres (parent_id);

create table if not exists public.genre_extra_parents (   -- e.g. gothic rock also under post-punk
  genre_id  int references public.genres(id) on delete cascade,
  parent_id int references public.genres(id) on delete cascade,
  primary key (genre_id, parent_id)
);

create table if not exists public.genre_aliases (
  alias_norm text primary key,                           -- result of norm_tag()
  genre_id   int not null references public.genres(id) on delete cascade,
  origin     text not null default 'manual'
);
create index if not exists genre_aliases_trgm  on public.genre_aliases using gin (alias_norm extensions.gin_trgm_ops);
create index if not exists genre_aliases_genre on public.genre_aliases (genre_id);

create table if not exists public.source_weights (source text primary key, w real not null);
insert into public.source_weights values ('manual', 5), ('discogs', 3), ('musicbrainz', 2), ('lastfm', 1)
on conflict (source) do nothing;

-- ---------------------------------------------------------------------
-- 2. Catalog
-- ---------------------------------------------------------------------
create table if not exists public.catalog_artists (
  id                   bigint generated always as identity primary key,
  mbid                 uuid not null unique,
  name                 text not null,
  name_norm            text generated always as (public.norm_tag(name)) stored,
  sort_name            text,
  artist_type          text,
  country              text check (country ~ '^[A-Z]{2}$'),
  begin_area           text,
  begin_year           smallint,
  end_year             smallint,
  album_count          smallint,
  latest_release_year  smallint,
  deezer_id            text,                              -- link key only, no Deezer content
  discogs_id           text,
  popularity           int not null default 0,            -- Last.fm listeners
  primary_genre_id     int references public.genres(id),
  genre_ids            int[] not null default '{}',       -- own genres + all ancestors
  seeded_from_genre_id int references public.genres(id),
  mb_done              boolean not null default false,    -- MusicBrainz lookup applied
  lfm_tags_done        boolean not null default false,    -- Last.fm top tags applied
  lfm_info_done        boolean not null default false,    -- Last.fm listeners applied
  lfm_by_name          boolean not null default false,    -- Last.fm does not know the MBID
  dc_done              boolean not null default false,    -- Discogs styles applied
  enrich_status        text not null default 'pending' check (enrich_status in ('pending', 'done', 'error')),
  enrich_attempts      smallint not null default 0,
  enriched_at          timestamptz,
  created_at           timestamptz not null default now()
);
create index if not exists catalog_artists_genre_ids on public.catalog_artists using gin (genre_ids);
create index if not exists catalog_artists_pop       on public.catalog_artists (popularity desc, id desc);
create index if not exists catalog_artists_name_trgm on public.catalog_artists using gin (name_norm extensions.gin_trgm_ops);
create index if not exists catalog_artists_mb_todo   on public.catalog_artists (id) where not mb_done;
create index if not exists catalog_artists_lfm_todo  on public.catalog_artists (id) where not (lfm_tags_done and lfm_info_done);
create index if not exists catalog_artists_dc_todo   on public.catalog_artists (id) where not dc_done;

create table if not exists public.artist_tags_raw (
  artist_id  bigint not null references public.catalog_artists(id) on delete cascade,
  source     text   not null references public.source_weights(source),
  tag        text   not null,
  weight     real   not null default 1,
  fetched_at timestamptz not null default now(),
  primary key (artist_id, source, tag)
);
create index if not exists artist_tags_raw_tag on public.artist_tags_raw (tag);

create table if not exists public.genre_overrides (       -- manual signal: always wins
  artist_id  bigint not null references public.catalog_artists(id) on delete cascade,
  genre_id   int not null references public.genres(id),
  is_primary boolean not null default false,
  note       text,
  primary key (artist_id, genre_id)
);

create table if not exists public.artist_genres (
  artist_id  bigint not null references public.catalog_artists(id) on delete cascade,
  genre_id   int    not null references public.genres(id),
  weight     real   not null,
  is_primary boolean not null,
  primary key (genre_id, artist_id)
);
create index if not exists artist_genres_artist on public.artist_genres (artist_id);
create unique index if not exists artist_genres_one_primary on public.artist_genres (artist_id) where is_primary;

create table if not exists public.unmapped_tags (
  tag_norm  text primary key,
  example   text not null,
  uses      int  not null,
  last_seen timestamptz not null default now()
);

create table if not exists public.genre_review_queue (
  artist_id       bigint primary key references public.catalog_artists(id) on delete cascade,
  confidence      real not null,
  runner_up_ratio real,
  created_at      timestamptz not null default now()
);

create table if not exists public.genre_golden (
  artist_id         bigint primary key references public.catalog_artists(id) on delete cascade,
  expected_genre_id int not null references public.genres(id)
);

-- ---------------------------------------------------------------------
-- 3. Mapping step ("whitelist script"). Service role only.
--    select * from refresh_artist_genres();              -- full rebuild
--    select * from refresh_artist_genres(array[1,2,3]);  -- incremental
-- ---------------------------------------------------------------------
create or replace function public.refresh_artist_genres(p_artist_ids bigint[] default null)
returns table (artists_done int, in_review int, unmapped int)
language plpgsql
set search_path = public, extensions
as $$
declare
  c_parent_share constant real := 0.25;   -- a subgenre tag also supports its micro-genres
  c_secondary    constant real := 0.40;   -- secondary genre needs >= 40% of the winner
  c_min_conf     constant real := 0.35;   -- below this the artist goes to review
  c_tie          constant real := 0.80;   -- runner-up this close -> review
begin
  drop table if exists _raw, _dict, _scores, _picked;

  create temp table _raw on commit drop as
    -- normalize within (artist, source): Last.fm counts (0-100), MB votes and Discogs shares become comparable
    select r.artist_id, r.source, r.tag,
           (r.weight / nullif(max(r.weight) over (partition by r.artist_id, r.source), 0))::real as weight
    from artist_tags_raw r
    where p_artist_ids is null or r.artist_id = any(p_artist_ids);

  create temp table _dict on commit drop as
    select tag, norm_tag(tag) as n, count(*) as uses from _raw group by tag;

  insert into unmapped_tags (tag_norm, example, uses)
    select d.n, min(d.tag), sum(d.uses) from _dict d
    left join genre_aliases a on a.alias_norm = d.n
    where a.genre_id is null and d.n <> '' group by d.n
  on conflict (tag_norm) do update
    set uses = unmapped_tags.uses + excluded.uses, last_seen = now();

  create temp table _scores on commit drop as
    select r.artist_id, g.id as genre_id, g.parent_id, g.depth, g.path,
           sum(r.weight * sw.w)::real as score
    from _raw r
    join _dict d on d.tag = r.tag
    join genre_aliases a on a.alias_norm = d.n
    join source_weights sw on sw.source = r.source
    join genres g on g.id = a.genre_id
    group by 1, 2, 3, 4, 5;

  create temp table _picked on commit drop as
    select x.*,
           row_number()  over w as rn,
           first_value(x.adj) over w as top,
           sum(x.score)  over (partition by x.artist_id) as total
    from (select s.*, s.score + coalesce(c_parent_share * p.score, 0) as adj
          from _scores s
          left join _scores p on p.artist_id = s.artist_id and p.genre_id = s.parent_id) x
    window w as (partition by x.artist_id order by x.adj desc, x.depth desc, x.genre_id);

  delete from artist_genres ag where p_artist_ids is null or ag.artist_id = any(p_artist_ids);

  insert into artist_genres (artist_id, genre_id, weight, is_primary)
    select p.artist_id, p.genre_id, p.adj, p.rn = 1
    from _picked p
    join _picked prim on prim.artist_id = p.artist_id and prim.rn = 1
    where (p.rn = 1
           or (p.rn <= 4 and p.adj >= c_secondary * p.top and not path_contains(p.path, prim.path)))
      and not exists (select 1 from genre_overrides o where o.artist_id = p.artist_id);

  insert into artist_genres (artist_id, genre_id, weight, is_primary)
    select o.artist_id, o.genre_id, 999, o.is_primary from genre_overrides o
    where p_artist_ids is null or o.artist_id = any(p_artist_ids);

  with anc as materialized (
         select g.id as genre_id, a2.id as anc_id
         from genres g join genres a2 on path_contains(a2.path, g.path)
         union
         select ep.genre_id, a3.id
         from genre_extra_parents ep
         join genres p  on p.id = ep.parent_id
         join genres a3 on path_contains(a3.path, p.path)),
  agg as (
         select ag.artist_id,
                max(ag.genre_id) filter (where ag.is_primary) as pg,
                array_agg(distinct anc.anc_id order by anc.anc_id) as ids
         from artist_genres ag
         join anc on anc.genre_id = ag.genre_id
         where p_artist_ids is null or ag.artist_id = any(p_artist_ids)
         group by ag.artist_id)
  update catalog_artists a
     set primary_genre_id = agg.pg, genre_ids = coalesce(agg.ids, '{}')
    from catalog_artists c
    left join agg on agg.artist_id = c.id
   where a.id = c.id
     and (p_artist_ids is null or c.id = any(p_artist_ids))
     and (a.primary_genre_id is distinct from agg.pg or a.genre_ids is distinct from coalesce(agg.ids, '{}'));

  delete from genre_review_queue q where p_artist_ids is null or q.artist_id = any(p_artist_ids);
  insert into genre_review_queue (artist_id, confidence, runner_up_ratio)
    select artist_id, (top / nullif(total, 0))::real, (max(adj) filter (where rn = 2) / top)::real
    from _picked
    where artist_id not in (select artist_id from genre_overrides)
    group by artist_id, top, total
    having top / nullif(total, 0) < c_min_conf or max(adj) filter (where rn = 2) / top > c_tie;

  return query select
    (select count(distinct artist_id)::int from _picked),
    (select count(*)::int from genre_review_queue q where p_artist_ids is null or q.artist_id = any(p_artist_ids)),
    (select count(*)::int from unmapped_tags);
end $$;

-- ---------------------------------------------------------------------
-- 4. Accuracy report against a hand-labelled golden set
-- ---------------------------------------------------------------------
create or replace view public.genre_golden_report
with (security_invoker = true) as
select count(*)                                                                  as artists,
       round(avg((a.primary_genre_id = gg.expected_genre_id)::int), 3)           as exact,
       round(avg((split_part(pg.path, '.', 1) = split_part(eg.path, '.', 1))::int), 3) as same_top_genre
from public.genre_golden gg
join public.catalog_artists a on a.id = gg.artist_id
join public.genres eg on eg.id = gg.expected_genre_id
left join public.genres pg on pg.id = a.primary_genre_id;

-- community counts per artist (aggregates only, like community_album_averages)
create or replace view public.community_artist_counts as
select ar.artist_deezer_id               as artist_key,
       count(distinct ar.user_id)        as raters,
       round(avg(ar.rating)::numeric, 1) as avg_rating
from public.album_ratings ar
where ar.artist_deezer_id is not null
group by ar.artist_deezer_id;

-- ---------------------------------------------------------------------
-- 5. Read RPCs for the genre page
-- ---------------------------------------------------------------------
-- slug, or any alias ("goth", "post punk") -> genre id
create or replace function public.genre_resolve(p_slug text) returns int
language sql stable
set search_path = public, extensions
as $$
  select coalesce(
    (select id from genres where slug = lower(btrim(p_slug))),
    (select genre_id from genre_aliases where alias_norm = norm_tag(replace(p_slug, '-', ' '))))
$$;

-- Navigation for one page: the node, breadcrumbs, the chip row (children,
-- or siblings for a leaf), neighbouring subgenres one level up and the
-- top-level genres. p_slug null/'all' = level 0 (popular subgenres).
create or replace function public.genre_nav(p_slug text default null)
returns jsonb language sql stable
set search_path = public, extensions
as $$
  with
  counts as (select gid, count(*)::int as n from catalog_artists, unnest(genre_ids) gid group by gid),
  kids_of as (
    select parent_id as pid, id as cid from genres where parent_id is not null
    union
    select parent_id, genre_id from genre_extra_parents),
  card as (
    select g.id, g.slug, g.name, g.depth, g.parent_id, g.path,
           exists (select 1 from kids_of k where k.pid = g.id) as has_children,
           coalesce(c.n, 0) as artist_count
    from genres g left join counts c on c.gid = g.id),
  node as (select * from card where id = genre_resolve(nullif(nullif(btrim(coalesce(p_slug, '')), ''), 'all'))),
  row_parent as (
    select case when (select has_children from node) then (select id from node)
                else (select parent_id from node) end as id),
  row_items as (
    select cd.* from kids_of k join card cd on cd.id = k.cid
    where k.pid = (select id from row_parent)),
  neigh_parent as (select parent_id as id from genres where id = (select id from row_parent)),
  neigh_items as (
    select cd.* from card cd
    where (select id from row_parent) is not null
      and cd.id <> (select id from row_parent)
      and (((select id from neigh_parent) is null and cd.depth = 1)
           or cd.id in (select cid from kids_of where pid = (select id from neigh_parent))))
  select jsonb_build_object(
    'node', (select jsonb_build_object('slug', n.slug, 'name', n.name, 'depth', n.depth,
                                       'has_children', n.has_children, 'artist_count', n.artist_count) from node n),
    'ancestors', coalesce((select jsonb_agg(jsonb_build_object('slug', a.slug, 'name', a.name, 'depth', a.depth) order by a.depth)
                           from card a, node n
                           where path_contains(a.path, n.path) and a.id <> n.id), '[]'::jsonb),
    'row_parent', (select jsonb_build_object('slug', g.slug, 'name', g.name, 'depth', g.depth)
                   from genres g where g.id = (select id from row_parent)),
    'row', case when not exists (select 1 from node) then
             coalesce((select jsonb_agg(jsonb_build_object('slug', x.slug, 'name', x.name, 'depth', x.depth,
                                                           'has_children', x.has_children, 'artist_count', x.artist_count)
                                        order by x.artist_count desc, x.name)
                       from (select * from card where depth > 1 order by artist_count desc, name limit 40) x), '[]'::jsonb)
           else
             coalesce((select jsonb_agg(jsonb_build_object('slug', r.slug, 'name', r.name, 'depth', r.depth,
                                                           'has_children', r.has_children, 'artist_count', r.artist_count)
                                        order by r.artist_count desc, r.name)
                       from row_items r), '[]'::jsonb)
           end,
    'row_total', case when not exists (select 1 from node) then (select count(*) from genres where depth > 1)
                      else (select count(*) from row_items) end,
    'neighbours', coalesce((select jsonb_agg(jsonb_build_object('slug', r.slug, 'name', r.name, 'depth', r.depth,
                                                                'has_children', r.has_children, 'artist_count', r.artist_count)
                                             order by r.artist_count desc, r.name)
                            from neigh_items r), '[]'::jsonb),
    'top', (select jsonb_agg(jsonb_build_object('slug', t.slug, 'name', t.name, 'artist_count', t.artist_count) order by t.id)
            from card t where t.depth = 1),
    'total_artists', (select count(*) from catalog_artists where cardinality(genre_ids) > 0)
  )
$$;

-- One page of artists for a genre (all genres when p_slug is null/'all').
--   p_countries {GB,IS}; era overlap p_from..p_to (artist active at some point);
--   p_rated: rated | unrated | high (8-10) | mid (5-7) | low (1-4), from the caller's own album ratings;
--   p_sort: popular | my_rating | most_rated | newest | recent | name.
create or replace function public.genre_page(
  p_slug      text     default null,
  p_countries text[]   default null,
  p_from      smallint default null,
  p_to        smallint default null,
  p_rated     text     default null,
  p_sort      text     default 'popular',
  p_limit     int      default 24,
  p_offset    int      default 0)
returns table (id bigint, mbid uuid, name text, country text, begin_area text,
               begin_year smallint, end_year smallint, album_count smallint, latest_release_year smallint,
               popularity int, deezer_id text, primary_genre_slug text, primary_genre_name text,
               genres jsonb, my_rating numeric, raters bigint, total_count bigint)
language sql stable
set search_path = public, extensions
as $$
  with
  target as (select genre_resolve(nullif(nullif(btrim(coalesce(p_slug, '')), ''), 'all')) as gid),
  mine as (
    select ar.artist_deezer_id as k, round(avg(ar.rating)::numeric, 1) as r
    from album_ratings ar
    where ar.user_id = auth.uid() and ar.artist_deezer_id is not null
    group by ar.artist_deezer_id),
  base as (
    select a.id, a.mbid, a.name, a.sort_name, a.country, a.begin_area, a.begin_year, a.end_year,
           a.album_count, a.latest_release_year, a.popularity, a.deezer_id, a.primary_genre_id, a.created_at,
           m.r as my_rating, coalesce(cc.raters, 0) as raters
    from catalog_artists a
    left join mine m on m.k = a.mbid::text
    left join community_artist_counts cc on cc.artist_key = a.mbid::text
    where cardinality(a.genre_ids) > 0
      and (case when btrim(coalesce(p_slug, '')) in ('', 'all') then true
                else a.genre_ids @> array[(select gid from target)] end)
      and (coalesce(cardinality(p_countries), 0) = 0 or a.country = any(p_countries))
      and (p_from is null or (a.begin_year is not null
                              and a.begin_year <= coalesce(p_to, p_from + 9)
                              and coalesce(a.end_year, 9999) >= p_from))
      and (case p_rated
             when 'rated'   then m.r is not null
             when 'unrated' then m.r is null
             when 'high'    then m.r >= 8
             when 'mid'     then m.r >= 5 and m.r < 8
             when 'low'     then m.r < 5
             else true end)),
  ranked as (
    select b.*, count(*) over () as total_count,
           row_number() over (order by
             case when p_sort = 'my_rating'  then b.my_rating end desc nulls last,
             case when p_sort = 'most_rated' then b.raters end desc nulls last,
             case when p_sort = 'newest'     then coalesce(b.latest_release_year, b.begin_year) end desc nulls last,
             case when p_sort = 'recent'     then b.created_at end desc,
             case when p_sort = 'name'       then lower(coalesce(b.sort_name, b.name)) end asc,
             b.popularity desc, b.id desc) as rn
    from base b)
  select r.id, r.mbid, r.name, r.country, r.begin_area, r.begin_year, r.end_year, r.album_count,
         r.latest_release_year, r.popularity, r.deezer_id, pg.slug, pg.name,
         coalesce((select jsonb_agg(jsonb_build_object('slug', g.slug, 'name', g.name, 'primary', x.is_primary)
                                    order by x.is_primary desc, x.weight desc)
                   from (select ag.genre_id, ag.is_primary, ag.weight from artist_genres ag
                         where ag.artist_id = r.id order by ag.is_primary desc, ag.weight desc limit 4) x
                   join genres g on g.id = x.genre_id), '[]'::jsonb),
         r.my_rating, r.raters, r.total_count
  from ranked r
  left join genres pg on pg.id = r.primary_genre_id
  where r.rn > greatest(p_offset, 0)
    and r.rn <= greatest(p_offset, 0) + least(greatest(p_limit, 1), 100)
  order by r.rn
$$;

-- Facet counts for the filter menus (country, decade the artist was active in)
create or replace function public.genre_facets(p_slug text default null)
returns table (facet text, value text, artists bigint)
language sql stable
set search_path = public, extensions
as $$
  with target as (select genre_resolve(nullif(nullif(btrim(coalesce(p_slug, '')), ''), 'all')) as gid),
  a as (
    select ca.country, ca.begin_year, ca.end_year from catalog_artists ca
    where cardinality(ca.genre_ids) > 0
      and (case when btrim(coalesce(p_slug, '')) in ('', 'all') then true
                else ca.genre_ids @> array[(select gid from target)] end))
  select 'country'::text, country, count(*) from a where country is not null group by country
  union all
  select 'decade', d::text, count(*)
  from a, generate_series((a.begin_year / 10) * 10,
                          (least(coalesce(a.end_year, extract(year from now())::int), extract(year from now())::int) / 10) * 10,
                          10) d
  where a.begin_year is not null
  group by d
  order by 1, 3 desc
$$;

-- "Find a genre or subgenre…"
create or replace function public.genre_search(p_q text, p_limit int default 8)
returns table (slug text, name text, depth smallint, trail text, artist_count bigint)
language sql stable
set search_path = public, extensions
as $$
  with q as (select norm_tag(p_q) as n),
  hits as (
    select a.genre_id as id,
           max(case when a.alias_norm = q.n then 3
                    when a.alias_norm like q.n || '%' then 2
                    else 1 end + similarity(a.alias_norm, q.n)) as score
    from genre_aliases a, q
    where length(q.n) >= 2
      and (a.alias_norm like '%' || q.n || '%' or similarity(a.alias_norm, q.n) > 0.35)
    group by a.genre_id)
  select g.slug, g.name, g.depth,
         (select string_agg(x.name, ' / ' order by x.depth) from genres x
           where path_contains(x.path, g.path) and x.id <> g.id),
         (select count(*) from catalog_artists ca where ca.genre_ids @> array[g.id])
  from hits h join genres g on g.id = h.id
  order by h.score desc, g.depth, g.name
  limit least(greatest(p_limit, 1), 20)
$$;

-- ---------------------------------------------------------------------
-- 6. Security: taxonomy & catalog are public read-only; the rest is
--    reachable only by the service role / database owner.
-- ---------------------------------------------------------------------
alter table public.genres              enable row level security;
alter table public.genre_extra_parents enable row level security;
alter table public.genre_aliases       enable row level security;
alter table public.source_weights      enable row level security;
alter table public.catalog_artists     enable row level security;
alter table public.artist_genres       enable row level security;
alter table public.artist_tags_raw     enable row level security;
alter table public.genre_overrides     enable row level security;
alter table public.unmapped_tags       enable row level security;
alter table public.genre_review_queue  enable row level security;
alter table public.genre_golden        enable row level security;

grant usage on schema extensions to anon, authenticated, service_role;

revoke all on public.genres, public.genre_extra_parents, public.genre_aliases, public.source_weights,
              public.catalog_artists, public.artist_genres, public.artist_tags_raw, public.genre_overrides,
              public.unmapped_tags, public.genre_review_queue, public.genre_golden
  from anon, authenticated;
grant select on public.genres, public.genre_extra_parents, public.genre_aliases,
                public.catalog_artists, public.artist_genres to anon, authenticated;
grant all on public.genres, public.genre_extra_parents, public.genre_aliases, public.source_weights,
             public.catalog_artists, public.artist_genres, public.artist_tags_raw, public.genre_overrides,
             public.unmapped_tags, public.genre_review_queue, public.genre_golden to service_role;
grant select on public.community_artist_counts to anon, authenticated;
grant usage, select on all sequences in schema public to service_role;

drop policy if exists "genres are public"              on public.genres;
drop policy if exists "genre_extra_parents are public" on public.genre_extra_parents;
drop policy if exists "genre_aliases are public"       on public.genre_aliases;
drop policy if exists "catalog_artists are public"     on public.catalog_artists;
drop policy if exists "artist_genres are public"       on public.artist_genres;
create policy "genres are public"              on public.genres              for select using (true);
create policy "genre_extra_parents are public" on public.genre_extra_parents for select using (true);
create policy "genre_aliases are public"       on public.genre_aliases       for select using (true);
create policy "catalog_artists are public"     on public.catalog_artists     for select using (true);
create policy "artist_genres are public"       on public.artist_genres       for select using (true);

revoke execute on function public.refresh_artist_genres(bigint[]) from public, anon, authenticated;
grant  execute on function public.refresh_artist_genres(bigint[]) to service_role;
grant  execute on function public.genre_resolve(text)             to anon, authenticated;
grant  execute on function public.genre_nav(text)                 to anon, authenticated;
grant  execute on function public.genre_page(text, text[], smallint, smallint, text, text, int, int) to anon, authenticated;
grant  execute on function public.genre_facets(text)              to anon, authenticated;
grant  execute on function public.genre_search(text, int)         to anon, authenticated;
