-- Countdown: Bei Fragen hat man ab dem Start 30 Sekunden zum Antworten (bei „3 Emojis“ 60).
-- Ohne Countdown: Haiku, Spiele (eigene Regeln), Foto-Challenges, Gruppen-Tattoo („frei“),
-- Zeichnen (hat schon „30 Sekunden ab dem ersten Strich“ über doors.seconds).
--
-- Ablauf:
--   1. Türchen öffnen → Startknopf. Die Frage selbst gibt der Server erst nach dem Start heraus.
--   2. start_door(d) merkt sich die Startzeit (nur einmal, ein zweites Öffnen startet nicht neu).
--   3. Wer nach Ablauf (plus 5 s Puffer fürs Netz) antwortet, bekommt „⏱“ gespeichert: keine Punkte,
--      aber der Versuch ist verbraucht und man sieht Lösung und Antworten der anderen.

alter table public.doors add column if not exists countdown int check (countdown between 5 and 600);

-- „3 Emojis“ (aufgabe) bekommt 60 Sekunden, alles andere 30
update public.doors set countdown = case when kind = 'aufgabe' then 60 else 30 end
where countdown is null
  and (kind in ('emoji', 'wort', 'schaetzen', 'aufgabe', 'meme')
       or (kind = 'frage' and question not ilike '%haiku%'));

create table if not exists public.door_starts (
  day        int not null references public.doors(day) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  started_at timestamptz not null default now(),
  primary key (day, user_id)
);
alter table public.door_starts enable row level security; -- keine Regeln: nur über die Funktionen unten

create or replace function public.door_started(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.door_starts where day = d and user_id = auth.uid());
$$;

-- Startet den Countdown (falls noch nicht gestartet) und liefert die verbleibenden Sekunden.
create or replace function public.start_door(d int) returns numeric
language plpgsql volatile security definer set search_path = public as $$
declare c int; t timestamptz;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  select countdown into c from doors where day = d;
  if c is null then return null; end if;
  if not (is_admin() or (door_is_open(d) and not door_is_revealed(d))) then raise exception 'Dieses Türchen ist gerade nicht offen'; end if;
  insert into door_starts (day, user_id) values (d, auth.uid()) on conflict do nothing;
  select started_at into t from door_starts where day = d and user_id = auth.uid();
  return greatest(0, round(c - extract(epoch from now() - t), 1));
end $$;
revoke all on function public.start_door(int) from public, anon;
grant execute on function public.start_door(int) to authenticated;

-- Türchen mit Countdown: Frage erst nach dem Start sichtbar (oder wenn der Tag vorbei ist).
drop policy if exists "Offene Türchen sehen" on public.doors;
create policy "Offene Türchen sehen" on public.doors
  for select to authenticated using (
    public.is_admin()
    or (public.door_is_open(day)
        and (countdown is null or public.door_is_revealed(day) or public.door_started(day)))
  );

-- Antwort nach Ablauf der Zeit → „⏱“. Ohne Start geht gar nichts.
create or replace function public.answers_countdown_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare c int; t timestamptz;
begin
  select countdown into c from doors where day = new.day;
  if c is null then return new; end if;
  select started_at into t from door_starts where day = new.day and user_id = new.user_id;
  if t is null then raise exception 'Bitte erst den Countdown starten'; end if;
  if now() > t + make_interval(secs => c + 5) then new.answer := '⏱'; end if;
  return new;
end $$;
drop trigger if exists answers_countdown_guard on public.answers;
create trigger answers_countdown_guard before insert on public.answers
  for each row execute function public.answers_countdown_guard();

-- Übersicht: zusätzlich Countdown und ob schon gestartet (Rückgabetyp ändert sich → neu anlegen)
drop function if exists public.door_overview();
create function public.door_overview()
returns table(day int, kind text, is_open boolean, is_revealed boolean, done boolean, count int, countdown int, started boolean)
language sql stable security definer set search_path = public as $$
  select d.day,
    case when public.is_admin() or public.door_is_open(d.day) then d.kind end,
    public.door_is_open(d.day), public.door_is_revealed(d.day),
    exists (select 1 from public.answers a where a.day = d.day and a.user_id = auth.uid())
      or exists (select 1 from public.posts p where p.day = d.day and p.user_id = auth.uid()),
    (select count(*)::int from public.answers a where a.day = d.day)
      + (select count(*)::int from public.posts p where p.day = d.day),
    d.countdown,
    exists (select 1 from public.door_starts s where s.day = d.day and s.user_id = auth.uid())
  from public.doors d
  where auth.uid() is not null
  order by d.day;
$$;
revoke all on function public.door_overview() from public, anon;
grant execute on function public.door_overview() to authenticated;

-- Wertung: „⏱“ (Zeit abgelaufen) zählt nicht als Mitmachen
create or replace function public.scoreboard()
returns table(user_id uuid, name text, punkte int, raetsel int, spiele int, mitmachen int, reaktionen int, is_me boolean)
language sql stable security definer set search_path = public as $$
  with
  richtig as (
    select a.user_id, 2 * count(*) as p
    from answers a join doors d on d.day = a.day join door_solutions s on s.day = a.day
    where d.kind in ('emoji', 'wort')
      and coalesce(a.override, answer_matches(a.answer, case when cardinality(s.accepted) > 0 then s.accepted else array[s.solution] end))
    group by a.user_id
  ),
  werte as (
    select a.user_id, a.day,
      case when d.kind = 'schaetzen' then abs(zahl_aus(a.answer) - zahl_aus(s.accepted[1]))
           else -zahl_aus(a.answer) end as w
    from answers a join doors d on d.day = a.day left join door_solutions s on s.day = a.day
    where d.kind in ('schaetzen', 'raten', 'spiel')
      and (d.kind = 'schaetzen' or zahl_aus(a.answer) > 0)
  ),
  plaetze as (
    select user_id, rank() over (partition by day order by w) as platz from werte where w is not null
  ),
  spiele as (
    select user_id, sum(4 - platz)::int as p from plaetze where platz <= 3 group by user_id
  ),
  mit as (
    select user_id, count(*) as p from (
      select a.user_id, a.day from answers a join doors d on d.day = a.day
        where d.kind in ('aufgabe', 'frage', 'meme') and a.answer <> '⏱'
      union
      select o.user_id, o.day from posts o join doors d on d.day = o.day where d.kind in ('foto', 'zeichnen', 'frei')
    ) x group by user_id
  ),
  reak as (
    select author_id as user_id, count(*) as p from reactions group by author_id
  )
  select pr.id, pr.name,
    (coalesce(r.p, 0) + coalesce(sp.p, 0) + coalesce(m.p, 0) + coalesce(rk.p, 0))::int,
    coalesce(r.p, 0)::int, coalesce(sp.p, 0)::int, coalesce(m.p, 0)::int, coalesce(rk.p, 0)::int,
    pr.id = auth.uid()
  from profiles pr
  left join richtig r on r.user_id = pr.id
  left join spiele sp on sp.user_id = pr.id
  left join mit m on m.user_id = pr.id
  left join reak rk on rk.user_id = pr.id
  where auth.uid() is not null and exists (select 1 from profiles where id = auth.uid())
  order by 3 desc, pr.name;
$$;

-- Reset löscht auch die Startzeiten
create or replace function public.admin_reset() returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Nur für Admins'; end if;
  delete from door_starts where true;
  delete from raten_runden where true;
  delete from door_assignments where true;
  delete from door_seen where true;
  delete from posts where true;
  delete from answers where true;
  update app_settings set reset_at = now() where id = 1;
end $$;
