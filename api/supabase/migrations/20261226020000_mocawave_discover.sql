-- Discover: new music for somebody, found in what DJs played beside theirs.
-- Three tables are a cleaned copy of the set catalogue next door, read by everyone on the list and written by nobody but
-- refresh_discover(). The fourth is what each person answered, and only theirs.

-- Names as they are compared: "[012] Beyoncé & Jay-Z" and "BEYONCE, Jay Z" have to meet.
create function mocawave.discover_plain(words text) returns text language sql immutable parallel safe set search_path = '' as $$
    select btrim(regexp_replace(regexp_replace(lower(normalize(coalesce(words, ''), NFKD)), '[\u0300-\u036f''’`´]|(?<=[a-z])_(?=(s|m|t|d|re|ll|ve)\M)', '', 'g'), '[^[:alnum:]]+', ' ', 'g'))
$$;

create function mocawave.discover_names(words text) returns text[] language sql immutable parallel safe set search_path = '' as $$
    select coalesce(array_agg(distinct name order by name), '{}') from (
        select mocawave.discover_plain(piece) as name
        from regexp_split_to_table(coalesce(words, ''), '\s*[,&+;/]\s*|\s+(?:feat|ft|featuring|vs|pres|presents|and|x|b2b|with)\M\.?\s*', 'i') piece) names
    where length(name) > 1 and name not in ('id', 'unknown', 'unknown artist', 'various', 'various artists', 'va')
$$;

-- A title taken apart. `names` signed it, `people` are those and whoever sang on it or remixed it, `version` is empty for the
-- original, and `artist_shown` and `title_shown` are the two sides when a file only has "Band - Song".
create function mocawave.discover_song(artist text, title text, out names text[], out people text[], out base text, out version text,
                                       out artist_shown text, out title_shown text)
language plpgsql immutable parallel safe set search_path = '' as $$
declare
    who text := btrim(regexp_replace(coalesce(artist, ''), '^\s*((\[[^\]]*\]|\+)\s*)+', ''));
    what text := btrim(regexp_replace(coalesce(title, ''), '^\s*((\[[^\]]*\]|\+)\s*)+', ''));
    piece text; plain text; found text[] := '{}';
begin
    if mocawave.discover_names(who) = '{}' and what ~ '\s[-–—]\s' then      -- "Band - Song" in the title, and no artist
        who := btrim(substring(what from '^(.*?)\s[-–—]\s'));
        what := btrim(regexp_replace(what, '^.*?\s[-–—]\s', ''));
    elsif who <> '' and starts_with(lower(what), lower(who) || ' - ') then
        what := btrim(substr(what, length(who) + 4));
    end if;
    -- What files carry after the name: "(Extended Mix) 122", "[Clean] 6A 87", "(Awka Remix) MSTRD 16BIT".
    what := regexp_replace(what, '\s+\d{1,2}[AB]\s+\d{2,3}(\s*\(\d\))?\s*$', '');
    what := regexp_replace(what, '(\m(?:mix|remix|edit|version|dub|rework|bootleg|extended|clean|dirty)\s*[\)\]])\s+[^\(\[]+', '\1 ', 'gi');
    artist_shown := who; title_shown := btrim(what);
    who := regexp_replace(who, '\s*\([A-Z]{2,3}\)', '', 'g');                  -- JUNO (DE) is JUNO
    names := mocawave.discover_names(regexp_replace(who, '\s\(?(feat|ft|featuring)\M.*$', '', 'i'));
    people := mocawave.discover_names(who);
    what := regexp_replace(what, '\s[-–—]\s([^-–—]*\m(remaster|remastered|version|edit|mix|remix|dub|rework)\M[^-–—]*)$', ' (\1)', 'i');
    what := regexp_replace(what, '^\s*[\(\[]([^)\]]*)[\)\]]\s*(?=\S)', '\1 ');  -- "(I Just) Died": those are words of the title
    for piece in select m[1] from regexp_matches(what, '[\(\[]([^)\]]*)(?:[\)\]]|$)', 'g') m loop
        if piece ~* '^\s*(feat|ft|featuring|with|prod)\M' then
            people := people || mocawave.discover_names(regexp_replace(piece, '^\s*(featuring|feat|ft|with|prod)\M\.?\s*(by\s)?', '', 'i'));
            continue;
        end if;
        plain := btrim(regexp_replace(regexp_replace(mocawave.discover_plain(piece),
            '\m(original|extended|club|radio|album|single|full|length|main|remaster|remastered|digital|mix|remix|rmx|rework|edit|version|official|audio|video|explicit|clean|dirty|inch|7|12|(19|20)\d\d)\M', ' ', 'g'), '\s+', ' ', 'g'));
        if plain <> '' then
            found := found || plain;
            if piece ~* '\m(remix|rmx|rework|edit|mix|dub|interpretation|bootleg)\M' then
                people := people || mocawave.discover_names(regexp_replace(piece, '\m(original|extended|club|radio|vocal|instrumental|remix|rmx|rework|edit|mix|dub|interpretation|bootleg|remaster(ed)?|version)\M.*$', '', 'i'));
            end if;
        end if;
    end loop;
    base := regexp_replace(mocawave.discover_plain(regexp_replace(what, '[\(\[][^)\]]*([\)\]]|$)', ' ', 'g')), '\s+(original|extended|radio|club)\s+(mix|edit|version|remix)$', '');
    if base = '' then base := mocawave.discover_plain(what); end if;
    base := regexp_replace(base, '\s+(feat|ft|featuring)\s.*$', '');
    version := array_to_string(found, ' ');
    select coalesce(array_agg(distinct p order by p), '{}') into people from unnest(names || people) p;
