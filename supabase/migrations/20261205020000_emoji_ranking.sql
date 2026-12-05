-- Ab Tag 6 bei den Reaktions-Tagen (frage, meme, foto, zeichnen, frei):
--   kein Punkt fürs Mitmachen, keine Punkte pro Emoji,
--   sondern Ranking nach Emojis von den anderen: Platz 1 bis 3 bekommt 3, 2, 1.
--   Gleichstand: wer früher abgegeben hat. Kein Emoji bekommen: kein Platz.
--   Minuspunkt fürs Nicht-Vergeben bleibt. Tage 1 bis 5 bleiben wie sie sind.

create or replace function public.emoji_ranking_alle()
returns table(day int, user_id uuid, n int, platz int)
language sql stable security definer set search_path = public as $$
  select t.day, t.user_id, t.n, row_number() over (partition by t.day order by t.n desc, t.ab)::int
  from (
    select r.day, r.author_id as user_id, count(distinct (r.user_id, r.post_id))::int as n,
      coalesce((select a.updated_at from answers a where a.day = r.day and a.user_id = r.author_id),
               (select min(o.created_at) from posts o where o.day = r.day and o.user_id = r.author_id)) as ab
    from reactions r join doors d on d.day = r.day
    where r.day >= 6 and d.kind in ('frage', 'meme', 'foto', 'zeichnen', 'frei')
      and public.door_is_revealed(r.day) and r.user_id <> r.author_id
    group by r.day, r.author_id
  ) t;
$$;
revoke all on function public.emoji_ranking_alle() from public, anon, authenticated;

create or replace function public.tag_punkte(d int)
returns table(user_id uuid, p int)
language sql stable security definer set search_path = public as $$
  with k as (select kind from doors where day = d),
  x as (
    -- Rätsel: richtige Antwort 2 Punkte
    select a.user_id, 2 as p
    from answers a join door_solutions s on s.day = a.day
    where a.day = d and (select kind from k) in ('emoji', 'wort')
      and coalesce(a.override, answer_matches(a.answer, case when cardinality(s.accepted) > 0 then s.accepted else array[s.solution] end))
    union all
    -- Schätzen und Spiele: Platz 1 bis 3
    select t.user_id, 4 - t.platz from (
      select w.user_id, row_number() over (order by w.w, w.fertig)::int as platz from (
        select a.user_id, a.updated_at as fertig,
          case when dd.kind = 'schaetzen' then abs(zahl_aus(a.answer) - zahl_aus(s.accepted[1])) else -zahl_aus(a.answer) end as w
        from answers a join doors dd on dd.day = a.day left join door_solutions s on s.day = a.day
        where a.day = d and dd.kind in ('schaetzen', 'raten', 'spiel')
          and (dd.kind = 'schaetzen' or zahl_aus(a.answer) > 0)
      ) w where w.w is not null
    ) t where t.platz <= 3
    union all
    select q.user_id, 4 - q.platz from public.quiz_board(d) q
    where public.is_quiz(d) and q.gesamt > 0 and q.platz <= 3
    union all
    select f.user_id, 4 - f.platz from public.film_board(d) f
    where (select kind from k) = 'filme' and f.richtig > 0 and f.platz <= 3
    union all
    select m.user_id, 4 - m.platz from public.montag_board(d) m
    where (select kind from k) = 'montag' and m.gesamt > 0 and m.platz <= 3
    union all
    -- ab Tag 6: Ranking nach Emojis, Platz 1 bis 3
    select e.user_id, 4 - e.platz from public.emoji_ranking_alle() e where e.day = d and e.platz <= 3
    union all
    -- Mitmachen: 1 Punkt (bis Tag 5)
    select y.user_id, 1 from (
      select a.user_id from answers a where a.day = d and (select kind from k) in ('frage', 'meme') and a.answer <> '⏱' and d < 6
      union
      select o.user_id from posts o where o.day = d and (select kind from k) in ('foto', 'zeichnen', 'frei') and d < 6
    ) y
    union all
    -- Emojis der anderen: jede Person einmal pro Beitrag, höchstens 3
    select r.author_id, least(3, count(distinct (r.user_id, r.post_id)))::int
    from reactions r
    where r.day = d and (select kind from k) not in ('aufgabe', 'montag') and r.user_id <> r.author_id and d < 6
    group by r.author_id
    union all
    -- Mitgemacht, aber bis Mitternacht kein Emoji vergeben: −1
    select pr.id, -1 from profiles pr
    where (select kind from k) in ('frage', 'meme', 'foto', 'zeichnen', 'frei')
      and pr.created_at < public.door_open_at(d + 1)
      and (exists (select 1 from answers a where a.day = d and a.user_id = pr.id)
           or exists (select 1 from posts o where o.day = d and o.user_id = pr.id))
      and (exists (select 1 from answers a where a.day = d and a.user_id <> pr.id and a.answer <> '⏱')
           or exists (select 1 from posts o where o.day = d and o.user_id <> pr.id))
      and not exists (select 1 from reactions r where r.day = d and r.user_id = pr.id
                      and r.created_at < public.door_open_at(d + 1))
  )
  select x.user_id, sum(x.p)::int from x
  where auth.uid() is not null and public.door_is_revealed(d)
  group by x.user_id;
