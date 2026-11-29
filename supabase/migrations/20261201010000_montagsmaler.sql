-- Montagsmaler (kind 'montag'): Jede Person bekommt einen geheimen Begriff und zeichnet ihn (30 s ab dem ersten Strich).
--   * Abgabe bis 18 Uhr. 18–24 Uhr Quiz: Zeichnungen der anderen ansehen und den Begriff eintippen (ein Versuch).
--   * Tagesbestenliste: richtige Tipps + wie oft die eigene Zeichnung erkannt wurde → Platz 1–3: 3/2/1 (nach Mitternacht).
--   * Begriffe stehen nur in der Datenbank (montag_terms), nie im Code.

alter table public.doors drop constraint if exists doors_kind_check;
alter table public.doors add constraint doors_kind_check check (kind in ('emoji', 'wort', 'aufgabe', 'frage', 'meme', 'schaetzen', 'spiel', 'raten', 'foto', 'zeichnen', 'frei', 'rueckblick', 'filme', 'montag'));

create or replace function public.is_challenge(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.doors where day = d and kind in ('foto', 'zeichnen', 'frei', 'montag'));
$$;

-- Quiz-Zeitplan (18 Uhr) gilt auch für Montagsmaler
create or replace function public.is_quiz(d int) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from doors where day = d and (kind = 'montag' or (kind = 'aufgabe' and question like '%{person}%')));
$$;

create table if not exists public.montag_terms (
  day int not null references public.doors(day) on delete cascade,
  nr  int not null,
  term text not null,
  accepted text[] not null default '{}',
  primary key (day, nr)
);
alter table public.montag_terms enable row level security;

create table if not exists public.montag_assign (
  day int not null references public.doors(day) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  nr int not null,
  primary key (day, user_id)
);
alter table public.montag_assign enable row level security;

create table if not exists public.montag_guesses (
  day int not null references public.doors(day) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  author_id uuid not null references public.profiles(id) on delete cascade,
  guess text not null,
  correct boolean not null,
  created_at timestamptz not null default now(),
  primary key (day, user_id, author_id),
  check (user_id <> author_id)
);
alter table public.montag_guesses enable row level security;

-- Eigener Begriff (wird beim ersten Mal zugelost: der am seltensten vergebene, bei Gleichstand zufällig)
create or replace function public.montag_term(d int) returns text
language plpgsql volatile security definer set search_path = public as $$
declare me uuid := auth.uid(); n int; t text;
begin
  if me is null or not exists (select 1 from doors where day = d and kind = 'montag') then return null; end if;
  select nr into n from montag_assign where day = d and user_id = me;
  if n is null then
    if not door_is_open(d) then  -- Admin-Vorschau: nur zeigen, nicht festlegen
      select term into t from montag_terms where day = d order by random() limit 1;
      return t;
    end if;
    if door_is_revealed(d) or quiz_open(d) then return null; end if;
    perform pg_advisory_xact_lock(hashtext('montag'), d);
    select m.nr into n from montag_terms m
      left join montag_assign a on a.day = m.day and a.nr = m.nr
      where m.day = d group by m.nr order by count(a.user_id), random() limit 1;
    insert into montag_assign (day, user_id, nr) values (d, me, n) on conflict do nothing;
    select nr into n from montag_assign where day = d and user_id = me;
  end if;
  select term into t from montag_terms where day = d and nr = n;
  return t;
end $$;

-- Zeichnung nur bis 18 Uhr und nur mit zugelostem Begriff
create or replace function public.posts_quiz_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from doors where day = new.day and kind = 'montag') then
    if quiz_open(new.day) then raise exception 'Zeichnungen gehen nur bis 18 Uhr'; end if;
    if not exists (select 1 from montag_assign where day = new.day and user_id = new.user_id) then raise exception 'Du hast noch keinen Begriff'; end if;
  end if;
  return new;
end $$;
drop trigger if exists posts_0_quiz_guard on public.posts;
create trigger posts_0_quiz_guard before insert on public.posts for each row execute function public.posts_quiz_guard();

-- Galerie: an Quiz-Tagen vor 18 Uhr nur das Eigene (auch als Admin), ab 18 Uhr fürs Quiz sichtbar
drop policy if exists "Galerie nach eigenem Beitrag" on public.posts;
create policy "Galerie nach eigenem Beitrag" on public.posts
  for select to authenticated using (
    user_id = auth.uid() or public.door_is_revealed(day) or public.door_is_open(24) or public.quiz_open(day)
    or (not public.is_quiz(day) and (public.is_admin() or public.has_posted(day) or public.countdown_over(day)))
  );

