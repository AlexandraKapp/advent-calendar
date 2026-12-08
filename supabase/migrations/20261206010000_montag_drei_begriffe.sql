-- Montagsmaler neu:
--   * Jede Person bekommt 3 geheime Begriffe und zeichnet jeden einzeln (90 s ab dem ersten Strich, Rückgängig statt Neuanfang).
--   * Die Zeichnungen liegen in montag_bilder (nicht mehr in posts), eine pro Begriff.
--   * Ab 18 Uhr: jede Zeichnung der anderen raten, 1 Minute pro Zeichnung (die Zeit misst der Server).
--   * Tageswertung: erkannte Zeichnungen + wie oft die eigenen erkannt wurden.
--     Bei Gleichstand liegt vorn, wer im Schnitt schneller richtig geraten hat.
--   * Begriffe stehen nur in der Datenbank (montag_terms), nie im Code.

drop function if exists public.montag_term(int);
drop function if exists public.montag_items(int);
drop function if exists public.montag_guess(int, text, text);
drop function if exists public.montag_reveal(int);
drop table if exists public.montag_guesses;
drop table if exists public.montag_assign;

-- Zugeloste Begriffe: 3 pro Person (slot 1–3), jeder Begriff höchstens einmal pro Person
create table public.montag_assign (
  day int not null references public.doors(day) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  slot int not null check (slot between 1 and 3),
  nr int not null,
  primary key (day, user_id, slot),
  unique (day, user_id, nr)
);
alter table public.montag_assign enable row level security;   -- nur über die Funktionen unten

-- Zeichnungen: eine pro Begriff. path = null: Zeit abgelaufen, ohne etwas zu zeichnen.
create table public.montag_bilder (
  id uuid primary key default gen_random_uuid(),
  day int not null references public.doors(day) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  slot int not null check (slot between 1 and 3),
  path text unique,
  created_at timestamptz not null default now(),
  unique (day, user_id, slot)
);
alter table public.montag_bilder enable row level security;
-- Eigene immer; die der anderen erst ab 18 Uhr (Raten) bzw. nach Mitternacht
create policy "Montagsmaler-Bilder" on public.montag_bilder for select to authenticated
  using (user_id = auth.uid() or public.quiz_open(day) or public.door_is_revealed(day) or public.is_admin());
grant select on public.montag_bilder to authenticated;
grant all on public.montag_bilder to service_role;

-- Bilddatei ansehen, wenn man den Eintrag sehen darf
create policy "Montagsmaler-Bild ansehen" on storage.objects for select to authenticated
  using (bucket_id = 'posts' and exists (select 1 from public.montag_bilder m where m.path = objects.name));

-- Rate-Tipps: shown_at = Zeichnung angezeigt (Start der Minute), guess/correct nach dem Tipp
create table public.montag_guesses (
  day int not null references public.doors(day) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  bild_id uuid not null references public.montag_bilder(id) on delete cascade,
  shown_at timestamptz not null default now(),
  guess text,
  correct boolean,
  answered_at timestamptz,
  primary key (user_id, bild_id)
);
alter table public.montag_guesses enable row level security;   -- nur über die Funktionen unten

-- Meine 3 Begriffe (beim ersten Mal zugelost: die am seltensten vergebenen, bei Gleichstand zufällig)
create function public.montag_meine(d int)
returns table (slot int, term text, fertig boolean, path text)
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid(); s int; n int;
begin
  if me is null or not exists (select 1 from doors where day = d and kind = 'montag') then return; end if;
  if not door_is_open(d) then  -- Admin-Vorschau: Beispiele zeigen, nichts festlegen
    if not is_admin() then return; end if;
    return query select x.i, x.term, false, null::text
      from (select row_number() over ()::int as i, t.term from (select term from montag_terms where day = d order by random() limit 3) t) x;
    return;
  end if;
  if not exists (select 1 from montag_assign a where a.day = d and a.user_id = me)
     and not door_is_revealed(d) and not quiz_open(d) then
    perform pg_advisory_xact_lock(hashtext('montag'), d);
    for s in 1..3 loop
      select m.nr into n from montag_terms m
        left join montag_assign a on a.day = m.day and a.nr = m.nr
        where m.day = d and m.nr not in (select x.nr from montag_assign x where x.day = d and x.user_id = me)
        group by m.nr order by count(a.user_id), random() limit 1;
      exit when n is null;
      insert into montag_assign (day, user_id, slot, nr) values (d, me, s, n) on conflict do nothing;
    end loop;
  end if;
  return query
    select a.slot, t.term, b.id is not null, b.path
    from montag_assign a
    join montag_terms t on t.day = a.day and t.nr = a.nr
    left join montag_bilder b on b.day = a.day and b.user_id = a.user_id and b.slot = a.slot
    where a.day = d and a.user_id = me
    order by a.slot;
end $$;

