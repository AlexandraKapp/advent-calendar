-- Zweite Erinnerung um 18 Uhr Berliner Zeit: „Schau, was die anderen geantwortet haben“.
-- pg_cron rechnet in UTC: 6/7 Uhr (morgens) und 16/17 Uhr (abends); die Funktion nimmt nur die passende Berliner Stunde.
create or replace function public.erinnerung_ausloesen() returns void
language plpgsql security definer set search_path = public as $$
declare u text; s text; h int := extract(hour from now() at time zone 'Europe/Berlin');
begin
  if h not in (8, 18) then return; end if;
  select decrypted_secret into u from vault.decrypted_secrets where name = 'erinnerung_url';
  select decrypted_secret into s from vault.decrypted_secrets where name = 'erinnerung_secret';
  if u is null or s is null then raise warning 'Erinnerung: erinnerung_url/erinnerung_secret fehlen im Vault'; return; end if;
  perform net.http_post(url := u, headers := jsonb_build_object('Content-Type', 'application/json', 'x-erinnerung', s),
    body := jsonb_build_object('slot', case when h = 18 then 'abend' else 'morgen' end));
end $$;
revoke all on function public.erinnerung_ausloesen() from public, anon, authenticated;

select cron.unschedule('erinnerung') where exists (select 1 from cron.job where jobname = 'erinnerung');
select cron.schedule('erinnerung', '0 6,7,16,17 1-24 12 *', 'select public.erinnerung_ausloesen()');
