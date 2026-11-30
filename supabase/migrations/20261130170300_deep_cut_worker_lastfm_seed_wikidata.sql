-- =====================================================================
-- Deep cut · worker upgrade: MusicBrainz answers the shared database IP
-- with HTTP 503 most of the time, so the catalog no longer depends on it
-- for breadth:
--   * Last.fm tag.getTopArtists seeds every genre (artists that come with
--     an MBID), popularity-ranked;
--   * Wikidata (CC0) fills country and active years, 50 artists per query,
--     matched by MusicBrainz artist ID (P434);
--   * MusicBrainz lookups keep running in the background as rate limits
--     allow (genres, Deezer/Discogs IDs, album counts).
-- Idempotent: safe to run more than once.
-- =====================================================================

alter table public.genres add column if not exists lfm_tag text;
alter table public.genres add column if not exists lfm_seed_page int not null default 0;  -- last page fetched
alter table public.genres add column if not exists lfm_seed_pages int;                    -- pages Last.fm has
update public.genres g set lfm_tag = v.tag
from (values ('hip-hop', 'hip-hop'), ('rnb', 'rnb'), ('nwobhm', 'nwobhm'), ('ebm', 'ebm'),
             ('synth-pop', 'synthpop'), ('two-tone', '2 tone'), ('contemporary-rnb', 'contemporary r&b'),
             ('drum-and-bass', 'drum and bass'), ('lo-fi-hip-hop', 'lo-fi'), ('rnb-soul', 'soul')) v(slug, tag)
where g.slug = v.slug and g.lfm_tag is distinct from v.tag;

alter table public.catalog_artists add column if not exists wd_done boolean not null default false;
create index if not exists catalog_artists_wd_todo on public.catalog_artists (id) where not wd_done;

alter table public.ingest_requests add column if not exists artist_ids bigint[];
alter table public.ingest_requests drop constraint if exists ingest_requests_source_check;
alter table public.ingest_requests add constraint ingest_requests_source_check
  check (source in ('musicbrainz', 'lastfm', 'discogs', 'wikidata'));
alter table public.ingest_requests drop constraint if exists ingest_requests_kind_check;
alter table public.ingest_requests add constraint ingest_requests_kind_check
  check (kind in ('mb_search', 'mb_artist', 'lfm_seed', 'lfm_tags', 'lfm_info', 'dc_search', 'wd_facts'));

alter table public.ingest_config add column if not exists lfm_seed_pages int not null default 2;   -- x 50 artists per genre
alter table public.ingest_config add column if not exists wd_batch int not null default 50;
alter table public.ingest_config add column if not exists wd_gap_ms int not null default 3000;
alter table public.ingest_state  add column if not exists wd_backoff_until timestamptz;

-- ---------------------------------------------------------------------
-- apply(): adds lfm_seed and wd_facts
-- ---------------------------------------------------------------------
drop function if exists public.ingest_apply(text, int, bigint, int, boolean, int, text, boolean, text);

