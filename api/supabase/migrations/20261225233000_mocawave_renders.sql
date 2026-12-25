-- Stems and MIDI, one copy for each recording and way of making them. Whoever makes it first leaves it here, and anyone
-- on the list with the same audio gets it ready, instead of spending minutes making it again.
-- mocawave.stems and mocawave.midi stay private: they say where the files are on each person's computer.
create table mocawave.renders (
    track_id uuid not null references mocawave.tracks (id) on delete cascade,
    kind text not null check (kind in ('stems', 'midi')),
    recipe text not null,                   -- the model, or the MIDI version and its tempo: "BS-Roformer-SW.ckpt", "midi-26@124.00000"
    folder text not null,                   -- in the bucket: <who made it>/<kind>/<track>/<folder>
    files jsonb not null,                   -- name in the bucket -> {"name", "bytes"}. Only these are shared
    manifest jsonb not null,                -- what the app needs to open it, without any path from the computer that made it
    made_at timestamptz,
    added_by uuid not null default auth.uid() references auth.users (id),
    added_at timestamptz not null default now(),
    primary key (track_id, kind, recipe),
    check (jsonb_typeof(files) = 'object' and files <> '{}'::jsonb)
);
create unique index on mocawave.renders (folder);
create index on mocawave.renders (added_by);

-- Read by everyone on the list, added by each and only from their own folder, changed by nobody.
alter table mocawave.renders enable row level security;
create policy "members read" on mocawave.renders for select to authenticated using ((select mocawave.is_member()));
create policy "members add their own" on mocawave.renders for insert to authenticated
    with check ((select mocawave.is_member()) and added_by = (select auth.uid())
        and folder ~ '^[^/]+/[^/]+/[^/]+/[^/]+$' and starts_with(folder, (select auth.uid())::text || '/' || kind || '/' || track_id::text || '/'));
revoke all on mocawave.renders from anon, authenticated;
grant select, insert on mocawave.renders to authenticated;
grant select, insert, update, delete on mocawave.renders to service_role;

-- The files named there can be read by the list too. Everything else in the bucket stays with its owner, and so does writing.
create policy "mocawave: members read what is shared" on storage.objects for select to authenticated
    using (bucket_id = 'mocawave' and (select mocawave.is_member()) and exists (
        select 1 from mocawave.renders r
        where r.folder = array_to_string((storage.foldername(objects.name))[1:4], '/') and r.files ? substr(objects.name, length(r.folder) + 2)));
