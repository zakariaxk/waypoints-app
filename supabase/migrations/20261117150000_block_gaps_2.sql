-- SAFE-2 / SAFE-4 follow-up to 20261115150000 (block gaps): a blocked person's content
-- disappears in both directions, hidden or suspended content disappears for everyone.
-- The checks.sql coverage pass found four reads that skipped this:
--   roads_read and roads_in_bbox ignored blocks;
--   venue_notes_near (security definer) bypassed the block filter venue_notes_read got;
--   listings_read ignored blocks;
--   saved_listings (security definer) returned hidden, suspended, and blocked listings;
--   showdown_next_pair (security definer) served hidden cars, suspended owners' cars, and
--   cars across a block for voting.

drop policy roads_read on public.roads;
create policy roads_read on public.roads
  for select to authenticated
  using (
    public.content_visible(author_id, hidden_at)
    and not public.is_blocked_pair(author_id, auth.uid())
  );

drop policy listings_read on public.listings;
create policy listings_read on public.listings
  for select to authenticated
  using (
    public.content_visible(seller_id, hidden_at)
    and not public.is_blocked_pair(seller_id, auth.uid())
  );

create or replace function public.roads_in_bbox(min_lng double precision, min_lat double precision,
                                                max_lng double precision, max_lat double precision)
returns table (id uuid, author_id uuid, name text, length_m integer, path_geojson text,
               surface_avg numeric, scenery_avg numeric, traffic_avg numeric, rating_count integer,
               created_at timestamptz)
language sql stable security definer
set search_path = public, extensions, pg_temp
as $$
  select r.id, r.author_id, r.name, r.length_m, st_asgeojson(r.path, 6),
         round(avg(rr.surface), 1), round(avg(rr.scenery), 1), round(avg(rr.traffic), 1),
         count(rr.user_id)::int, r.created_at
  from public.roads r
  left join public.road_ratings rr on rr.road_id = r.id
  where auth.uid() is not null
    and r.path && st_makeenvelope(min_lng, min_lat, max_lng, max_lat, 4326)::geography
    and public.content_visible(r.author_id, r.hidden_at)
    and not public.is_blocked_pair(r.author_id, auth.uid())
  group by r.id
  limit 500;
$$;

create or replace function public.venue_notes_near(lng double precision, lat double precision, meters integer)
returns table (id uuid, author_id uuid, latitude double precision, longitude double precision,
               entrance public.entrance_grade, lot_size public.lot_size, lit boolean, note text,
               distance_m integer, created_at timestamptz)
language sql stable security definer
set search_path = public, extensions, pg_temp
as $$
  with here as (
    select st_setsrid(st_makepoint(lng, lat), 4326)::geography as g
  )
  select v.id, v.author_id, st_y(v.geom::geometry), st_x(v.geom::geometry),
         v.entrance, v.lot_size, v.lit, v.note,
         round(st_distance(v.geom, here.g))::int, v.created_at
  from public.venue_notes v, here
  where auth.uid() is not null
    and st_dwithin(v.geom, here.g, least(greatest(meters, 1), 50000))
    and public.content_visible(v.author_id, null)
    and not public.is_blocked_pair(v.author_id, auth.uid())
  order by st_distance(v.geom, here.g)
  limit 100;
$$;

create or replace function public.saved_listings(lim integer default 200)
returns setof public.listings
language sql stable security definer
set search_path = public, extensions, pg_temp
as $$
  select l.*
  from public.listings l
  join public.listing_saves s on s.listing_id = l.id and s.user_id = auth.uid()
  where auth.uid() is not null
    and public.content_visible(l.seller_id, l.hidden_at)
    and not public.is_blocked_pair(l.seller_id, auth.uid())
  order by s.created_at desc
  limit least(greatest(coalesce(saved_listings.lim, 200), 1), 500);
$$;

create or replace function public.showdown_next_pair(cls public.showdown_class)
returns table (a uuid, b uuid)
language sql security definer
set search_path = public, pg_temp
as $$
  select x.car_id, y.car_id
  from public.showdown_entries x
  join public.cars cx on cx.id = x.car_id
  join public.showdown_entries y
    on y.class = x.class
   and y.car_id > x.car_id
   and abs(x.rating - y.rating) <= 150
  join public.cars cy on cy.id = y.car_id
  where x.class = showdown_next_pair.cls
    and cx.owner_id is distinct from auth.uid()
    and cy.owner_id is distinct from auth.uid()
    and cx.hidden_at is null and cy.hidden_at is null
    and not public.is_suspended(cx.owner_id) and not public.is_suspended(cy.owner_id)
    and not public.is_blocked_pair(cx.owner_id, auth.uid())
    and not public.is_blocked_pair(cy.owner_id, auth.uid())
    and not exists (
      select 1 from public.showdown_votes v
      where v.voter_id = auth.uid()
        and v.car_lo = x.car_id
        and v.car_hi = y.car_id
    )
  order by random()
  limit 1;
$$;
