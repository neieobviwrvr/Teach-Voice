// supabase/functions/_shared/entitlement.ts
//
// Ist das Konto des Aufrufers freigeschaltet (`profiles.is_paid_user`)?
//
// Gelesen wird bewusst mit dem Token des AUFRUFERS statt mit service_role:
// PostgREST prüft dabei dessen Signatur und Ablauf, und RLS gibt nur die
// eigene Zeile heraus. resolveIdentity() in rateLimit.ts liest die User-ID
// dagegen ungeprüft aus dem Token -- fürs Zählen reicht das, für bezahlte
// Rechte nicht.

/// "unavailable" = die Prüfung selbst ist fehlgeschlagen. Aufrufer müssen das
/// wie "locked" behandeln (fail closed), nur mit anderer Meldung.
export type PaidAccess = "allowed" | "locked" | "unavailable";

const USER_IDENTITY = /^user:([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$/i;

/// `identity` kommt aus resolveIdentity(). Gäste ("ip:…") haben kein Konto und
/// sind ohne weitere Abfrage gesperrt.
export async function checkPaidAccess(req: Request, identity: string): Promise<PaidAccess> {
  const userId = USER_IDENTITY.exec(identity)?.[1];
  const authorization = req.headers.get("authorization");
  if (!userId || !authorization) return "locked";

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  if (!supabaseUrl || !anonKey) {
    console.error("Freischaltung nicht prüfbar (SUPABASE_URL/SUPABASE_ANON_KEY fehlt).");
    return "unavailable";
  }

  try {
    const response = await fetch(`${supabaseUrl}/rest/v1/profiles?select=is_paid_user&user_id=eq.${userId}`, {
      headers: { apikey: anonKey, Authorization: authorization },
    });
    // Ungültiger oder abgelaufener Token.
    if (response.status === 401 || response.status === 403) return "locked";
    if (!response.ok) {
      console.error("Freischaltung nicht prüfbar:", response.status, await response.text());
      return "unavailable";
    }
    const rows = (await response.json()) as Array<{ is_paid_user?: unknown }>;
    return rows[0]?.is_paid_user === true ? "allowed" : "locked";
  } catch (err) {
    console.error("Freischaltung nicht prüfbar:", err);
    return "unavailable";
  }
}
