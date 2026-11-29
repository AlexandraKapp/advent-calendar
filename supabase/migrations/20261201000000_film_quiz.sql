-- Film-Quiz (kind 'filme'): mehrere Emoji-Filme nacheinander in einem Türchen.
--   * Pro Film 20 Sekunden ab dem Anzeigen, ein Versuch. Danach sofort richtig/falsch + Lösung.
--   * Die Filme und Lösungen stehen nur in der Datenbank (film_items), nie im Code.
--   * Wertung: Anzahl richtiger Filme → Platz 1–3 bekommt 3/2/1; Gleichstand: wer zuerst fertig war.

alter table public.doors drop constraint if exists doors_kind_check;
alter table public.doors add constraint doors_kind_check check (kind in ('emoji', 'wort', 'aufgabe', 'frage', 'meme', 'schaetzen', 'spiel', 'raten', 'foto', 'zeichnen', 'frei', 'rueckblick', 'filme'));

create table if not exists public.film_items (
  day      int  not null references public.doors(day) on delete cascade,
  nr       int  not null check (nr between 1 and 30),
  emoji    text not null,
  solution text not null,
  accepted text[] not null default '{}',
  primary key (day, nr)
);
alter table public.film_items enable row level security; -- keine Regeln: nur über die Funktionen

create table if not exists public.film_answers (
  day         int  not null references public.doors(day) on delete cascade,
  user_id     uuid not null references public.profiles(id) on delete cascade,
  nr          int  not null,
  shown_at    timestamptz not null default now(),
  answer      text,
  correct     boolean,
  answered_at timestamptz,
  primary key (day, user_id, nr)
);
alter table public.film_answers enable row level security;

create or replace function public.film_secs() returns int language sql immutable as $$ select 20; $$;

create or replace function public.film_done(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from film_items where day = d)
     and (select count(*) from film_answers where day = d and user_id = auth.uid() and answered_at is not null)
       = (select count(*) from film_items where day = d);
$$;

-- Nächster Film: der angezeigte, aber noch nicht beantwortete, sonst der nächste neue (startet seine 20 s).
-- Liefert nichts, wenn alle durch sind.
create or replace function public.film_next(d int)
returns table (nr int, emoji text, total int, pos int, left_secs numeric)
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid(); n int; t timestamptz;
begin
  if me is null then raise exception 'Nicht angemeldet'; end if;
  if not (door_is_open(d) and not door_is_revealed(d)) then raise exception 'Dieses Türchen ist gerade nicht offen'; end if;
  select a.nr, a.shown_at into n, t from film_answers a where a.day = d and a.user_id = me and a.answered_at is null order by a.nr limit 1;
  if n is null then
    select i.nr into n from film_items i where i.day = d
      and not exists (select 1 from film_answers a where a.day = d and a.user_id = me and a.nr = i.nr)
    order by i.nr limit 1;
    if n is null then return; end if;
    insert into film_answers (day, user_id, nr) values (d, me, n) returning shown_at into t;
  end if;
  return query select i.nr, i.emoji, (select count(*)::int from film_items where day = d),
    (select count(*)::int from film_answers a where a.day = d and a.user_id = me),
    greatest(0, round(film_secs() - extract(epoch from now() - t), 1))
  from film_items i where i.day = d and i.nr = n;
end $$;

-- Antwort auf den angezeigten Film; zu spät (20 s + 3 s Puffer) → „⏱“
create or replace function public.film_answer(d int, n int, ans text)
returns table (correct boolean, solution text, late boolean)
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid(); t timestamptz; acc text[]; sol text; is_late boolean; ok boolean;
begin
  select shown_at into t from film_answers where day = d and user_id = me and nr = n and answered_at is null;
  if t is null then raise exception 'Dieser Film ist gerade nicht dran'; end if;
  select i.accepted, i.solution into acc, sol from film_items i where i.day = d and i.nr = n;
  is_late := now() > t + make_interval(secs => film_secs() + 3);
  ok := not is_late and answer_matches(coalesce(ans, ''), case when cardinality(acc) > 0 then acc else array[sol] end);
  update film_answers set answer = case when is_late or coalesce(btrim(ans), '') = '' then '⏱' else left(btrim(ans), 120) end,
    correct = ok, answered_at = now()
  where day = d and user_id = me and nr = n;
  return query select ok, sol, is_late;
end $$;

-- Eigene Antworten mit Lösungen (nach dem eigenen Durchgang oder wenn der Tag vorbei ist)
create or replace function public.film_review(d int)
returns table (nr int, emoji text, solution text, answer text, correct boolean)
language sql stable security definer set search_path = public as $$
  select i.nr, i.emoji, i.solution, a.answer, a.correct
  from film_items i
  left join film_answers a on a.day = i.day and a.nr = i.nr and a.user_id = auth.uid()
  where i.day = d and auth.uid() is not null and (film_done(d) or door_is_revealed(d))
  order by i.nr;
$$;

-- Bestenliste: richtige Filme, Gleichstand: wer zuerst fertig war
create or replace function public.film_board(d int)
returns table (user_id uuid, name text, richtig int, fertig boolean, platz int, is_me boolean)
language sql stable security definer set search_path = public as $$
  with w as (
    select a.user_id, count(*) filter (where a.correct)::int as richtig,
      count(*) filter (where a.answered_at is not null) = (select count(*) from film_items where day = d) as fertig,
      max(a.answered_at) as zeit
    from film_answers a where a.day = d group by a.user_id
  )
  select w.user_id, p.name, w.richtig, w.fertig,
    (row_number() over (order by w.richtig desc, w.zeit))::int, w.user_id = auth.uid()
  from w join profiles p on p.id = w.user_id
  where auth.uid() is not null
  order by 5;
$$;

grant execute on function public.film_next(int), public.film_answer(int, int, text), public.film_review(int), public.film_board(int), public.film_done(int) to authenticated;

drop function if exists public.door_overview();
create function public.door_overview()
returns table(day int, kind text, is_open boolean, is_revealed boolean, done boolean, count int, countdown int, started boolean, quiz boolean, quiz_open boolean)
language sql stable security definer set search_path = public as $$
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
    public.quiz_open(d.day)
  from public.doors d
  where auth.uid() is not null
  order by d.day;
$$;
revoke all on function public.door_overview() from public, anon;
grant execute on function public.door_overview() to authenticated;

-- Gesamtwertung: Film-Quiz wie Spiele (Platz 1–3 → 3/2/1)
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
    union all
    select f.user_id, f.platz from doors d cross join lateral public.film_board(d.day) f
    where d.kind = 'filme' and f.richtig > 0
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

-- Reset löscht auch die Film-Antworten
create or replace function public.admin_reset() returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Nur für Admins'; end if;
  delete from film_answers where true;
  delete from quiz_guesses where true;
  delete from door_starts where true;
  delete from raten_runden where true;
  delete from door_assignments where true;
  delete from door_seen where true;
  delete from posts where true;
  delete from answers where true;
  update app_settings set reset_at = now() where id = 1;
end $$;
