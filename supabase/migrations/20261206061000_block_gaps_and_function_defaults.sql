-- T-S1: access gaps left open by wave T3.
--
-- 1. achievements were readable signed out; they now follow the owner's profile
--    (signed in, not blocked by the owner, owner not suspended).
-- 2. road_ratings, race_results and showdown_week_top ignored blocks: a blocked pair
--    no longer sees each other's rows. hazards_along deliberately still shows every
--    report: hiding a hazard because of who reported it is a safety risk.
-- 3. New functions in public were executable by anon by default (Postgres grants
--    EXECUTE to PUBLIC); every function anon may call is granted explicitly.

drop policy achievements_read on public.achievements;
create policy achievements_read on public.achievements
  for select to authenticated
  using (public.can_read_profile(user_id));

drop policy road_ratings_read on public.road_ratings;
create policy road_ratings_read on public.road_ratings
  for select to authenticated
  using (public.content_visible(user_id, null) and not public.is_blocked_pair(auth.uid(), user_id));

drop policy race_results_read on public.race_results;
create policy race_results_read on public.race_results
  for select to authenticated
  using (public.content_visible(user_id, null) and not public.is_blocked_pair(auth.uid(), user_id));

create or replace function public.showdown_week_top(
  cls public.showdown_class,
  week_start timestamptz default null,
  lim int default 50
)
returns table (car_id uuid, week_wins int)
language sql stable security definer
set search_path = public, pg_temp
as $$
  with bounds as (
    select coalesce(showdown_week_top.week_start,
                    date_trunc('week', now() at time zone 'utc') at time zone 'utc') as s
  )
  select e.car_id, count(*)::int as week_wins
  from public.showdown_votes v
  join public.showdown_entries e on e.car_id = v.winner_car_id
  join public.cars c on c.id = e.car_id
  cross join bounds b
  where e.class = showdown_week_top.cls
    and v.created_at >= b.s
    and v.created_at < b.s + interval '7 days'
    and c.hidden_at is null
    and not public.is_suspended(c.owner_id)
    and not public.is_blocked_pair(auth.uid(), c.owner_id)
  group by e.car_id, e.rating
  order by count(*) desc, e.rating desc, e.car_id
  limit least(greatest(coalesce(showdown_week_top.lim, 50), 1), 100);
$$;

alter default privileges for role postgres in schema public
  revoke execute on functions from public, anon;
-- Postgres also grants EXECUTE to PUBLIC through a global default, which a schema-level
-- revoke cannot remove; every function here lives in public, whose schema default above
-- still grants authenticated and service_role.
alter default privileges for role postgres revoke execute on functions from public;
