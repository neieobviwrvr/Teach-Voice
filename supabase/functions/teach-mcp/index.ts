// supabase/functions/teach-mcp/index.ts
//
// MCP-Server ("Konnektor") für Claude: Claude kann darüber die Teach-
// Bibliothek eines Nutzers ansehen und neue Ordner, Unterordner und
// Karteikarten anlegen. Die App liest die Karten danach ganz normal aus Supabase.
//
// Bewusst nur LESEN und NEU ANLEGEN (Simons Entscheidung): kein Ändern von
// Frage/Antwort, kein Löschen -- ein Fehler der KI kann so nichts
// kaputtmachen. Zwei Ausnahmen, beide von Simon freigegeben:
// - `set_kontrollpunkte` (19.11.2026) setzt die BEWERTUNGSPUNKTE bestehender
//   Karten, damit Claude Karten ohne Kontrollpunkte nachrüsten kann. Frage und
//   Antwort fasst auch dieses Werkzeug nicht an.
// - `set_folder_details` (30.12.2026) trägt FEHLENDE Pflichtangaben eines
//   Ordners nach (Hochschule, Modul, Professor, Semester). Vorhandene Angaben
//   überschreibt es nie, das geht nur in der App.
//
// Pflichtangaben: Ohne sie legt der Konnektor keinen Ordner an und trägt in
// einen bestehenden Ordner nichts ein (`missingDetailsMessage`).
//
// Anmeldung: persönlicher Schlüssel (`tvk_…`), den die App über die Edge
// Function `connector-key` erzeugt. Hauptweg ist der "persönliche
// Claude-Link" `…/functions/v1/teach-mcp/tvk_…`: der Schlüssel steckt im
// Pfad, weil Claude beim Hinzufügen eigener Konnektoren in normalen Konten
// keine Request-Header anbietet (nur Beta für einzelne Organisationen). Der
// Link ist damit so geheim wie ein Passwort -- Zapier & Co. machen es genauso.
// Weiter akzeptiert: `?key=tvk_…`, `Authorization: Bearer tvk_…` und
// `X-Teach-Key` (z.B. für Claude Code oder die API). Hier wird nur der
// SHA-256-Hash in `connector_keys` nachgeschlagen (siehe
// 0012_connector_keys.sql). Für fremde Nutzer / ChatGPT später: OAuth über
// Supabases OAuth-2.1-Server statt Schlüssel.
//
// Die Request-URL wird deshalb NIE geloggt. Bekannter, akzeptierter
// Nachteil: Supabase selbst protokolliert Aufrufpfade in den Function-Logs
// des Projekts (nur für den Projekt-Owner sichtbar).
//
// Deploy NUR mit verify_jwt = false (siehe supabase/config.toml), weil der
// Schlüssel kein JWT ist -- sonst lehnt das Supabase-Gateway jede Anfrage ab.
//
// SICHERHEIT: Datenzugriff läuft über service_role (umgeht RLS). Deshalb
// filtert hier JEDE Abfrage explizit auf `user_id=eq.<userId>`, jeder Insert
// setzt `user_id` selbst, und vor jedem Schreiben wird geprüft, dass Ordner/
// Unterordner diesem Nutzer gehören. Neue Tools müssen das genauso machen.
//
// Gastmodus wird nicht unterstützt: Gast-Daten liegen nur auf dem iPhone.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";

import { createMcpHandler, McpServer } from "npm:@modelcontextprotocol/server@^2.4.0";
import { z } from "npm:zod@^4.3.6";

import { CONNECTOR_KEY_PREFIX, hashConnectorKey, looksLikeConnectorKey } from "../_shared/connectorKey.ts";
import { checkBucketRateLimit } from "../_shared/rateLimit.ts";
import { serviceRest } from "../_shared/serviceRest.ts";
import { answerHash } from "../_shared/answerHash.ts";
import {
  type AngabenEingabe,
  describeDetails,
  FOLDER_DETAIL_SELECT,
  type FolderDetailColumns,
  hasDetails,
  prepareDetails,
  SEMESTER_PATTERN,
} from "../_shared/folderDetails.ts";

// Kontrollpunkte pro Karte (Pflichtangabe in add_flashcards, siehe
// CARD_STYLE_GUIDE): sie sind die Bewertungsgrundlage in grade-answer.
// Empfohlen 1-6; die harte Grenze liegt etwas höher, damit Claude nicht an
// einer knappen Zählung scheitert.
const MAX_KONTROLLPUNKTE = 8;
const MAX_KONTROLLPUNKT_LENGTH = 300;

// Keine Mengen-Limits für Ordner/Unterordner/Karten mehr (Simons Entscheidung
// fürs MVP, siehe 0013_remove_limits.sql). Nur die Anzahl Karten PRO AUFRUF
// ist gedeckelt, damit ein einzelner Request überschaubar groß bleibt --
// mehr Karten legt Claude einfach mit mehreren Aufrufen an.
const MAX_CARDS_PER_CALL = 50;

// Frage <= MAX_TEXT_LENGTH in text-to-speech (sonst nicht vorlesbar),
// Antwort <= MAX_ANSWER_LENGTH in grade-answer (sonst nicht bewertbar).
const MAX_QUESTION_LENGTH = 2_000;
const MAX_ANSWER_LENGTH = 5_000;
const MAX_NAME_LENGTH = 100;

