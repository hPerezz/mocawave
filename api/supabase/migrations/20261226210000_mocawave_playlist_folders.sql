-- Playlists can be kept in folders. A folder is only its name on each playlist, and older versions of the app never write this column.
alter table mocawave.playlists add column folder text;   -- null: in no folder
