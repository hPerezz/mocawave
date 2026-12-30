-- Every analysis ever made of a recording, side by side: what made it, which version, and when. Nothing is written over.
-- Anyone on the list finds what somebody else already worked out for the same audio, and does not have to do it again.
-- It takes the place of track_analyses, which kept only the last one.
create table mocawave.analyses (
    id uuid primary key default gen_random_uuid(),
    track_id uuid not null references mocawave.tracks (id) on delete cascade,
    kind text not null check (kind in ('metadata', 'sections', 'energy', 'sound', 'loudness', 'heard', 'groove', 'waveform', 'overview', 'voices')),
    recipe text not null,                   -- the program or model and its version: "gpt-6.3-astra/listen-1", "mocawave-cues/12"
    result text not null,                   -- a checksum of data, so the same answer is not kept twice
    data jsonb not null,
    made_at timestamptz,                    -- empty when it was made before Mocawave wrote this down
    added_by uuid not null default auth.uid() references auth.users (id),
    added_at timestamptz not null default now(),
    unique (track_id, kind, recipe, result)
);
create index on mocawave.analyses (added_by);

-- Read by everyone on the list, added by each, changed by nobody.
alter table mocawave.analyses enable row level security;
create policy "members read" on mocawave.analyses for select to authenticated using ((select mocawave.is_member()));
create policy "members add their own" on mocawave.analyses for insert to authenticated
    with check ((select mocawave.is_member()) and added_by = (select auth.uid()));
revoke all on mocawave.analyses from anon, authenticated;
grant select, insert on mocawave.analyses to authenticated;
grant select, insert, update, delete on mocawave.analyses to service_role;

-- The newest of each kind.
create view mocawave.latest_analyses with (security_invoker = true) as
    select distinct on (track_id, kind) * from mocawave.analyses order by track_id, kind, coalesce(made_at, added_at) desc, added_at desc;
revoke all on mocawave.latest_analyses from anon, authenticated;
grant select on mocawave.latest_analyses to authenticated, service_role;

-- Markers and beat grids somebody corrected by hand are theirs, like their tags.
alter table mocawave.track_tags add column cues jsonb;