// Zählt JEDE MCP-Anfrage (auch initialize/tools/list, die Claude zu Beginn
// jedes Chats schickt). Kein OpenAI-Kostenrisiko hier, nur DB-Zugriffe --
// deshalb großzügiger als grade-answer. Eigener Bucket ("connector:"), damit
// Konnektor-Nutzung nicht das Bewertungs-Kontingent der App aufbraucht.
const RATE_LIMIT_MAX_PER_HOUR = 200;

// `last_used_at` nur alle paar Minuten schreiben statt bei jeder Anfrage.
const LAST_USED_UPDATE_INTERVAL_MS = 5 * 60 * 1000;

const SERVER_INSTRUCTIONS = `Teach (Voice) ist eine Karteikarten-App fürs Lernen per Sprache: Die App liest die Frage vor, der Nutzer antwortet laut, und eine KI prüft die Antwort Punkt für Punkt gegen die Kontrollpunkte der Karte.

Struktur: Ordner (ein Fach bzw. Modul) -> Unterordner (z.B. ein Thema oder Kapitel) -> Karteikarten (Frage + Musterantwort + Kontrollpunkte). Es gibt keine Mengen-Limits.

Die Kontrollpunkte legst DU beim Anlegen fest. Sie sind die einzige Bewertungsgrundlage -- eine Karte ist nur so fair bewertbar wie ihre Kontrollpunkte. Halte dich deshalb genau an die Regeln in add_flashcards.

Ablauf:
1. list_library aufrufen, um Ordner, Unterordner und IDs zu sehen.
2. Fehlt der passende Ordner, mit create_folder anlegen. Fehlt das passende Thema, mit create_subfolder einen Unterordner anlegen.
   Steht bei einem bestehenden Ordner "angaben": null, zuerst die Pflichtangaben mit set_folder_details nachtragen. Vorher nimmt der Ordner nichts Neues an.
3. Vor dem Ergänzen eines bestehenden Unterordners list_flashcards aufrufen, um Doppelungen zu vermeiden.
4. Mit add_flashcards die Karten anlegen (höchstens ${MAX_CARDS_PER_CALL} pro Aufruf, bei mehr einfach mehrere Aufrufe).

PFLICHTANGABEN JE ORDNER: Hochschule, Modul, Professor und Semester. Frag den Nutzer danach, bevor du etwas anlegst. Stehen sie in seinen Unterlagen (z.B. auf der Titelfolie), schlag sie vor und lass sie dir bestätigen. Rate nie und trag keine Platzhalter wie "unbekannt" ein. "kein_uni_modul" nur, wenn der Nutzer ausdrücklich sagt, dass der Ordner zu keinem Uni-Modul gehört. Hat ein anderer Ordner dieselbe Hochschule oder denselben Professor, übernimm die Schreibweise aus list_library.

Ältere Karten ohne Kontrollpunkte (in list_flashcards "kontrollpunkte": null) kannst du mit set_kontrollpunkte nachrüsten -- dieselben Regeln wie bei add_flashcards.

Frage und Antwort bestehender Karten und schon vorhandene Pflichtangaben kann der Konnektor nicht ändern, und löschen kann er nichts. Das geht nur in der App.`;

const CARD_STYLE_GUIDE = `So entstehen gute Karten für Teach:
- Frage: eine klare, eigenständige Frage, die sich gut vorlesen lässt (keine Tabellen, keine Formelnotation, Abkürzungen ausschreiben). Sie muss erkennen lassen, wie viel erwartet wird (z.B. "Nenne zwei Grenzen ..." statt nur "Grenzen?").
- Musterantwort: prägnant statt Fließtext, meist 1-3 Sätze oder bis zu 5 Aufzählungspunkte. Sie wird nach der Abfrage angezeigt.
- Formatierung der Musterantwort: nur **fett** und Zeilen, die mit "- " beginnen. Keine Überschriften, Nummerierungen, Links oder Tabellen.
- Sprache: die Sprache des Nutzers, normalerweise Deutsch.

KONTROLLPUNKTE (Pflicht, die Bewertungsgrundlage): Die Aussagen, die eine mündliche Antwort enthalten muss, um vollständig richtig zu sein. Die KI prüft jede gesprochene Antwort Punkt für Punkt (getroffen / teilweise / fehlt) und rechnet daraus die Note. Regeln:
1. Jeder Punkt ist EINE eigenständige Aussage, die man unabhängig von den anderen wissen oder nicht wissen kann.
2. KEINE ÜBERSCHNEIDUNGEN: Wer Punkt A sinngemäß nennt, darf damit nicht automatisch auch Punkt B abdecken. Was im Kern dasselbe meint, ist EIN Punkt.
3. Meist 1-4 Punkte, höchstens 6. Eine kurze Definition oder ein einzelnes Faktum ist oft nur 1 Punkt.
4. Nur Wesentliches: Beispiele, Präzisierungen und Nebendetails gehören zum Punkt, den sie erläutern -- außer die Frage verlangt sie ausdrücklich.
5. Jeder Punkt steht inhaltlich auch in der Musterantwort und ist kurz formuliert (höchstens ~15 Wörter, reiner Text ohne "**" oder "- ").

Beispiel: Frage "Wo liegen die Grenzen des Behaviorismus?"
SCHLECHT (überschneidend): ["ignoriert innere Prozesse", "lehnt Begriffe für Unsichtbares ab", "erklärt nicht, was beim Lernen im Inneren passiert", "wissenschaftlich unfruchtbar"]
GUT: ["blendet innere, nicht beobachtbare Vorgänge wie Gedanken und Gefühle aus", "gilt als wissenschaftlich unfruchtbar, weil andere Wissenschaften auch mit nicht beobachtbaren Begriffen arbeiten"]`;

