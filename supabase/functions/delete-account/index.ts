// supabase/functions/delete-account/index.ts
//
// Löscht den EIGENEN Account des aufrufenden Users unwiderruflich, inklusive
// aller seiner Ordner/Unterordner/Karteikarten. Braucht dafür die GoTrue
// Admin-API (`DELETE /auth/v1/admin/users/{id}`), die nur mit dem
// `service_role`-Key funktioniert -- deshalb zwingend eine Edge Function
// (der Client besitzt/darf diesen Key nie besitzen, siehe rateLimit.ts).
//
// Sicherheitskritisch (im Unterschied zu rateLimit.ts's `resolveIdentity`,
// die das JWT nur DEKODIERT, ohne Signatur zu prüfen -- dort reicht das,
// weil im schlimmsten Fall nur ein falscher Rate-Limit-Bucket getroffen
// wird): hier MUSS das Token echt verifiziert werden, sonst könnte jemand
// mit einem manipulierten Token behaupten, ein anderer User zu sein, und
// dessen Account löschen. Verifikation läuft über GoTrue selbst
// (`GET /auth/v1/user` mit dem Caller-Token) -- liefert die echte User-ID nur
// zurück, wenn das Token tatsächlich gültig ist.
//
// Cascade: `folders.user_id references auth.users(id) on delete cascade`
// (siehe supabase/migrations/0001_init.sql) -- ein einziges Admin-Delete des
// auth.users-Eintrags räumt dadurch automatisch auch alle Ordner, Unterordner
// und Karteikarten des Users mit ab, kein manuelles Aufräumen nötig.
//
// Ausnahme Storage: Dateien im Bucket `summaries` hängen an keinem
// Fremdschlüssel und würden das Konto überleben. Deshalb werden sie VOR dem
// Löschen des Kontos entfernt. Klappt das nicht, bleibt das Konto bestehen und
// der User kann es erneut versuchen -- sonst gäbe es keinen Weg mehr, die
// Dateien einem Konto zuzuordnen und zu löschen.

const SUMMARY_BUCKET = "summaries";
const STORAGE_PAGE_SIZE = 1000;
/** Sicherung gegen eine Endlosschleife: reicht für 100.000 Dateien. */
const STORAGE_MAX_PAGES = 100;

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: CORS_HEADERS });
  }
  if (req.method !== "POST") {
    return jsonResponse({ error: "Nur POST erlaubt." }, 405);
  }

  try {
    const authHeader = req.headers.get("authorization");
    if (!authHeader?.startsWith("Bearer ")) {
      return jsonResponse({ error: "Kein gültiger Token." }, 401);
    }
    const callerToken = authHeader.slice("Bearer ".length).trim();

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !anonKey || !serviceRoleKey) {
      console.error("delete-account: SUPABASE_URL/ANON_KEY/SERVICE_ROLE_KEY fehlt.");
      return jsonResponse({ error: "Server-Konfiguration unvollständig." }, 500);
    }

    // Token-Echtheit + eigene User-ID über GoTrue selbst verifizieren --
    // NICHT einfach das `sub`-Claim ungeprüft aus dem JWT lesen (siehe
    // Datei-Kopf-Kommentar).
    const whoami = await fetch(`${supabaseUrl}/auth/v1/user`, {
      headers: { apikey: anonKey, Authorization: `Bearer ${callerToken}` },
    });
    if (!whoami.ok) {
      return jsonResponse({ error: "Sitzung ungültig oder abgelaufen. Bitte neu anmelden und erneut versuchen." }, 401);
    }
    const whoamiBody = await whoami.json();
    const userId = whoamiBody?.id as string | undefined;
    if (!userId) {
      return jsonResponse({ error: "Konnte den Account nicht ermitteln." }, 400);
    }

    try {
      await deleteSummaryFiles(supabaseUrl, serviceRoleKey, userId);
    } catch (err) {
      console.error("delete-account: Dateien konnten nicht gelöscht werden", err);
      return jsonResponse({ error: "Account konnte nicht gelöscht werden. Bitte versuche es gleich noch einmal." }, 500);
    }

    const deleteResp = await fetch(`${supabaseUrl}/auth/v1/admin/users/${userId}`, {
      method: "DELETE",
      headers: { apikey: serviceRoleKey, Authorization: `Bearer ${serviceRoleKey}` },
    });
    if (!deleteResp.ok) {
      const text = await deleteResp.text();
      console.error("delete-account: Admin-Delete fehlgeschlagen", deleteResp.status, text);
      return jsonResponse({ error: "Account konnte nicht gelöscht werden." }, 500);
    }

    return jsonResponse({ deleted: true }, 200);
  } catch (err) {
    console.error(err);
    const message = err instanceof Error ? err.message : "Unbekannter Fehler";
    return jsonResponse({ error: `Unerwarteter Fehler beim Löschen: ${message}` }, 500);
  }
});

/**
 * Löscht alle Dateien unter `<userId>/` seitenweise. Fehlt der Bucket (Migration
 * 0017 noch nicht eingespielt), gibt es nichts zu löschen.
 */
async function deleteSummaryFiles(supabaseUrl: string, serviceRoleKey: string, userId: string): Promise<void> {
  const headers = {
    apikey: serviceRoleKey,
    Authorization: `Bearer ${serviceRoleKey}`,
    "Content-Type": "application/json",
  };

  for (let page = 0; page < STORAGE_MAX_PAGES; page++) {
    // Immer ab Offset 0: die vorige Seite ist da schon gelöscht.
    const listResp = await fetch(`${supabaseUrl}/storage/v1/object/list/${SUMMARY_BUCKET}`, {
      method: "POST",
      headers,
      body: JSON.stringify({ prefix: userId, limit: STORAGE_PAGE_SIZE, offset: 0 }),
    });
    if (!listResp.ok) {
      const text = await listResp.text();
      if (isBucketMissing(listResp.status, text)) return;
      throw new Error(`Liste fehlgeschlagen (${listResp.status})`);
    }

    const entries = await listResp.json() as Array<{ name?: string }>;
    const paths = entries
      .map((entry) => entry.name)
      .filter((name): name is string => typeof name === "string" && name.length > 0)
      .map((name) => `${userId}/${name}`);
    if (paths.length === 0) return;

    const removeResp = await fetch(`${supabaseUrl}/storage/v1/object/${SUMMARY_BUCKET}`, {
      method: "DELETE",
      headers,
      body: JSON.stringify({ prefixes: paths }),
    });
    if (!removeResp.ok) {
      throw new Error(`Löschen fehlgeschlagen (${removeResp.status})`);
    }
    const removed = await removeResp.json() as unknown[];
    if (!Array.isArray(removed) || removed.length === 0) {
      throw new Error("Löschen hat keine Datei entfernt");
    }
  }
  throw new Error("Zu viele Dateien");
}

/** Storage meldet einen fehlenden Bucket teils als HTTP 400 mit Code 404 im Body. */
function isBucketMissing(status: number, body: string): boolean {
  if (status === 404) return true;
  try {
    const parsed = JSON.parse(body);
    return String(parsed?.statusCode) === "404" && /bucket/i.test(String(parsed?.message ?? parsed?.error ?? ""));
  } catch {
    return false;
  }
}

function jsonResponse(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
  });
}
