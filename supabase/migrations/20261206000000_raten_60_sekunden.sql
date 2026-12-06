-- „Wer ist das?“ neu: 1 Minute pro Foto, alle 5 Sekunden schärfer.
-- Fotos mit 13 Stufen: 12 Pixelstufen (je 5 Sekunden), Stufe 13 = scharf nach 60 Sekunden.
-- Punkte nach Sekunden: 60 sofort, 1 Punkt nach 59 Sekunden, 0 wenn scharf.
-- Fotos mit 5 Stufen (frühere Tage) laufen weiter wie bisher: alle 4 Sekunden schärfer, 4 bis 0 Punkte.

alter table public.raten_bilder drop constraint raten_bilder_stages_check;
alter table public.raten_bilder add constraint raten_bilder_stages_check check (cardinality(stages) in (5, 13));

-- Stufe nach Startzeit und Anzahl der Stufen
create function public.raten_stufe(started timestamptz, n int) returns int
language sql stable as $$
  select case when n = 5
    then least(5, 1 + floor(extract(epoch from (now() - started)) / 4)::int)
    else least(n, 1 + floor(extract(epoch from (now() - started)) / 5)::int) end;
$$;

-- Punkte für einen richtigen Tipp jetzt: alt 5 − Stufe, neu jede Sekunde einer weniger
create function public.raten_punkte(started timestamptz, n int) returns int
language sql stable as $$
  select case when n = 5
    then 5 - raten_stufe(started, 5)
    else greatest(0, 60 - floor(extract(epoch from (now() - started)))::int) end;
$$;

drop function public.raten_start(int, int);
create function public.raten_start(d int, n int)
returns table (stufe int, bild text, fertig boolean, stufen int, sek double precision)
language plpgsql volatile security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  b raten_bilder;
  r raten_runden;
  k int;
  s int;
begin
  if not raten_darf(d) then return; end if;
  if not is_admin() and door_is_revealed(d) then return; end if;   -- vorbei: nur noch ansehen
  select * into b from raten_bilder where day = d and nr = n;
  if not found then return; end if;
  k := cardinality(b.stages);
  insert into raten_runden (day, user_id, nr) values (d, me, n) on conflict do nothing;
  select * into r from raten_runden where day = d and user_id = me and nr = n;
  s := case when r.tipp is not null then k else raten_stufe(r.started_at, k) end;
  return query select s, b.stages[s], r.tipp is not null, k, extract(epoch from (now() - r.started_at))::double precision;
end;
$$;

create or replace function public.raten_bild(d int, n int, habe int)
returns table (stufe int, bild text)
language sql stable security definer set search_path = public as $$
  select s, case when s <> habe then b.stages[s] end
  from raten_runden r
  join raten_bilder b on b.day = r.day and b.nr = r.nr
  cross join lateral (select case when r.tipp is not null then cardinality(b.stages)
                                  else raten_stufe(r.started_at, cardinality(b.stages)) end as s) z
  where r.day = d and r.nr = n and r.user_id = auth.uid() and raten_darf(d);
$$;

create or replace function public.raten_tipp(d int, n int, t text)
returns table (correct boolean, points int, solution text, bild text, gesamt int)
language plpgsql volatile security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  b raten_bilder;
  r raten_runden;
  ok boolean;
  pts int;
  total int;
  k int;
begin
  if not raten_darf(d) then return; end if;
  if not is_admin() and door_is_revealed(d) then return; end if;
  select * into b from raten_bilder where day = d and nr = n;
  select * into r from raten_runden where day = d and user_id = me and nr = n for update;
  if b.day is null or r.day is null then return; end if;
  k := cardinality(b.stages);
  if r.tipp is null then
    ok := public.answer_matches(t, b.accepted || b.solution);
    pts := case when ok then raten_punkte(r.started_at, k) else 0 end;
    update raten_runden set tipp = left(t, 60), correct = ok, points = pts
      where day = d and user_id = me and nr = n;
    -- Gesamtpunkte als „Antwort“ speichern (für die Bestenliste), solange das Türchen nicht vorbei ist
    select coalesce(sum(x.points), 0) into total from raten_runden x where x.day = d and x.user_id = me;
    if is_admin() or not door_is_revealed(d) then
      insert into answers (day, user_id, answer) values (d, me, total::text)
      on conflict (day, user_id) do update set answer = excluded.answer, updated_at = now();
    end if;
  end if;
  select * into r from raten_runden where day = d and user_id = me and nr = n;
  select coalesce(sum(x.points), 0) into total from raten_runden x where x.day = d and x.user_id = me;
  return query select r.correct, r.points, b.solution, b.stages[k], total;
end;
$$;

create or replace function public.raten_aufloesung(d int)
returns table (nr int, solution text, bild text)
language sql stable security definer set search_path = public as $$
  select b.nr, b.solution, b.stages[cardinality(b.stages)] from raten_bilder b
  where b.day = d and auth.uid() is not null and (is_admin() or door_is_revealed(d))
  order by b.nr;
$$;

-- Admin: scharfes Bild + Anzahl Stufen (zum Umstellen alter Fotos auf 60 Sekunden)
drop function public.raten_admin_list(int);
create function public.raten_admin_list(d int)
returns table (nr int, solution text, accepted text[], bild text, stufen int)
language sql stable security definer set search_path = public as $$
  select b.nr, b.solution, b.accepted, b.stages[cardinality(b.stages)], cardinality(b.stages)
  from raten_bilder b where b.day = d and is_admin() order by b.nr;
$$;

create or replace function public.raten_admin_save(d int, n int, sol text, acc text[], st text[])
returns int
language plpgsql volatile security definer set search_path = public as $$
declare k int;
begin
  if not is_admin() then raise exception 'Nur für Admins'; end if;
  if coalesce(btrim(sol), '') = '' then raise exception 'Name fehlt'; end if;
  if st is not null and cardinality(st) not in (5, 13) then raise exception 'Es braucht 13 Bildstufen'; end if;
  if n is null then
    if st is null then raise exception 'Foto fehlt'; end if;
    select coalesce(max(nr), 0) + 1 into k from raten_bilder where day = d;
    insert into raten_bilder (day, nr, solution, accepted, stages) values (d, k, btrim(sol), coalesce(acc, '{}'), st);
    return k;
  end if;
  update raten_bilder set solution = btrim(sol), accepted = coalesce(acc, '{}'), stages = coalesce(st, stages)
    where day = d and nr = n;
  if not found then raise exception 'Foto % gibt es nicht', n; end if;
  return n;
end $$;

revoke execute on function public.raten_start(int, int), public.raten_admin_list(int) from anon, public;
grant execute on function public.raten_start(int, int), public.raten_admin_list(int) to authenticated;