-- Zeichnung zu Begriff s abgeben (ein Versuch pro Begriff, nur bis 18 Uhr). p = null: Zeit abgelaufen, leer.
create function public.montag_abgeben(d int, s int, p text) returns void
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'Nicht angemeldet'; end if;
  if not door_is_open(d) or door_is_revealed(d) then raise exception 'Das Türchen ist gerade nicht offen'; end if;
  if quiz_open(d) then raise exception 'Zeichnungen gehen nur bis 18 Uhr'; end if;
  if not exists (select 1 from montag_assign where day = d and user_id = me and slot = s) then raise exception 'Du hast noch keinen Begriff'; end if;
  if p is not null and p not like d || '/' || me || '/%' then raise exception 'Falscher Speicherort'; end if;
  insert into montag_bilder (day, user_id, slot, path) values (d, me, s, p);
exception when unique_violation then
  raise exception 'Diesen Begriff hast du schon abgegeben';
end $$;

-- Rate-Karten: alle Zeichnungen der anderen, mit eigenem Stand
create function public.montag_items(d int)
returns table (k text, path text, guess text, correct boolean, term text, left_secs int)
language sql stable security definer set search_path = public as $$
  select b.id::text, b.path, g.guess, g.correct,
         case when g.answered_at is not null or door_is_revealed(d) then t.term end,
         case when g.shown_at is null then 60
              else greatest(0, 60 - floor(extract(epoch from (now() - g.shown_at)))::int) end
  from montag_bilder b
  join montag_assign a on a.day = b.day and a.user_id = b.user_id and a.slot = b.slot
  join montag_terms t on t.day = a.day and t.nr = a.nr
  left join montag_guesses g on g.bild_id = b.id and g.user_id = auth.uid()
  where b.day = d and b.path is not null and b.user_id <> auth.uid() and auth.uid() is not null and quiz_open(d)
  order by md5(b.id::text || auth.uid()::text);
$$;

-- Zeichnung anzeigen: startet die Minute (beim zweiten Aufruf läuft sie einfach weiter). Gibt die Restsekunden zurück.
create function public.montag_zeigen(d int, k text) returns int
language plpgsql volatile security definer set search_path = public as $$
declare b montag_bilder; t timestamptz;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if not quiz_open(d) or door_is_revealed(d) then raise exception 'Das Raten läuft gerade nicht'; end if;
  select * into b from montag_bilder where id::text = k and day = d and path is not null;
  if b.id is null or b.user_id = auth.uid() then raise exception 'Unbekannte Zeichnung'; end if;
  insert into montag_guesses (day, user_id, bild_id) values (d, auth.uid(), b.id) on conflict do nothing;
  select shown_at into t from montag_guesses where user_id = auth.uid() and bild_id = b.id;
  return greatest(0, 60 - floor(extract(epoch from (now() - t)))::int);
end $$;

-- Tipp abgeben: ein Versuch, innerhalb der Minute (2 Sekunden Kulanz für die Leitung)
create function public.montag_guess(d int, k text, g text)
returns table (correct boolean, term text)
language plpgsql volatile security definer set search_path = public as $$
declare b montag_bilder; t text; acc text[]; r montag_guesses; late boolean;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if not quiz_open(d) or door_is_revealed(d) then raise exception 'Das Raten läuft gerade nicht'; end if;
  select * into b from montag_bilder where id::text = k and day = d and path is not null;
  if b.id is null or b.user_id = auth.uid() then raise exception 'Unbekannte Zeichnung'; end if;
  select m.term, m.accepted into t, acc from montag_assign a join montag_terms m on m.day = a.day and m.nr = a.nr
    where a.day = d and a.user_id = b.user_id and a.slot = b.slot;
  insert into montag_guesses (day, user_id, bild_id) values (d, auth.uid(), b.id) on conflict do nothing;
  select * into r from montag_guesses q where q.user_id = auth.uid() and q.bild_id = b.id for update;
  if r.answered_at is null then
    late := now() > r.shown_at + interval '62 seconds';
    update montag_guesses q set
      guess = case when late or btrim(coalesce(g, '')) = '' then '⏱' else left(btrim(g), 80) end,
      correct = not late and answer_matches(coalesce(g, ''), case when cardinality(acc) > 0 then acc else array[t] end),
      answered_at = now()
    where q.user_id = auth.uid() and q.bild_id = b.id;
  end if;
  return query select q.correct, t from montag_guesses q where q.user_id = auth.uid() and q.bild_id = b.id;
end $$;

