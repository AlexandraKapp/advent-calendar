-- Emoji-Türchen (Frage, Caption, Foto, Zeichnen, Tattoo): Abgabe bis 18 Uhr.
-- Ab 18 Uhr keine neuen Beiträge mehr; dafür sehen ALLE die Beiträge und können Emojis vergeben (bis Mitternacht, sonst −1).

create or replace function public.reaktions_tag(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from doors where day = d and kind in ('frage', 'meme', 'foto', 'zeichnen', 'frei'));
$$;
create or replace function public.abgabe_zu(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select public.reaktions_tag(d) and now() >= public.door_open_at(d) + interval '18 hours';
$$;
grant execute on function public.reaktions_tag(int), public.abgabe_zu(int) to authenticated;

-- Abgabe nach 18 Uhr ablehnen, Countdown nach 18 Uhr nicht mehr starten
CREATE OR REPLACE FUNCTION public.answers_quiz_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if public.quiz_open(new.day) then raise exception 'Die Emojis konnten nur bis 18 Uhr abgegeben werden'; end if;
  if public.abgabe_zu(new.day) then raise exception 'Abgeben ging nur bis 18 Uhr'; end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.posts_quiz_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if public.abgabe_zu(new.day) then raise exception 'Abgeben ging nur bis 18 Uhr'; end if;
  if exists (select 1 from doors where day = new.day and kind = 'montag') then
    if quiz_open(new.day) then raise exception 'Zeichnungen gehen nur bis 18 Uhr'; end if;
    if not exists (select 1 from montag_assign where day = new.day and user_id = new.user_id) then raise exception 'Du hast noch keinen Begriff'; end if;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.start_door(d integer)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c int; t timestamptz;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  select countdown into c from doors where day = d;
  if c is null then return null; end if;
  if not (is_admin() or (door_is_open(d) and not door_is_revealed(d))) then raise exception 'Dieses Türchen ist gerade nicht offen'; end if;
  if quiz_open(d) then raise exception 'Die Emojis konnten nur bis 18 Uhr abgegeben werden'; end if;
  if abgabe_zu(d) then raise exception 'Abgeben ging nur bis 18 Uhr'; end if;
  insert into door_starts (day, user_id) values (d, auth.uid()) on conflict do nothing;
  select started_at into t from door_starts where day = d and user_id = auth.uid();
  return greatest(0, round(c - extract(epoch from now() - t), 1));
end $function$;

-- Reagieren: ab 18 Uhr dürfen alle (nicht nur wer selbst abgegeben hat)
CREATE OR REPLACE FUNCTION public.react(d integer, a uuid, p uuid, e text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  me uuid := auth.uid();
  author uuid;
begin
  if me is null or not exists (select 1 from profiles where id = me) then raise exception 'Nicht angemeldet'; end if;
  if not reaction_kind_ok(d) then raise exception 'Hier gibt es keine Reaktionen'; end if;
  if not public.is_reaction_emoji(e) then raise exception 'Bitte ein Emoji'; end if;
  if p is not null then
    select user_id into author from posts where id = p and day = d;
    if author is null then raise exception 'Beitrag nicht gefunden'; end if;
    if not (is_admin() or has_posted(d) or abgabe_zu(d) or door_is_revealed(d) or door_is_open(24)) then raise exception 'Erst selbst mitmachen'; end if;
  else
    select user_id into author from answers where day = d and user_id = a;
    if author is null then raise exception 'Antwort nicht gefunden'; end if;
    if not (is_admin() or has_answered(d) or abgabe_zu(d) or door_is_revealed(d)) then raise exception 'Erst selbst mitmachen'; end if;
  end if;
  if author = me then raise exception 'Auf die eigene Antwort kann man nicht reagieren'; end if;

  delete from reactions r where r.day = d and r.author_id = author and r.post_id is not distinct from p
    and r.user_id = me and r.emoji = e;
  if found then return false; end if;
  -- höchstens 3 verschiedene Emojis pro Person und Antwort
  if (select count(*) from reactions r where r.day = d and r.author_id = author and r.post_id is not distinct from p and r.user_id = me) >= 3 then
    raise exception 'Höchstens 3 Reaktionen pro Antwort';
  end if;
  insert into reactions (day, author_id, post_id, user_id, emoji) values (d, author, p, me, e);
  return true;
end $function$;

-- Ab 18 Uhr sieht jede Person die Beiträge, die Zulosung ({person}) und die Frage
drop policy if exists "Antworten sehen nach eigener Antwort" on public.answers;
create policy "Antworten sehen nach eigener Antwort" on public.answers for select to authenticated using (
  user_id = auth.uid() or public.is_admin() or public.has_answered(day) or public.door_is_revealed(day) or public.abgabe_zu(day));
drop policy if exists "Galerie nach eigenem Beitrag" on public.posts;
create policy "Galerie nach eigenem Beitrag" on public.posts for select to authenticated using (
  user_id = auth.uid() or public.door_is_revealed(day) or public.door_is_open(24) or public.quiz_open(day) or public.abgabe_zu(day)
  or (not public.is_quiz(day) and (public.is_admin() or public.has_posted(day) or public.countdown_over(day))));
drop policy if exists "Zuteilung ansehen" on public.door_assignments;
create policy "Zuteilung ansehen" on public.door_assignments for select to authenticated using (
  user_id = auth.uid() or public.door_is_revealed(day) or public.door_is_open(24) or public.abgabe_zu(day)
  or (not public.is_quiz(day) and (public.is_admin() or public.has_posted(day) or public.has_answered(day))));
drop policy if exists "Offene Türchen sehen" on public.doors;
create policy "Offene Türchen sehen" on public.doors for select to authenticated using (
  public.is_admin() or (public.door_is_open(day) and (countdown is null or public.door_is_revealed(day) or public.door_started(day)
  or public.quiz_open(day) or public.abgabe_zu(day))));

-- Übersicht: zusätzlich „Abgabe vorbei“
drop function if exists public.door_overview();
CREATE FUNCTION public.door_overview()
 RETURNS TABLE(day integer, kind text, is_open boolean, is_revealed boolean, done boolean, count integer, countdown integer, started boolean, quiz boolean, quiz_open boolean, abgabe_zu boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select d.day,
    case when public.is_admin() or public.door_is_open(d.day) then d.kind end,
    public.door_is_open(d.day), public.door_is_revealed(d.day),
    exists (select 1 from public.answers a where a.day = d.day and a.user_id = auth.uid())
      or exists (select 1 from public.posts p where p.day = d.day and p.user_id = auth.uid())
      or public.film_done(d.day),
    (select count(*)::int from public.answers a where a.day = d.day)
      + (select count(*)::int from public.posts p where p.day = d.day)
      + (select count(distinct f.user_id)::int from public.film_answers f where f.day = d.day),
    d.countdown,
    exists (select 1 from public.door_starts s where s.day = d.day and s.user_id = auth.uid()),
    public.is_quiz(d.day),
    public.quiz_open(d.day),
    public.abgabe_zu(d.day)
  from public.doors d
  where auth.uid() is not null
  order by d.day;
$function$;
revoke all on function public.door_overview() from public, anon;
grant execute on function public.door_overview() to authenticated;
