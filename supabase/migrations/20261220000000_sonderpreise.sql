-- Sonderpreise: werden am 24. vor der Gesamtwertung verliehen. Bis dahin gibt die Datenbank nichts heraus
-- (auch nicht an Admins, die spielen ja mit). Gezählt werden nur vergangene Tage vor dem 24.
-- Bei Gleichstand bekommen alle die Punkte.

-- Wer hat wann mitgemacht? Eine Zeile pro Person und Tag, nur pünktliche Abgaben.
create or replace function public.abgaben_alle()
returns table (day int, user_id uuid, ab timestamptz)
language sql stable security definer set search_path = public as $$
  select x.day, x.user_id, min(x.ab)
  from (
    select a.day, a.user_id, a.created_at as ab from answers a where a.answer <> '⏱'
    union all select p.day, p.user_id, p.created_at from posts p
    union all select f.day, f.user_id, max(f.answered_at) from film_answers f where f.answered_at is not null group by 1, 2
    union all select b.day, b.user_id, max(b.created_at) from montag_bilder b where b.path is not null group by 1, 2
  ) x
  where x.day < 24 and door_is_revealed(x.day) and x.ab >= door_open_at(x.day) and x.ab < door_open_at(x.day + 1)
  group by x.day, x.user_id;
$$;

-- Wie oft war jemand an einem Tag genau auf Platz 4? (gleiche Tageswertungen wie in scoreboard())
create or replace function public.vierte_plaetze()
returns table (user_id uuid, n int)
language sql stable security definer set search_path = public as $$
  with werte as (
    select a.user_id, a.day, a.updated_at as fertig,
      case when d.kind = 'schaetzen' then abs(zahl_aus(a.answer) - zahl_aus(s.accepted[1])) else -zahl_aus(a.answer) end as w
    from answers a join doors d on d.day = a.day left join door_solutions s on s.day = a.day
    where d.kind in ('schaetzen', 'raten', 'spiel') and (d.kind = 'schaetzen' or zahl_aus(a.answer) > 0) and door_is_revealed(a.day)
  ),
  plaetze as (
    select w.user_id, w.day, row_number() over (partition by w.day order by w.w, w.fertig) as platz from werte w where w.w is not null
    union all
    select q.user_id, d.day, q.platz from doors d cross join lateral quiz_board(d.day) q
      where is_quiz(d.day) and door_is_revealed(d.day) and q.gesamt > 0
    union all
    select f.user_id, d.day, f.platz from doors d cross join lateral film_board(d.day) f
      where d.kind = 'filme' and door_is_revealed(d.day) and f.richtig > 0
    union all
    select m.user_id, d.day, m.platz from doors d cross join lateral montag_board(d.day) m
      where d.kind = 'montag' and door_is_revealed(d.day) and m.gesamt > 0
    union all
    select e.user_id, e.day, e.platz from emoji_ranking_alle() e
  )
  select p.user_id, count(*)::int from plaetze p where p.platz = 4 and p.day < 24 group by p.user_id;
$$;

-- Spiele auf Zeit: welchen Anteil der Zeit hat jemand pro Spiel im Schnitt bis zum Tipp gebraucht (0 bis 1)?
-- Anteil statt Sekunden, weil die Spiele verschieden lang sind. Bei Film, Montagsmaler und „Wer ist das?“
-- zählen nur richtige Tipps, sonst gewinnt blindes Drauflostippen. Schätzfragen haben kein Richtig/Falsch.
create or replace function public.tipp_tempo()
returns table (day int, user_id uuid, anteil numeric)
language sql stable security definer set search_path = public as $$
  select x.day, x.user_id, avg(least(1, greatest(0, x.anteil)))
  from (
    select a.day, a.user_id, extract(epoch from (a.created_at - s.started_at)) / d.countdown as anteil
      from doors d join door_starts s on s.day = d.day join answers a on a.day = d.day and a.user_id = s.user_id
      where d.kind = 'schaetzen' and d.countdown is not null and a.answer <> '⏱'
    union all
    select f.day, f.user_id, extract(epoch from (f.answered_at - f.shown_at)) / film_secs()
      from film_answers f where f.correct and f.answered_at is not null
    union all
    select m.day, m.user_id, extract(epoch from (m.answered_at - m.shown_at)) / 60
      from montag_guesses m where m.correct and m.answered_at is not null
    union all
    -- „Wer ist das?“: Die Punkte zählen mit der Zeit runter, daraus ergibt sich der Anteil
    select r.day, r.user_id, 1 - r.points / 60.0 from raten_runden r where r.correct and r.points is not null
  ) x
  where x.day < 24 and door_is_revealed(x.day)
  group by x.day, x.user_id;