-- Quiz-Karten: Zeichnungen der anderen (Pfad zum Bild), eigener Tipp und Auflösung, falls schon getippt
create or replace function public.montag_items(d int)
returns table (k text, path text, guess text, correct boolean, term text)
language sql stable security definer set search_path = public as $$
  select quiz_key(d, p.user_id), p.path, g.guess, g.correct,
         case when g.user_id is not null or door_is_revealed(d) then t.term end
  from posts p
  join montag_assign a on a.day = p.day and a.user_id = p.user_id
  join montag_terms t on t.day = a.day and t.nr = a.nr
  left join montag_guesses g on g.day = p.day and g.author_id = p.user_id and g.user_id = auth.uid()
  where p.day = d and p.user_id <> auth.uid() and auth.uid() is not null and quiz_open(d)
  order by md5(p.user_id::text || auth.uid()::text);
$$;

create or replace function public.montag_guess(d int, k text, g text)
returns table (correct boolean, term text)
language plpgsql volatile security definer set search_path = public as $$
declare author uuid; t text; acc text[];
begin
  if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
  if not quiz_open(d) or door_is_revealed(d) then raise exception 'Das Quiz läuft gerade nicht'; end if;
  select p.user_id into author from posts p where p.day = d and quiz_key(d, p.user_id) = k;
  if author is null or author = auth.uid() then raise exception 'Unbekannte Karte'; end if;
  select m.term, m.accepted into t, acc from montag_assign a join montag_terms m on m.day = a.day and m.nr = a.nr
    where a.day = d and a.user_id = author;
  insert into montag_guesses (day, user_id, author_id, guess, correct)
  values (d, auth.uid(), author, left(btrim(coalesce(g, '')), 80),
          answer_matches(coalesce(g, ''), case when cardinality(acc) > 0 then acc else array[t] end))
  on conflict (day, user_id, author_id) do nothing;
  return query select q.correct, t from montag_guesses q where q.day = d and q.user_id = auth.uid() and q.author_id = author;
end $$;

-- Bestenliste: vor Mitternacht nur die eigene Zeile
create or replace function public.montag_board(d int)
returns table (user_id uuid, name text, richtig int, erraten int, gesamt int, platz int, is_me boolean)
language sql stable security definer set search_path = public as $$
  with
  teil as (select user_id from posts where day = d union select user_id from montag_guesses where day = d),
  werte as (
    select t.user_id,
      (select count(*) from montag_guesses g where g.day = d and g.user_id = t.user_id and g.correct)::int as richtig,
      (select count(*) from montag_guesses g where g.day = d and g.author_id = t.user_id and g.correct)::int as erraten,
      coalesce((select max(created_at) from montag_guesses g where g.day = d and g.user_id = t.user_id),
               (select min(created_at) from posts p where p.day = d and p.user_id = t.user_id)) as fertig
    from teil t
  ),
  rang as (
    select w.*, w.richtig + w.erraten as gesamt,
      row_number() over (order by w.richtig + w.erraten desc, w.fertig) as platz
    from werte w
  )
  select r.user_id, p.name, r.richtig, r.erraten, r.gesamt, r.platz::int, r.user_id = auth.uid()
  from rang r join profiles p on p.id = r.user_id
  where auth.uid() is not null and (door_is_revealed(d) or r.user_id = auth.uid())
  order by r.platz;
$$;

-- Auflösung nach Mitternacht: wer hat was gezeichnet
create or replace function public.montag_reveal(d int)
returns table (user_id uuid, term text)
language sql stable security definer set search_path = public as $$
  select a.user_id, t.term from montag_assign a join montag_terms t on t.day = a.day and t.nr = a.nr
  where a.day = d and (door_is_revealed(d) or a.user_id = auth.uid());
$$;

grant execute on function public.montag_term(int), public.montag_items(int), public.montag_guess(int, text, text),
  public.montag_board(int), public.montag_reveal(int) to authenticated;

-- Gesamtwertung: Montagsmaler wie Spiele (nach Mitternacht); Reaktionen dort zählen nicht
create or replace function public.scoreboard()
returns table(user_id uuid, name text, punkte int, raetsel int, spiele int, mitmachen int, reaktionen int, is_me boolean)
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
  )
  select pr.id, pr.name,
    (coalesce(r.p, 0) + coalesce(sp.p, 0) + coalesce(m.p, 0) + coalesce(rk.p, 0))::int,
    coalesce(r.p, 0)::int, coalesce(sp.p, 0)::int, coalesce(m.p, 0)::int, coalesce(rk.p, 0)::int,
    pr.id = auth.uid()
  from profiles pr
  left join richtig r on r.user_id = pr.id
  left join spiele sp on sp.user_id = pr.id
  left join mit m on m.user_id = pr.id
  left join reak rk on rk.user_id = pr.id
  where auth.uid() is not null and exists (select 1 from profiles where id = auth.uid())
  order by 3 desc, pr.name;
$$;

-- Reset löscht auch Montagsmaler-Daten
create or replace function public.admin_reset() returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Nur für Admins'; end if;
  delete from montag_guesses where true;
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
