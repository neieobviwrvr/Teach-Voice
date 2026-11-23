import Foundation

/// Der Cloud-Teil der Zusammenfassungen eines Kontos. Als Protokoll, damit
/// `SummaryStore` in den Tests ohne Netz läuft.
protocol SummaryCloud: AnyObject {
    var userId: UUID { get }

    func fetchFolders() async throws -> [RemoteSummaryFolder]
    func fetchSummaries() async throws -> [RemoteSummary]
    func upsertFolder(_ folder: RemoteSummaryFolder) async throws
    func deleteFolder(_ id: UUID) async throws
    func upsertSummary(_ row: RemoteSummary) async throws
    func deleteSummary(_ id: UUID) async throws

    func uploadFile(summaryId: UUID, from fileURL: URL) async throws
    func downloadFile(summaryId: UUID, to target: URL) async throws
    /// Darf auch für eine schon gelöschte Datei erfolgreich sein.
    func deleteFile(summaryId: UUID) async throws
}

/// Supabase: Tabellen `summaries` / `summary_folders` über PostgREST, Dateien
/// im privaten Bucket `summaries`. Wie beim Rest der App ohne SDK. RLS sorgt
/// dafür, dass jedes Konto nur seine eigenen Zeilen und Dateien erreicht
/// (`0017_summaries_cloud.sql`).
final class RemoteSummaryCloud: SummaryCloud {
    private static let bucket = "summaries"

    let userId: UUID
    private let auth: AuthManager

    init(auth: AuthManager, userId: UUID) {
        self.auth = auth
        self.userId = userId
    }

    private func accessToken() async throws -> String {
        guard let token = await auth.validAccessToken() else { throw APIError.notAuthenticated }
        return token
    }

    private var ownRows: URLQueryItem {
        URLQueryItem(name: "user_id", value: "eq.\(userId.uuidString)")
    }

    // MARK: - Zeilen

    func fetchFolders() async throws -> [RemoteSummaryFolder] {
        let token = try await accessToken()
        return try await SupabaseRestClient.selectAll(
            table: "summary_folders",
            query: [ownRows, URLQueryItem(name: "select", value: "id,name,created_at")],
            accessToken: token
        )
    }

    func fetchSummaries() async throws -> [RemoteSummary] {
        let token = try await accessToken()
        let columns = "id,folder_id,title,original_file_name,file_extension,byte_size,imported_at"
        return try await SupabaseRestClient.selectAll(
            table: "summaries",
            query: [ownRows, URLQueryItem(name: "select", value: columns)],
            accessToken: token
        )
    }

    func upsertFolder(_ folder: RemoteSummaryFolder) async throws {
        let token = try await accessToken()
        try await SupabaseRestClient.upsert(table: "summary_folders", body: folder, accessToken: token)
    }

    func deleteFolder(_ id: UUID) async throws {
        let token = try await accessToken()
        try await SupabaseRestClient.delete(table: "summary_folders", id: id, accessToken: token)
    }

    func upsertSummary(_ row: RemoteSummary) async throws {
        let token = try await accessToken()
        try await SupabaseRestClient.upsert(table: "summaries", body: row, accessToken: token)
    }

    func deleteSummary(_ id: UUID) async throws {
        let token = try await accessToken()
        try await SupabaseRestClient.delete(table: "summaries", id: id, accessToken: token)
    }

    // MARK: - Dateien

    private func objectPath(_ summaryId: UUID) -> String {
        SummaryCloudRule.storagePath(userId: userId, summaryId: summaryId)
    }

    private func storageRequest(path: String, method: String, token: String) -> URLRequest {
        var request = URLRequest(url: SupabaseConfig.url.appendingPathComponent("storage/v1/object/\(path)"))
        request.httpMethod = method
        request.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    func uploadFile(summaryId: UUID, from fileURL: URL) async throws {
        let token = try await accessToken()
        var request = storageRequest(path: "\(Self.bucket)/\(objectPath(summaryId))", method: "POST", token: token)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        // Ein abgebrochener Versuch darf beim nächsten Mal überschrieben werden.
        request.setValue("true", forHTTPHeaderField: "x-upsert")
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: fileURL)
        try Self.check(data, response)
    }

    func downloadFile(summaryId: UUID, to target: URL) async throws {
        let token = try await accessToken()
        let request = storageRequest(
            path: "authenticated/\(Self.bucket)/\(objectPath(summaryId))",
            method: "GET",
            token: token
        )
        let (tempURL, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            try Self.check((try? Data(contentsOf: tempURL)) ?? Data(), response)
            return
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: tempURL, to: target)
    }

    func deleteFile(summaryId: UUID) async throws {
        let token = try await accessToken()
        var request = storageRequest(path: Self.bucket, method: "DELETE", token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["prefixes": [objectPath(summaryId)]])
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(data, response)
    }

    private static func check(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(APIErrorBody.self, from: data))?.readableMessage
                ?? "Unbekannter Fehler"
            throw APIError.server(status: http.statusCode, message: message)
        }
    }
}