create or replace function public.ingest_apply(
  p_kind text, p_genre_id int, p_artist_id bigint, p_offset int, p_by_name boolean,
  p_status int, p_content text, p_timed_out boolean, p_error text, p_artist_ids bigint[] default null)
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

  if p_kind in ('mb_search', 'mb_artist') and p_status in (429, 503) then
    update ingest_state set mb_backoff_until = now() + interval '30 seconds' where id = 1;
    return '{}';
  end if;

  if p_kind = 'mb_search' then
    if p_status between 400 and 499 then
      update genres set seed_total = 0, seeded_at = now() where id = p_genre_id;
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

    insert into artist_tags_raw (artist_id, source, tag, weight)
    select c.id, 'musicbrainz', t->>'name', max((t->>'count')::real)
    from jsonb_array_elements(coalesce(j->'artists', '[]'::jsonb)) a
    join catalog_artists c on c.id = any(v_ids) and c.mbid::text = a->>'id'
    cross join lateral jsonb_array_elements(coalesce(a->'tags', '[]'::jsonb)) t
    where coalesce(t->>'name', '') <> '' and coalesce((t->>'count')::int, 0) > 0
    group by c.id, t->>'name'
    on conflict (artist_id, source, tag) do update set weight = excluded.weight, fetched_at = now();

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
    if p_status = 404 then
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

  elsif p_kind in ('lfm_seed', 'lfm_tags', 'lfm_info') then
    if p_status in (429, 500, 502, 503, 504) then
      update ingest_state set lfm_backoff_until = now() + interval '30 seconds' where id = 1;
      return '{}';
    end if;
    j := p_content::jsonb;
    if j ? 'error' then
      v_err := (j->>'error')::int;
      if v_err in (8, 11, 16, 29) then
        update ingest_state set lfm_backoff_until = now() + interval '60 seconds' where id = 1;
        return '{}';
      elsif p_kind = 'lfm_seed' then
        update genres set lfm_seed_pages = 0 where id = p_genre_id;            -- unknown tag: stop
        return '{}';
      elsif v_err = 6 and not coalesce(p_by_name, false) then
        update catalog_artists set lfm_by_name = true where id = p_artist_id;  -- retry by name
        return '{}';
      end if;
      update catalog_artists
         set lfm_tags_done = lfm_tags_done or p_kind = 'lfm_tags',
             lfm_info_done = lfm_info_done or p_kind = 'lfm_info'
       where id = p_artist_id;
      return array[p_artist_id];
    end if;

    if p_kind = 'lfm_seed' then
      -- popularity-ranked artists for the tag; only those Last.fm can link to an MBID
      with x as (
        select distinct on (e->>'mbid') e as a
        from jsonb_array_elements(case jsonb_typeof(j->'topartists'->'artist')
                                    when 'array'  then j->'topartists'->'artist'
                                    when 'object' then jsonb_build_array(j->'topartists'->'artist')
                                    else '[]'::jsonb end) e
        where e->>'mbid' ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
          and coalesce(e->>'name', '') <> ''),
      up as (
        insert into catalog_artists as c (mbid, name, seeded_from_genre_id)
        select (a->>'mbid')::uuid, a->>'name', p_genre_id from x
        on conflict (mbid) do update set name = c.name
        returning c.id)
      select coalesce(array_agg(id), '{}') into v_ids from up;

      insert into artist_tags_raw (artist_id, source, tag, weight)
      select x.id, 'lastfm', coalesce(g.lfm_tag, g.mb_tag), 1
      from unnest(v_ids) as x(id), genres g
      where g.id = p_genre_id and coalesce(g.lfm_tag, g.mb_tag) is not null
      on conflict (artist_id, source, tag) do nothing;

      update genres
         set lfm_seed_page  = greatest(lfm_seed_page, coalesce(p_offset, 1)),
             lfm_seed_pages = coalesce((j->'topartists'->'@attr'->>'totalPages')::int, 0)
       where id = p_genre_id;
      return v_ids;

    elsif p_kind = 'lfm_tags' then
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

  elsif p_kind = 'wd_facts' then
    if p_status in (429, 503) then
      update ingest_state set wd_backoff_until = now() + interval '60 seconds' where id = 1;
      return '{}';
    elsif p_status <> 200 then
      raise exception 'wikidata http %', p_status;
    end if;
    j := p_content::jsonb;
    with b as (
      select r->'mbid'->>'value' as mbid,
             iso_country(coalesce(r->'cc'->>'value', r->'cc2'->>'value')) as cc,
             year_of(coalesce(r->'inc'->>'value', r->'birth'->>'value')) as y1,
             year_of(coalesce(r->'dis'->>'value', r->'death'->>'value')) as y2
      from jsonb_array_elements(coalesce(j->'results'->'bindings', '[]'::jsonb)) r),
    agg as (select mbid, min(cc) as cc, min(y1) as y1, max(y2) as y2 from b group by mbid)
    update catalog_artists c set
      country    = coalesce(c.country, agg.cc),
      begin_year = coalesce(c.begin_year, agg.y1),
      end_year   = coalesce(c.end_year, case when agg.y2 >= coalesce(c.begin_year, agg.y1, 0) then agg.y2 end)
    from agg
    where c.id = any(p_artist_ids) and c.mbid::text = agg.mbid;
    update catalog_artists set wd_done = true where id = any(p_artist_ids);
    return p_artist_ids;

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
-- tick(): Last.fm seeds + Wikidata batches added
-- ---------------------------------------------------------------------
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
  v_batch   bigint[];
  v_mbids   text;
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
    select q.id, q.kind, q.genre_id, q.artist_id, q.req_offset, q.by_name, q.artist_ids,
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
                            r.status_code, r.content, r.timed_out, r.error_msg, r.artist_ids);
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
      delete from net._http_response where id = r.resp_id;
    exception when others then null;
    end;
  end loop;

  with lost as (
    update ingest_requests set status = 'failed', error = 'no response', done_at = now()
     where status = 'sent' and sent_at < now() - interval '2 minutes'
     returning artist_id)
  update catalog_artists set enrich_attempts = enrich_attempts + 1
   where id in (select artist_id from lost where artist_id is not null);

  update catalog_artists
     set mb_done = true, lfm_tags_done = true, lfm_info_done = true, dc_done = true, wd_done = true,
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

  -- 2b. Last.fm: one genre seed page + tags/listeners for a couple of artists
  if cfg.lastfm_api_key is not null
     and coalesce(st.lfm_backoff_until, '-infinity'::timestamptz) <= now() then
    g := null;
    select * into g from genres gg
     where coalesce(gg.lfm_tag, gg.mb_tag) is not null
       and gg.lfm_seed_page < least(coalesce(gg.lfm_seed_pages, cfg.lfm_seed_pages), cfg.lfm_seed_pages)
       and not exists (select 1 from ingest_requests q
                        where q.genre_id = gg.id and q.kind = 'lfm_seed' and q.status = 'sent')
     order by gg.lfm_seed_page, gg.depth desc, gg.id
     limit 1;
    if g.id is not null then
      v_req := net.http_get(
        url => 'https://ws.audioscrobbler.com/2.0/',
        params => jsonb_build_object('method', 'tag.gettopartists', 'tag', coalesce(g.lfm_tag, g.mb_tag),
                                     'limit', '50', 'page', (g.lfm_seed_page + 1)::text,
                                     'api_key', cfg.lastfm_api_key, 'format', 'json'),
        headers => jsonb_build_object('User-Agent', cfg.user_agent),
        timeout_milliseconds => 20000);
      insert into ingest_requests (source, kind, genre_id, req_offset, request_id)
      values ('lastfm', 'lfm_seed', g.id, g.lfm_seed_page + 1, v_req);
      v_sent := v_sent + 1;
    end if;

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

  -- 2c. Wikidata: country + active years for a batch of artists ---------
  if coalesce(st.wd_backoff_until, '-infinity'::timestamptz) <= now()
     and not exists (select 1 from ingest_requests where source = 'wikidata' and status = 'sent')
     and coalesce((select max(sent_at) from ingest_requests where source = 'wikidata'), '-infinity'::timestamptz)
         <= now() - make_interval(secs => cfg.wd_gap_ms / 1000.0)
  then
    select array_agg(id), string_agg('"' || mbid::text || '"', ' ')
      into v_batch, v_mbids
      from (select id, mbid from catalog_artists where not wd_done
            order by popularity desc, id limit cfg.wd_batch) s;
    if v_batch is not null then
      v_req := net.http_get(
        url => 'https://query.wikidata.org/sparql',
        params => jsonb_build_object('format', 'json', 'query',
          'SELECT ?mbid ?cc ?cc2 ?inc ?dis ?birth ?death WHERE { VALUES ?mbid { ' || v_mbids || ' } '
          || '?item wdt:P434 ?mbid . '
          || 'OPTIONAL { ?item wdt:P495/wdt:P297 ?cc . } OPTIONAL { ?item wdt:P27/wdt:P297 ?cc2 . } '
          || 'OPTIONAL { ?item wdt:P571 ?inc . } OPTIONAL { ?item wdt:P576 ?dis . } '
          || 'OPTIONAL { ?item wdt:P569 ?birth . } OPTIONAL { ?item wdt:P570 ?death . } }'),
        headers => jsonb_build_object('User-Agent', cfg.user_agent, 'Accept', 'application/sparql-results+json'),
        timeout_milliseconds => 30000);
      insert into ingest_requests (source, kind, artist_ids, request_id)
      values ('wikidata', 'wd_facts', v_batch, v_req);
      v_sent := v_sent + 1;
    end if;
  end if;

  -- 2d. Discogs: only with a personal access token ------------------------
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
       and c.lfm_tags_done and c.lfm_info_done and c.wd_done and (c.dc_done or v_token is null);
  end if;

  update ingest_state
     set last_tick_at = now(),
         last_result = jsonb_build_object('collected', v_got, 'sent', v_sent, 'touched', cardinality(v_touched))
   where id = 1;
  return jsonb_build_object('collected', v_got, 'sent', v_sent, 'touched', cardinality(v_touched));
