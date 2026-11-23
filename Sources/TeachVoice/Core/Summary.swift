import Foundation

/// Eine fertige Zusammenfassung als Datei (PDF, Word, PowerPoint, Text,
/// Bild …). Mit Konto liegt sie zusätzlich in Supabase und ist auf allen
/// Geräten abrufbar (Simon, 2026-11-22), im Gastmodus nur auf dem Gerät.
/// Angezeigt mit QuickLook, also ohne eigenen Viewer.
struct Summary: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    /// Nur der Dateiname im Zusammenfassungs-Ordner, nie ein voller Pfad.
    let fileName: String
    /// Name, unter dem die Datei importiert wurde (z.B. beim Teilen).
    let originalFileName: String
    let byteSize: Int64
    let importedAt: Date
    var folderId: UUID?

    var kind: SummaryKind { SummaryKind(fileExtension: (fileName as NSString).pathExtension) }
}

/// Grobe Dateiart -- nur für Symbol und Beschriftung in der Liste.
enum SummaryKind: Equatable {
    case pdf, document, presentation, spreadsheet, text, image, other

    init(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "pdf": self = .pdf
        case "doc", "docx", "pages", "rtf", "odt": self = .document
        case "ppt", "pptx", "key", "odp": self = .presentation
        case "xls", "xlsx", "numbers", "csv", "ods": self = .spreadsheet
        case "txt", "md", "markdown": self = .text
        case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tif", "tiff": self = .image
        default: self = .other
        }
    }

    var label: String {
        switch self {
        case .pdf: return "PDF"
        case .document: return "Dokument"
        case .presentation: return "Präsentation"
        case .spreadsheet: return "Tabelle"
        case .text: return "Text"
        case .image: return "Bild"
        case .other: return "Datei"
        }
    }

    var symbol: String {
        switch self {
        case .pdf: return "doc.richtext"
        case .document: return "doc.text"
        case .presentation: return "rectangle.on.rectangle"
        case .spreadsheet: return "tablecells"
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .other: return "doc"
        }
    }
}

/// Die Liste aller Zusammenfassungen als reiner Wert (`SummaryLibraryTests`),
/// gespeichert als `summaries.json`.
struct SummaryIndex: Codable, Equatable {
    private(set) var summaries: [Summary] = []
    private(set) var folderList = LocalFolderList()
    /// Noch offene Abgleiche mit Supabase (nur im Cloud-Modus relevant).
    private(set) var sync = SummarySyncState()

    enum CodingKeys: String, CodingKey {
        case summaries
        case folderList = "folders"
        case sync
    }

    /// Neueste zuerst.
    var sorted: [Summary] {
        summaries.sorted { $0.importedAt > $1.importedAt }
    }

    var totalBytes: Int64 {
        summaries.reduce(0) { $0 + $1.byteSize }
    }

    func summary(_ id: UUID) -> Summary? {
        summaries.first { $0.id == id }
    }

    /// Suche im Titel und im ursprünglichen Dateinamen, ohne Groß/Klein.
    func matching(_ query: String) -> [Summary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sorted }
        return sorted.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.originalFileName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    mutating func add(_ summary: Summary) {
        summaries.removeAll { $0.id == summary.id }
        summaries.append(summary)
    }

    @discardableResult
    mutating func remove(_ id: UUID) -> Summary? {
        guard let index = summaries.firstIndex(where: { $0.id == id }) else { return nil }
        sync.dirtySummaries.remove(id)
        if sync.uploaded.remove(id) != nil { sync.deletedSummaries.insert(id) }
        return summaries.remove(at: index)
    }