end $$;

create table mocawave.discover_sets (
    id integer generated always as identity primary key,
    source_id uuid not null unique,         -- the set in the catalogue it came from
    same_as text not null unique,           -- the same set told twice counts once
    source text not null,
    url text,
    credit text,                            -- what the licence asks to show
    name text not null,
    djs text[] not null default '{}',
    show text not null,                     -- the programme or party: many nights of one are one witness
    played_on date,
    genres text[] not null default '{}',
    source_updated timestamptz not null
);

create table mocawave.discover_tracks (
    id integer generated always as identity primary key,
    names text[] not null,
    people text[] not null,
    base text not null,
    version text not null,
    artist text not null,                   -- as it is shown
    title text not null,
    label text,
    plays integer not null default 0,
    shows integer not null default 0,
    first_on date,
    last_on date,
    unique (names, base, version)
);

create table mocawave.discover_evidence (
    set_id integer not null references mocawave.discover_sets (id) on delete cascade,
    position integer not null,
    track_id integer not null references mocawave.discover_tracks (id) on delete cascade,
    primary key (set_id, position)
);

create table mocawave.discover_answers (
    owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
    names text[] not null,
    base text not null,
    version text not null,
    artist text not null,
    title text not null,
    answer text not null check (answer in ('keep', 'pass', 'have', 'not_now')),
    reason text check (length(reason) <= 500),
    origin text not null check (origin in ('sets', 'memory', 'web')),   -- who brought it, to know which one is right more often
    link text check (link ~ '^https://' and length(link) <= 500),
    answered_at timestamptz not null default now(),
    primary key (owner, names, base, version)
);

create index on mocawave.discover_tracks (base);
create index on mocawave.discover_tracks using gin (people);
create index on mocawave.discover_evidence (track_id);

do $$
declare name text;
begin
    foreach name in array array['discover_sets', 'discover_tracks', 'discover_evidence', 'discover_answers'] loop
        execute format('alter table mocawave.%I enable row level security', name);
        execute format('revoke all on mocawave.%I from anon, authenticated', name);
        execute format('grant select, insert, update, delete on mocawave.%I to service_role', name);
    end loop;
    foreach name in array array['discover_sets', 'discover_tracks', 'discover_evidence'] loop
        execute format('create policy "members read" on mocawave.%I for select to authenticated using ((select mocawave.is_member()))', name);
        execute format('grant select on mocawave.%I to authenticated', name);
    end loop;
end $$;
create policy "only yours" on mocawave.discover_answers for all to authenticated
    using ((select mocawave.is_member()) and owner = (select auth.uid())) with check ((select mocawave.is_member()) and owner = (select auth.uid()));
