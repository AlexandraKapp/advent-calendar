-- Montagsmaler: Zeichnen ohne Zeitlimit. Raten weiter 1 Minute pro Bild, aber die Punkte zählen runter:
-- sofort richtig = 60 Punkte, nach 30 Sekunden = 30, mindestens 1.
-- Wer gezeichnet hat, bekommt dieselben Punkte wie die Ratenden, die die Zeichnung erkannt haben.

create or replace function public.montag_punkte(shown timestamptz, answered timestamptz) returns int
language sql immutable as $$
  select greatest(1, 60 - floor(extract(epoch from (answered - shown)))::int);
$$;

drop function if exists public.montag_guess(int, text, text);
create function public.montag_guess(d int, k text, g text)
returns table (correct boolean, term text, punkte int)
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
  return query select q.correct, t, case when q.correct then montag_punkte(q.shown_at, q.answered_at) else 0 end
    from montag_guesses q where q.user_id = auth.uid() and q.bild_id = b.id;
end $$;

-- Bestenliste: richtig = Ratepunkte, erraten = Punkte für die eigenen Zeichnungen (Spalten wie bisher)
create or replace function public.montag_board(d int)
returns table (user_id uuid, name text, richtig int, erraten int, gesamt int, platz int, is_me boolean, schnitt numeric)
language sql stable security definer set search_path = public as $$
  with
  teil as (select b.user_id from montag_bilder b where b.day = d and b.path is not null
           union select g.user_id from montag_guesses g where g.day = d and g.answered_at is not null),
  werte as (
    select t.user_id,
      coalesce((select sum(montag_punkte(g.shown_at, g.answered_at)) from montag_guesses g
        where g.day = d and g.user_id = t.user_id and g.correct), 0)::int as richtig,
      coalesce((select sum(montag_punkte(g.shown_at, g.answered_at)) from montag_guesses g join montag_bilder b on b.id = g.bild_id
        where g.day = d and b.user_id = t.user_id and g.correct), 0)::int as erraten,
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

revoke execute on function public.montag_guess(int, text, text) from anon, public;
grant execute on function public.montag_guess(int, text, text) to authenticated;

-- Zeichnen ohne Zeitlimit (nur Türchen, die noch nicht vorbei sind)
update doors set seconds = null, question = 'Zeichne deine 3 geheimen Begriffe, ganz ohne Zeitdruck. Ab 18 Uhr raten alle, was es ist: Je schneller, desto mehr Punkte!'
where kind = 'montag' and not door_is_revealed(day);
