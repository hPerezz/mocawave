-- The newest DJ sets come into Discover by themselves, every day from 08:00 to 08:58 UTC, a few at a time so the database
-- stays free for everybody else. It stops when the whole database, which is shared, passes 400 MB.
-- To turn it off: select cron.unschedule('mocawave-discover-daily');
create extension if not exists pg_cron with schema pg_catalog;

select cron.schedule('mocawave-discover-daily', '*/2 8 * * *', $$
    select case when pg_database_size(current_database()) < 400 * 1024 * 1024 then mocawave.refresh_discover(500) end
$$);