    mutating func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = summaries.firstIndex(where: { $0.id == id }) else { return }
        summaries[index].title = trimmed
        if sync.uploaded.contains(id) { sync.dirtySummaries.insert(id) }
    }

    mutating func setFolder(_ id: UUID, folderId: UUID?) {
        guard let index = summaries.firstIndex(where: { $0.id == id }) else { return }
        summaries[index].folderId = folderId
        if sync.uploaded.contains(id) { sync.dirtySummaries.insert(id) }
    }

    // MARK: - Ordner

    var folders: [LocalFolder] { folderList.sorted }

    /// `nil` = "Ohne Ordner".
    func items(inFolder id: UUID?) -> [Summary] {
        folderList.items(sorted, inFolder: id) { $0.folderId }
    }

    @discardableResult
    mutating func addFolder(named name: String) -> LocalFolder? {
        guard let folder = folderList.add(named: name) else { return nil }
        if !sync.knownFolders.contains(folder.id) { sync.dirtyFolders.insert(folder.id) }
        return folder
    }

    @discardableResult
    mutating func renameFolder(_ id: UUID, to name: String) -> Bool {
        let renamed = folderList.rename(id, to: name)
        if renamed { sync.dirtyFolders.insert(id) }
        return renamed
    }

    /// Löscht nur den Ordner -- die Einträge wandern nach "Ohne Ordner".
    /// Auf dem Server erledigt das `on delete set null` beim Löschen der Zeile.
    mutating func deleteFolder(_ id: UUID) {
        folderList.remove(id)
        sync.dirtyFolders.remove(id)
        if sync.knownFolders.remove(id) != nil { sync.deletedFolders.insert(id) }
        for index in summaries.indices where summaries[index].folderId == id {
            summaries[index].folderId = nil
        }
    }

    /// Alte Zuordnungen zu Lern-Ordnern als eigene Ordner übernehmen, damit
    /// durch die Umstellung auf lokale Ordner nichts durcheinanderkommt.
    @discardableResult
    mutating func adoptFolders(from known: [(id: UUID, name: String)]) -> Bool {
        var changed = false
        for entry in summaries {
            guard let id = entry.folderId, !folderList.contains(id),
                  let match = known.first(where: { $0.id == id }) else { continue }
            folderList.adopt(id: id, name: match.name)
            sync.dirtyFolders.insert(id)
            changed = true
        }
        return changed
    }

    /// Leere Liste ohne Datei, `nil` bei unlesbarer Datei (dann keine
    /// "verwaisten" Dateien wegräumen, siehe `FileImport.removeOrphans`).
    static func loadValidated(from url: URL) -> SummaryIndex? {
        guard FileManager.default.fileExists(atPath: url.path) else { return SummaryIndex() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SummaryIndex.self, from: data)
    }

    static func load(from url: URL) -> SummaryIndex {
        loadValidated(from: url) ?? SummaryIndex()
    }

    func save(to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Von Hand, weil ältere `summaries.json` noch keine Ordner und keinen
/// Sync-Zustand enthalten: ohne `decodeIfPresent` wäre die ganze Liste nach dem
/// Update unlesbar.
extension SummaryIndex {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summaries = try container.decode([Summary].self, forKey: .summaries)
        folderList = try container.decodeIfPresent(LocalFolderList.self, forKey: .folderList) ?? LocalFolderList()
        sync = try container.decodeIfPresent(SummarySyncState.self, forKey: .sync) ?? SummarySyncState()
    }
}

// MARK: - Abgleich mit Supabase

extension SummaryIndex {
    /// Noch nicht hochgeladen und hochladbar.
    var pendingUploads: [Summary] {
        sorted.filter { !sync.uploaded.contains($0.id) && SummaryCloudRule.canUpload($0) }
    }

    /// Hochgeladen, aber Titel oder Ordner lokal geändert.
    var pendingMetadata: [Summary] {
        sorted.filter { sync.uploaded.contains($0.id) && sync.dirtySummaries.contains($0.id) }
    }

    /// Alles, was noch zum Server muss.
    var pendingChangeCount: Int {
        pendingUploads.count + pendingMetadata.count + sync.dirtyFolders.count
            + sync.deletedSummaries.count + sync.deletedFolders.count
    }

    /// Die Zeile, die für diesen Eintrag zum Server geht. Ein Ordner, den es
    /// nicht (mehr) gibt, wird zu "Ohne Ordner".
    func remoteRow(for summary: Summary) -> RemoteSummary {
        let folderId = summary.folderId.flatMap { (id: UUID) -> UUID? in
            folderList.contains(id) ? id : nil
        }
        return RemoteSummary(
            id: summary.id,
            folderId: folderId,
            title: SummaryCloudRule.clipped(summary.title),
            originalFileName: SummaryCloudRule.clipped(summary.originalFileName),
            fileExtension: (summary.fileName as NSString).pathExtension,
            byteSize: summary.byteSize,
            importedAt: summary.importedAt
        )
    }

    /// Der Fremdschlüssel verlangt, dass der Ordner schon auf dem Server liegt.
    func isFolderOnServer(for summary: Summary) -> Bool {
        guard let id = summary.folderId, folderList.contains(id) else { return true }
        return sync.knownFolders.contains(id)
    }

