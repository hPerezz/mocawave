-- Joining by invitation. Whoever may invite makes a code in the app; the function mocawave-join turns it into an account.
-- The code is asked before anything else, so without one nobody learns which emails or names exist.

alter table mocawave.members
    add column username text unique check (username ~ '^[a-z0-9][a-z0-9._-]{2,23}$'),
    add column can_invite boolean not null default false;

create table mocawave.invites (
    code text primary key,
    places integer not null check (places >= 0),   -- how many people can still join with it
    made_by uuid not null references auth.users (id) on delete cascade,
    made_at timestamptz not null default now(),
    until timestamptz not null
);
alter table mocawave.invites enable row level security;   -- no rule: only the functions below reach it
grant select, insert, update, delete on mocawave.invites to service_role;

-- A new code: 10 people, 30 days.
create function mocawave.invite() returns text language plpgsql security definer set search_path to '' as $$
declare
    letters constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';   -- 32, none that looks like another
    drawn bytea := extensions.gen_random_bytes(10);
    made text := '';
begin
    if not exists (select 1 from mocawave.members where user_id = auth.uid() and can_invite) then
        raise exception 'not a host' using errcode = '42501';
    end if;
    for n in 0..9 loop
        made := made || case when n = 5 then '-' else '' end || substr(letters, get_byte(drawn, n) % 32 + 1, 1);
    end loop;
    insert into mocawave.invites (code, places, made_by, until) values (made, 10, auth.uid(), now() + interval '30 days');
    return made;
end $$;

-- What mocawave-join asks before making the account, and what it does after.
create function mocawave.can_join(code text, username text) returns text language sql stable security definer set search_path to '' as $$
    select case
        when not exists (select 1 from mocawave.invites i where i.code = can_join.code and i.places > 0 and i.until > now()) then 'bad_invite'
        when exists (select 1 from mocawave.members m where m.username = can_join.username) then 'name_taken'
        else 'ok' end
$$;

create function mocawave.join_with(person uuid, username text, code text) returns text language plpgsql security definer set search_path to '' as $$
begin
    if exists (select 1 from mocawave.members m where m.user_id = person) then return 'ok'; end if;
    update mocawave.invites i set places = i.places - 1 where i.code = join_with.code and i.places > 0 and i.until > now();
    if not found then return 'bad_invite'; end if;
    insert into mocawave.members (user_id, username) values (person, join_with.username);
    return 'ok';
exception when unique_violation then
    return 'name_taken';   -- the place in the invite comes back with it
end $$;

revoke all on function mocawave.invite(), mocawave.can_join(text, text), mocawave.join_with(uuid, text, text) from public, anon, authenticated;
grant execute on function mocawave.invite() to authenticated;
grant execute on function mocawave.can_join(text, text), mocawave.join_with(uuid, text, text) to service_role;