$$;

create or replace function public.scoreboard()
returns table(user_id uuid, name text, punkte int, raetsel int, spiele int, mitmachen int, reaktionen int, abzug int, is_me boolean)
language sql stable security definer set search_path = public as $$
  with
  richtig as (
    select a.user_id, 2 * count(*) as p
    from answers a join doors d on d.day = a.day join door_solutions s on s.day = a.day
    where d.kind in ('emoji', 'wort') and public.door_is_revealed(a.day)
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
      and public.door_is_revealed(a.day)
  ),
  plaetze as (
    select user_id, row_number() over (partition by day order by w, fertig) as platz from werte where w is not null
    union all
    select q.user_id, q.platz from doors d cross join lateral public.quiz_board(d.day) q
    where public.is_quiz(d.day) and public.door_is_revealed(d.day) and q.gesamt > 0
    union all
    select f.user_id, f.platz from doors d cross join lateral public.film_board(d.day) f
    where d.kind = 'filme' and public.door_is_revealed(d.day) and f.richtig > 0
    union all
    select m.user_id, m.platz from doors d cross join lateral public.montag_board(d.day) m
    where d.kind = 'montag' and public.door_is_revealed(d.day) and m.gesamt > 0
    union all
    -- ab Tag 6: Reaktions-Tage als Ranking nach Emojis (jede Person einmal pro Beitrag)
    select e.user_id, e.platz from public.emoji_ranking_alle() e
  ),
  spiele as (
    select user_id, sum(4 - platz)::int as p from plaetze where platz <= 3 group by user_id
  ),
  mit as (
    select user_id, count(*) as p from (
      select a.user_id, a.day from answers a join doors d on d.day = a.day
        where d.kind in ('frage', 'meme') and a.answer <> '⏱' and public.door_is_revealed(a.day) and a.day < 6
      union
      select o.user_id, o.day from posts o join doors d on d.day = o.day where d.kind in ('foto', 'zeichnen', 'frei') and public.door_is_revealed(o.day) and o.day < 6
    ) x group by user_id
  ),
  -- Emoji-Punkte: jede Person zählt pro Beitrag nur einmal, höchstens 3 Punkte pro Tag
  reak as (
    select user_id, sum(p)::int as p from (
      select r.author_id as user_id, r.day, least(3, count(distinct (r.user_id, r.post_id))) as p
      from reactions r join doors d on d.day = r.day
      where public.door_is_revealed(r.day) and d.kind not in ('aufgabe', 'montag') and r.user_id <> r.author_id and r.day < 6
      group by r.author_id, r.day
    ) t group by user_id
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
