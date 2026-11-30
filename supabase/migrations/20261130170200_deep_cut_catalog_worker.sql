-- =====================================================================
-- Deep cut · catalog ingestion worker that runs inside Postgres
-- (pg_net for HTTP, pg_cron for the schedule). No edge function needed.
--
-- Every 2 seconds public.ingest_tick():
--   1. reads finished HTTP responses and applies them:
--        MusicBrainz artist search  -> new artists (country, area, years, tags)
--        MusicBrainz artist lookup  -> genres/tags, album count, Deezer +
--                                      Discogs IDs from URL relations
--        Last.fm artist.getTopTags  -> tags,  artist.getInfo -> listeners
--        Discogs master search      -> styles (only if a token is stored)
--   2. sends at most ONE MusicBrainz request (>= 1.1 s apart, descriptive
--      User-Agent), a few Last.fm requests and at most one Discogs request;
--   3. recomputes genres for the artists it touched.
--
-- Pause:   update public.ingest_config set enabled = false;
-- Discogs: insert into public.ingest_secrets (name, value)
--          values ('discogs_token', '<personal access token>');
-- Idempotent: safe to run more than once.
-- =====================================================================

create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;

-- ---------------------------------------------------------------------
-- 1. Worker tables (service role / owner only)
-- ---------------------------------------------------------------------
create table if not exists public.ingest_config (
  id                      int primary key default 1 check (id = 1),
  enabled                 boolean not null default true,
  user_agent              text not null default 'DeepCut/0.1 ( https://github.com/Igorrr1138/musigraph )',
  lastfm_api_key          text,
  seed_page_size          int not null default 50,     -- artists per MusicBrainz search page
  seed_max_offset         int not null default 150,    -- up to 200 seeded artists per genre
  pending_low_water       int not null default 60,     -- seed more pages when fewer lookups are waiting
  mb_gap_ms               int not null default 1100,   -- MusicBrainz: max 1 request per second
  lastfm_artists_per_tick int not null default 2,      -- 2 requests per artist
  lastfm_max_inflight     int not null default 8,
  discogs_gap_ms          int not null default 1100    -- Discogs: 60 requests per minute with a token
);
-- the Last.fm key below is the public key the web app already ships in its bundle
insert into public.ingest_config (id, lastfm_api_key) values (1, '3786d2446250a6394a81de4d0855df60')
on conflict (id) do nothing;

create table if not exists public.ingest_state (
  id                int primary key default 1 check (id = 1),
  mb_backoff_until  timestamptz,
  lfm_backoff_until timestamptz,
  dc_backoff_until  timestamptz,
  dc_disabled       text,
  last_tick_at      timestamptz,
  last_result       jsonb
);
insert into public.ingest_state (id) values (1) on conflict (id) do nothing;

create table if not exists public.ingest_secrets (
  name  text primary key,
  value text not null
);

create table if not exists public.ingest_requests (
  id          bigint generated always as identity primary key,
  source      text not null check (source in ('musicbrainz', 'lastfm', 'discogs')),
  kind        text not null check (kind in ('mb_search', 'mb_artist', 'lfm_tags', 'lfm_info', 'dc_search')),
  genre_id    int references public.genres(id) on delete cascade,
  artist_id   bigint references public.catalog_artists(id) on delete cascade,
  req_offset  int,
  by_name     boolean not null default false,
  request_id  bigint,
  status      text not null default 'sent' check (status in ('sent', 'done', 'failed')),
  http_status int,
  error       text,
  sent_at     timestamptz not null default now(),
  done_at     timestamptz
);
create index if not exists ingest_requests_open   on public.ingest_requests (source, artist_id) where status = 'sent';
create index if not exists ingest_requests_recent on public.ingest_requests (source, sent_at desc);

alter table public.ingest_config   enable row level security;
alter table public.ingest_state    enable row level security;
alter table public.ingest_secrets  enable row level security;
alter table public.ingest_requests enable row level security;
revoke all on public.ingest_config, public.ingest_state, public.ingest_secrets, public.ingest_requests
  from anon, authenticated;
