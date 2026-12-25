-- What Mocawave knows about music. Never the audio itself.
-- Shared by the people on the list: which recordings exist and what was heard in them.
-- Private to each person: files, sets, tags, stems and MIDI.

create table public.mocawave_members (
    user_id uuid primary key references auth.users (id) on delete cascade,
    added_at timestamptz not null default now()
);

create table public.tracks (
    id uuid primary key,
    audio_id text not null unique,          -- "flac:…": the audio alone, not its name or tags
    fingerprint text,                       -- for the same song in another format; not filled yet
    title text,
    artist text,
    seconds double precision,
    bpm double precision,
    camelot text,
    added_by uuid not null default auth.uid() references auth.users (id),
    created_at timestamptz not null default now()
);

create table public.track_analyses (
    track_id uuid not null references public.tracks (id) on delete cascade,
    kind text not null check (kind in ('metadata', 'sections', 'energy', 'sound', 'loudness', 'heard', 'groove', 'waveform', 'overview', 'voices')),
    data jsonb not null,
    made_by text,                           -- the model or program behind it
    added_by uuid not null default auth.uid() references auth.users (id),
    updated_at timestamptz not null default now(),
    primary key (track_id, kind)
);

create table public.track_files (
    owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
    track_id uuid not null references public.tracks (id) on delete cascade,
    path text not null,
    bytes bigint,
    format text,
    modified timestamptz,
    primary key (owner, path)
);

create table public.track_tags (
    owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
    track_id uuid not null references public.tracks (id) on delete cascade,
    suggested jsonb,
    edited jsonb,
    updated_at timestamptz not null default now(),
    primary key (owner, track_id)
);

create table public.stems (
    owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
    track_id uuid not null references public.tracks (id) on delete cascade,
    folder text not null,                   -- where the six files are; they stay on that computer
    model text,
    sample_rate integer,
    parts jsonb not null,
    made_at timestamptz,
    primary key (owner, folder)
);

create table public.midi (
    owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
    track_id uuid not null references public.tracks (id) on delete cascade,
    folder text not null,
    bpm double precision,
    bar_one double precision,
    parts jsonb,
    files jsonb not null,                   -- name -> the .mid itself, in base64
    made_at timestamptz,
    primary key (owner, folder)
);

create table public.sets (
    owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
    id uuid not null,
    name text not null,
    minutes integer,
    data jsonb not null,                    -- the set as the app keeps it, with track ids in place of paths
    updated_at timestamptz not null default now(),
    primary key (owner, id)
);

create table public.set_tracks (
    owner uuid not null default auth.uid(),
    set_id uuid not null,
    position integer not null,
    moment text,                            -- empty while the track waits on the bench
    benched boolean not null default false,
    track_id uuid not null references public.tracks (id),
    primary key (owner, set_id, benched, position),
    foreign key (owner, set_id) references public.sets (owner, id) on delete cascade
);

create table public.folders (
    owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
    id uuid not null,
    name text not null,
    why text,
    tracks uuid[] not null default '{}',
    updated_at timestamptz not null default now(),
    primary key (owner, id)
);

create index on public.track_analyses (added_by);
create index on public.tracks (added_by);
create index on public.track_files (track_id);
create index on public.track_tags (track_id);
create index on public.stems (track_id);
create index on public.midi (track_id);
create index on public.set_tracks (track_id);

-- Everything is closed until a rule opens it, and only to people on the list.
create function public.is_mocawave_member() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.mocawave_members where user_id = (select auth.uid())) $$;
revoke execute on function public.is_mocawave_member() from public, anon;
grant execute on function public.is_mocawave_member() to authenticated, service_role;

alter table public.mocawave_members enable row level security;
create policy "see yourself on the list" on public.mocawave_members for select to authenticated using (user_id = (select auth.uid()));

do $$
declare name text;
begin
    foreach name in array array['tracks', 'track_analyses'] loop
        execute format('alter table public.%I enable row level security', name);
        execute format('create policy "members read" on public.%I for select to authenticated using ((select public.is_mocawave_member()))', name);
        execute format('create policy "members add their own" on public.%I for insert to authenticated with check ((select public.is_mocawave_member()) and added_by = (select auth.uid()))', name);
        execute format('create policy "change what you added" on public.%I for update to authenticated using ((select public.is_mocawave_member()) and added_by = (select auth.uid())) with check (added_by = (select auth.uid()))', name);
    end loop;
    foreach name in array array['track_files', 'track_tags', 'stems', 'midi', 'sets', 'set_tracks', 'folders'] loop
        execute format('alter table public.%I enable row level security', name);
        execute format('create policy "only yours" on public.%I for all to authenticated using ((select public.is_mocawave_member()) and owner = (select auth.uid())) with check ((select public.is_mocawave_member()) and owner = (select auth.uid()))', name);
    end loop;
    foreach name in array array['mocawave_members', 'tracks', 'track_analyses', 'track_files', 'track_tags', 'stems', 'midi', 'sets', 'set_tracks', 'folders'] loop
        execute format('revoke all on public.%I from anon', name);
        execute format('revoke all on public.%I from authenticated', name);
        execute format('grant select, insert, update, delete on public.%I to service_role', name);
    end loop;
    execute 'grant select on public.mocawave_members to authenticated';
    execute 'grant select, insert, update on public.tracks, public.track_analyses to authenticated';
    execute 'grant select, insert, update, delete on public.track_files, public.track_tags, public.stems, public.midi, public.sets, public.set_tracks, public.folders to authenticated';
end $$;
