-- The files behind stems and MIDI: a private bucket, one folder per person.
--   mocawave/<user>/midi/<track>/<folder>/drums.mid
--   mocawave/<user>/stems/<track>/<folder>/vocals.flac
insert into storage.buckets (id, name, public, file_size_limit) values ('mocawave', 'mocawave', false, 157286400);

create policy "mocawave: only yours" on storage.objects for all to authenticated
    using (bucket_id = 'mocawave' and (storage.foldername(name))[1] = (select auth.uid())::text and (select mocawave.is_member()))
    with check (bucket_id = 'mocawave' and (storage.foldername(name))[1] = (select auth.uid())::text and (select mocawave.is_member()));

-- `folder` says where the files are on that computer; this says where they are in the bucket. Empty until all of them arrived.
alter table mocawave.stems add column cloud_folder text;
alter table mocawave.midi add column cloud_folder text;