/// Eingabe der Pflichtangaben, gleich für create_folder und set_folder_details.
const ANGABEN_SCHEMA = z
  .discriminatedUnion("art", [
    z.object({
      art: z.literal("uni_modul"),
      hochschule: z.string().trim().min(2).max(200).describe('Name der Hochschule, z.B. "Hochschule Neu-Ulm". Kurznamen wie "HNU" gehen auch und werden vereinheitlicht'),
      hochschule_nicht_in_liste: z
        .boolean()
        .optional()
        .describe("Nur true, wenn die Hochschule laut Nutzer stimmt, aber nicht in der Liste deutscher Hochschulen steht (z.B. im Ausland)"),
      modul: z.string().trim().min(2).max(150).describe('Offizieller Name des Moduls oder der Vorlesung, z.B. "Sozialpsychologie"'),
      professor: z.string().trim().min(2).max(150).describe('Professor oder Dozent, möglichst Vor- und Nachname, ohne Titel, z.B. "Erika Muster"'),
      semester: z
        .string()
        .trim()
        .regex(SEMESTER_PATTERN)
        .describe('Semester, in dem die Veranstaltung läuft: "2026-WS" = Wintersemester 2026/27 (Jahr des Beginns), "2026-SS" = Sommersemester 2026. Nicht das Fachsemester'),
    }),
    z.object({
      art: z.literal("kein_uni_modul").describe("Nur wenn der Nutzer ausdrücklich sagt, dass der Ordner zu keinem Uni-Modul gehört"),
    }),
  ])
  .describe("PFLICHT. Vom Nutzer erfragt oder bestätigt, nie geraten.");

Deno.serve(async (req: Request) => {
  // Kein CORS: Claude ruft den Konnektor serverseitig aus der Anthropic-Cloud
  // auf, nicht aus einem Browser.
  try {
    // Schlüssel aus Pfad/Query herauslösen. Der MCP-Handler bekommt danach
    // eine bereinigte Kopie des Requests mit der Basis-URL wie vorher, damit
    // der Schlüssel nirgends weitergereicht oder zurückgegeben wird.
    const { key: urlKey, cleanedUrl } = splitKeyFromUrl(req.url);
    const userId = await authenticate(extractHeaderKey(req) ?? urlKey);
    if (!userId) {
      return jsonResponse(
        { error: "Ungültiger oder gesperrter Teach-Konnektor-Schlüssel. Erzeuge in der App unter Profil -> KI-Konnektor einen neuen." },
        401
      );
    }

    // Bucket-Name ist schon eindeutig pro Function -> direkt zählen (gleicher
    // Bucket wie bisher, das Verhalten ändert sich nicht).
    const rateLimitOutcome = await checkBucketRateLimit(`connector:${userId}`, RATE_LIMIT_MAX_PER_HOUR);
    if (rateLimitOutcome === "rate_limited") {
      return jsonResponse({ error: "Zu viele Anfragen an den Teach-Konnektor. Bitte etwas später erneut versuchen." }, 429);
    }
    if (rateLimitOutcome === "unavailable") {
      return jsonResponse({ error: "Teach-Konnektor vorübergehend nicht verfügbar (Sicherheitsprüfung fehlgeschlagen)." }, 503);
    }

    // Pro Anfrage ein frischer Server (Edge Functions sind zustandslos), mit
    // der geprüften User-ID fest eingebaut. Ältere MCP-Clients (2025er
    // Protokoll mit `initialize`) bedient createMcpHandler standardmäßig mit
    // (`legacy: 'stateless'`).
    const handler = createMcpHandler(() => buildServer(userId));
    return await handler.fetch(await withUrl(req, cleanedUrl));
  } catch (err) {
    console.error("teach-mcp:", err);
    return jsonResponse({ error: "Teach-Konnektor vorübergehend nicht verfügbar." }, 503);
  }
});

// MARK: - Anmeldung

interface ConnectorKeyRow {
  id: string;
  user_id: string;
  last_used_at: string | null;
}

/// Liefert die User-ID zum Schlüssel oder `null`, wenn er fehlt, falsch oder
/// gesperrt ist.
async function authenticate(key: string | null): Promise<string | null> {
  if (!key || !looksLikeConnectorKey(key)) return null;

  const keyHash = await hashConnectorKey(key);
  const rows = await serviceRest<ConnectorKeyRow[]>(
    `connector_keys?key_hash=eq.${keyHash}&revoked_at=is.null&select=id,user_id,last_used_at`
  );
  const row = rows[0];
  if (!row) return null;

  const lastUsed = row.last_used_at ? Date.parse(row.last_used_at) : 0;
  if (Date.now() - lastUsed > LAST_USED_UPDATE_INTERVAL_MS) {
    try {
      await serviceRest<null>(`connector_keys?id=eq.${row.id}`, {
        method: "PATCH",
        body: { last_used_at: new Date().toISOString() },
        prefer: "return=minimal",
      });
    } catch (err) {
      // Nur Komfort-Anzeige in der App -- darf die Anfrage nicht scheitern lassen.
      console.error("teach-mcp: last_used_at konnte nicht aktualisiert werden", err);
    }
  }
  return row.user_id;
}

