-- ============================================================
-- Pflichtangaben pro Ordner (Simon, 2026-12-30): Hochschule, Modul,
-- Professor und Semester.
--
-- Ein Ordner ist in genau einem von drei Zuständen:
--   1. Uni-Modul: alle vier Angaben gesetzt
--   2. kein Uni-Modul (privat): kein_uni_modul = true, alle vier leer
--   3. noch offen: nichts gesetzt (Ordner von vor dieser Migration und aus
--      älteren App-Versionen). Der KI-Konnektor legt darin nichts an, bis die
--      Angaben nachgetragen sind (siehe teach-mcp).
-- Halb ausgefüllt gibt es nicht, dafür sorgt der CHECK.
--
-- semester: "2026-SS" = Sommersemester 2026, "2026-WS" = Wintersemester
-- 2026/27 (Jahr des Beginns). So sortiert die Spalte zeitlich richtig.
--
-- Nur neue Spalten: RLS und die bestehenden Grants gelten automatisch auch
-- für sie. Jeder sieht weiterhin nur die eigenen Ordner, geteilt oder
-- ausgewertet wird hier nichts.
--
-- Reihenfolge beim Ausrollen: erst diese Migration, dann teach-mcp, dann die
-- neue App. Ohne die Spalten schlagen dort Lesen bzw. Anlegen fehl.
-- ============================================================

alter table public.folders
  add column if not exists hochschule text,
  add column if not exists modul text,
  add column if not exists professor text,
  add column if not exists semester text,
  add column if not exists kein_uni_modul boolean not null default false;

alter table public.folders drop constraint if exists folders_module_details_check;
alter table public.folders add constraint folders_module_details_check check (
  num_nonnulls(hochschule, modul, professor, semester) = 0
  or (
    not kein_uni_modul
    and num_nonnulls(hochschule, modul, professor, semester) = 4
    and char_length(btrim(hochschule)) between 2 and 200
    and char_length(btrim(modul)) between 2 and 150
    and char_length(btrim(professor)) between 2 and 150
    and semester ~ '^20[0-9]{2}-(SS|WS)$'
  )
);
