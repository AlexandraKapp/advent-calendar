-- Reaktionen: nur noch ein Emoji pro Person und Antwort (ein neues ersetzt das alte).
-- Ab Mitternacht sind die Emojis fest.
-- Wertung: pro Beitrag zählt jede Person einmal, höchstens 3 Emoji-Punkte pro Tag.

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

  -- ab Mitternacht (Tag vorbei) stehen die Emojis fest: nichts Neues, nichts wegnehmen
  if door_is_revealed(d) then raise exception 'Seit Mitternacht stehen die Emojis fest'; end if;

  delete from reactions r where r.day = d and r.author_id = author and r.post_id is not distinct from p
    and r.user_id = me and r.emoji = e;
  if found then return false; end if;
  -- nur ein Emoji pro Person und Antwort: ein anderes Emoji ersetzt das alte
  delete from reactions r where r.day = d and r.author_id = author and r.post_id is not distinct from p and r.user_id = me;
  insert into reactions (day, author_id, post_id, user_id, emoji) values (d, author, p, me, e);
  return true;
end $function$;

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
  -- Emoji-Punkte: jede Person zählt pro Beitrag nur einmal, höchstens 3 Punkte pro Tag
  reak as (
    select user_id, sum(p)::int as p from (
      select r.author_id as user_id, r.day, least(3, count(distinct (r.user_id, r.post_id))) as p
      from reactions r join doors d on d.day = r.day
      where public.door_is_revealed(r.day) and d.kind not in ('aufgabe', 'montag') and r.user_id <> r.author_id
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
