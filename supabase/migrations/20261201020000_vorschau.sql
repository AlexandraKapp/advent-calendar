-- Admin-Vorschau fürs Film-Quiz: vor dem Tag durchklicken, ohne dass etwas gespeichert wird
create or replace function public.film_preview(d int)
returns table (nr int, emoji text, total int)
language sql stable security definer set search_path = public as $$
  select i.nr, i.emoji, (select count(*)::int from film_items where day = d)
  from film_items i where i.day = d and is_admin() order by i.nr;
$$;
create or replace function public.film_preview_check(d int, n int, ans text)
returns table (correct boolean, solution text)
language sql stable security definer set search_path = public as $$
  select answer_matches(coalesce(ans, ''), case when cardinality(i.accepted) > 0 then i.accepted else array[i.solution] end), i.solution
  from film_items i where i.day = d and i.nr = n and is_admin();
$$;
grant execute on function public.film_preview(int), public.film_preview_check(int, int, text) to authenticated;
