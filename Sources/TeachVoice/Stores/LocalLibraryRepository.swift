import Foundation

/// Rein lokale Datenhaltung für den Gastzugang: Ordner/Unterordner/Karteikarten
/// leben ausschließlich als JSON-Datei im App-Sandbox-Verzeichnis dieses Geräts.
/// Es findet kein Netzwerk-Request statt – nichts verlässt das iPhone.
final class LocalLibraryRepository: LibraryRepository {
    private struct Snapshot: Codable {
        var folders: [Folder] = []
        var subfolders: [Subfolder] = []
        var flashcards: [Flashcard] = []
        /// Optional, damit ältere Snapshots (ohne Lernverlauf) lesbar bleiben.
        var reviewLogs: [ReviewLog]? = nil
    }

    private let userId = GuestIdentity.id
    var ownerKey: String { "guest:\(userId.uuidString)" }
    private let fileURL: URL
    private var snapshot: Snapshot

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init() {
        let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        fileURL = supportDir.appendingPathComponent("guest_library.json")

        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? Self.decoder.decode(Snapshot.self, from: data) {
            snapshot = loaded
        } else {
            snapshot = Snapshot()
        }
    }

    private func persist() {
        guard let data = try? Self.encoder.encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Folders

    func fetchFolders() async throws -> [Folder] {
        snapshot.folders.sorted(by: Self.order)
    }

    func insertFolder(name: String, details: FolderDetails) async throws -> Folder {
        var folder = Folder(
            id: UUID(), userId: userId, name: name, position: snapshot.folders.count,
            createdAt: Date(), updatedAt: Date()
        )
        folder.setDetails(details)
        snapshot.folders.append(folder)
        persist()
        return folder
    }

    func renameFolder(id: UUID, name: String) async throws -> Folder {
        guard let idx = snapshot.folders.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, message: "Ordner nicht gefunden.")
        }
        snapshot.folders[idx].name = name
        snapshot.folders[idx].updatedAt = Date()
        persist()
        return snapshot.folders[idx]
    }

    func setFolderExamDate(id: UUID, examAt: Date?) async throws -> Folder {
        guard let idx = snapshot.folders.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, message: "Ordner nicht gefunden.")
        }
        snapshot.folders[idx].examAt = examAt
        snapshot.folders[idx].updatedAt = Date()
        persist()
        return snapshot.folders[idx]
    }

    func setFolderDetails(id: UUID, details: FolderDetails) async throws -> Folder {
        guard let idx = snapshot.folders.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, message: "Ordner nicht gefunden.")
        }
        snapshot.folders[idx].setDetails(details)
        snapshot.folders[idx].updatedAt = Date()
        persist()
        return snapshot.folders[idx]
    }

    func deleteFolder(id: UUID) async throws {
        snapshot.folders.removeAll { $0.id == id }
        let orphanedSubfolderIds = Set(snapshot.subfolders.filter { $0.folderId == id }.map(\.id))
        snapshot.subfolders.removeAll { $0.folderId == id }
        snapshot.flashcards.removeAll { orphanedSubfolderIds.contains($0.subfolderId) }
        persist()
    }

    // MARK: - Subfolders

    func fetchSubfolders(folderId: UUID) async throws -> [Subfolder] {
        snapshot.subfolders.filter { $0.folderId == folderId }.sorted(by: Self.order)
    }

    func insertSubfolder(name: String, folderId: UUID) async throws -> Subfolder {
        let position = snapshot.subfolders.filter { $0.folderId == folderId }.count
        let subfolder = Subfolder(
            id: UUID(), folderId: folderId, userId: userId, name: name, position: position,
            createdAt: Date(), updatedAt: Date()
        )
        snapshot.subfolders.append(subfolder)
        persist()
        return subfolder
    }

    func renameSubfolder(id: UUID, name: String) async throws -> Subfolder {
        guard let idx = snapshot.subfolders.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, message: "Unterordner nicht gefunden.")
        }
        snapshot.subfolders[idx].name = name
        snapshot.subfolders[idx].updatedAt = Date()
        persist()
        return snapshot.subfolders[idx]
    }

    func deleteSubfolder(id: UUID) async throws {
        snapshot.subfolders.removeAll { $0.id == id }
        snapshot.flashcards.removeAll { $0.subfolderId == id }
        persist()
    }

    // MARK: - Flashcards

    func fetchFlashcards(subfolderId: UUID) async throws -> [Flashcard] {
        snapshot.flashcards.filter { $0.subfolderId == subfolderId }.sorted(by: Self.order)
    }

    func insertFlashcard(question: String, answer: String, subfolderId: UUID) async throws -> Flashcard {
        let count = snapshot.flashcards.filter { $0.subfolderId == subfolderId }.count
        let card = Flashcard(
            id: UUID(), subfolderId: subfolderId, userId: userId, question: question, answer: answer,
            position: count, createdAt: Date(), updatedAt: Date()
        )
        snapshot.flashcards.append(card)
        persist()
        return card
    }

    func updateFlashcard(id: UUID, question: String, answer: String) async throws -> Flashcard {
        guard let idx = snapshot.flashcards.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, message: "Karteikarte nicht gefunden.")
        }
        snapshot.flashcards[idx].question = question
        snapshot.flashcards[idx].answer = answer
        snapshot.flashcards[idx].updatedAt = Date()
        persist()
        return snapshot.flashcards[idx]
    }

    func deleteFlashcard(id: UUID) async throws {
        snapshot.flashcards.removeAll { $0.id == id }
        persist()
    }

    func updateFlashcardGradingCache(id: UUID, kernelemente: [String], sourceHash: String) async throws -> Flashcard {
        guard let idx = snapshot.flashcards.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, message: "Karteikarte nicht gefunden.")
        }
        snapshot.flashcards[idx].kernelemente = kernelemente
        snapshot.flashcards[idx].kernelementeSourceHash = sourceHash
        persist()
        return snapshot.flashcards[idx]
    }

    func insertReviewLog(_ log: NewReviewLog) async throws {
        // Wiederholter Speicherversuch derselben Bewertung: nichts doppelt.
        guard !(snapshot.reviewLogs ?? []).contains(where: { $0.id == log.id }) else { return }
        let entry = ReviewLog(
            id: log.id, userId: userId, flashcardId: log.flashcardId, rating: log.rating.rawValue,
            reviewedAt: log.reviewedAt, mode: log.mode.logValue, elapsedDays: log.elapsedDays,
            intervalDays: log.intervalDays, stability: log.stability, difficulty: log.difficulty,
            deckungProzent: log.deckungProzent
        )
        snapshot.reviewLogs = (snapshot.reviewLogs ?? []) + [entry]
        persist()
    }

    func fetchReviewLogs(since: Date) async throws -> [ReviewLog] {
        (snapshot.reviewLogs ?? []).filter { $0.reviewedAt >= since }.sorted { $0.reviewedAt < $1.reviewedAt }
    }

    func updateFlashcardReview(id: UUID, state: FSRSCardState) async throws -> Flashcard {
        guard let idx = snapshot.flashcards.firstIndex(where: { $0.id == id }) else {
            throw APIError.server(status: 404, message: "Karteikarte nicht gefunden.")
        }
        snapshot.flashcards[idx].apply(state)
        persist()
        return snapshot.flashcards[idx]
    }

    private static func order<T>(_ a: T, _ b: T) -> Bool where T: Positioned & Timestamped {
        a.position == b.position ? a.createdAt < b.createdAt : a.position < b.position
    }
}

protocol Positioned { var position: Int { get } }
protocol Timestamped { var createdAt: Date { get } }

extension Folder: Positioned, Timestamped {}
extension Subfolder: Positioned, Timestamped {}
extension Flashcard: Positioned, Timestamped {}