/// Schlüssel aus den Headern: `X-Teach-Key` oder `Authorization: Bearer tvk_…`
/// (aus Toleranz auch ohne "Bearer "). Nur ein `tvk_…`-Wert zählt, damit z.B.
/// ein fremdes Bearer-Token eines Clients den Schlüssel aus der URL nicht
/// verdrängt.
function extractHeaderKey(req: Request): string | null {
  const explicit = req.headers.get("x-teach-key")?.trim();
  if (explicit?.startsWith(CONNECTOR_KEY_PREFIX)) return explicit;

  const auth = req.headers.get("authorization")?.trim();
  if (!auth) return null;
  const value = auth.toLowerCase().startsWith("bearer ") ? auth.slice("bearer ".length).trim() : auth;
  return value.startsWith(CONNECTOR_KEY_PREFIX) ? value : null;
}

/// Löst einen Schlüssel aus der URL heraus -- als Pfad-Segment
/// (`…/teach-mcp/tvk_…`, so steht der persönliche Claude-Link in der App)
/// oder als `?key=tvk_…` -- und liefert die URL ohne ihn zurück.
function splitKeyFromUrl(rawUrl: string): { key: string | null; cleanedUrl: string } {
  const url = new URL(rawUrl);
  let key: string | null = null;

  const segments = url.pathname.split("/");
  const keyIndex = segments.findIndex((segment) => segment.startsWith(CONNECTOR_KEY_PREFIX));
  if (keyIndex !== -1) {
    key = safeDecode(segments[keyIndex]);
    segments.splice(keyIndex, 1);
    url.pathname = segments.join("/") || "/";
  }

  const queryKey = url.searchParams.get("key")?.trim();
  if (queryKey) {
    key = key ?? queryKey;
    url.searchParams.delete("key");
  }

  return { key, cleanedUrl: url.toString() };
}

/// Kopie des Requests mit anderer URL. Der Body wird gepuffert statt als
/// Stream weitergereicht (MCP-Nachrichten sind klein), damit die Kopie in
/// jeder Runtime ohne `duplex`-Sonderoption funktioniert.
async function withUrl(req: Request, url: string): Promise<Request> {
  if (url === req.url) return req;
  const hasBody = req.method !== "GET" && req.method !== "HEAD";
  return new Request(url, {
    method: req.method,
    headers: req.headers,
    body: hasBody ? await req.arrayBuffer() : undefined,
    signal: req.signal,
  });
}

