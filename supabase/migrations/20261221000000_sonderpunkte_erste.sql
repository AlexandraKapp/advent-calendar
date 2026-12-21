-- Statt der Nachteule: wer an den meisten Tagen als Erste*r geantwortet hat (sonst unverändert)
create or replace function public.sonderpreise()
returns table (nr int, preis text, user_id uuid, name text, punkte int, wert numeric, is_me boolean)
language sql stable security definer set search_path = public as $$
  with
  ab as (
    select a.day, a.user_id, extract(hour from a.ab at time zone 'Europe/Berlin') as std,
      row_number() over (partition by a.day order by a.ab) as nr -- 1 = an diesem Tag als Erste*r abgegeben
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
    select 3, 'erste', 1, ab.user_id, count(*)::numeric from ab where ab.nr = 1 group by ab.user_id
    union all
    select 4, 'druecker', 1, ab.user_id, count(*)::numeric from ab where ab.std >= 23 group by ab.user_id
    union all
    -- Nur wer bei mindestens zwei Dritteln der Zeitspiele dabei war; wert = verbrauchte Zeit in Prozent.
    -- Negativ, damit überall der größte Wert gewinnt.
    select 5, 'blitz', 3, t.user_id, -round(100 * avg(t.anteil), 1) from tipp_tempo() t group by t.user_id
      having count(*) >= greatest(1, floor((select count(distinct z.day) from tipp_tempo() z) * 2 / 3.0))
    union all
    select 6, 'schleuder', 3, r.user_id, count(*)::numeric from reactions r
      where r.day < 24 and door_is_revealed(r.day) group by r.user_id
    union all
    select 7, 'liebling', 3, r.author_id, count(*)::numeric from reactions r
      where r.day < 24 and door_is_revealed(r.day) and r.user_id <> r.author_id group by r.author_id
  ),
  rang as (
    select x.*, p.name, rank() over (partition by x.nr order by x.wert desc) as platz
    from roh x join profiles p on p.id = x.user_id and p.aktiv
    where not exists (select 1 from admins ad where ad.user_id = x.user_id)
  )
  select r.nr, r.preis, r.user_id, r.name, r.punkte, abs(r.wert), r.user_id = auth.uid()
  from rang r
  where r.platz = 1 and door_is_open(24)
    and exists (select 1 from profiles me where me.id = auth.uid())
  order by r.nr, r.name;
$$;
