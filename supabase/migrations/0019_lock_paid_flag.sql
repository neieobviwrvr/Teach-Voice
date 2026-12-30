-- ============================================================
-- HD-Stimmen nur für freigeschaltete Konten (Simon, 2026-12-30).
--
-- `profiles.is_paid_user` (0006) wird jetzt wirklich ausgewertet: von der
-- Edge Function `text-to-speech` und von der App. Bisher durfte jeder Nutzer
-- seine eigene Zeile frei ändern und hätte sich selbst freischalten können.
-- Ab jetzt darf er sie nur noch lesen.
--
-- Freischalten geht nur mit Datenbankzugriff (es gibt noch keine echte
-- Bezahlfunktion), Befehl siehe CLAUDE.md.
-- ============================================================

drop policy if exists "Users manage own profile" on public.profiles;
drop policy if exists "Users read own profile" on public.profiles;

create policy "Users read own profile" on public.profiles
  for select to authenticated using (auth.uid() = user_id);

-- Doppelt gesichert: selbst eine später versehentlich zu weite Policy
-- erlaubt ohne diese Rechte kein Schreiben.
revoke all on public.profiles from public, anon, authenticated;
grant select on public.profiles to authenticated;

-- Konten von vor 0006 haben noch keine Zeile.
insert into public.profiles (user_id)
select id from auth.users
on conflict (user_id) do nothing;