grant select, insert, update, delete on mocawave.discover_answers to authenticated;

-- Brings sets that are new or changed, `batch` at a time, and answers with how many are still waiting. It only reads the
-- catalogue. Run by whoever looks after the database; nobody signed in to the app can.
create function mocawave.refresh_discover(batch integer default 500) returns integer language plpgsql set search_path = '' as $$
declare waiting integer; done uuid[]; touched integer[];
begin
    create temp table if not exists discover_todo (source_id uuid, dup text) on commit drop;
    truncate pg_temp.discover_todo;
    insert into pg_temp.discover_todo
        select distinct on (coalesce(s.dup_group, s.id::text)) s.id, coalesce(s.dup_group, s.id::text)
        from channel_tv.catalog_sets s
        join channel_tv.catalog_sources o on o.id = s.source and o.allowed
        left join mocawave.discover_sets d on d.source_id = s.id
        where s.identified_count > 1 and (d.id is null or d.source_updated < s.updated_at)
          and not exists (select 1 from mocawave.discover_sets x where x.same_as = coalesce(s.dup_group, s.id::text) and x.source_id <> s.id)
        order by coalesce(s.dup_group, s.id::text), s.identified_count desc, s.id;
    select count(*) into waiting from pg_temp.discover_todo;
    select array_agg(source_id) into done from (select source_id from pg_temp.discover_todo order by source_id limit batch) t;
    if done is null then return 0; end if;

    insert into mocawave.discover_sets (source_id, same_as, source, url, credit, name, djs, show, played_on, genres, source_updated)
        select s.id, coalesce(s.dup_group, s.id::text), s.source, s.source_url, o.attribution, s.name, coalesce(s.djs, '{}'),
               coalesce(nullif(mocawave.discover_plain(regexp_replace(coalesce(s.show, ''), '\d+', '', 'g')), ''), s.dj_key, s.id::text),
               s.set_date, coalesce(s.genres, '{}'), s.updated_at
        from channel_tv.catalog_sets s join channel_tv.catalog_sources o on o.id = s.source where s.id = any(done)
        on conflict (source_id) do update set source_updated = excluded.source_updated, name = excluded.name, djs = excluded.djs,
            show = excluded.show, played_on = excluded.played_on, genres = excluded.genres, url = excluded.url;

    create temp table if not exists discover_rows (set_id integer, pos integer, artist text, title text, label text, names text[], people text[], base text, version text) on commit drop;
    truncate pg_temp.discover_rows;
    insert into pg_temp.discover_rows
        select d.id, t.position, btrim(regexp_replace(t.artist, '^\s*((\[[^\]]*\]|\+)\s*)+', '')), btrim(t.title), t.label, p.names, p.people, p.base, p.version
        from channel_tv.catalog_set_tracks t join mocawave.discover_sets d on d.source_id = t.set_id
        cross join lateral mocawave.discover_song(t.artist, t.title) p
        where t.set_id = any(done) and not coalesce(t.is_id, false) and t.artist is not null and t.title is not null
          and p.names <> '{}' and p.base not in ('', 'id', 'unknown');
    insert into mocawave.discover_tracks (names, people, base, version, artist, title, label)
        select distinct on (names, base, version) names, people, base, version, artist, title, label from pg_temp.discover_rows
        order by names, base, version, label nulls last on conflict (names, base, version) do nothing;

    select array_agg(distinct e.track_id) into touched from mocawave.discover_evidence e join mocawave.discover_sets d on d.id = e.set_id where d.source_id = any(done);
    delete from mocawave.discover_evidence e using mocawave.discover_sets d where d.id = e.set_id and d.source_id = any(done);
    insert into mocawave.discover_evidence (set_id, position, track_id)
        select r.set_id, r.pos, t.id from pg_temp.discover_rows r join mocawave.discover_tracks t using (names, base, version)
        on conflict do nothing;
    select touched || array_agg(distinct e.track_id) into touched from mocawave.discover_evidence e join mocawave.discover_sets d on d.id = e.set_id where d.source_id = any(done);
    update mocawave.discover_tracks t set plays = n.plays, shows = n.shows, first_on = n.first_on, last_on = n.last_on
        from (select x.id, count(e.set_id) plays, count(distinct s.show) shows, min(s.played_on) first_on, max(s.played_on) last_on
              from unnest(touched) x(id) left join mocawave.discover_evidence e on e.track_id = x.id left join mocawave.discover_sets s on s.id = e.set_id group by x.id) n
        where t.id = n.id and (t.plays, t.shows, t.first_on, t.last_on) is distinct from (n.plays, n.shows, n.first_on, n.last_on);
    return greatest(0, waiting - cardinality(done));
