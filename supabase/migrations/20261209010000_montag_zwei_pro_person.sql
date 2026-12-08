-- Montagsmaler: Alle zeichnen 3 Begriffe, geraten werden aber nur 2 Zeichnungen pro Person.
-- Welche 2, ist zufällig, aber für alle gleich (die Zeichnungs-IDs sind zufällig, daraus wird ausgelost).
-- Die Reihenfolge ist für jede ratende Person anders.

create or replace function public.montag_auswahl(d int, me uuid) returns setof uuid
language sql stable security definer set search_path = public as $$
  select x.id from (
    select b.id, row_number() over (partition by b.user_id order by md5(b.id::text)) as r
    from montag_bilder b
    where b.day = d and b.path is not null and b.user_id <> me
  ) x where x.r <= 2;
$$;
revoke all on function public.montag_auswahl(int, uuid) from public, anon, authenticated;

create or replace function public.montag_items(d int)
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
    and b.id in (select montag_auswahl(d, auth.uid()))
  order by md5(b.id::text || auth.uid()::text);
$$;

create or replace function public.montag_zeigen(d int, k text) returns int
language plpgsql volatile security definer set search_path = public as $$
declare b montag_bilder; t timestamptz;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if not quiz_open(d) or door_is_revealed(d) then raise exception 'Das Raten läuft gerade nicht'; end if;
  select * into b from montag_bilder where id::text = k and day = d and path is not null;
  if b.id is null or b.user_id = auth.uid() or b.id not in (select montag_auswahl(d, auth.uid())) then raise exception 'Unbekannte Zeichnung'; end if;
  insert into montag_guesses (day, user_id, bild_id) values (d, auth.uid(), b.id) on conflict do nothing;
  select shown_at into t from montag_guesses where user_id = auth.uid() and bild_id = b.id;
  return greatest(0, 60 - floor(extract(epoch from (now() - t)))::int);
end $$;

create or replace function public.montag_guess(d int, k text, g text)
returns table (correct boolean, term text)
language plpgsql volatile security definer set search_path = public as $$
declare b montag_bilder; t text; acc text[]; r montag_guesses; late boolean;
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if not quiz_open(d) or door_is_revealed(d) then raise exception 'Das Raten läuft gerade nicht'; end if;
  select * into b from montag_bilder where id::text = k and day = d and path is not null;
  if b.id is null or b.user_id = auth.uid() or b.id not in (select montag_auswahl(d, auth.uid())) then raise exception 'Unbekannte Zeichnung'; end if;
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
