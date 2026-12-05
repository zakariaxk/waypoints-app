-- MEET-17 / SAFE-2 / SEC-1 follow-up to 20261117130000 and the L75/L80/L82 triggers.
--
-- 1. meet_comments_read was `using (true)`: any signed-in user could read the thread of a
--    friends-only, team, or private meet, a blocked user's comments, and a suspended
--    author's comments. Reads now follow the meet's visibility, blocks, and suspension,
--    like post_comments_read.
-- 2. meet_comments had no suspended_write_guard trigger (every RLS table carries one).
-- 3. Client ids: the column grant withheld `id`, unlike post_comments (20261115120000).
-- 4. guide_votes_count, on_price_drop_notify, and ach_loops are SECURITY DEFINER trigger
--    functions that kept Supabase's default EXECUTE grant to anon. Trigger functions need
--    no EXECUTE grant at all, so revoke it from every client role.

drop policy meet_comments_read on public.meet_comments;
create policy meet_comments_read on public.meet_comments
  for select to authenticated
  using (
    public.content_visible(author_id, null)
    and not public.is_blocked_pair(author_id, auth.uid())
    and public.can_read_meet(meet_id)
  );

create trigger suspended_write_guard before insert or update on public.meet_comments
  for each row execute function public.suspended_write_guard();

grant insert (id) on public.meet_comments to authenticated;

revoke execute on function public.guide_votes_count() from public, anon, authenticated;
revoke execute on function public.on_price_drop_notify() from public, anon, authenticated;
revoke execute on function public.ach_loops() from public, anon, authenticated;
