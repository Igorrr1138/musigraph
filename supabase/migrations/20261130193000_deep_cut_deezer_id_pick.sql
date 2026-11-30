-- Deep cut: pick the main Deezer / Discogs page when MusicBrainz links several.
--
-- MusicBrainz often links one artist to several Deezer pages: the main page plus
-- duplicates created by distributors. The worker took the first link, and
-- MusicBrainz orders links by URL text, so "deezer.com/artist/316813311" (an empty
-- duplicate) won over "deezer.com/artist/892" (Coldplay's real page). The app then
-- showed no photo and "Play top tracks" played the duplicate.
--
-- Now the worker takes the smallest id among links that have not ended (the oldest
-- page is the main one), for Deezer and for Discogs alike.
--
-- Applied to the live database directly. Safe to re-run: the function is replaced
-- and the artists are queued for one more MusicBrainz lookup.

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
      -- MusicBrainz often links several Deezer pages (the main one plus duplicates);
      -- the oldest page, i.e. the smallest id, is the main one. Ended links are skipped.
      deezer_id   = coalesce((select min(substring(rel->'url'->>'resource' from 'deezer\.com/(?:[a-z]{2}/)?artist/([0-9]+)')::bigint)::text
                              from jsonb_array_elements(coalesce(j->'relations', '[]'::jsonb)) rel
                              where rel->'url'->>'resource' ~ 'deezer\.com/(?:[a-z]{2}/)?artist/[0-9]+'
                                and not coalesce((rel->>'ended')::boolean, false)), c.deezer_id),
      discogs_id  = coalesce((select min(substring(rel->'url'->>'resource' from 'discogs\.com/artist/([0-9]+)')::bigint)::text
                              from jsonb_array_elements(coalesce(j->'relations', '[]'::jsonb)) rel
                              where rel->'url'->>'resource' ~ 'discogs\.com/artist/[0-9]+'
                                and not coalesce((rel->>'ended')::boolean, false)), c.discogs_id),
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

-- Re-check every artist that already got a Deezer or Discogs id from MusicBrainz.
-- Ids with 8+ digits are most likely duplicates: clear them now, so the app falls
-- back to a live Deezer search by name until the re-lookup stores the right id.
-- The worker re-checks them first, most popular artists first.
update public.catalog_artists
   set mb_done   = false,
       deezer_id = case when deezer_id ~ '^[0-9]{8,}$' then null else deezer_id end
 where mb_done
   and (deezer_id is not null or discogs_id is not null);
