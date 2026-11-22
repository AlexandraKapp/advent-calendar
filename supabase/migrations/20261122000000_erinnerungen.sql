-- Morgendliche Erinnerung (Web-Push): Jedes Gerät, das zugestimmt hat, landet hier.
-- Versendet wird von der Edge Function „erinnerung“, angestoßen per pg_cron um 8 Uhr Berliner Zeit.
create table if not exists public.push_subscriptions (
  endpoint   text primary key,
  user_id    uuid not null references auth.users(id) on delete cascade default auth.uid(),
  p256dh     text not null,
  auth       text not null,
  created_at timestamptz not null default now()
);
alter table public.push_subscriptions enable row level security;
grant select, insert, update, delete on public.push_subscriptions to authenticated;
grant all on public.push_subscriptions to service_role;

-- Jede Person sieht und verwaltet nur die eigenen Geräte.
drop policy if exists "eigene Geräte" on public.push_subscriptions;
create policy "eigene Geräte" on public.push_subscriptions
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

-- Gerät an- oder ummelden (gleicher Endpoint nach Kontowechsel → gehört dann der neuen Person)
create or replace function public.save_push(e text, k text, a text) returns void
language sql security definer set search_path = public as $$
  insert into public.push_subscriptions (endpoint, user_id, p256dh, auth)
  values (e, auth.uid(), k, a)
  on conflict (endpoint) do update set user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth;
$$;
revoke all on function public.save_push(text, text, text) from public, anon;
grant execute on function public.save_push(text, text, text) to authenticated;

-- Zeitplan: 1.–24. Dezember, 8:00 Berliner Zeit. pg_cron rechnet in UTC, deshalb stündlich 6 und 7 Uhr
-- und die Funktion prüft selbst, ob es in Berlin gerade 8 Uhr ist (so passt es auch bei Sommerzeit).
-- Adresse und Geheimnis der Funktion stehen im Vault (einmalig von Hand eintragen, siehe ANLEITUNG.md):
--   erinnerung_url     z. B. https://<ref>.supabase.co/functions/v1/erinnerung
--   erinnerung_secret  beliebiges langes Passwort, gleich wie REMINDER_SECRET der Funktion
create extension if not exists pg_cron;
create extension if not exists pg_net;

create or replace function public.erinnerung_ausloesen() returns void
language plpgsql security definer set search_path = public as $$
declare u text; s text;
begin
  if extract(hour from now() at time zone 'Europe/Berlin') <> 8 then return; end if;
  select decrypted_secret into u from vault.decrypted_secrets where name = 'erinnerung_url';
  select decrypted_secret into s from vault.decrypted_secrets where name = 'erinnerung_secret';
  if u is null or s is null then raise warning 'Erinnerung: erinnerung_url/erinnerung_secret fehlen im Vault'; return; end if;
  perform net.http_post(url := u, headers := jsonb_build_object('Content-Type', 'application/json', 'x-erinnerung', s), body := '{}'::jsonb);
end $$;
revoke all on function public.erinnerung_ausloesen() from public, anon, authenticated;

select cron.unschedule('erinnerung') where exists (select 1 from cron.job where jobname = 'erinnerung');
select cron.schedule('erinnerung', '0 6,7 1-24 12 *', 'select public.erinnerung_ausloesen()');
