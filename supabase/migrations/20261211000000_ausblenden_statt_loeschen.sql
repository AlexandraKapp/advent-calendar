-- Wer nicht mehr mitspielt, wird ausgeblendet statt gelöscht.
-- Löschen eines Profils reißt per ON DELETE CASCADE Zuteilungen, Quiz-Tipps,
-- Reaktionen usw. mit – auch die der anderen (z. B. „X zeichnet Y“ und alle Tipps auf Y).

alter table public.profiles add column if not exists aktiv boolean not null default true;

-- Nur Admins dürfen aktiv ändern: Spieler dürfen nur ihren Namen ändern
revoke update on public.profiles from authenticated, anon;
grant update (id, name) on public.profiles to authenticated;

create or replace function public.set_aktiv(uid uuid, an boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Nur für Admins'; end if;
  if uid = auth.uid() then raise exception 'Dich selbst kannst du nicht ausblenden'; end if;
  update profiles set aktiv = an where id = uid;
end $$;
revoke all on function public.set_aktiv(uuid, boolean) from public, anon;
grant execute on function public.set_aktiv(uuid, boolean) to authenticated;

-- Profile nicht mehr über die App löschen
drop policy if exists "Admin löscht Profile" on public.profiles;

create or replace function public.my_person(d integer)
 RETURNS TABLE(target_id uuid, name text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  me uuid := auth.uid();
  pick uuid;
begin
  if me is null or not exists (select 1 from profiles where id = me and aktiv) then return; end if;
  if not (is_admin() or door_is_open(d)) then return; end if;
  if not exists (select 1 from doors where day = d and question like '%{person}%') then return; end if;

  -- Vorschau vor dem Tag: nur zufällig anzeigen, nichts festlegen
  if not door_is_open(d) then
    return query select p.id, p.name from profiles p where p.id <> me and p.aktiv order by random() limit 1;
    return;
  end if;

  if not exists (select 1 from door_assignments a where a.day = d and a.user_id = me) then
    -- Nur einer auf einmal: verhindert, dass zwei gleichzeitig verschieden losen
    perform pg_advisory_xact_lock(hashtext('my_person'), d);

    if not exists (select 1 from door_assignments a where a.day = d) then
      -- Ring für alle auf einmal (braucht mindestens 2 Leute)
      insert into door_assignments (day, user_id, target_id)
      select d, r.id, coalesce(lead(r.id) over (order by r.k), first_value(r.id) over (order by r.k))
      from (select p.id, random() as k from profiles p where p.aktiv) r
      where (select count(*) from profiles where aktiv) >= 2;
    end if;

    if not exists (select 1 from door_assignments a where a.day = d and a.user_id = me) then
      -- Später angemeldet: wer am seltensten gezogen wurde, sonst Zufall
      select p.id into pick
      from profiles p
      where p.id <> me and p.aktiv
      order by (select count(*) from door_assignments a where a.day = d and a.target_id = p.id), random()
      limit 1;
      if pick is null then return; end if;
      insert into door_assignments (day, user_id, target_id) values (d, me, pick)
      on conflict (day, user_id) do nothing;
    end if;
  end if;

  return query
    select a.target_id, p.name
    from door_assignments a join profiles p on p.id = a.target_id
    where a.day = d and a.user_id = me;
end;
$function$;

create or replace function public.quiz_people(d integer)
 RETURNS TABLE(id uuid, name text, is_me boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select p.id, p.name, p.id = auth.uid() from profiles p
  where auth.uid() is not null and public.quiz_open(d) and p.aktiv
  order by p.name;
$function$;

create or replace function public.scoreboard()
 RETURNS TABLE(user_id uuid, name text, punkte integer, raetsel integer, spiele integer, mitmachen integer, reaktionen integer, abzug integer, is_me boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  where auth.uid() is not null and exists (select 1 from profiles where id = auth.uid()) and pr.aktiv
  order by 3 desc, pr.name;
$function$;