end $$;
revoke execute on function mocawave.refresh_discover(integer) from public, anon, authenticated;

-- What follows runs as the person who asks, so it only ever sees their own tracks and answers.

-- Their tracks, with the stars, comments and tags they gave them.
create function mocawave.discover_mine() returns table (track_id uuid, artist text, title text, names text[], people text[], base text, version text, stars integer, comment text, genres text[])
language sql stable set search_path = '' as $$
    select t.id, p.artist_shown, p.title_shown, p.names, p.people, p.base, p.version,
           (g.edited -> 'opinion' ->> 'stars')::numeric::integer, g.edited -> 'opinion' ->> 'comment',
           array(select distinct w from (
               select jsonb_array_elements_text(j) w from (values (g.suggested -> 'genres'), (g.edited -> 'genres'),
                   ((select a.data -> 'tags' -> 'genres' from mocawave.latest_analyses a where a.track_id = t.id and a.kind = 'heard' limit 1))) v(j) where jsonb_typeof(j) = 'array'
               union all select a.data ->> 'fileGenre' from mocawave.latest_analyses a where a.track_id = t.id and a.kind = 'metadata') x where w <> '')
    from (select distinct f.track_id from mocawave.track_files f where f.owner = (select auth.uid())) mine
    join mocawave.tracks t on t.id = mine.track_id
    left join mocawave.track_tags g on g.track_id = t.id and g.owner = (select auth.uid())
    cross join lateral (   -- some files say "Song - Band": the catalogue knows which way round it is
        select w.* from (
            select 0 o, s.* from mocawave.discover_song(t.artist, t.title) s
            union all select 1, s.* from regexp_match(t.title, '^(.*?)\s[-–—]\s([^\(\[]*)(.*)$') m, mocawave.discover_song(m[2], m[1] || ' ' || m[3]) s where t.artist is null and m is not null) w
        order by (t.artist is null and exists (select 1 from mocawave.discover_tracks c where c.base = w.base and c.names && w.names)) desc, w.o limit 1) p
$$;

-- The sets with these names in them. It skips the row rules, which would keep it from using the index, so it asks who is
-- there itself and only touches the catalogue everyone on the list may read.
create function mocawave.discover_places(people text[]) returns table (set_id integer, who text) language sql stable security definer set search_path = '' as $$
    select e.set_id, p.who from mocawave.discover_tracks t cross join lateral unnest(t.people) p(who)
    join (select distinct unnest(discover_places.people) who) w on w.who = p.who join mocawave.discover_evidence e on e.track_id = t.id
    where t.people && discover_places.people and (select mocawave.is_member())
$$;

-- More like some tracks. The start is any mix of the person's own tracks (ids), songs by name, artists and genres they
-- have. look: 'vibe' what is played around them, 'after' what is played right after them, 'artists' one track per artist.
create function mocawave.discover_like(ids uuid[] default '{}', songs jsonb default '[]', artists text[] default '{}', genres text[] default '{}',
                                       look text default 'vibe', new_artists boolean default false, since integer default null, many integer default 40)
returns jsonb language sql stable set search_path = '' as $$
with mine as materialized (select * from mocawave.discover_mine()),
my_people as materialized (select coalesce(array_agg(distinct p), '{}') list from mine, unnest(mine.people) p),
asked as materialized (
    select coalesce((select array_agg(distinct n) from unnest(discover_like.artists) a, unnest(mocawave.discover_names(a)) n), '{}') names,
           array(select mocawave.discover_plain(g) from unnest(discover_like.genres) g where mocawave.discover_plain(g) <> '') genres),
