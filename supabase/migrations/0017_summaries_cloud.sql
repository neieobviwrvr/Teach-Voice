-- ============================================================
-- Zusammenfassungen in der Cloud (Simon, 2026-11-22): auf allen Geräten
-- desselben Kontos abrufbar.
--
-- Titel, Ordner und Dateiangaben liegen in zwei Tabellen, die Dateien selbst
-- im PRIVATEN Storage-Bucket `summaries` unter `<user_id>/<summary_id>`.
-- Die IDs erzeugt die App (sie legt Einträge zuerst lokal an und lädt sie
-- später hoch), deshalb haben `id`-Spalten keinen Default.
--
-- Der Inhalt der Dateien wird nirgends gelesen oder ausgewertet. Beim Löschen
-- eines Kontos räumt die Edge Function `delete-account` die Dateien ab
-- (Storage kennt kein ON DELETE CASCADE), die Zeilen gehen per Cascade.
-- ============================================================

create table if not exists public.summary_folders (
  id uuid primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 300),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  -- Ziel des zusammengesetzten Fremdschlüssels unten.
  unique (id, user_id)
);

create table if not exists public.summaries (
  id uuid primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  folder_id uuid,
  title text not null check (char_length(title) between 1 and 300),
  original_file_name text not null check (char_length(original_file_name) between 1 and 300),
  -- Wird in der App zum lokalen Dateinamen, darf also keinen Pfad enthalten.
  file_extension text not null check (file_extension ~ '^[A-Za-z0-9]{1,16}$'),
  byte_size bigint not null check (byte_size between 0 and 52428800),
  imported_at timestamptz not null,
  updated_at timestamptz not null default now(),
  -- Zusammengesetzt, damit niemand auf den Ordner eines anderen Kontos zeigen
  -- kann (Fremdschlüssel-Prüfungen umgehen RLS). Ordner gelöscht = die Datei
  -- bleibt und steht danach unter "Ohne Ordner".
  constraint summaries_folder_same_user
    foreign key (folder_id, user_id)
    references public.summary_folders(id, user_id)
    on delete set null (folder_id)
);

create index if not exists idx_summary_folders_user on public.summary_folders(user_id);
create index if not exists idx_summaries_user on public.summaries(user_id);
create index if not exists idx_summaries_folder on public.summaries(folder_id, user_id);

drop trigger if exists trg_summary_folders_updated_at on public.summary_folders;
create trigger trg_summary_folders_updated_at before update on public.summary_folders
  for each row execute function public.set_updated_at();

drop trigger if exists trg_summaries_updated_at on public.summaries;
create trigger trg_summaries_updated_at before update on public.summaries
  for each row execute function public.set_updated_at();

-- ------------------------------------------------------------
-- Zeilen: jeder sieht und ändert nur die eigenen.
-- ------------------------------------------------------------

alter table public.summary_folders enable row level security;
alter table public.summaries enable row level security;

revoke all on public.summary_folders from anon;
revoke all on public.summaries from anon;
grant select, insert, update, delete on public.summary_folders to authenticated;
grant select, insert, update, delete on public.summaries to authenticated;

drop policy if exists "Users read own summary folders" on public.summary_folders;
create policy "Users read own summary folders" on public.summary_folders
  for select to authenticated using (auth.uid() = user_id);

drop policy if exists "Users insert own summary folders" on public.summary_folders;
create policy "Users insert own summary folders" on public.summary_folders
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists "Users update own summary folders" on public.summary_folders;
create policy "Users update own summary folders" on public.summary_folders
  for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "Users delete own summary folders" on public.summary_folders;
create policy "Users delete own summary folders" on public.summary_folders
  for delete to authenticated using (auth.uid() = user_id);

drop policy if exists "Users read own summaries" on public.summaries;
create policy "Users read own summaries" on public.summaries
  for select to authenticated using (auth.uid() = user_id);

drop policy if exists "Users insert own summaries" on public.summaries;
create policy "Users insert own summaries" on public.summaries
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists "Users update own summaries" on public.summaries;
create policy "Users update own summaries" on public.summaries
  for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "Users delete own summaries" on public.summaries;
create policy "Users delete own summaries" on public.summaries
  for delete to authenticated using (auth.uid() = user_id);

-- ------------------------------------------------------------
-- Dateien: privater Bucket, 50 MB pro Datei. Pfad genau
-- `<eigene user_id>/<datei>`, auth.uid() ist kleingeschrieben.
-- ------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit)
values ('summaries', 'summaries', false, 52428800)
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit;

drop policy if exists "Users read own summary files" on storage.objects;
create policy "Users read own summary files" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'summaries'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Users upload own summary files" on storage.objects;
create policy "Users upload own summary files" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'summaries'
    and array_length(storage.foldername(name), 1) = 1
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Users replace own summary files" on storage.objects;
create policy "Users replace own summary files" on storage.objects
  for update to authenticated
  using (
    bucket_id = 'summaries'
    and (storage.foldername(name))[1] = auth.uid()::text
  )
  with check (
    bucket_id = 'summaries'
    and array_length(storage.foldername(name), 1) = 1
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Users delete own summary files" on storage.objects;
create policy "Users delete own summary files" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'summaries'
    and (storage.foldername(name))[1] = auth.uid()::text
  );
