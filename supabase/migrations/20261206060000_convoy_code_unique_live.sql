-- T-G4: a join code is unique among live convoys only. Ended convoys keep their row
-- (the mirror) but free the code, so a reused code no longer fails the mirror write.
alter table public.convoys drop constraint convoys_join_code_key;
drop index public.convoys_live_idx;
create unique index convoys_live_code_key on public.convoys (join_code) where not ended;