end $$;

create or replace function public.ingest_status()
returns jsonb language sql stable
set search_path = public
as $$
  select jsonb_build_object(
    'artists',            (select count(*) from catalog_artists),
    'with_genres',        (select count(*) from catalog_artists where cardinality(genre_ids) > 0),
    'with_country',       (select count(*) from catalog_artists where country is not null),
    'mb_pending',         (select count(*) from catalog_artists where not mb_done),
    'lastfm_pending',     (select count(*) from catalog_artists where not (lfm_tags_done and lfm_info_done)),
    'wikidata_pending',   (select count(*) from catalog_artists where not wd_done),
    'discogs_pending',    (select count(*) from catalog_artists where not dc_done),
    'genres_lfm_unseeded',(select count(*) from genres where lfm_seed_page = 0),
    'genres_mb_unseeded', (select count(*) from genres where seed_total is null),
    'requests_last_10min',(select jsonb_object_agg(k, n) from (
                             select source || ':' || status || ':' || coalesce(http_status::text, '-') as k, count(*) as n
                             from ingest_requests where sent_at > now() - interval '10 minutes' group by 1) s),
    'last_errors',        (select jsonb_agg(e) from (
                             select kind, http_status, error from ingest_requests
                             where status = 'failed' order by id desc limit 5) e),
    'state',              (select to_jsonb(s) from ingest_state s where id = 1),
    'in_review',          (select count(*) from genre_review_queue),
    'top_unmapped',       (select jsonb_agg(u) from (
                             select tag_norm, uses from unmapped_tags order by uses desc limit 15) u))
$$;

revoke execute on function public.ingest_apply(text, int, bigint, int, boolean, int, text, boolean, text, bigint[])
  from public, anon, authenticated;
revoke execute on function public.ingest_tick(), public.ingest_status() from public, anon, authenticated;