-- Bestenliste (Spalten wie bisher, damit Gesamtwertung und Tagespunkte weiter passen).
-- Vor Mitternacht nur die eigene Zeile.
drop function if exists public.montag_board(int);
create function public.montag_board(d int)
returns table (user_id uuid, name text, richtig int, erraten int, gesamt int, platz int, is_me boolean, schnitt numeric)
language sql stable security definer set search_path = public as $$
  with
  teil as (select b.user_id from montag_bilder b where b.day = d and b.path is not null
           union select g.user_id from montag_guesses g where g.day = d and g.answered_at is not null),
  werte as (
    select t.user_id,
      (select count(*) from montag_guesses g where g.day = d and g.user_id = t.user_id and g.correct)::int as richtig,
      (select count(*) from montag_guesses g join montag_bilder b on b.id = g.bild_id
        where g.day = d and b.user_id = t.user_id and g.correct)::int as erraten,
      (select avg(least(60, extract(epoch from (g.answered_at - g.shown_at))))
        from montag_guesses g where g.day = d and g.user_id = t.user_id and g.correct) as schnitt,
      coalesce((select max(answered_at) from montag_guesses g where g.day = d and g.user_id = t.user_id),
               (select max(created_at) from montag_bilder b where b.day = d and b.user_id = t.user_id)) as fertig
    from teil t
  ),
  rang as (
    select w.*, w.richtig + w.erraten as gesamt,
      row_number() over (order by w.richtig + w.erraten desc, w.schnitt nulls last, w.fertig) as platz
    from werte w
  )
  select r.user_id, p.name, r.richtig, r.erraten, r.gesamt, r.platz::int, r.user_id = auth.uid(), round(r.schnitt, 1)
  from rang r join profiles p on p.id = r.user_id
  where auth.uid() is not null and (door_is_revealed(d) or r.user_id = auth.uid())
  order by r.platz;
$$;

-- Auflösung: alle Zeichnungen mit Begriff, wer sie gemalt hat und wie oft sie erkannt wurden (eigene schon vorher)
create function public.montag_reveal(d int)
returns table (user_id uuid, name text, slot int, term text, path text, erkannt int)
language sql stable security definer set search_path = public as $$
  select b.user_id, p.name, b.slot, t.term, b.path,
    (select count(*) from montag_guesses g where g.bild_id = b.id and g.correct)::int
  from montag_bilder b
  join profiles p on p.id = b.user_id
  join montag_assign a on a.day = b.day and a.user_id = b.user_id and a.slot = b.slot
  join montag_terms t on t.day = a.day and t.nr = a.nr
  where b.day = d and b.path is not null and auth.uid() is not null
    and (door_is_revealed(d) or b.user_id = auth.uid())
  order by p.name, b.slot;
$$;

revoke execute on function public.montag_meine(int), public.montag_abgeben(int, int, text), public.montag_items(int),
  public.montag_zeigen(int, text), public.montag_guess(int, text, text), public.montag_board(int), public.montag_reveal(int) from anon, public;
grant execute on function public.montag_meine(int), public.montag_abgeben(int, int, text), public.montag_items(int),
  public.montag_zeigen(int, text), public.montag_guess(int, text, text), public.montag_board(int), public.montag_reveal(int) to authenticated;

-- Montagsmaler zählt als erledigt, wenn alle 3 Begriffe abgegeben sind
create or replace function public.door_overview()
returns table (day int, kind text, is_open boolean, is_revealed boolean, done boolean, count int, countdown int,
               started boolean, quiz boolean, quiz_open boolean, abgabe_zu boolean)
language sql stable security definer set search_path = public as $$
  select d.day,
    case when public.is_admin() or public.door_is_open(d.day) then d.kind end,
    public.door_is_open(d.day), public.door_is_revealed(d.day),
    exists (select 1 from public.answers a where a.day = d.day and a.user_id = auth.uid())
      or exists (select 1 from public.posts p where p.day = d.day and p.user_id = auth.uid())
      or public.film_done(d.day)
      or (select count(*) from public.montag_bilder b where b.day = d.day and b.user_id = auth.uid()) >= 3,
    (select count(*)::int from public.answers a where a.day = d.day)
      + (select count(*)::int from public.posts p where p.day = d.day)
      + (select count(distinct f.user_id)::int from public.film_answers f where f.day = d.day)
      + (select count(distinct b.user_id)::int from public.montag_bilder b where b.day = d.day),
    d.countdown,
    exists (select 1 from public.door_starts s where s.day = d.day and s.user_id = auth.uid()),
    public.is_quiz(d.day),
    public.quiz_open(d.day),
    public.abgabe_zu(d.day)
  from public.doors d
  where auth.uid() is not null
  order by d.day;
$$;

-- Zeichnungen gehen beim Montagsmaler nicht mehr über posts
create or replace function public.posts_quiz_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.abgabe_zu(new.day) then raise exception 'Abgeben ging nur bis 18 Uhr'; end if;
  if exists (select 1 from doors where day = new.day and kind = 'montag') then
    raise exception 'Beim Montagsmaler bitte über die Zeichen-Ansicht abgeben';
  end if;
  return new;
end $$;

-- Reset löscht auch die neuen Montagsmaler-Daten
create or replace function public.admin_reset() returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Nur für Admins'; end if;
  delete from montag_guesses where true;
  delete from montag_bilder where true;
  delete from montag_assign where true;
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
