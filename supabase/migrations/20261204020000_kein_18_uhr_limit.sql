-- Doch kein 18-Uhr-Limit: Abgabe bei Emoji-Türchen wieder bis Mitternacht, Antworten sieht nur, wer selbst mitgemacht hat.
-- Der Minuspunkt fürs Nicht-Reagieren gilt deshalb nur noch für Leute, die an dem Tag selbst mitgemacht haben.
create or replace function public.abgabe_zu(d int) returns boolean
language sql stable as $$ select false; $$;

create or replace function public.scoreboard()
returns table(user_id uuid, name text, punkte int, raetsel int, spiele int, mitmachen int, reaktionen int, abzug int, is_me boolean)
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
    union all
    select m.user_id, m.platz from doors d cross join lateral public.montag_board(d.day) m
    where d.kind = 'montag' and public.door_is_revealed(d.day) and m.gesamt > 0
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
    where public.door_is_revealed(r.day) and d.kind not in ('aufgabe', 'montag') group by r.author_id
  ),
  -- Minuspunkt: an jedem vorbeigegangenen Reaktions-Tag, an dem man selbst mitgemacht,
  -- aber bis Mitternacht kein einziges Emoji vergeben hat (nur wenn es Beiträge anderer gab)
  faul as (
    select pr.id as user_id, count(*) as p
    from profiles pr cross join doors d
    where d.kind in ('frage', 'meme', 'foto', 'zeichnen', 'frei')
      and public.door_is_revealed(d.day)
      and pr.created_at < public.door_open_at(d.day + 1)
      and (exists (select 1 from answers a where a.day = d.day and a.user_id = pr.id)
           or exists (select 1 from posts o where o.day = d.day and o.user_id = pr.id))
      and (exists (select 1 from answers a where a.day = d.day and a.user_id <> pr.id and a.answer <> '⏱')
           or exists (select 1 from posts o where o.day = d.day and o.user_id <> pr.id))
      and not exists (select 1 from reactions r where r.day = d.day and r.user_id = pr.id
                      and r.created_at < public.door_open_at(d.day + 1))
    group by pr.id
  )
  select pr.id, pr.name,
    (coalesce(r.p, 0) + coalesce(sp.p, 0) + coalesce(m.p, 0) + coalesce(rk.p, 0) - coalesce(fz.p, 0))::int,
    coalesce(r.p, 0)::int, coalesce(sp.p, 0)::int, coalesce(m.p, 0)::int, coalesce(rk.p, 0)::int, coalesce(fz.p, 0)::int,
    pr.id = auth.uid()
  from profiles pr
  left join richtig r on r.user_id = pr.id
  left join spiele sp on sp.user_id = pr.id
  left join mit m on m.user_id = pr.id
  left join reak rk on rk.user_id = pr.id
  left join faul fz on fz.user_id = pr.id
  where auth.uid() is not null and exists (select 1 from profiles where id = auth.uid())
  order by 3 desc, pr.name;
$$;