function safeDecode(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

// MARK: - Tools

interface FolderRow {
  id: string;
  name: string;
}

type FolderWithDetails = FolderRow & FolderDetailColumns;

interface SubfolderRow {
  id: string;
  folder_id: string;
  name: string;
}

interface CardRow {
  id: string;
  subfolder_id: string;
  question: string;
  answer: string;
  kernelemente: string[] | null;
}

interface NewCard {
  question: string;
  answer: string;
  kontrollpunkte: string[];
}

type ToolResult = {
  content: { type: "text"; text: string }[];
  isError?: boolean;
};

function textResult(data: unknown): ToolResult {
  return { content: [{ type: "text", text: JSON.stringify(data, null, 2) }] };
}

function errorResult(message: string): ToolResult {
  return { content: [{ type: "text", text: message }], isError: true };
}

/// Unerwartete technische Fehler als lesbares Tool-Ergebnis an Claude statt
/// als Absturz der ganzen Anfrage.
function safe<A>(fn: (args: A) => Promise<ToolResult>): (args: A) => Promise<ToolResult> {
  return async (args: A) => {
    try {
      return await fn(args);
    } catch (err) {
      console.error("teach-mcp tool:", err);
      return errorResult("Technischer Fehler beim Zugriff auf die Teach-Datenbank. Es wurde nichts gespeichert. Bitte später erneut versuchen.");
    }
  };
}

function buildServer(userId: string): McpServer {
  const server = new McpServer({ name: "teach-voice", version: "1.1.0" }, { instructions: SERVER_INSTRUCTIONS });

  // --- Lesen ---------------------------------------------------------------

  server.registerTool(
    "list_library",
    {
      title: "Teach-Bibliothek anzeigen",
      description:
        'Zeigt alle Ordner und Unterordner des Nutzers mit IDs, Kartenanzahl und Pflichtangaben (Hochschule, Modul, Professor, Semester). "angaben": null heißt, sie fehlen noch. Immer zuerst aufrufen, bevor Ordner oder Karten angelegt werden.',
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    safe(async () => {
      const [folders, subfolders, cards] = await Promise.all([
        serviceRest<FolderWithDetails[]>(
          `folders?user_id=eq.${userId}&select=id,name,${FOLDER_DETAIL_SELECT}&order=position.asc,created_at.asc`
        ),
        serviceRest<SubfolderRow[]>(
          `subfolders?user_id=eq.${userId}&select=id,folder_id,name&order=position.asc,created_at.asc`
        ),
        serviceRest<{ subfolder_id: string }[]>(`flashcards?user_id=eq.${userId}&select=subfolder_id`),
      ]);

      const cardsPerSubfolder = new Map<string, number>();
      for (const card of cards) {
        cardsPerSubfolder.set(card.subfolder_id, (cardsPerSubfolder.get(card.subfolder_id) ?? 0) + 1);
      }

      const ordner = folders.map((folder) => {
        const own = subfolders.filter((s) => s.folder_id === folder.id);
        const folderTotal = own.reduce((sum, s) => sum + (cardsPerSubfolder.get(s.id) ?? 0), 0);
        return {
          id: folder.id,
          name: folder.name,
          angaben: describeDetails(folder),
          karten_gesamt: folderTotal,
          unterordner: own.map((s) => ({
            id: s.id,
            name: s.name,
            karten: cardsPerSubfolder.get(s.id) ?? 0,
          })),
        };
      });

      if (ordner.length === 0) {
        return textResult({
          ordner: [],
          hinweis: "Der Nutzer hat noch keinen Ordner. Lege mit create_folder einen an.",
        });
      }
      return textResult({ ordner });
    })
  );

  server.registerTool(
    "list_flashcards",
    {
      title: "Karteikarten eines Unterordners anzeigen",
      description:
        "Zeigt alle Fragen, Musterantworten und Kontrollpunkte eines Unterordners. Vor dem Ergänzen eines bestehenden Unterordners aufrufen, um Doppelungen zu vermeiden.",
      inputSchema: z.object({
        subfolder_id: z.uuid().describe("ID des Unterordners aus list_library"),
      }),
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    safe(async ({ subfolder_id }: { subfolder_id: string }) => {
      const subfolder = await ownedSubfolder(userId, subfolder_id);
      if (!subfolder) return errorResult("Unterordner nicht gefunden. Rufe list_library auf, um die gültigen IDs zu sehen.");

      const cards = await cardsIn(userId, subfolder_id);
      return textResult({
        unterordner: subfolder.name,
        karten: cards.map((c, i) => ({
          nr: i + 1,
          id: c.id,
          frage: c.question,
          antwort: c.answer,
          // null = noch keine festgelegten Kontrollpunkte (z.B. in der App
          // selbst geschrieben); die Bewertung leitet sie dann selbst ab.
          kontrollpunkte: Array.isArray(c.kernelemente) ? c.kernelemente : null,
        })),
      });
    })
  );

  // --- Neu anlegen ---------------------------------------------------------

  server.registerTool(
    "create_folder",
    {
      title: "Ordner anlegen",
      description:
        "Legt einen neuen, leeren Ober-Ordner für ein Fach bzw. Modul an und gibt seine ID zurück. Vorher mit list_library prüfen, ob es einen passenden Ordner schon gibt, und den Nutzer nach Hochschule, Modul, Professor und Semester fragen. Ohne diese Angaben geht es nicht.",
      inputSchema: z.object({
        name: z.string().trim().min(1).max(MAX_NAME_LENGTH).describe("Name des neuen Ordners"),
        angaben: ANGABEN_SCHEMA,
      }),
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    safe(async ({ name, angaben }: { name: string; angaben: AngabenEingabe }) => {
      const details = prepareDetails(angaben);
      if (!details.ok) return errorResult(details.fehler);

      // Doppelte Namen abfangen, z.B. wenn Claude nach einem Timeout erneut
      // versucht -- sonst entstehen zwei gleichnamige Ordner.
      const existing = await serviceRest<FolderRow[]>(`folders?user_id=eq.${userId}&select=id,name`);
      const duplicate = existing.find((f) => normalize(f.name) === normalize(name));
      if (duplicate) {
        return errorResult(
          `Es gibt bereits einen Ordner "${duplicate.name}" (id ${duplicate.id}). Nutze ihn mit create_subfolder oder wähle einen anderen Namen.`
        );
      }

      // `position` bleibt beim DB-Default 0 wie beim Anlegen in der App: die
      // App sortiert nach `position, created_at`, der neue Ordner steht also hinten.
      const inserted = await serviceRest<FolderWithDetails[]>(`folders?select=id,name,${FOLDER_DETAIL_SELECT}`, {
        method: "POST",
        body: { user_id: userId, name, ...details.columns },
        prefer: "return=representation",
      });
      const created = inserted[0];
      return textResult({
        angelegt: true,
        ordner: { id: created.id, name: created.name, angaben: describeDetails(created) },
      });
    })
  );

  server.registerTool(
    "set_folder_details",
    {
      title: "Pflichtangaben eines Ordners nachtragen",
      description:
        'Trägt Hochschule, Modul, Professor und Semester bei einem bestehenden Ordner nach, dem sie noch fehlen ("angaben": null in list_library). Vorher den Nutzer fragen, nie raten. Schon vorhandene Angaben werden NICHT überschrieben, die ändert nur der Nutzer in der App.',
      inputSchema: z.object({
        folder_id: z.uuid().describe("ID des Ordners aus list_library"),
        angaben: ANGABEN_SCHEMA,
      }),
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
    },
    safe(async ({ folder_id, angaben }: { folder_id: string; angaben: AngabenEingabe }) => {
      const folder = await ownedFolder(userId, folder_id);
      if (!folder) return errorResult("Ordner nicht gefunden. Rufe list_library auf, um die gültigen IDs zu sehen.");
      if (hasDetails(folder)) return errorResult(alreadySetMessage(folder));

      const details = prepareDetails(angaben);
      if (!details.ok) return errorResult(details.fehler);

      // Die Filter auf "noch leer" stehen auch in der Abfrage selbst: Hat der
      // Nutzer die Angaben inzwischen in der App eingetragen, trifft sie keine
      // Zeile und überschreibt nichts.
      const updated = await serviceRest<FolderWithDetails[]>(
        `folders?id=eq.${folder_id}&user_id=eq.${userId}&hochschule=is.null&kein_uni_modul=is.false&select=id,name,${FOLDER_DETAIL_SELECT}`,
        { method: "PATCH", body: details.columns, prefer: "return=representation" }
      );
      if (updated.length === 0) {
        const current = await ownedFolder(userId, folder_id);
        return errorResult(current ? alreadySetMessage(current) : "Ordner nicht gefunden. Er wurde inzwischen gelöscht.");
      }
      return textResult({
        gespeichert: true,
        ordner: { id: updated[0].id, name: updated[0].name, angaben: describeDetails(updated[0]) },
      });
    })
  );

  server.registerTool(
    "create_subfolder",
    {
      title: "Unterordner anlegen",
      description:
        "Legt in einem bestehenden Ordner einen neuen, leeren Unterordner an und gibt seine ID zurück. Der Ordner braucht dafür seine Pflichtangaben (siehe set_folder_details).",
      inputSchema: z.object({
        folder_id: z.uuid().describe("ID des Ordners aus list_library"),
        name: z.string().trim().min(1).max(MAX_NAME_LENGTH).describe("Name des neuen Unterordners"),
      }),
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    safe(async ({ folder_id, name }: { folder_id: string; name: string }) => {
      const folder = await ownedFolder(userId, folder_id);
      if (!folder) return errorResult("Ordner nicht gefunden. Rufe list_library auf, um die gültigen IDs zu sehen.");
      if (!hasDetails(folder)) return errorResult(missingDetailsMessage(folder));

      // Doppelte Namen abfangen, z.B. wenn Claude nach einem Timeout erneut
      // versucht -- sonst entstehen zwei gleichnamige Unterordner.
      const existing = await serviceRest<SubfolderRow[]>(
        `subfolders?folder_id=eq.${folder_id}&user_id=eq.${userId}&select=id,folder_id,name`
      );
      const duplicate = existing.find((s) => normalize(s.name) === normalize(name));
      if (duplicate) {
        return errorResult(
          `Im Ordner "${folder.name}" gibt es bereits einen Unterordner "${duplicate.name}" (id ${duplicate.id}). Nutze ihn mit add_flashcards oder wähle einen anderen Namen.`
        );
      }

      const inserted = await serviceRest<SubfolderRow[]>("subfolders?select=id,folder_id,name", {
        method: "POST",
        body: { folder_id, user_id: userId, name },
        prefer: "return=representation",
      });
      const created = inserted[0];
      return textResult({
        angelegt: true,
        ordner: folder.name,
        unterordner: { id: created.id, name: created.name },
      });
    })
  );

  server.registerTool(
    "add_flashcards",
    {
      title: "Karteikarten anlegen",
      description: `Legt neue Karteikarten in einem Unterordner an (1-${MAX_CARDS_PER_CALL} pro Aufruf, für mehr einfach mehrmals aufrufen). Fragen, die es im Unterordner schon gibt, werden übersprungen. Der Ober-Ordner braucht seine Pflichtangaben (siehe set_folder_details).\n\n${CARD_STYLE_GUIDE}`,
      inputSchema: z.object({
        subfolder_id: z.uuid().describe("ID des Unterordners aus list_library oder create_subfolder"),
        cards: z
          .array(
            z.object({
              question: z.string().trim().min(1).max(MAX_QUESTION_LENGTH).describe("Die Frage, die die App vorliest"),
              answer: z.string().trim().min(1).max(MAX_ANSWER_LENGTH).describe("Die Musterantwort, wird nach der Abfrage angezeigt"),
              kontrollpunkte: z
                .array(z.string().trim().min(2).max(MAX_KONTROLLPUNKT_LENGTH))
                .min(1)
                .max(MAX_KONTROLLPUNKTE)
                .describe(
                  "PFLICHT: 1-6 eigenständige, sich nicht überschneidende Aussagen, die eine vollständig richtige Antwort enthalten muss. Einzige Bewertungsgrundlage, siehe Regeln in der Tool-Beschreibung."
                ),
            })
          )
          .min(1)
          .max(MAX_CARDS_PER_CALL),
      }),
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
    },
    safe(async ({ subfolder_id, cards }: { subfolder_id: string; cards: NewCard[] }) => {
      const subfolder = await ownedSubfolder(userId, subfolder_id);
      if (!subfolder) return errorResult("Unterordner nicht gefunden. Rufe list_library auf, um die gültigen IDs zu sehen.");

      const folder = await ownedFolder(userId, subfolder.folder_id);
      if (!folder) return errorResult("Ordner nicht gefunden. Rufe list_library auf, um die gültigen IDs zu sehen.");
      if (!hasDetails(folder)) return errorResult(missingDetailsMessage(folder));

      // Kontrollpunkte säubern: Formatierung entfernen, leere und doppelte
      // raus. Bleibt bei einer Karte keiner übrig, wird NICHTS angelegt --
      // eine Karte ohne Bewertungsgrundlage soll gar nicht erst entstehen.
      const prepared = cards.map((card) => ({ ...card, kontrollpunkte: cleanKontrollpunkte(card.kontrollpunkte) }));
      const ohnePunkte = prepared.filter((card) => card.kontrollpunkte.length === 0);
      if (ohnePunkte.length > 0) {
        return errorResult(
          `Nichts angelegt: ${ohnePunkte.length} Karte(n) haben keine gültigen Kontrollpunkte (z.B. "${ohnePunkte[0].question}"). Jede Karte braucht 1-6 eigenständige Kontrollpunkte.`
        );
      }

      const existingCards = await cardsIn(userId, subfolder_id);

      // Doppelte Fragen überspringen: gegen den Bestand UND innerhalb des
      // Aufrufs. Schützt vor Duplikaten, wenn Claude einen Aufruf wiederholt.
      const seen = new Set(existingCards.map((c) => normalize(c.question)));
      const toInsert: NewCard[] = [];
      const skipped: string[] = [];
      for (const card of prepared) {
        const key = normalize(card.question);
        if (seen.has(key)) {
          skipped.push(card.question);
        } else {
          seen.add(key);
          toInsert.push(card);
        }
      }

      if (toInsert.length === 0) {
        return textResult({ angelegt: 0, uebersprungen_weil_schon_vorhanden: skipped });
      }

      // Die App sortiert nach `position, created_at`. Alle Karten eines
      // Bulk-Inserts hätten sonst denselben Zeitstempel (now() = Beginn der
      // Transaktion) und damit keine feste Reihenfolge -- deshalb pro Karte
      // 1 ms Abstand. `position` bleibt 0 wie bei Karten aus der App.
      // Die Kontrollpunkte landen direkt im Bewertungs-Cache der Karte
      // (`kernelemente` + Hash der Antwort, passend zu Core/TextHash.swift):
      // die App schickt sie bei jeder Bewertung mit, grade-answer muss nichts
      // mehr extrahieren. `srs_*` bleiben leer (Karte gilt als neu).
      const base = Date.now();
      const rows = await Promise.all(
        toInsert.map(async (card, i) => ({
          subfolder_id,
          user_id: userId,
          question: card.question,
          answer: card.answer,
          kernelemente: card.kontrollpunkte,
          kernelemente_source_hash: await answerHash(card.answer),
          created_at: new Date(base + i).toISOString(),
        }))
      );

      // Der Insert ist atomar: schlägt er fehl, ist gar nichts gespeichert
      // (`safe` meldet das dann lesbar an Claude).
      await serviceRest<null>("flashcards", { method: "POST", body: rows, prefer: "return=minimal" });

      return textResult({
        angelegt: toInsert.length,
        unterordner: subfolder.name,
        karten_im_unterordner: existingCards.length + toInsert.length,
        uebersprungen_weil_schon_vorhanden: skipped,
        hinweis: "In der App erscheinen die Karten beim nächsten Öffnen des Unterordners oder nach Runterziehen der Liste.",
      });
    })
  );

  // --- Kontrollpunkte nachrüsten (einzige Änderung an bestehenden Karten) ---

  server.registerTool(
    "set_kontrollpunkte",
    {
      title: "Kontrollpunkte bestehender Karten setzen",
      description: `Setzt die Kontrollpunkte (Bewertungsgrundlage) bestehender Karten eines Unterordners, z.B. für ältere Karten, die noch keine haben ("kontrollpunkte": null in list_flashcards). Frage und Musterantwort werden NICHT verändert. Vorhandene Kontrollpunkte einer Karte werden ersetzt. Vorher list_flashcards aufrufen, um IDs, Fragen und Antworten zu sehen. Höchstens ${MAX_CARDS_PER_CALL} Karten pro Aufruf.

Die Kontrollpunkte müssen zur jeweiligen Musterantwort passen und denselben Regeln folgen wie bei add_flashcards:
1. Jeder Punkt ist EINE eigenständige Aussage, die man unabhängig von den anderen wissen oder nicht wissen kann.
2. KEINE ÜBERSCHNEIDUNGEN: Was im Kern dasselbe meint, ist EIN Punkt.
3. Meist 1-4 Punkte, höchstens 6.
4. Nur Wesentliches, das auch in der Musterantwort steht; Beispiele und Nebendetails gehören zum Punkt, den sie erläutern.
5. Kurz formuliert (höchstens ~15 Wörter), reiner Text ohne "**" oder "- ".`,
      inputSchema: z.object({
        subfolder_id: z.uuid().describe("ID des Unterordners aus list_library"),
        karten: z
          .array(
            z.object({
              id: z.uuid().describe("ID der Karte aus list_flashcards"),
              kontrollpunkte: z
                .array(z.string().trim().min(2).max(MAX_KONTROLLPUNKT_LENGTH))
                .min(1)
                .max(MAX_KONTROLLPUNKTE)
                .describe("1-6 eigenständige, sich nicht überschneidende Kontrollpunkte"),
            })
          )
          .min(1)
          .max(MAX_CARDS_PER_CALL),
      }),
      annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
    },
    safe(async ({ subfolder_id, karten }: { subfolder_id: string; karten: { id: string; kontrollpunkte: string[] }[] }) => {
      const subfolder = await ownedSubfolder(userId, subfolder_id);
      if (!subfolder) return errorResult("Unterordner nicht gefunden. Rufe list_library auf, um die gültigen IDs zu sehen.");

      // Nur Karten dieses Nutzers UND dieses Unterordners -- fremde oder
      // falsch zugeordnete IDs werden gemeldet statt still übergangen.
      const existing = await cardsIn(userId, subfolder_id);
      const byId = new Map(existing.map((card) => [card.id, card]));

      const unbekannt: string[] = [];
      const ohnePunkte: string[] = [];
      const updates: { card: CardRow; kontrollpunkte: string[] }[] = [];
      const seenIds = new Set<string>();
      for (const eintrag of karten) {
        const card = byId.get(eintrag.id);
        if (!card) {
          unbekannt.push(eintrag.id);
          continue;
        }
        if (seenIds.has(card.id)) continue;
        seenIds.add(card.id);
        const kontrollpunkte = cleanKontrollpunkte(eintrag.kontrollpunkte);
        if (kontrollpunkte.length === 0) {
          ohnePunkte.push(card.question);
          continue;
        }
        updates.push({ card, kontrollpunkte });
      }

      if (unbekannt.length > 0 || ohnePunkte.length > 0) {
        return errorResult(
          "Nichts geändert: " +
            [
              unbekannt.length > 0
                ? `${unbekannt.length} Karten-ID(s) gehören nicht zu diesem Unterordner (z.B. ${unbekannt[0]}). Rufe list_flashcards für den richtigen Unterordner auf.`
                : "",
              ohnePunkte.length > 0
                ? `${ohnePunkte.length} Karte(n) ohne gültige Kontrollpunkte (z.B. "${ohnePunkte[0]}").`
                : "",
            ]
              .filter(Boolean)
              .join(" ")
        );
      }

      // Hash passend zur GESPEICHERTEN Antwort (Core/TextHash.swift), damit
      // die App die Punkte als gültig erkennt. Ändert der Nutzer die Antwort
      // später in der App, passt der Hash nicht mehr und die Punkte werden
      // dort automatisch neu abgeleitet.
      const ergebnisse = await Promise.allSettled(
        updates.map(async ({ card, kontrollpunkte }) =>
          serviceRest<null>(`flashcards?id=eq.${card.id}&user_id=eq.${userId}&subfolder_id=eq.${subfolder_id}`, {
            method: "PATCH",
            body: { kernelemente: kontrollpunkte, kernelemente_source_hash: await answerHash(card.answer) },
            prefer: "return=minimal",
          })
        )
      );
      const fehlgeschlagen = ergebnisse.filter((r) => r.status === "rejected");
      if (fehlgeschlagen.length > 0) {
        console.error("teach-mcp set_kontrollpunkte:", (fehlgeschlagen[0] as PromiseRejectedResult).reason);
        return errorResult(
          `Technischer Fehler: ${updates.length - fehlgeschlagen.length} von ${updates.length} Karten wurden aktualisiert. ` +
            "Ein erneuter Aufruf mit denselben Karten ist gefahrlos (die Punkte werden einfach neu gesetzt)."
        );
      }

      const nochOhne = existing.filter((card) => !seenIds.has(card.id) && !Array.isArray(card.kernelemente)).length;
      return textResult({
        aktualisiert: updates.length,
        unterordner: subfolder.name,
        karten_ohne_kontrollpunkte_uebrig: nochOhne,
      });
    })
  );

  return server;
}

// MARK: - Datenzugriff (immer mit user_id-Filter, siehe Datei-Kopf)

async function ownedFolder(userId: string, folderId: string): Promise<FolderWithDetails | null> {
  const rows = await serviceRest<FolderWithDetails[]>(
    `folders?id=eq.${folderId}&user_id=eq.${userId}&select=id,name,${FOLDER_DETAIL_SELECT}`
  );
  return rows[0] ?? null;
}

function missingDetailsMessage(folder: FolderRow): string {
  return (
    `Nichts angelegt: Dem Ordner "${folder.name}" (id ${folder.id}) fehlen die Pflichtangaben Hochschule, Modul, Professor und Semester. ` +
    "Frag den Nutzer danach, trag sie mit set_folder_details nach und versuch es dann erneut. Rate nicht."
  );
}

function alreadySetMessage(folder: FolderWithDetails): string {
  return (
    `Nichts geändert: Der Ordner "${folder.name}" hat schon Angaben (${JSON.stringify(describeDetails(folder))}). ` +
    "Ändern kann sie nur der Nutzer in der App (Ordner öffnen, Abschnitt Modul)."
  );
}

async function ownedSubfolder(userId: string, subfolderId: string): Promise<SubfolderRow | null> {
  const rows = await serviceRest<SubfolderRow[]>(
    `subfolders?id=eq.${subfolderId}&user_id=eq.${userId}&select=id,folder_id,name`
  );
  return rows[0] ?? null;
}

async function cardsIn(userId: string, subfolderId: string): Promise<CardRow[]> {
  return await serviceRest<CardRow[]>(
    `flashcards?subfolder_id=eq.${subfolderId}&user_id=eq.${userId}&select=id,subfolder_id,question,answer,kernelemente&order=position.asc,created_at.asc`
  );
}

function normalize(text: string): string {
  return text.trim().replace(/\s+/g, " ").toLowerCase();
}

/// Formatierung ("**", führendes "- ") entfernen, leere und doppelte Punkte
/// raus, auf MAX_KONTROLLPUNKTE begrenzen.
function cleanKontrollpunkte(points: string[]): string[] {
  const seen = new Set<string>();
  const result: string[] = [];
  for (const raw of points) {
    const text = raw.replace(/\*\*/g, "").replace(/^\s*-\s*/, "").trim();
    const key = normalize(text);
    if (text.length < 2 || seen.has(key)) continue;
    seen.add(key);
    result.push(text);
  }
  return result.slice(0, MAX_KONTROLLPUNKTE);
}

function jsonResponse(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}