grant all on public.ingest_config, public.ingest_state, public.ingest_secrets, public.ingest_requests to service_role;

-- ---------------------------------------------------------------------
-- 2. Apply one HTTP response. Returns the artist ids it touched.
--    Raises on unexpected errors (the caller logs them and counts an attempt).
-- ---------------------------------------------------------------------
create or replace function public.ingest_apply(
  p_kind text, p_genre_id int, p_artist_id bigint, p_offset int, p_by_name boolean,
  p_status int, p_content text, p_timed_out boolean, p_error text)
returns bigint[]
language plpgsql
set search_path = public, extensions
as $$
declare
  j      jsonb;
  v_ids  bigint[] := '{}';
  v_page int;
  v_n    int;
  v_err  int;
begin
  if coalesce(p_timed_out, false) or p_status is null then
    raise exception 'request failed: %', coalesce(p_error, 'timeout');
  end if;

  -- MusicBrainz rate limiting: back off, keep the step pending
  if p_kind in ('mb_search', 'mb_artist') and p_status in (429, 503) then
    update ingest_state set mb_backoff_until = now() + interval '15 seconds' where id = 1;
    return '{}';
  end if;

  if p_kind = 'mb_search' then
    if p_status between 400 and 499 then
      update genres set seed_total = 0, seeded_at = now() where id = p_genre_id;   -- give up on this tag
      return '{}';
    elsif p_status <> 200 then
      raise exception 'musicbrainz search http %', p_status;
    end if;
    j := p_content::jsonb;
    select seed_page_size into v_page from ingest_config where id = 1;

    with x as (
      select distinct on (e->>'id') e as a
      from jsonb_array_elements(coalesce(j->'artists', '[]'::jsonb)) e
      where e->>'id' ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        and coalesce(e->>'name', '') <> ''),
    up as (
      insert into catalog_artists as c
             (mbid, name, sort_name, artist_type, country, begin_area, begin_year, end_year, seeded_from_genre_id)
      select (a->>'id')::uuid, a->>'name', a->>'sort-name', a->>'type',
             iso_country(a->>'country'), a->'begin-area'->>'name',
             year_of(a->'life-span'->>'begin'), year_of(a->'life-span'->>'end'),
             p_genre_id
      from x
      on conflict (mbid) do update set
        name        = excluded.name,
        sort_name   = coalesce(excluded.sort_name,   c.sort_name),
        artist_type = coalesce(excluded.artist_type, c.artist_type),
        country     = coalesce(excluded.country,     c.country),
        begin_area  = coalesce(excluded.begin_area,  c.begin_area),
        begin_year  = coalesce(excluded.begin_year,  c.begin_year),
        end_year    = coalesce(excluded.end_year,    c.end_year)
      returning c.id)
    select coalesce(array_agg(id), '{}') into v_ids from up;

    -- MusicBrainz folksonomy tags from the search result (positive votes only)
    insert into artist_tags_raw (artist_id, source, tag, weight)
    select c.id, 'musicbrainz', t->>'name', max((t->>'count')::real)
    from jsonb_array_elements(coalesce(j->'artists', '[]'::jsonb)) a
    join catalog_artists c on c.id = any(v_ids) and c.mbid::text = a->>'id'
    cross join lateral jsonb_array_elements(coalesce(a->'tags', '[]'::jsonb)) t
    where coalesce(t->>'name', '') <> '' and coalesce((t->>'count')::int, 0) > 0
    group by c.id, t->>'name'
    on conflict (artist_id, source, tag) do update set weight = excluded.weight, fetched_at = now();

    -- the tag the artist was found by always counts a little
    insert into artist_tags_raw (artist_id, source, tag, weight)
    select c.id, 'musicbrainz', g.mb_tag, 1
    from catalog_artists c, genres g
    where c.id = any(v_ids) and g.id = p_genre_id and g.mb_tag is not null
    on conflict (artist_id, source, tag) do nothing;

    update genres set seeded_at = now(),
                      seed_offset = coalesce(p_offset, 0) + v_page,
                      seed_total = coalesce((j->>'count')::int, 0)
    where id = p_genre_id;
    return v_ids;

  elsif p_kind = 'mb_artist' then
    if p_status = 404 then                       -- removed from MusicBrainz
      update catalog_artists set mb_done = true where id = p_artist_id;
      return array[p_artist_id];
    elsif p_status <> 200 then
      raise exception 'musicbrainz lookup http %', p_status;
    end if;
    j := p_content::jsonb;

    delete from artist_tags_raw where artist_id = p_artist_id and source = 'musicbrainz';
    insert into artist_tags_raw (artist_id, source, tag, weight)
    select p_artist_id, 'musicbrainz', t->>'name', max((t->>'count')::real)
    from jsonb_array_elements(coalesce(j->'genres', '[]'::jsonb) || coalesce(j->'tags', '[]'::jsonb)) t
    where coalesce(t->>'name', '') <> '' and coalesce((t->>'count')::int, 0) > 0
    group by t->>'name';
    insert into artist_tags_raw (artist_id, source, tag, weight)
    select c.id, 'musicbrainz', g.mb_tag, 1
    from catalog_artists c join genres g on g.id = c.seeded_from_genre_id
    where c.id = p_artist_id and g.mb_tag is not null
    on conflict (artist_id, source, tag) do nothing;

    update catalog_artists c set
      name        = coalesce(nullif(j->>'name', ''), c.name),
      sort_name   = coalesce(nullif(j->>'sort-name', ''), c.sort_name),
      artist_type = coalesce(j->>'type', c.artist_type),
      country     = coalesce(iso_country(j->>'country'), c.country),
      begin_area  = coalesce(j->'begin-area'->>'name', c.begin_area),
      begin_year  = coalesce(year_of(j->'life-span'->>'begin'), c.begin_year),
      end_year    = coalesce(year_of(j->'life-span'->>'end'), c.end_year),
      deezer_id   = coalesce((select substring(rel->'url'->>'resource' from 'deezer\.com/(?:[a-z]{2}/)?artist/([0-9]+)')
                              from jsonb_array_elements(coalesce(j->'relations', '[]'::jsonb)) rel
                              where rel->'url'->>'resource' ~ 'deezer\.com/(?:[a-z]{2}/)?artist/[0-9]+'
                              limit 1), c.deezer_id),
      discogs_id  = coalesce((select substring(rel->'url'->>'resource' from 'discogs\.com/artist/([0-9]+)')
                              from jsonb_array_elements(coalesce(j->'relations', '[]'::jsonb)) rel
                              where rel->'url'->>'resource' ~ 'discogs\.com/artist/[0-9]+'
                              limit 1), c.discogs_id),
      album_count = (select count(*)::smallint
                     from jsonb_array_elements(coalesce(j->'release-groups', '[]'::jsonb)) rg
                     where rg->>'primary-type' = 'Album'
                       and jsonb_array_length(coalesce(rg->'secondary-types', '[]'::jsonb)) = 0),
      latest_release_year = coalesce((select max(year_of(rg->>'first-release-date'))
                                      from jsonb_array_elements(coalesce(j->'release-groups', '[]'::jsonb)) rg
                                      where rg->>'primary-type' = 'Album'), c.latest_release_year),
      mb_done     = true
    where c.id = p_artist_id;
    return array[p_artist_id];

  elsif p_kind in ('lfm_tags', 'lfm_info') then
    if p_status in (429, 500, 502, 503, 504) then
      update ingest_state set lfm_backoff_until = now() + interval '30 seconds' where id = 1;
      return '{}';
    end if;
    j := p_content::jsonb;                       -- Last.fm answers errors as JSON
    if j ? 'error' then
      v_err := (j->>'error')::int;
      if v_err in (8, 11, 16, 29) then           -- temporary / rate limit
        update ingest_state set lfm_backoff_until = now() + interval '60 seconds' where id = 1;
        return '{}';
      elsif v_err = 6 and not coalesce(p_by_name, false) then
        update catalog_artists set lfm_by_name = true where id = p_artist_id;   -- retry by name
        return '{}';
      end if;
      update catalog_artists
         set lfm_tags_done = lfm_tags_done or p_kind = 'lfm_tags',
             lfm_info_done = lfm_info_done or p_kind = 'lfm_info'
       where id = p_artist_id;                   -- unknown to Last.fm: give up on this step
      return array[p_artist_id];
    end if;

    if p_kind = 'lfm_tags' then
      delete from artist_tags_raw where artist_id = p_artist_id and source = 'lastfm';
      insert into artist_tags_raw (artist_id, source, tag, weight)
      select p_artist_id, 'lastfm', s.name, max(s.cnt)
      from (select t->>'name' as name, (t->>'count')::real as cnt, e.ord
            from jsonb_array_elements(case jsonb_typeof(j->'toptags'->'tag')
                                        when 'array'  then j->'toptags'->'tag'
                                        when 'object' then jsonb_build_array(j->'toptags'->'tag')
                                        else '[]'::jsonb end) with ordinality as e(t, ord)) s
      where coalesce(s.name, '') <> '' and s.cnt > 0 and s.ord <= 15
      group by s.name;
      update catalog_artists set lfm_tags_done = true where id = p_artist_id;
    else
      update catalog_artists
         set popularity = coalesce(nullif(j->'artist'->'stats'->>'listeners', '')::int, popularity),
             lfm_info_done = true
       where id = p_artist_id;
    end if;
    return array[p_artist_id];

  elsif p_kind = 'dc_search' then
    if p_status = 429 then
      update ingest_state set dc_backoff_until = now() + interval '60 seconds' where id = 1;
      return '{}';
    elsif p_status in (401, 403) then
      update ingest_state set dc_disabled = 'Discogs answered HTTP ' || p_status || ': check the token' where id = 1;
      return '{}';
    elsif p_status <> 200 then
      raise exception 'discogs http %', p_status;
    end if;
    j := p_content::jsonb;
    v_n := jsonb_array_length(coalesce(j->'results', '[]'::jsonb));
    delete from artist_tags_raw where artist_id = p_artist_id and source = 'discogs';
    if v_n > 0 then
      -- weight = share of the artist's masters that carry the style
      insert into artist_tags_raw (artist_id, source, tag, weight)
      select p_artist_id, 'discogs', s, count(*)::real / v_n
      from jsonb_array_elements(j->'results') res
      cross join lateral jsonb_array_elements_text(coalesce(res->'style', '[]'::jsonb)) s
      where s <> ''
      group by s;
    end if;
    update catalog_artists set dc_done = true where id = p_artist_id;
    return array[p_artist_id];
  end if;

  return '{}';
