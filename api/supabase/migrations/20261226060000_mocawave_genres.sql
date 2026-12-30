-- What each artist plays. Shops say "Dance" for nearly everything. `tags` are the genres people gave the artist in MusicBrainz
-- (musicbrainz.org, CC BY-NC-SA 3.0: with credit, not for sale), as ListenBrainz tells them; empty when it knows none.
create table mocawave.discover_artists (
    who text primary key check (length(who) between 1 and 200),
    tags jsonb not null default '{}' check (jsonb_typeof(tags) = 'object' and pg_column_size(tags) < 4000),
    asked_at timestamptz not null default now()
);
alter table mocawave.discover_artists enable row level security;
revoke all on mocawave.discover_artists from anon, authenticated;
grant select, insert, update, delete on mocawave.discover_artists to service_role;

-- For each name: its tags (null when nobody asked yet, or long ago) and in how many sets of each genre it was played, with all of
-- them under ''. The row with no name counts every set.
create function mocawave.discover_people(names text[]) returns table (who text, tags jsonb, sets jsonb)
language sql stable security definer set search_path = '' as $$
    with asked as (select distinct n who from unnest(discover_people.names[1:300]) n where n <> ''),
    played as (select distinct p.who, p.set_id from mocawave.discover_places(discover_people.names[1:300]) p),
    counted as (
        select p.who, g.genre, count(*) n from played p join mocawave.discover_sets s on s.id = p.set_id
            cross join lateral unnest(s.genres || ''::text) g(genre) where cardinality(s.genres) > 0 group by 1, 2
        union all
        select '', g.genre, count(*) from mocawave.discover_sets s cross join lateral unnest(s.genres || ''::text) g(genre) where cardinality(s.genres) > 0 group by 2)
    select a.who, (select k.tags from mocawave.discover_artists k where k.who = a.who and k.asked_at > now() - interval '180 days'),
           coalesce((select jsonb_object_agg(c.genre, c.n) from counted c where c.who = a.who), '{}')
    from (select who from asked union all select '') a where (select mocawave.is_member())
$$;

-- What a member's Mocawave found out, for everyone: public names of artists and their genres, not who asked. A bad answer never empties what is known.
create function mocawave.discover_learn(people jsonb) returns integer language plpgsql security definer set search_path = '' as $$
declare done integer;
begin
    if not (select mocawave.is_member()) then raise exception 'not a member' using errcode = '42501'; end if;
    insert into mocawave.discover_artists as k (who, tags)
        select left(p.key, 200), p.value from jsonb_each(people) p where p.key <> '' and jsonb_typeof(p.value) = 'object' limit 100
        on conflict (who) do update set tags = case when excluded.tags = '{}' then k.tags else excluded.tags end, asked_at = now();
    get diagnostics done = row_count;
    return done;
end $$;

revoke execute on function mocawave.discover_people(text[]), mocawave.discover_learn(jsonb) from public, anon;
grant execute on function mocawave.discover_people(text[]), mocawave.discover_learn(jsonb) to authenticated, service_role;
