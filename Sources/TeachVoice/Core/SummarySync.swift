import Foundation

/// Was am Bestand eines Kontos noch mit Supabase abgeglichen werden muss.
/// Liegt in `summaries.json`, überlebt also Neustarts und Offline-Phasen.
struct SummarySyncState: Codable, Equatable {
    /// Zusammenfassungen, deren Datei UND Zeile auf dem Server liegen.
    var uploaded: Set<UUID> = []
    /// Hochgeladen, aber Titel oder Ordner lokal geändert.
    var dirtySummaries: Set<UUID> = []
    /// Ordner, die auf dem Server existieren.
    var knownFolders: Set<UUID> = []
    /// Ordner, die neu sind oder lokal umbenannt wurden.
    var dirtyFolders: Set<UUID> = []
    /// Lokal gelöscht, auf dem Server noch zu löschen.
    var deletedSummaries: Set<UUID> = []
    var deletedFolders: Set<UUID> = []
}

/// Eine Zeile aus `public.summary_folders`.
struct RemoteSummaryFolder: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, name
        case createdAt = "created_at"
    }
}

extension RemoteSummaryFolder {
    init(_ folder: LocalFolder) {
        self.init(id: folder.id, name: SummaryCloudRule.clipped(folder.name), createdAt: folder.createdAt)
    }
}

/// Eine Zeile aus `public.summaries`.
struct RemoteSummary: Codable, Equatable, Identifiable {
    let id: UUID
    var folderId: UUID?
    var title: String
    let originalFileName: String
    let fileExtension: String
    let byteSize: Int64
    let importedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case folderId = "folder_id"
        case title
        case originalFileName = "original_file_name"
        case fileExtension = "file_extension"
        case byteSize = "byte_size"
        case importedAt = "imported_at"
    }

    /// Von Hand, weil das automatische `Encodable` `nil` einfach weglässt:
    /// Beim Upsert bliebe die Datei dann im alten Ordner, statt nach
    /// "Ohne Ordner" zu wandern.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(folderId, forKey: .folderId)
        try container.encode(title, forKey: .title)
        try container.encode(originalFileName, forKey: .originalFileName)
        try container.encode(fileExtension, forKey: .fileExtension)
        try container.encode(byteSize, forKey: .byteSize)
        try container.encode(importedAt, forKey: .importedAt)
    }

    /// Dateiname im lokalen Ordner des Kontos.
    var localFileName: String { "\(id.uuidString).\(fileExtension)" }
}

/// Regeln, die zur Migration `0017_summaries_cloud.sql` passen müssen.
enum SummaryCloudRule {
    /// 50 MB, identisch mit dem Limit des Storage-Buckets.
    static let maxFileBytes: Int64 = 52_428_800
    /// Längenlimit der Textspalten (zählt wie Postgres in Unicode-Zeichen).
    static let maxTextLength = 300

    /// Die Endung wird zum lokalen Dateinamen, darf also keinen Pfad enthalten.
    static func isValidExtension(_ ext: String) -> Bool {
        let scalars = ext.unicodeScalars
        guard (1...16).contains(scalars.count) else { return false }
        return scalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...90, 97...122: return true
            default: return false
            }
        }
    }

    /// Zu große Dateien oder ungewöhnliche Endungen bleiben auf dem Gerät.
    static func canUpload(_ summary: Summary) -> Bool {
        summary.byteSize <= maxFileBytes
            && isValidExtension((summary.fileName as NSString).pathExtension)
    }

    /// Kleingeschrieben, weil die Storage-Regel gegen `auth.uid()::text`
    /// prüft -- `UUID.uuidString` ist in Swift dagegen GROSS.
    static func storagePath(userId: UUID, summaryId: UUID) -> String {
        "\(userId.uuidString.lowercased())/\(summaryId.uuidString.lowercased())"
    }

    static func clipped(_ text: String) -> String {
        guard text.unicodeScalars.count > maxTextLength else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.prefix(maxTextLength))
        return String(scalars)
    }
}

/// Wo eine Zusammenfassung gerade liegt -- für das Symbol in der Liste.
enum SummaryAvailability: Equatable {
    /// Gastmodus: nur auf diesem Gerät, ohne Cloud.
    case deviceOnly
    /// In der Cloud und schon auf diesem Gerät (auch offline lesbar).
    case onDevice
    /// In der Cloud, wird beim ersten Öffnen geladen.
    case inCloud
    case waitingForUpload
    case tooLargeForCloud

    var symbol: String? {
        switch self {
        case .deviceOnly: return nil
        case .onDevice: return "checkmark.icloud"
        case .inCloud: return "icloud.and.arrow.down"
        case .waitingForUpload: return "icloud.and.arrow.up"
        case .tooLargeForCloud: return "iphone"
        }
    }

    var label: String {
        switch self {
        case .deviceOnly: return "Nur auf diesem iPhone"
        case .onDevice: return "In der Cloud und offline verfügbar"
        case .inCloud: return "In der Cloud, wird beim Öffnen geladen"
        case .waitingForUpload: return "Wird noch hochgeladen"
        case .tooLargeForCloud: return "Nur auf diesem iPhone, passt nicht in die Cloud"
        }
    }
}

enum SummaryCloudError: LocalizedError {
    case fileMissing

    var errorDescription: String? {
        switch self {
        case .fileMissing:
            return "Die Datei liegt weder auf diesem iPhone noch in der Cloud."
        }
    }
}
