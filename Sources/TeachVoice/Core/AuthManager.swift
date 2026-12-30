import Foundation

struct AuthSession: Codable {
    let accessToken: String
    let refreshToken: String
    let userId: UUID
    let email: String
    let expiresAt: Date
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let user: SupabaseUser

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case user
    }
}

private struct SupabaseUser: Decodable {
    let id: UUID
    let email: String?
}

private struct ProfileRow: Decodable {
    let isPaidUser: Bool

    enum CodingKeys: String, CodingKey { case isPaidUser = "is_paid_user" }
}

/// Verwaltet Login/Registrierung/Logout gegen Supabase Auth (GoTrue) per REST –
/// bewusst ohne das `supabase-swift` SPM-Package, um die Build-Abhängigkeiten
/// für die (unsignierte) CI-Build-Pipeline gering zu halten.
@MainActor
final class AuthManager: ObservableObject {
    @Published private(set) var session: AuthSession?
    @Published private(set) var isGuest: Bool
    /// Ist das Konto freigeschaltet (`profiles.is_paid_user`)? Gibt aktuell die
    /// HD-Stimmen frei. Nur für die Anzeige und die Wahl der Stimme, die Sperre
    /// selbst sitzt in der Edge Function `text-to-speech`. Freigeschaltet wird
    /// von Hand in der Datenbank, eine echte Bezahlfunktion gibt es noch nicht.
    /// Der letzte Stand wird gemerkt, damit die Stimme ohne Netz nicht wechselt.
    @Published private(set) var isPaidUser: Bool
    @Published var isLoading = false
    @Published var errorMessage: String?

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601WithFractionalSeconds
        return d
    }()

    private enum KeychainKey {
        static let refreshToken = "refresh_token"
    }

    private enum DefaultsKey {
        static let isGuest = "teachvoice.isGuest"
        static let isPaidUser = "teachvoice.isPaidUser"
    }

    init() {
        isGuest = UserDefaults.standard.bool(forKey: DefaultsKey.isGuest)
        isPaidUser = UserDefaults.standard.bool(forKey: DefaultsKey.isPaidUser)
        if let refreshToken = Keychain.get(KeychainKey.refreshToken) {
            Task { await refresh(refreshToken: refreshToken) }
        }
    }

    var isAuthenticated: Bool { session != nil }

    /// Fragt die Freischaltung neu ab (nach jeder Anmeldung, beim Öffnen der
    /// Stimmauswahl und wenn der Server eine HD-Stimme ablehnt). Ohne Netz
    /// bleibt der letzte Stand.
    func refreshPaidStatus() async {
        guard let userId = session?.userId, let token = await validAccessToken() else { return }
        let query = [
            URLQueryItem(name: "select", value: "is_paid_user"),
            URLQueryItem(name: "user_id", value: "eq.\(userId.uuidString)")
        ]
        do {
            let rows: [ProfileRow] = try await SupabaseRestClient.select(
                table: "profiles", query: query, accessToken: token
            )
            // Inzwischen abgemeldet oder anderes Konto: Antwort verwerfen.
            guard session?.userId == userId else { return }
            setPaidUser(rows.first?.isPaidUser ?? false)
        } catch {
            print("Freischaltung nicht abrufbar: \(error)")
        }
    }

    private func setPaidUser(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: DefaultsKey.isPaidUser)
        if isPaidUser != value { isPaidUser = value }
    }

    /// Startet die App im Gastmodus: keine Registrierung, keine Cloud-Anbindung –
    /// Karteikarten werden ausschließlich lokal auf diesem Gerät gespeichert.
    func continueAsGuest() {
        isGuest = true
        UserDefaults.standard.set(true, forKey: DefaultsKey.isGuest)
        setPaidUser(false)
    }

    /// Verlässt den Gastmodus wieder (z.B. um sich stattdessen per E-Mail anzumelden).
    /// Bereits lokal gespeicherte Gastdaten bleiben auf dem Gerät erhalten, bis der
    /// Gastmodus erneut aktiviert wird.
    func exitGuestMode() {
        isGuest = false
        UserDefaults.standard.set(false, forKey: DefaultsKey.isGuest)
    }

    /// Beendet die aktuelle Sitzung, egal ob Cloud-Login oder Gastmodus.
    func leaveCurrentSession() {
        if isGuest {
            exitGuestMode()
        } else {
            signOut()
        }
    }

    func signUp(email: String, password: String) async {
        await performAuthRequest(path: "signup", body: ["email": email, "password": password]) { [weak self] result in
            // Falls E-Mail-Bestätigung in Supabase aktiviert ist, kommt ggf. keine Session zurück.
            if result == nil {
                self?.errorMessage = "Konto erstellt. Falls Bestätigung aktiviert ist, prüfe dein E-Mail-Postfach und melde dich danach an."
            }
        }
    }

    func signIn(email: String, password: String) async {
        await performAuthRequest(path: "token?grant_type=password", body: ["email": email, "password": password]) { _ in }
    }

    /// Fängt den Rücksprung aus der Supabase-Bestätigungs-/Magic-Link-Mail ab
    /// (siehe TeachVoiceApp `.onOpenURL`, project.yml `CFBundleURLTypes`) --
    /// vorher landete dieser Link in einer Browser-Sackgasse
    /// (`localhost:3000`, Supabase-Standard-"Site URL"), weil es keinen
    /// Rücksprung-Mechanismus in die App gab. Simon: "Sag mir doch einfach,
    /// wie ich das richtig aktivieren kann" -- das hier ist der "richtig"-Weg
    /// (E-Mail-Bestätigung bleibt AN), statt sie nur auszuschalten.
    ///
    /// Supabase hängt die Session bei diesem Redirect als URL-FRAGMENT an
    /// (`#access_token=...&refresh_token=...&expires_in=...`), nicht als
    /// Query-String -- deshalb eigenes Fragment-Parsing statt
    /// `URLComponents.queryItems`. Die Tokens selbst kommen NICHT mit den
    /// User-Stammdaten (id/email) mit; die werden zusätzlich per
    /// `GET /auth/v1/user` mit dem frischen Access-Token abgefragt (dasselbe
    /// Muster wie die `delete-account`-Edge-Function serverseitig nutzt).
    func handleAuthRedirect(url: URL) async {
        guard let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment else { return }
        var params: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, let value = String(parts[1]).removingPercentEncoding else { continue }
            params[String(parts[0])] = value
        }

        guard let accessToken = params["access_token"],
              let refreshToken = params["refresh_token"],
              let expiresInString = params["expires_in"],
              let expiresIn = TimeInterval(expiresInString) else {
            errorMessage = params["error_description"]?.replacingOccurrences(of: "+", with: " ")
                ?? "Bestätigungslink ungültig oder abgelaufen."
            return
        }

        guard let user = await fetchUser(accessToken: accessToken) else {
            errorMessage = "Bestätigung erhalten, aber Kontodaten konnten nicht geladen werden. Bitte manuell anmelden."
            return
        }

        let newSession = AuthSession(
            accessToken: accessToken,
            refreshToken: refreshToken,
            userId: user.id,
            email: user.email ?? "",
            expiresAt: Date().addingTimeInterval(expiresIn)
        )
        session = newSession
        Keychain.set(newSession.refreshToken, for: KeychainKey.refreshToken)
        await refreshPaidStatus()
    }

    private func fetchUser(accessToken: String) async -> SupabaseUser? {
        var request = URLRequest(url: SupabaseConfig.authURL.appendingPathComponent("user"))
        request.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        return try? decoder.decode(SupabaseUser.self, from: data)
    }

    func signOut() {
        Keychain.remove(KeychainKey.refreshToken)
        session = nil
        setPaidUser(false)
    }

    /// Löscht den eingeloggten Account server-seitig UNWIDERRUFLICH, inklusive
    /// aller Ordner/Unterordner/Karteikarten (via `ON DELETE CASCADE`, siehe
    /// `supabase/migrations/0001_init.sql`) -- über die Edge Function
    /// `delete-account`, da das Löschen eines Auth-Users den `service_role`-
    /// Key braucht, den der Client nie besitzt (wie bei allen anderen
    /// Edge Functions in diesem Projekt). Beendet bei Erfolg lokal die
    /// Sitzung wie `signOut()`, da Account+Session serverseitig nicht mehr
    /// existieren.
    func deleteAccount() async throws {
        guard let token = await validAccessToken() else {
            throw APIError.notAuthenticated
        }

        var request = URLRequest(url: SupabaseConfig.url.appendingPathComponent("functions/v1/delete-account"))
        request.httpMethod = "POST"
        request.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            let message = (try? decoder.decode(APIErrorBody.self, from: data))?.readableMessage ?? "Unbekannter Fehler"
            throw APIError.server(status: http.statusCode, message: message)
        }

        signOut()
    }

    /// Liefert einen gültigen Access-Token, refresht bei Bedarf.
    func validAccessToken() async -> String? {
        guard let session else { return nil }
        if session.expiresAt > Date().addingTimeInterval(30) {
            return session.accessToken
        }
        await refresh(refreshToken: session.refreshToken)
        return self.session?.accessToken
    }

    private func refresh(refreshToken: String) async {
        await performAuthRequest(path: "token?grant_type=refresh_token", body: ["refresh_token": refreshToken]) { _ in }
    }

    private func performAuthRequest(path: String, body: [String: String], onSuccessWithNoSession: (AuthSession?) -> Void) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        // `token?grant_type=...` enthält einen Query-String – URL manuell zusammensetzen,
        // da appendingPathComponent das "?" escapen würde.
        let parts = path.split(separator: "?", maxSplits: 1)
        let basePath = String(parts[0])
        var components = URLComponents(
            url: SupabaseConfig.authURL.appendingPathComponent(basePath),
            resolvingAgainstBaseURL: false
        )!
        if parts.count > 1 {
            components.query = String(parts[1])
        }

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }

            guard (200...299).contains(http.statusCode) else {
                let body = (try? decoder.decode(APIErrorBody.self, from: data))?.readableMessage ?? "Unbekannter Fehler"
                throw APIError.server(status: http.statusCode, message: body)
            }

            if let token = try? decoder.decode(TokenResponse.self, from: data) {
                let newSession = AuthSession(
                    accessToken: token.accessToken,
                    refreshToken: token.refreshToken,
                    userId: token.user.id,
                    email: token.user.email ?? "",
                    expiresAt: Date().addingTimeInterval(TimeInterval(token.expiresIn))
                )
                self.session = newSession
                Keychain.set(newSession.refreshToken, for: KeychainKey.refreshToken)
                Task { await refreshPaidStatus() }
                onSuccessWithNoSession(newSession)
            } else {
                onSuccessWithNoSession(nil)
            }
        } catch let error as APIError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension JSONDecoder.DateDecodingStrategy {
    static var iso8601WithFractionalSeconds: JSONDecoder.DateDecodingStrategy {
        .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: string) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: string) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Ungültiges Datum: \(string)")
        }
    }
}
