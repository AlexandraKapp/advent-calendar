-- Tür 24: Admins dürfen das Video über den Admin-Bereich der App hochladen und ersetzen
-- (nur genau diese eine Datei; ansehen weiterhin erst ab dem 24., Admins jederzeit).
drop policy if exists "Video hochladen (Admin)" on storage.objects;
create policy "Video hochladen (Admin)" on storage.objects for insert to authenticated
  with check (bucket_id = 'videos' and name = 'rueckblick-2026.mp4' and public.is_admin());
drop policy if exists "Video ersetzen (Admin)" on storage.objects;
create policy "Video ersetzen (Admin)" on storage.objects for update to authenticated
  using (bucket_id = 'videos' and public.is_admin())
  with check (bucket_id = 'videos' and name = 'rueckblick-2026.mp4' and public.is_admin());
drop policy if exists "Video löschen (Admin)" on storage.objects;
create policy "Video löschen (Admin)" on storage.objects for delete to authenticated
  using (bucket_id = 'videos' and public.is_admin());
