-- Emoji-Quiz für „Beschreibe {person} in 3 Emojis“ (kind = 'aufgabe' mit {person}):
--   * Emojis abgeben bis 18 Uhr (mit Countdown).
--   * Ab 18 Uhr bis Mitternacht: Quiz. Man sieht die Emojis der anderen und tippt, wer gemeint ist
--     (alle Teilnehmenden als Auswahl). Ein Tipp pro Emoji-Reihe, sofort Auflösung.
--   * Tagesbestenliste: richtige Tipps + wie oft die eigenen Emojis richtig erraten wurden.
--     Platz 1–3 bekommt 3/2/1 Punkte (wie bei Spielen). Zählt erst nach Mitternacht.
-- Außerdem:
--   * Gleichstand überall in den Bestenlisten: wer zuerst fertig war, liegt vorn.
--   * Celebrity-Doppelgänger: ohne Countdown (man darf länger nachdenken).
--   * Caption this: 5 Minuten.

update public.doors set countdown = 300 where kind = 'meme';

update public.doors set countdown = null
where kind = 'frage' and (question ilike '%doppelg%' or question ilike '%look-alike%' or question ilike '%lookalike%');

create or replace function public.is_quiz(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from doors where day = d and kind = 'aufgabe' and question like '%{person}%');
$$;
create or replace function public.quiz_start(d int) returns timestamptz
language sql stable as $$ select public.door_open_at(d) + interval '18 hours'; $$;
create or replace function public.quiz_open(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_quiz(d) and now() >= public.quiz_start(d);
$$;

-- Emojis nur bis 18 Uhr
create or replace function public.answers_quiz_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.quiz_open(new.day) then raise exception 'Die Emojis konnten nur bis 18 Uhr abgegeben werden'; end if;
  return new;
end $$;
-- „0_“: läuft vor dem Countdown-Wächter (Trigger laufen alphabetisch), damit die richtige Meldung kommt
drop trigger if exists answers_0_quiz_guard on public.answers;
create trigger answers_0_quiz_guard before insert on public.answers
  for each row execute function public.answers_quiz_guard();

-- Wer wen beschreibt, ist beim Quiz die Lösung: vor Mitternacht sieht man nur die eigene Zuteilung
-- (auch als Admin, die spielt ja mit).
drop policy if exists "Zuteilung ansehen" on public.door_assignments;
create policy "Zuteilung ansehen" on public.door_assignments
  for select to authenticated using (
    user_id = auth.uid() or public.door_is_revealed(day) or public.door_is_open(24)
    or (not public.is_quiz(day) and (public.is_admin() or public.has_posted(day) or public.has_answered(day)))
  );

-- Frage ist ab 18 Uhr auch ohne Countdown-Start sichtbar (dann gibt es nur noch das Quiz)
drop policy if exists "Offene Türchen sehen" on public.doors;
create policy "Offene Türchen sehen" on public.doors
  for select to authenticated using (
    public.is_admin()
    or (public.door_is_open(day)
        and (countdown is null or public.door_is_revealed(day) or public.door_started(day) or public.quiz_open(day)))
  );

-- Countdown-Start geht beim Quiz-Türchen nur bis 18 Uhr
create or replace function public.start_door(d int) returns numeric
language plpgsql volatile security definer set search_path = public as $$
declare c int; t timestamptz;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  select countdown into c from doors where day = d;
  if c is null then return null; end if;
  if not (is_admin() or (door_is_open(d) and not door_is_revealed(d))) then raise exception 'Dieses Türchen ist gerade nicht offen'; end if;
  if quiz_open(d) then raise exception 'Die Emojis konnten nur bis 18 Uhr abgegeben werden'; end if;
  insert into door_starts (day, user_id) values (d, auth.uid()) on conflict do nothing;
  select started_at into t from door_starts where day = d and user_id = auth.uid();
  return greatest(0, round(c - extract(epoch from now() - t), 1));
end $$;

-- Tipps
create table if not exists public.quiz_guesses (
  day        int  not null references public.doors(day) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  author_id  uuid not null references public.profiles(id) on delete cascade,
  guess_id   uuid not null references public.profiles(id) on delete cascade,
  correct    boolean not null,
  created_at timestamptz not null default now(),
  primary key (day, user_id, author_id),
  check (user_id <> author_id)
);
alter table public.quiz_guesses enable row level security; -- nur über die Funktionen unten

-- Geheimes Salz, damit die Quiz-Karten nicht verraten, von wem sie sind
create table if not exists public.quiz_salt (id int primary key default 1 check (id = 1), salt text not null default gen_random_uuid()::text);
alter table public.quiz_salt enable row level security;
insert into public.quiz_salt (id) values (1) on conflict do nothing;

create or replace function public.quiz_key(d int, author uuid) returns text
language sql stable security definer set search_path = public as $$
  select md5(d::text || author::text || (select salt from quiz_salt where id = 1));
$$;
revoke all on function public.quiz_key(int, uuid) from public, anon, authenticated;

-- Alle zum Auswählen (inklusive man selbst: jemand kann ja einen selbst beschrieben haben)
create or replace function public.quiz_people(d int)
returns table (id uuid, name text, is_me boolean)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, p.id = auth.uid() from profiles p
  where auth.uid() is not null and public.quiz_open(d)
  order by p.name;
$$;

-- Die Emoji-Reihen der anderen, in fester zufälliger Reihenfolge, mit dem eigenen Tipp (falls schon getippt)
create or replace function public.quiz_items(d int)
returns table (k text, emojis text, guess_name text, correct boolean, target_name text)
language sql stable security definer set search_path = public as $$
  select quiz_key(d, a.user_id), a.answer, gp.name, g.correct,
         case when g.user_id is not null or door_is_revealed(d) then tp.name end
  from answers a
  join door_assignments da on da.day = a.day and da.user_id = a.user_id
  join profiles tp on tp.id = da.target_id
  left join quiz_guesses g on g.day = a.day and g.author_id = a.user_id and g.user_id = auth.uid()
  left join profiles gp on gp.id = g.guess_id
  where a.day = d and a.user_id <> auth.uid() and a.answer <> '⏱'
    and auth.uid() is not null and quiz_open(d)
  order by md5(a.user_id::text || auth.uid()::text);
$$;

-- Tipp abgeben: einmal pro Emoji-Reihe, nur zwischen 18 Uhr und Mitternacht
create or replace function public.quiz_guess(d int, k text, g uuid)
returns table (correct boolean, target_name text)
language plpgsql volatile security definer set search_path = public as $$
declare author uuid; tgt uuid;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if not quiz_open(d) or door_is_revealed(d) then raise exception 'Das Quiz läuft gerade nicht'; end if;
  select a.user_id into author from answers a where a.day = d and quiz_key(d, a.user_id) = k and a.answer <> '⏱';
  if author is null or author = auth.uid() then raise exception 'Unbekannte Karte'; end if;
  select target_id into tgt from door_assignments where day = d and user_id = author;
  insert into quiz_guesses (day, user_id, author_id, guess_id, correct)
  values (d, auth.uid(), author, g, g = tgt)
  on conflict (day, user_id, author_id) do nothing;
  return query select q.correct, p.name from quiz_guesses q join profiles p on p.id = tgt
    where q.day = d and q.user_id = auth.uid() and q.author_id = author;
end $$;

-- Tagesbestenliste des Quiz: vor Mitternacht nur die eigene Zeile, danach alle
create or replace function public.quiz_board(d int)
returns table (user_id uuid, name text, richtig int, erraten int, gesamt int, platz int, is_me boolean)
language sql stable security definer set search_path = public as $$
  with
  teil as (
    select user_id from answers where day = d and answer <> '⏱'
    union select user_id from quiz_guesses where day = d
  ),
  werte as (
    select t.user_id,
      (select count(*) from quiz_guesses g where g.day = d and g.user_id = t.user_id and g.correct)::int as richtig,
      (select count(*) from quiz_guesses g where g.day = d and g.author_id = t.user_id and g.correct)::int as erraten,
      coalesce((select max(created_at) from quiz_guesses g where g.day = d and g.user_id = t.user_id),
               (select created_at from answers a where a.day = d and a.user_id = t.user_id)) as fertig
    from teil t
  ),
  rang as (
    select w.*, w.richtig + w.erraten as gesamt,
      row_number() over (order by w.richtig + w.erraten desc, w.fertig) as platz
    from werte w
  )
  select r.user_id, p.name, r.richtig, r.erraten, r.gesamt, r.platz::int, r.user_id = auth.uid()
  from rang r join profiles p on p.id = r.user_id
  where auth.uid() is not null and is_quiz(d)
    and (door_is_revealed(d) or r.user_id = auth.uid())
  order by r.platz;
$$;

grant execute on function public.quiz_people(int), public.quiz_items(int), public.quiz_guess(int, text, uuid), public.quiz_board(int), public.quiz_open(int) to authenticated;

-- Übersicht: zusätzlich, ob das Quiz läuft
drop function if exists public.door_overview();
create function public.door_overview()
returns table(day int, kind text, is_open boolean, is_revealed boolean, done boolean, count int, countdown int, started boolean, quiz boolean, quiz_open boolean)
language sql stable security definer set search_path = public as $$
  select d.day,
    case when public.is_admin() or public.door_is_open(d.day) then d.kind end,
    public.door_is_open(d.day), public.door_is_revealed(d.day),
    exists (select 1 from public.answers a where a.day = d.day and a.user_id = auth.uid())
      or exists (select 1 from public.posts p where p.day = d.day and p.user_id = auth.uid()),
    (select count(*)::int from public.answers a where a.day = d.day)
      + (select count(*)::int from public.posts p where p.day = d.day),
    d.countdown,
    exists (select 1 from public.door_starts s where s.day = d.day and s.user_id = auth.uid()),
    public.is_quiz(d.day),
    public.quiz_open(d.day)
  from public.doors d
  where auth.uid() is not null
  order by d.day;
$$;
revoke all on function public.door_overview() from public, anon;
grant execute on function public.door_overview() to authenticated;

-- Gesamtwertung: Quiz-Tage wie Spiele (Platz 1–3 → 3/2/1, erst nach Mitternacht);
-- Gleichstand überall: wer zuerst fertig war.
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
    select a.user_id, a.day, a.updated_at as fertig,
      case when d.kind = 'schaetzen' then abs(zahl_aus(a.answer) - zahl_aus(s.accepted[1]))
           else -zahl_aus(a.answer) end as w
    from answers a join doors d on d.day = a.day left join door_solutions s on s.day = a.day
    where d.kind in ('schaetzen', 'raten', 'spiel')
      and (d.kind = 'schaetzen' or zahl_aus(a.answer) > 0)
  ),
  plaetze as (
    select user_id, row_number() over (partition by day order by w, fertig) as platz from werte where w is not null
    union all
    select q.user_id, q.platz from doors d cross join lateral public.quiz_board(d.day) q
    where public.is_quiz(d.day) and public.door_is_revealed(d.day) and q.gesamt > 0
  ),
  spiele as (
    select user_id, sum(4 - platz)::int as p from plaetze where platz <= 3 group by user_id
  ),
  mit as (
    select user_id, count(*) as p from (
      select a.user_id, a.day from answers a join doors d on d.day = a.day
        where d.kind in ('frage', 'meme') and a.answer <> '⏱'
      union
      select o.user_id, o.day from posts o join doors d on d.day = o.day where d.kind in ('foto', 'zeichnen', 'frei')
    ) x group by user_id
  ),
  reak as (
    select r.author_id as user_id, count(*) as p from reactions r join doors d on d.day = r.day
    where public.door_is_revealed(r.day) and d.kind <> 'aufgabe' group by r.author_id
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

-- Reset löscht auch die Quiz-Tipps
create or replace function public.admin_reset() returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Nur für Admins'; end if;
  delete from quiz_guesses where true;
  delete from door_starts where true;
  delete from raten_runden where true;
  delete from door_assignments where true;
  delete from door_seen where true;
  delete from posts where true;
  delete from answers where true;
  update app_settings set reset_at = now() where id = 1;
end $$;