$$;

create or replace function public.sonderpreise()
returns table (nr int, preis text, user_id uuid, name text, punkte int, wert numeric, is_me boolean)
language sql stable security definer set search_path = public as $$
  with
  ab as (
    select a.day, a.user_id, extract(hour from a.ab at time zone 'Europe/Berlin') as std
    from abgaben_alle() a
  ),
  roh as (
    select 1 as nr, 'knapp' as preis, 1 as punkte, v.user_id, v.n::numeric as wert from vierte_plaetze() v
    union all
    -- falsche Tipps in allen Quizzen (abgelaufene Zeit zählt nicht als Tipp)
    select 2, 'daneben', 1, x.user_id, count(*)::numeric from (
      select g.user_id, g.day from quiz_guesses g where not g.correct
      union all select f.user_id, f.day from film_answers f where f.correct = false and btrim(coalesce(f.answer, '')) not in ('', '⏱')
      union all select m.user_id, m.day from montag_guesses m where m.correct = false and btrim(coalesce(m.guess, '')) not in ('', '⏱')
      union all select r.user_id, r.day from raten_runden r where r.correct = false and btrim(coalesce(r.tipp, '')) not in ('', '⏱')
    ) x where x.day < 24 and door_is_revealed(x.day) group by x.user_id
    union all
    select 3, 'eule', 1, ab.user_id, count(*)::numeric from ab where ab.std < 5 group by ab.user_id
    union all
    select 4, 'druecker', 1, ab.user_id, count(*)::numeric from ab where ab.std >= 23 group by ab.user_id
    union all
    -- Nur wer bei mindestens zwei Dritteln der Zeitspiele dabei war; wert = verbrauchte Zeit in Prozent.
    -- Negativ, damit überall der größte Wert gewinnt.
    select 5, 'blitz', 2, t.user_id, -round(100 * avg(t.anteil), 1) from tipp_tempo() t group by t.user_id
      having count(*) >= greatest(1, floor((select count(distinct z.day) from tipp_tempo() z) * 2 / 3.0))
    union all
    select 6, 'schleuder', 2, r.user_id, count(*)::numeric from reactions r
      where r.day < 24 and door_is_revealed(r.day) group by r.user_id
    union all
    select 7, 'liebling', 2, r.author_id, count(*)::numeric from reactions r
      where r.day < 24 and door_is_revealed(r.day) and r.user_id <> r.author_id group by r.author_id
  ),
  rang as (
    select x.*, p.name, rank() over (partition by x.nr order by x.wert desc) as platz
    from roh x join profiles p on p.id = x.user_id and p.aktiv
  )
  select r.nr, r.preis, r.user_id, r.name, r.punkte, abs(r.wert), r.user_id = auth.uid()
  from rang r
  where r.platz = 1 and door_is_open(24)
    and exists (select 1 from profiles me where me.id = auth.uid())
  order by r.nr, r.name;
$$;

revoke all on function public.abgaben_alle(), public.vierte_plaetze(), public.tipp_tempo() from public, anon, authenticated;
revoke all on function public.sonderpreise() from public, anon;
grant execute on function public.sonderpreise() to authenticated;