end $$;

-- ---------------------------------------------------------------------
-- 3. The tick (called by pg_cron every 2 seconds)
-- ---------------------------------------------------------------------
create or replace function public.lastfm_params(p_method text, p_mbid uuid, p_name text, p_by_name boolean, p_key text)
returns jsonb language sql immutable
as $$
  select case when p_by_name
    then jsonb_build_object('method', p_method, 'artist', p_name, 'autocorrect', '1', 'api_key', p_key, 'format', 'json')
    else jsonb_build_object('method', p_method, 'mbid', p_mbid::text, 'api_key', p_key, 'format', 'json') end
$$;

create or replace function public.ingest_tick()
returns jsonb
language plpgsql
set search_path = public, extensions
as $$
declare
  cfg       public.ingest_config;
  st        public.ingest_state;
  g         public.genres;
  a         public.catalog_artists;
  r         record;
  v_ids     bigint[];
  v_touched bigint[] := '{}';
  v_got     int := 0;
  v_sent    int := 0;
  v_req     bigint;
  v_token   text;
  v_open    int;
  v_pending int;
begin
  if not pg_try_advisory_xact_lock(hashtext('deep_cut_ingest_tick')) then
    return jsonb_build_object('skipped', 'locked');
  end if;
  select * into cfg from ingest_config where id = 1;
  if cfg.id is null or not cfg.enabled then
    return jsonb_build_object('skipped', 'disabled');
  end if;

  -- 1. collect finished responses ------------------------------------
  for r in
    select q.id, q.kind, q.genre_id, q.artist_id, q.req_offset, q.by_name,
           h.id as resp_id, h.status_code, h.content, h.timed_out, h.error_msg
    from ingest_requests q
    join net._http_response h on h.id = q.request_id
    where q.status = 'sent'
    order by q.id
    limit 60
  loop
    v_got := v_got + 1;
    begin
      v_ids := ingest_apply(r.kind, r.genre_id, r.artist_id, r.req_offset, r.by_name,
                            r.status_code, r.content, r.timed_out, r.error_msg);
      v_touched := v_touched || coalesce(v_ids, '{}');
      update ingest_requests set status = 'done', http_status = r.status_code, done_at = now() where id = r.id;
    exception when others then
      update ingest_requests
         set status = 'failed', http_status = r.status_code, error = left(sqlerrm, 300), done_at = now()
       where id = r.id;
      if r.artist_id is not null then
        update catalog_artists set enrich_attempts = enrich_attempts + 1 where id = r.artist_id;
      end if;
    end;
    begin
      delete from net._http_response where id = r.resp_id;   -- keep the response table small
    exception when others then null;
    end;
  end loop;

  -- requests that never got an answer
  with lost as (
    update ingest_requests set status = 'failed', error = 'no response', done_at = now()
     where status = 'sent' and sent_at < now() - interval '2 minutes'
     returning artist_id)
  update catalog_artists set enrich_attempts = enrich_attempts + 1
   where id in (select artist_id from lost where artist_id is not null);

  -- give up on artists that keep failing
  update catalog_artists
     set mb_done = true, lfm_tags_done = true, lfm_info_done = true, dc_done = true,
         enrich_status = 'error'
   where enrich_attempts >= 4 and enrich_status <> 'error';

  select * into st from ingest_state where id = 1;
  begin
    select value into v_token from ingest_secrets where name = 'discogs_token';
  exception when others then v_token := null;
  end;
  v_token := nullif(btrim(coalesce(v_token, '')), '');

  -- 2a. MusicBrainz: at most one request in flight, >= mb_gap_ms apart ---
  if coalesce(st.mb_backoff_until, '-infinity'::timestamptz) <= now()
     and not exists (select 1 from ingest_requests where source = 'musicbrainz' and status = 'sent')
     and coalesce((select max(sent_at) from ingest_requests where source = 'musicbrainz'), '-infinity'::timestamptz)
         <= now() - make_interval(secs => cfg.mb_gap_ms / 1000.0)
  then
    -- first page of every genre before anything else (micro-genres first)
    select * into g from genres where seed_total is null and mb_tag is not null order by depth desc, id limit 1;
    if g.id is null then
      select count(*) into v_pending from catalog_artists where not mb_done;
      if v_pending < cfg.pending_low_water then
        select * into g from genres
         where mb_tag is not null and seed_offset < least(seed_total, cfg.seed_max_offset)
         order by seeded_at nulls first, depth desc, id
         limit 1;
      end if;
    end if;

    if g.id is not null then
      v_req := net.http_get(
        url => 'https://musicbrainz.org/ws/2/artist',
        params => jsonb_build_object('query', 'tag:"' || replace(g.mb_tag, '"', '') || '"',
                                     'limit', cfg.seed_page_size::text,
                                     'offset', g.seed_offset::text,
                                     'fmt', 'json'),
        headers => jsonb_build_object('User-Agent', cfg.user_agent, 'Accept', 'application/json'),
        timeout_milliseconds => 20000);
      insert into ingest_requests (source, kind, genre_id, req_offset, request_id)
      values ('musicbrainz', 'mb_search', g.id, g.seed_offset, v_req);
      v_sent := v_sent + 1;
    else
      select * into a from catalog_artists where not mb_done order by popularity desc, id limit 1;
      if a.id is not null then
        v_req := net.http_get(
          url => 'https://musicbrainz.org/ws/2/artist/' || a.mbid::text
                 || '?inc=genres+tags+url-rels+release-groups&type=album&fmt=json',
          headers => jsonb_build_object('User-Agent', cfg.user_agent, 'Accept', 'application/json'),
          timeout_milliseconds => 20000);
        insert into ingest_requests (source, kind, artist_id, request_id)
        values ('musicbrainz', 'mb_artist', a.id, v_req);
        v_sent := v_sent + 1;
      end if;
    end if;
  end if;

  -- 2b. Last.fm: tags + listeners for a couple of artists per tick -------
  if cfg.lastfm_api_key is not null
     and coalesce(st.lfm_backoff_until, '-infinity'::timestamptz) <= now() then
    select count(*) into v_open from ingest_requests where source = 'lastfm' and status = 'sent';
    for a in
      select c.* from catalog_artists c
       where not (c.lfm_tags_done and c.lfm_info_done)
         and not exists (select 1 from ingest_requests q
                          where q.artist_id = c.id and q.source = 'lastfm' and q.status = 'sent')
       order by c.id
       limit greatest(0, least(cfg.lastfm_artists_per_tick, (cfg.lastfm_max_inflight - v_open) / 2))
    loop
      if not a.lfm_tags_done then
        v_req := net.http_get(
          url => 'https://ws.audioscrobbler.com/2.0/',
          params => lastfm_params('artist.gettoptags', a.mbid, a.name, a.lfm_by_name, cfg.lastfm_api_key),
          headers => jsonb_build_object('User-Agent', cfg.user_agent),
          timeout_milliseconds => 20000);
        insert into ingest_requests (source, kind, artist_id, by_name, request_id)
        values ('lastfm', 'lfm_tags', a.id, a.lfm_by_name, v_req);
        v_sent := v_sent + 1;
      end if;
      if not a.lfm_info_done then
        v_req := net.http_get(
          url => 'https://ws.audioscrobbler.com/2.0/',
          params => lastfm_params('artist.getinfo', a.mbid, a.name, a.lfm_by_name, cfg.lastfm_api_key),
          headers => jsonb_build_object('User-Agent', cfg.user_agent),
          timeout_milliseconds => 20000);
        insert into ingest_requests (source, kind, artist_id, by_name, request_id)
        values ('lastfm', 'lfm_info', a.id, a.lfm_by_name, v_req);
        v_sent := v_sent + 1;
      end if;
    end loop;
  end if;

  -- 2c. Discogs: only with a personal access token ------------------------
  if v_token is not null and st.dc_disabled is null
     and coalesce(st.dc_backoff_until, '-infinity'::timestamptz) <= now()
     and not exists (select 1 from ingest_requests where source = 'discogs' and status = 'sent')
     and coalesce((select max(sent_at) from ingest_requests where source = 'discogs'), '-infinity'::timestamptz)
         <= now() - make_interval(secs => cfg.discogs_gap_ms / 1000.0)
  then
    select * into a from catalog_artists where not dc_done order by popularity desc, id limit 1;
    if a.id is not null then
      v_req := net.http_get(
        url => 'https://api.discogs.com/database/search',
        params => jsonb_build_object('type', 'master', 'artist', a.name, 'per_page', '50'),
        headers => jsonb_build_object('User-Agent', cfg.user_agent, 'Authorization', 'Discogs token=' || v_token),
        timeout_milliseconds => 20000);
      insert into ingest_requests (source, kind, artist_id, request_id)
      values ('discogs', 'dc_search', a.id, v_req);
      v_sent := v_sent + 1;
    end if;
  end if;

  -- 3. genres for everything we touched ----------------------------------
  if cardinality(v_touched) > 0 then
    select array_agg(distinct x) into v_touched from unnest(v_touched) x;
    perform refresh_artist_genres(v_touched);
    update catalog_artists c
       set enrich_status = 'done', enriched_at = now()
     where c.id = any(v_touched) and c.enrich_status = 'pending'
       and c.mb_done and c.lfm_tags_done and c.lfm_info_done and (c.dc_done or v_token is null);
  end if;

  update ingest_state
     set last_tick_at = now(),
         last_result = jsonb_build_object('collected', v_got, 'sent', v_sent, 'touched', cardinality(v_touched))
   where id = 1;
  return jsonb_build_object('collected', v_got, 'sent', v_sent, 'touched', cardinality(v_touched));
