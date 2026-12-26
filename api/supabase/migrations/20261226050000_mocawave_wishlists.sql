-- More than one wishlist. A track that was kept is always in the Wishlist; `lists` names the others it is in, such as
-- "Afro" or "Remix ideas". A list exists while a track is in it.
alter table mocawave.discover_answers add column lists text[] not null default '{}' check (cardinality(lists) <= 30);

-- Names as the person already writes them: "afro" is their "Afro". The Wishlist itself needs no name.
create function mocawave.discover_lists(given jsonb) returns text[] language sql stable set search_path = '' as $$
    select coalesce(array_agg(coalesce(old.name, w.name) order by lower(w.name)), '{}') from (
        select distinct on (lower(c.name)) c.name from (
            select left(btrim(regexp_replace(x, '\s+', ' ', 'g')), 60) name from jsonb_array_elements_text(coalesce(given, '[]')) x) c
        where c.name <> '' and lower(c.name) <> 'wishlist' order by lower(c.name), c.name) w
    left join lateral (
        select l.name from mocawave.discover_answers d cross join lateral unnest(d.lists) l(name)
        where d.owner = (select auth.uid()) and lower(l.name) = lower(w.name) limit 1) old on true
$$;

-- As before, and `lists` puts a kept track in those lists too, `out_of` takes it out of them. Any other answer leaves them all.
create or replace function mocawave.discover_answer(answers jsonb) returns jsonb language plpgsql set search_path = '' as $$
declare a jsonb; who text; what text; p record; told jsonb := '[]'; put text[]; off text[]; now_in text[];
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
        now_in := '{}';
        if a ->> 'answer' = 'undo' then
            delete from mocawave.discover_answers d where d.owner = (select auth.uid()) and d.names = p.names and d.base = p.base and d.version = p.version;
        else
            off := mocawave.discover_lists(a -> 'out_of');
            put := case when a ->> 'answer' = 'keep' then array(select l from unnest(mocawave.discover_lists(a -> 'lists')) l where l <> all (off)) else '{}' end;
            insert into mocawave.discover_answers as d (names, base, version, artist, title, answer, reason, origin, link, lists)
                values (p.names, p.base, p.version, who, what, a ->> 'answer', nullif(a ->> 'reason', ''), coalesce(a ->> 'origin', case when a ? 'id' then 'sets' else 'memory' end), a ->> 'link', put)
                on conflict (owner, names, base, version) do update set answer = excluded.answer, reason = coalesce(excluded.reason, case when d.answer = excluded.answer then d.reason end),
                    answered_at = case when d.answer = 'keep' and excluded.answer = 'keep' then d.answered_at else now() end, link = coalesce(excluded.link, d.link),
                    lists = case when excluded.answer = 'keep' then array(select distinct l from unnest(d.lists || excluded.lists) l where l <> all (off) order by l) else '{}' end
                returning d.lists into now_in;
        end if;
        told := told || jsonb_build_object('artist', who, 'title', what, 'answer', a ->> 'answer', 'lists', to_jsonb(now_in));
    end loop;
    return told;
end $$;

-- A new name for a list, or none to undo the list: its tracks stay in the Wishlist. Two lists with one name become one.
create function mocawave.discover_rename(list text, new_name text default null) returns integer language plpgsql set search_path = '' as $$
declare target text; done integer;
begin
    target := case when lower(btrim(new_name)) = lower(btrim(list)) then left(btrim(new_name), 60) else (mocawave.discover_lists(jsonb_build_array(new_name)))[1] end;
    update mocawave.discover_answers d set lists = array(
            select distinct x.name from (select case when lower(l) = lower(btrim(list)) then target else l end name from unnest(d.lists) l) x where x.name is not null order by x.name)
        where d.owner = (select auth.uid()) and exists (select 1 from unnest(d.lists) l where lower(l) = lower(btrim(list)));
    get diagnostics done = row_count;
    return done;
end $$;

revoke execute on function mocawave.discover_lists(jsonb), mocawave.discover_rename(text, text) from public, anon;
grant execute on function mocawave.discover_lists(jsonb), mocawave.discover_rename(text, text) to authenticated, service_role;