seeds as materialized (
    select m.track_id, m.artist, m.title, m.names, m.people, m.base, m.stars, true as own,
           case m.stars when 5 then 1.5 when 4 then 1.25 when 3 then 0.8 when 2 then 0.3 when 1 then 0.1 else 1 end::float weight
    from mine m, asked where m.track_id = any(discover_like.ids) or m.people && asked.names
        or exists (select 1 from unnest(m.genres) g, unnest(asked.genres) w where ' ' || mocawave.discover_plain(g) || ' ' like '% ' || w || ' %')
    union all
    select null, p.artist_shown, p.title_shown, p.names, p.people, p.base, null, false, 1
    from jsonb_array_elements(discover_like.songs) s cross join lateral mocawave.discover_song(s ->> 'artist', s ->> 'title') p where p.base <> ''),
seed_people as materialized (
    select coalesce(array_agg(distinct p), '{}') list from (select unnest(s.people) p from seeds s union all select unnest(asked.names) from asked) x),
hits as materialized (
    select t.id, max(s.weight) weight, min(s.artist || ' - ' || s.title) label from seeds s join mocawave.discover_tracks t on t.base = s.base and t.names && s.names group by t.id),
spots as materialized (
    select e.set_id, e.position, h.weight, h.label from hits h join mocawave.discover_evidence e on e.track_id = h.id),
near_sets as materialized (   -- a set with several of them says more than a set with one
    select x.set_id, max(x.seeded) seeded, 1 + ln(count(distinct x.who)) about from (
        select s.set_id, s.weight seeded, s.label who from spots s
        union all select p.set_id, 0, p.who from mocawave.discover_places((select list from seed_people)) p) x
    join mocawave.discover_sets d on d.id = x.set_id
    where discover_like.since is null or d.played_on >= make_date(discover_like.since, 1, 1)
    group by x.set_id, d.played_on order by max(x.seeded) > 0 desc, count(distinct x.who) desc, d.played_on desc nulls last limit 600),   -- enough to choose from, and it answers in time
rows as materialized (
    select e.set_id, e.position, e.track_id, n.seeded, n.about, t.people && (select list from my_people) as mine
    from near_sets n join mocawave.discover_evidence e on e.set_id = n.set_id join mocawave.discover_tracks t on t.id = e.track_id),
kin as materialized (   -- a set with more of the person's own artists says more about them
    select set_id, max(about) * (0.6 + least(1, 3 * avg(mine::int))) as weight from rows group by set_id),
beside as materialized (
    select r.set_id, r.track_id, max(s.weight * case when discover_like.look = 'after' and s.position > r.position then 0.2 else 1 end) weight, min(s.label) label
    from spots s join rows r on r.set_id = s.set_id and abs(r.position - s.position) = 1 group by 1, 2),
shows as materialized (   -- one programme is one witness, however many nights it played the track
    select r.track_id, d.show, max(coalesce(b.weight, 0) * k.weight) beside, max(r.seeded * k.weight) same, max(k.weight) around
    from rows r join mocawave.discover_sets d on d.id = r.set_id join kin k on k.set_id = r.set_id left join beside b on b.set_id = r.set_id and b.track_id = r.track_id group by 1, 2),
sums as materialized (
    select track_id, sum(beside) / sqrt(t.shows + 3) b, sum(same) / sqrt(t.shows + 3) s, sum(around) / sqrt(t.shows + 3) a,
           count(*) filter (where beside > 0) nb, count(*) filter (where same > 0) ns, count(*) na, (array_agg(show order by beside desc, same desc, around desc, show))[1] main
    from shows join mocawave.discover_tracks t on t.id = track_id and t.shows > 0 group by track_id, t.shows),
tops as materialized (select nullif(max(b), 0) b, nullif(max(s), 0) s, nullif(max(a), 0) a from sums),
best as materialized (
    select u.*, coalesce(case when discover_like.look = 'after' then 6 else 1 end * u.b / tops.b, 0) + coalesce(2 * u.s / tops.s, 0) + coalesce(1 * u.a / tops.a, 0) as score
    from sums u cross join tops order by score desc, u.track_id limit 2000),
