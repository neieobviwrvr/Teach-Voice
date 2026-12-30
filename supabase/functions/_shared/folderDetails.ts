// supabase/functions/_shared/folderDetails.ts
//
// Pflichtangaben eines Ordners (0018_folder_module_details.sql): Hochschule,
// Modul, Professor, Semester -- oder ausdrücklich "kein Uni-Modul".
// Reine Prüf- und Aufräumregeln ohne Datenbankzugriff. Die Regeln für Namen
// und Platzhalter gelten genauso in der App (Core/FolderDetails.swift).

import { findHochschule } from "./hochschulen.ts";

/// Die Spalten aus `folders`, so wie PostgREST sie liefert.
export interface FolderDetailColumns {
  hochschule: string | null;
  modul: string | null;
  professor: string | null;
  semester: string | null;
  kein_uni_modul: boolean;
}

export const FOLDER_DETAIL_SELECT = "hochschule,modul,professor,semester,kein_uni_modul";

/// Eingabe von Claude (Schema siehe teach-mcp).
export type AngabenEingabe =
  | {
    art: "uni_modul";
    hochschule: string;
    hochschule_nicht_in_liste?: boolean;
    modul: string;
    professor: string;
    semester: string;
  }
  | { art: "kein_uni_modul" };

export const SEMESTER_PATTERN = /^20\d{2}-(SS|WS)$/;

export function hasDetails(folder: FolderDetailColumns): boolean {
  return folder.kein_uni_modul === true || Boolean(folder.hochschule && folder.modul && folder.professor && folder.semester);
}

/// "2026-WS" -> "Wintersemester 2026/27"
export function semesterLabel(code: string): string {
  const jahr = Number(code.slice(0, 4));
  return code.endsWith("WS")
    ? `Wintersemester ${jahr}/${String((jahr + 1) % 100).padStart(2, "0")}`
    : `Sommersemester ${jahr}`;
}

/// So sieht Claude die Angaben in list_library.
export function describeDetails(folder: FolderDetailColumns): unknown {
  if (folder.kein_uni_modul) return "kein Uni-Modul";
  if (!hasDetails(folder)) return null;
  return {
    hochschule: folder.hochschule,
    modul: folder.modul,
    professor: folder.professor,
    semester: folder.semester,
    semester_name: semesterLabel(folder.semester!),
  };
}

export function collapse(text: string): string {
  return text.normalize("NFC").trim().replace(/\s+/g, " ");
}

const TITEL = new Set([
  "prof", "professor", "professorin", "dr", "dres", "pd", "apl", "herr", "frau", "h.c.", "hc", "habil", "habil.", "med.",
  "rer.", "nat.", "phil.", "jur.", "iur.", "oec.", "pol.", "soc.", "psych.", "ing.", "paed.", "theol.", "mult.", "publ.",
  "msc", "m.sc.", "m.a.", "mba", "ph.d.", "phd",
]);

/// Titel und Anrede am Anfang weglassen, damit "Prof. Dr. Muster" und "Muster"
/// nicht als zwei Personen gelten.
export function cleanPerson(text: string): string {
  const woerter = collapse(text).split(" ");
  while (woerter.length > 0) {
    const wort = woerter[0].toLowerCase();
    const istTitel = TITEL.has(wort) || /^(prof\.|dr\.|dipl\.|dipl-|priv\.|jun\.|juniorprof|apl\.|dres\.)/.test(wort);
    if (!istTitel) break;
    woerter.shift();
  }
  return woerter.join(" ");
}

const PLATZHALTER = new Set([
  "unbekannt", "unknown", "nicht bekannt", "nicht angegeben", "keine angabe", "k a", "n a", "keine", "keiner", "kein",
  "professor", "prof", "dozent", "modul", "test", "tbd", "todo", "xxx", "offen", "egal", "siehe folien",
]);

/// Erkennt Verlegenheitsangaben wie "unbekannt" oder "-".
export function isPlaceholder(text: string): boolean {
  const kern = text.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim();
  return kern.length < 2 || PLATZHALTER.has(kern);
}

export type AngabenErgebnis = { ok: true; columns: FolderDetailColumns } | { ok: false; fehler: string };

/// Prüft und vereinheitlicht die Angaben. Fehlertexte richten sich an Claude.
export function prepareDetails(eingabe: AngabenEingabe): AngabenErgebnis {
  if (eingabe.art === "kein_uni_modul") {
    return {
      ok: true,
      columns: { hochschule: null, modul: null, professor: null, semester: null, kein_uni_modul: true },
    };
  }

  const probleme: string[] = [];

  let hochschule = collapse(eingabe.hochschule);
  const gefunden = findHochschule(hochschule);
  if (gefunden.name) {
    hochschule = gefunden.name;
  } else if (isPlaceholder(hochschule)) {
    probleme.push("hochschule ist nur ein Platzhalter");
  } else if (!eingabe.hochschule_nicht_in_liste) {
    probleme.push(
      gefunden.vorschlaege.length > 0
        ? `hochschule "${hochschule}" ist nicht eindeutig. Gemeint sein könnte: ${gefunden.vorschlaege.join("; ")}. Nimm genau einen dieser Namen, im Zweifel den Nutzer fragen`
        : `hochschule "${hochschule}" steht nicht in der Liste deutscher Hochschulen. Stimmt der Name laut Nutzer trotzdem (z.B. Ausland), setze hochschule_nicht_in_liste auf true`
    );
  }

  const modul = collapse(eingabe.modul);
  if (isPlaceholder(modul)) probleme.push("modul ist nur ein Platzhalter");

  const professor = cleanPerson(eingabe.professor);
  if (isPlaceholder(professor)) probleme.push("professor ist nur ein Platzhalter oder enthält keinen Namen");

  if (!SEMESTER_PATTERN.test(eingabe.semester)) {
    probleme.push('semester muss wie "2026-WS" (Wintersemester 2026/27) oder "2026-SS" (Sommersemester 2026) aussehen');
  }

  if (probleme.length > 0) {
    return { ok: false, fehler: `Es wurde nichts gespeichert. Problem bei den Pflichtangaben: ${probleme.join(". ")}. Rate nicht, frag den Nutzer.` };
  }
  return { ok: true, columns: { hochschule, modul, professor, semester: eingabe.semester, kein_uni_modul: false } };
}