end $$;

-- ---------------------------------------------------------------------
-- 4. Status: full detail for the owner, a public summary for the UI
-- ---------------------------------------------------------------------
create or replace function public.ingest_status()
returns jsonb language sql stable
set search_path = public
as $$
  select jsonb_build_object(
    'artists',            (select count(*) from catalog_artists),
    'with_genres',        (select count(*) from catalog_artists where cardinality(genre_ids) > 0),
    'mb_pending',         (select count(*) from catalog_artists where not mb_done),
    'lastfm_pending',     (select count(*) from catalog_artists where not (lfm_tags_done and lfm_info_done)),
    'discogs_pending',    (select count(*) from catalog_artists where not dc_done),
    'genres_unseeded',    (select count(*) from genres where seed_total is null),
    'requests_last_10min',(select jsonb_object_agg(k, n) from (
                             select source || ':' || status as k, count(*) as n from ingest_requests
                             where sent_at > now() - interval '10 minutes' group by 1) s),
    'last_errors',        (select jsonb_agg(e) from (
                             select kind, http_status, error from ingest_requests
                             where status = 'failed' order by id desc limit 5) e),
    'state',              (select to_jsonb(s) from ingest_state s where id = 1),
    'in_review',          (select count(*) from genre_review_queue),
    'top_unmapped',       (select jsonb_agg(u) from (
                             select tag_norm, uses from unmapped_tags order by uses desc limit 15) u))
