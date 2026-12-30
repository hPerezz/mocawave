-- Playlists made in Mocawave. They belong to the person, not to one computer: the app writes them here and reads them back.
create table mocawave.playlists (
    owner uuid not null default auth.uid() references auth.users (id) on delete cascade,
    id uuid not null,
    name text not null,
    tracks uuid[] not null default '{}',    -- in order; mocawave.tracks says what each one is
    changed double precision not null,      -- when the person changed it, in seconds since 1970: the later version wins
    gone boolean not null default false,    -- deleted by the person, so another computer does not bring it back
    updated_at timestamptz not null default now(),
    primary key (owner, id)
);

alter table mocawave.playlists enable row level security;
create policy "only yours" on mocawave.playlists for all to authenticated
    using ((select mocawave.is_member()) and owner = (select auth.uid()))
    with check ((select mocawave.is_member()) and owner = (select auth.uid()));
revoke all on mocawave.playlists from anon, authenticated;
grant select, insert, update, delete on mocawave.playlists to authenticated, service_role;