    /// Führt den Serverstand ein. Lokal geänderte Einträge gewinnen, sonst
    /// gilt der Server. Was schon hochgeladen war und dort fehlt, wurde auf
    /// einem anderen Gerät gelöscht. `remoteFolders`/`remoteSummaries` müssen
    /// VOLLSTÄNDIG sein, sonst gälten fehlende Einträge als gelöscht.
    ///
    /// - Returns: die entfernten Einträge, deren lokale Dateien wegkönnen.
    @discardableResult
    mutating func applyRemote(
        folders remoteFolders: [RemoteSummaryFolder],
        summaries remoteSummaries: [RemoteSummary]
    ) -> [Summary] {
        let remoteFolderIds = Set(remoteFolders.map(\.id))
        for folder in folderList.folders
        where sync.knownFolders.contains(folder.id) && !remoteFolderIds.contains(folder.id) {
            folderList.remove(folder.id)
            sync.knownFolders.remove(folder.id)
            sync.dirtyFolders.remove(folder.id)
            for index in summaries.indices where summaries[index].folderId == folder.id {
                summaries[index].folderId = nil
            }
        }

        for remote in remoteFolders where !sync.deletedFolders.contains(remote.id) {
            if let local = folderList.folder(remote.id) {
                if !sync.dirtyFolders.contains(remote.id), local.name != remote.name {
                    folderList.upsert(LocalFolder(id: local.id, name: remote.name, createdAt: local.createdAt))
                }
            } else {
                mergeUnsyncedTwin(of: remote)
                folderList.upsert(LocalFolder(id: remote.id, name: remote.name, createdAt: remote.createdAt))
            }
            sync.knownFolders.insert(remote.id)
        }

        let remoteIds = Set(remoteSummaries.map(\.id))
        let removed = summaries.filter { sync.uploaded.contains($0.id) && !remoteIds.contains($0.id) }
        for entry in removed {
            summaries.removeAll { $0.id == entry.id }
            sync.uploaded.remove(entry.id)
            sync.dirtySummaries.remove(entry.id)
        }

        for remote in remoteSummaries
        where !sync.deletedSummaries.contains(remote.id) && SummaryCloudRule.isValidExtension(remote.fileExtension) {
            let isFolderDeleted = remote.folderId.map { sync.deletedFolders.contains($0) } ?? false
            let folderId = isFolderDeleted ? nil : remote.folderId
            if let index = summaries.firstIndex(where: { $0.id == remote.id }) {
                if !sync.dirtySummaries.contains(remote.id) {
                    summaries[index].title = remote.title
                    summaries[index].folderId = folderId
                }
            } else {
                summaries.append(Summary(
                    id: remote.id,
                    title: remote.title,
                    fileName: remote.localFileName,
                    originalFileName: remote.originalFileName,
                    byteSize: remote.byteSize,
                    importedAt: remote.importedAt,
                    folderId: folderId
                ))
            }
            sync.uploaded.insert(remote.id)
        }
        return removed
    }

    /// Zwei Geräte haben offline denselben Ordner angelegt: der noch nicht
    /// hochgeladene geht im Ordner vom Server auf, statt doppelt zu erscheinen.
    private mutating func mergeUnsyncedTwin(of remote: RemoteSummaryFolder) {
        let known = sync.knownFolders
        guard let twin = folderList.folders.first(where: {
            !known.contains($0.id) && $0.name.caseInsensitiveCompare(remote.name) == .orderedSame
        }) else { return }
        folderList.remove(twin.id)
        sync.dirtyFolders.remove(twin.id)
        for index in summaries.indices where summaries[index].folderId == twin.id {
            summaries[index].folderId = remote.id
            if sync.uploaded.contains(summaries[index].id) {
                sync.dirtySummaries.insert(summaries[index].id)
            }
        }
    }

    /// Nach erfolgreichem Senden. Das Dirty-Flag fällt nur weg, wenn der
    /// aktuelle Stand noch dem gesendeten entspricht -- sonst hat der Nutzer
    /// währenddessen weiter geändert, und das muss auch noch zum Server.
    mutating func markFolderPushed(_ sent: RemoteSummaryFolder) {
        guard let current = folderList.folder(sent.id) else {
            sync.dirtyFolders.remove(sent.id)
            sync.knownFolders.remove(sent.id)
            sync.deletedFolders.insert(sent.id)
            return
        }
        sync.knownFolders.insert(sent.id)
        if RemoteSummaryFolder(current) == sent { sync.dirtyFolders.remove(sent.id) }
    }

    /// Siehe `markFolderPushed`. Wurde der Eintrag während des Hochladens
    /// gelöscht, muss er jetzt auch vom Server wieder weg.
    mutating func markSummaryPushed(_ sent: RemoteSummary) {
        guard let current = summary(sent.id) else {
            sync.uploaded.remove(sent.id)
            sync.dirtySummaries.remove(sent.id)
            sync.deletedSummaries.insert(sent.id)
            return
        }
        sync.uploaded.insert(sent.id)
        if remoteRow(for: current) == sent {
            sync.dirtySummaries.remove(sent.id)
        } else {
            sync.dirtySummaries.insert(sent.id)
        }
    }

    mutating func markSummaryDeletedOnServer(_ id: UUID) {
        sync.deletedSummaries.remove(id)
    }

    mutating func markFolderDeletedOnServer(_ id: UUID) {
        sync.deletedFolders.remove(id)
    }

    /// Übernimmt einen Ordner aus dem Gerätebestand ins Konto. Gibt es dort
    /// schon einen gleichnamigen, landen die Dateien in diesem.
    /// - Returns: die ID des Ordners im Konto.
    mutating func importDeviceFolder(_ folder: LocalFolder) -> UUID {
        if folderList.contains(folder.id) { return folder.id }
        if let twin = folderList.folders.first(where: {
            $0.name.caseInsensitiveCompare(folder.name) == .orderedSame
        }) {
            return twin.id
        }
        sync.deletedFolders.remove(folder.id)
        folderList.upsert(folder)
        if !sync.knownFolders.contains(folder.id) { sync.dirtyFolders.insert(folder.id) }
        return folder.id
    }
}