$$;

create or replace function public.catalog_stats()
returns jsonb language sql stable security definer
set search_path = public
as $$
  select jsonb_build_object(
    'artists',      (select count(*) from catalog_artists where cardinality(genre_ids) > 0),
    'enriched',     (select count(*) from catalog_artists where enrich_status = 'done'),
    'last_tick_at', (select last_tick_at from ingest_state where id = 1),
    'active',       coalesce((select last_tick_at > now() - interval '1 minute' from ingest_state where id = 1), false))
$$;

revoke execute on function public.ingest_tick() from public, anon, authenticated;
revoke execute on function public.ingest_apply(text, int, bigint, int, boolean, int, text, boolean, text) from public, anon, authenticated;
revoke execute on function public.ingest_status() from public, anon, authenticated;
grant  execute on function public.ingest_tick(), public.ingest_status() to service_role;
grant  execute on function public.catalog_stats() to anon, authenticated;

-- ---------------------------------------------------------------------
-- 5. Schedule
-- ---------------------------------------------------------------------
select cron.schedule('deep-cut-ingest', '2 seconds', 'select public.ingest_tick()');
select cron.schedule('deep-cut-housekeeping', '23 * * * *', $job$
  delete from cron.job_run_details
   where jobid in (select jobid from cron.job where jobname like 'deep-cut-%')
     and end_time < now() - interval '3 hours';
  delete from public.ingest_requests
   where status <> 'sent' and coalesce(done_at, sent_at) < now() - interval '1 day';
$job$);
