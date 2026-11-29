-- Gruppen-/Team-Tattoo (kind 'frei'): 5 Minuten Countdown.
-- Beiträge (Foto, Zeichnung, Text) nach Ablauf lehnt der Server ab (30 s Puffer fürs Hochladen).
-- Wer die Zeit verpasst hat, darf trotzdem die Galerie sehen.
update public.doors set countdown = 300 where kind = 'frei';

create or replace function public.countdown_over(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from door_starts s join doors t on t.day = s.day
    where s.day = d and s.user_id = auth.uid() and t.countdown is not null
      and now() > s.started_at + make_interval(secs => t.countdown));
$$;

create or replace function public.posts_countdown_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare c int; t timestamptz;
begin
  select countdown into c from doors where day = new.day;
  if c is null then return new; end if;
  select started_at into t from door_starts where day = new.day and user_id = new.user_id;
  if t is null then raise exception 'Bitte erst den Countdown starten'; end if;
  if now() > t + make_interval(secs => c + 30) then raise exception 'Die Zeit ist abgelaufen'; end if;
  return new;
end $$;
drop trigger if exists posts_countdown_guard on public.posts;
create trigger posts_countdown_guard before insert on public.posts
  for each row execute function public.posts_countdown_guard();

drop policy if exists "Galerie nach eigenem Beitrag" on public.posts;
create policy "Galerie nach eigenem Beitrag" on public.posts
  for select to authenticated using (
    user_id = auth.uid() or public.is_admin() or public.has_posted(day) or public.door_is_revealed(day)
    or public.door_is_open(24) or public.countdown_over(day)
  );
