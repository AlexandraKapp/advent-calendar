-- Montagsmaler-Vorschau für Admins: „term“ war mehrdeutig (Spalte und Rückgabefeld), deshalb kam ein Fehler
create or replace function public.montag_meine(d int)
returns table (slot int, term text, fertig boolean, path text)
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid(); s int; n int;
begin
  if me is null or not exists (select 1 from doors where day = d and kind = 'montag') then return; end if;
  if not door_is_open(d) then  -- Admin-Vorschau: Beispiele zeigen, nichts festlegen
    if not is_admin() then return; end if;
    return query select x.i, x.term, false, null::text
      from (select row_number() over ()::int as i, t.term from (select m.term from montag_terms m where m.day = d order by random() limit 3) t) x;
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