said as materialized (select * from mocawave.discover_answers where owner = (select auth.uid())),
scored as materialized (
    select t.*, u.nb, u.ns, u.na, u.main, t.people && (select list from my_people) known,
           u.score * case when (select count(*) from said where said.answer = 'pass' and said.names && t.names) >= 3 then 0.4 else 1 end   -- one no is about the track, three are about the artist
           * case when exists (select 1 from said where said.answer = 'keep' and said.names && t.names) then 1.2 else 1 end as score
    from best u join mocawave.discover_tracks t on t.id = u.track_id
    where not exists (select 1 from mine m where m.base = t.base and m.names && t.names and m.version = t.version)
      and not exists (select 1 from seeds s where s.base = t.base and s.names && t.names)
      and not exists (select 1 from said where said.base = t.base and said.names && t.names and (said.answer <> 'not_now' or said.answered_at > now() - interval '30 days'))
      and not (discover_like.new_artists and t.names && (select list from my_people))),
spread as (
    select *, row_number() over (partition by names[1] order by score desc, id) by_artist, row_number() over (partition by main order by score desc, id) by_show from scored),
picked as materialized (
    select * from spread where by_artist <= case when discover_like.look = 'artists' then 1 else 2 end and by_show <= greatest(3, least(discover_like.many, 60) / 8)
    order by score desc, id limit least(greatest(discover_like.many, 1), 60)),
listed as (
    select p.score, p.id, jsonb_strip_nulls(jsonb_build_object('id', 'd' || p.id, 'artist', p.artist, 'title', p.title, 'label', p.label,
        'beside', p.nb, 'same_set', p.ns, 'around', p.na, 'shows', p.shows, 'last', p.last_on, 'known_artist', case when p.known then true end,
        'have_version', (select m.artist || ' - ' || m.title from mine m where m.base = p.base and m.names && p.names limit 1),
        'seen', (select jsonb_agg(w.j) from (
            select jsonb_strip_nulls(jsonb_build_object('set', d.name, 'on', d.played_on, 'next_to', b.label, 'url', d.url, 'credit', d.credit)) j
            from mocawave.discover_evidence e join near_sets n on n.set_id = e.set_id join mocawave.discover_sets d on d.id = e.set_id
            left join beside b on b.set_id = e.set_id and b.track_id = e.track_id
            where e.track_id = p.id order by (b.label is not null) desc, n.seeded desc, d.played_on desc nulls last limit 2) w))) j
    from picked p)
select jsonb_build_object(
    'start', jsonb_build_object('tracks', (select count(*) from seeds), 'in_sets', (select count(distinct label) from hits), 'sets', (select count(*) from near_sets),
        'examples', (select jsonb_agg(x.j) from (select jsonb_strip_nulls(jsonb_build_object('artist', artist, 'title', title, 'stars', stars, 'own', own, 'track', track_id)) j from seeds order by weight desc, title limit 15) x)),
    'taste', jsonb_build_object(
        'loved', (select jsonb_agg(x.j) from (select jsonb_strip_nulls(jsonb_build_object('artist', artist, 'title', title, 'stars', stars, 'comment', nullif(comment, ''), 'track', track_id)) j from mine where stars >= 4 order by stars desc, title limit 15) x),
        'disliked', (select jsonb_agg(x.j) from (select jsonb_strip_nulls(jsonb_build_object('artist', artist, 'title', title, 'stars', stars, 'comment', nullif(comment, ''), 'track', track_id)) j from mine where stars <= 2 order by title limit 8) x),
        'genres', (select jsonb_agg(x.g) from (select g from mine, unnest(mine.genres) g where g !~* 'https?:' group by g order by count(*) desc, g limit 10) x),
        'kept', (select jsonb_agg(x.j) from (select artist || ' - ' || title j from said where answer = 'keep' order by answered_at desc limit 10) x),
        'passed', (select jsonb_agg(x.j) from (select artist || ' - ' || title || coalesce(' (' || reason || ')', '') j from said where answer = 'pass' order by answered_at desc limit 10) x)),
    'found', (select coalesce(jsonb_agg(j order by score desc, id), '[]') from listed))
