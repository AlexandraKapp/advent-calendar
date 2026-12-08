-- Zeichen-Quiz für „Zeichne {person}“ (neue Art 'zeichenquiz'):
--   * bis 18 Uhr zeichnen, ohne Zeitlimit (Rückgängig und Löschen statt „3 Versuche“)
--   * ab 18 Uhr bis Mitternacht: Quiz wie beim Emoji-Quiz: Wen zeigt diese Zeichnung?
--   * Tagesbestenliste: richtige Tipps + wie oft die eigene Zeichnung erkannt wurde, Platz 1–3 → 3/2/1
--   * keine Emoji-Reaktionen, kein Mitmach-Punkt, kein Minuspunkt (wie beim Emoji-Quiz)
-- Umgestellt werden nur Türchen, die noch nicht vorbei sind.

alter table public.doors drop constraint if exists doors_kind_check;
alter table public.doors add constraint doors_kind_check check (kind in ('emoji', 'wort', 'aufgabe', 'frage', 'meme', 'schaetzen', 'spiel', 'raten', 'foto', 'zeichnen', 'frei', 'rueckblick', 'filme', 'montag', 'zeichenquiz'));

update public.doors
set kind = 'zeichenquiz', seconds = null, countdown = null,
    question = regexp_replace(question, '\s*(Du hast|You have)\s.*$', '')
where kind = 'zeichnen' and question like '%{person}%' and not public.door_is_revealed(day);

create or replace function public.is_quiz(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from doors where day = d
    and (kind in ('montag', 'zeichenquiz') or (kind = 'aufgabe' and question like '%{person}%')));
$$;

-- Zeichnungen landen wie bei Challenges in posts
create or replace function public.is_challenge(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.doors where day = d and kind in ('foto', 'zeichnen', 'frei', 'montag', 'zeichenquiz'));
$$;

-- Zeichnungen nur bis 18 Uhr
create or replace function public.posts_quiz_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.abgabe_zu(new.day) then raise exception 'Abgeben ging nur bis 18 Uhr'; end if;
  if exists (select 1 from doors where day = new.day and kind = 'montag') then
    raise exception 'Beim Montagsmaler bitte über die Zeichen-Ansicht abgeben';
  end if;
  if public.quiz_open(new.day) then raise exception 'Zeichnen ging nur bis 18 Uhr'; end if;
  return new;
end $$;

-- Quiz-Karten mit Zeichnung: ab 18 Uhr die der anderen (eigener Tipp, Auflösung nach dem Tipp),
-- ab Mitternacht alle mit Namen
create or replace function public.quiz_bilder(d int)
returns table (k text, path text, guess_name text, correct boolean, target_name text, author_id uuid, author_name text, is_me boolean)
language sql stable security definer set search_path = public as $$
  select quiz_key(d, p.user_id), p.path, gp.name, g.correct,
         case when g.user_id is not null or door_is_revealed(d) then tp.name end,
         case when door_is_revealed(d) then p.user_id end,
         case when door_is_revealed(d) then ap.name end,
         p.user_id = auth.uid()
  from posts p
  join doors dd on dd.day = p.day and dd.kind = 'zeichenquiz'
  join door_assignments da on da.day = p.day and da.user_id = p.user_id
  join profiles tp on tp.id = da.target_id
  join profiles ap on ap.id = p.user_id
  left join quiz_guesses g on g.day = p.day and g.author_id = p.user_id and g.user_id = auth.uid()
  left join profiles gp on gp.id = g.guess_id
  where p.day = d and auth.uid() is not null
    and (door_is_revealed(d) or (quiz_open(d) and p.user_id <> auth.uid()))
  order by md5(p.user_id::text || auth.uid()::text);
$$;

-- Tipp abgeben: Karte kann eine Emoji-Reihe oder eine Zeichnung sein
create or replace function public.quiz_guess(d int, k text, g uuid)
returns table (correct boolean, target_name text)
language plpgsql volatile security definer set search_path = public as $$
declare author uuid; tgt uuid;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if not quiz_open(d) or door_is_revealed(d) then raise exception 'Das Quiz läuft gerade nicht'; end if;
  select x.user_id into author from (
    select a.user_id from answers a where a.day = d and a.answer <> '⏱'
    union
    select p.user_id from posts p join doors dd on dd.day = p.day and dd.kind = 'zeichenquiz' where p.day = d
  ) x where quiz_key(d, x.user_id) = k;
  if author is null or author = auth.uid() then raise exception 'Unbekannte Karte'; end if;
  select target_id into tgt from door_assignments where day = d and user_id = author;
  insert into quiz_guesses (day, user_id, author_id, guess_id, correct)
  values (d, auth.uid(), author, g, g = tgt)
  on conflict (day, user_id, author_id) do nothing;
  return query select q.correct, p.name from quiz_guesses q join profiles p on p.id = tgt
    where q.day = d and q.user_id = auth.uid() and q.author_id = author;
end $$;

-- Bestenliste: Zeichnungen zählen wie abgegebene Emojis
create or replace function public.quiz_board(d int)
returns table (user_id uuid, name text, richtig int, erraten int, gesamt int, platz int, is_me boolean)
language sql stable security definer set search_path = public as $$
  with
  abgabe as (
    select a.user_id, a.created_at from answers a where a.day = d and a.answer <> '⏱'
    union all
    select p.user_id, p.created_at from posts p join doors dd on dd.day = p.day and dd.kind = 'zeichenquiz' where p.day = d
  ),
  teil as (
    select user_id from abgabe
    union select user_id from quiz_guesses where day = d
  ),
  werte as (
    select t.user_id,
      (select count(*) from quiz_guesses g where g.day = d and g.user_id = t.user_id and g.correct)::int as richtig,
      (select count(*) from quiz_guesses g where g.day = d and g.author_id = t.user_id and g.correct)::int as erraten,
      coalesce((select max(created_at) from quiz_guesses g where g.day = d and g.user_id = t.user_id),
               (select min(b.created_at) from abgabe b where b.user_id = t.user_id)) as fertig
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

revoke all on function public.quiz_bilder(int) from public, anon;
grant execute on function public.quiz_bilder(int), public.quiz_guess(int, text, uuid), public.quiz_board(int) to authenticated;