$$;

-- Are these songs new to the person? [{"id": "d12"}, {"artist", "title"}], answered in the same order.
create function mocawave.discover_check(songs jsonb) returns jsonb language sql stable set search_path = '' as $$
with mine as materialized (select * from mocawave.discover_mine()),
asked as materialized (
    select a.n, coalesce(t.artist, a.s ->> 'artist') artist, coalesce(t.title, a.s ->> 'title') title, p.*
    from jsonb_array_elements(songs) with ordinality a(s, n)
    left join mocawave.discover_tracks t on 'd' || t.id = a.s ->> 'id'
    cross join lateral mocawave.discover_song(coalesce(t.artist, a.s ->> 'artist'), coalesce(t.title, a.s ->> 'title')) p)
select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('artist', q.artist, 'title', q.title, 'base', q.base, 'version', q.version, 'names', q.names,
    'id', (select 'd' || t.id from mocawave.discover_tracks t where t.base = q.base and t.names && q.names and t.version = q.version order by t.shows desc limit 1),
    'shows', (select max(t.shows) from mocawave.discover_tracks t where t.base = q.base and t.names && q.names and t.version = q.version),
    'have', (select m.artist || ' - ' || m.title from mine m where m.base = q.base and m.names && q.names and m.version = q.version limit 1),
    'have_version', (select m.artist || ' - ' || m.title from mine m where m.base = q.base and m.names && q.names and m.version <> q.version limit 1),
    'known_artist', (select true from mine m where m.people && q.names limit 1),
    'answer', (select a.answer from mocawave.discover_answers a where a.owner = (select auth.uid()) and a.base = q.base and a.names && q.names and a.version = q.version limit 1))) order by q.n), '[]')
from asked q
$$;

-- Keeps what the person said. answer 'undo' forgets it. [{"id" or "artist" and "title", "answer", "reason", "origin", "link"}]
create function mocawave.discover_answer(answers jsonb) returns jsonb language plpgsql set search_path = '' as $$
declare a jsonb; who text; what text; p record; told jsonb := '[]';
begin
    for a in select jsonb_array_elements(answers) loop
        who := a ->> 'artist'; what := a ->> 'title';
        if a ? 'id' then
            select t.artist, t.title into who, what from mocawave.discover_tracks t where 'd' || t.id = a ->> 'id';
        end if;
        select * into p from mocawave.discover_song(who, what);
        if coalesce(p.base, '') = '' or p.names = '{}' then
            told := told || jsonb_build_object('id', a ->> 'id', 'artist', who, 'title', what, 'answer', 'unknown');
            continue;
        end if;
        if a ->> 'answer' = 'undo' then
            delete from mocawave.discover_answers d where d.owner = (select auth.uid()) and d.names = p.names and d.base = p.base and d.version = p.version;
        else
            insert into mocawave.discover_answers (names, base, version, artist, title, answer, reason, origin, link)
                values (p.names, p.base, p.version, who, what, a ->> 'answer', nullif(a ->> 'reason', ''), coalesce(a ->> 'origin', case when a ? 'id' then 'sets' else 'memory' end), a ->> 'link')
                on conflict (owner, names, base, version) do update set answer = excluded.answer, reason = excluded.reason, answered_at = now(),
                    link = coalesce(excluded.link, mocawave.discover_answers.link);
        end if;
        told := told || jsonb_build_object('artist', who, 'title', what, 'answer', a ->> 'answer');
    end loop;
    return told;
end $$;

do $$
declare name text;
begin
    foreach name in array array['discover_plain(text)', 'discover_names(text)', 'discover_song(text, text)', 'discover_mine()', 'discover_places(text[])', 'discover_check(jsonb)', 'discover_answer(jsonb)',
                                'discover_like(uuid[], jsonb, text[], text[], text, boolean, integer, integer)'] loop
        execute format('revoke execute on function mocawave.%s from public, anon', name);
        execute format('grant execute on function mocawave.%s to authenticated, service_role', name);
    end loop;
end $$;
