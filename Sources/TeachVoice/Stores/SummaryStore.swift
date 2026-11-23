import Foundation
import Network

/// Hält die importierten Zusammenfassungen. Immer lokal zuerst: Importieren,
/// Umbenennen und Löschen wirken sofort, der Abgleich läuft im Hintergrund.
///
/// Zwei getrennte Bestände:
/// - **Gerät** (`Application Support/Summaries`): Gastmodus. Verlässt das
///   Gerät nie von selbst, nur über `moveDeviceEntriesToCloud` per Tipp.
/// - **Konto** (`Application Support/SummariesCloud/<userId>`): mit Supabase
///   abgeglichen (Simon, 2026-11-22: auf allen Geräten abrufbar). Absichtlich
///   NICHT unter `Summaries/`, sonst würde `removeOrphans` die Konto-Ordner
///   dort als verwaist löschen.
///
/// Dateien anderer Geräte werden erst beim Öffnen geladen (spart Speicher)
/// und bleiben danach offline verfügbar. Zusammenfassungen bleiben, anders als
/// Podcasts, im iCloud-Backup: Noch nicht hochgeladene Dateien gibt es sonst
/// nirgends.
@MainActor
final class SummaryStore: ObservableObject {
    @Published private(set) var index: SummaryIndex
    @Published private(set) var isSyncing = false
    /// Hinweis für die Liste, wenn der letzte Abgleich nicht durchlief.
    @Published private(set) var syncError: String?
    /// Die Datei, die gerade für die Anzeige geladen wird.
    @Published private(set) var downloadingId: UUID?
    /// Was im Cloud-Modus noch im Gerätebestand liegt.
    @Published private(set) var deviceFileCount = 0
    @Published private(set) var deviceFolderCount = 0
    @Published private(set) var isMovingToCloud = false

    private(set) var directory: URL
    private let deviceDirectory: URL
    private let cloudRoot: URL
    private var cloud: SummaryCloud?
    /// Steigt bei jedem Kontowechsel: Ergebnisse eines noch laufenden
    /// Abgleichs dürfen nicht im Bestand des nächsten Kontos landen.
    private var accountGeneration = 0
    private var syncTask: Task<Void, Never>?
    private var syncAgain = false
    private var pathMonitor: NWPathMonitor?

    private static let indexFileName = "summaries.json"
    private var indexURL: URL { directory.appendingPathComponent(Self.indexFileName) }
    private var deviceIndexURL: URL { deviceDirectory.appendingPathComponent(Self.indexFileName) }

    nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Summaries", isDirectory: true)
    }

    nonisolated static var defaultCloudRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SummariesCloud", isDirectory: true)
    }

    init(directory: URL = SummaryStore.defaultDirectory, cloudRoot: URL = SummaryStore.defaultCloudRoot) {
        self.directory = directory
        self.deviceDirectory = directory
        self.cloudRoot = cloudRoot
        index = SummaryStore.loadIndex(in: directory)
    }

    /// Lädt den Bestand und räumt verwaiste Dateien weg -- aber nur, wenn die
    /// Liste sicher lesbar war, sonst wären alle Dateien "verwaist".
    private static func loadIndex(in directory: URL) -> SummaryIndex {
        FileImport.prepareDirectory(directory, excludeFromBackup: false)
        let loaded = SummaryIndex.loadValidated(from: directory.appendingPathComponent(indexFileName))
        if let loaded {
            FileImport.removeOrphans(in: directory, keeping: Set(loaded.summaries.map(\.fileName) + [indexFileName]))
        }
        return loaded ?? SummaryIndex()
    }

    var summaries: [Summary] { index.sorted }
    var totalBytes: Int64 { index.totalBytes }
    var isCloudMode: Bool { cloud != nil }
    var hasDeviceEntries: Bool { deviceFileCount > 0 || deviceFolderCount > 0 }

    func fileURL(for summary: Summary) -> URL {
        directory.appendingPathComponent(summary.fileName)
    }

    func availability(of summary: Summary) -> SummaryAvailability {
        guard isCloudMode else { return .deviceOnly }
        if index.sync.uploaded.contains(summary.id) {
            return FileManager.default.fileExists(atPath: fileURL(for: summary).path) ? .onDevice : .inCloud
        }
        return SummaryCloudRule.canUpload(summary) ? .waitingForUpload : .tooLargeForCloud
    }

    // MARK: - Konto

    /// `nil` = Gastmodus / abgemeldet. Von `RootView` bei jedem Wechsel gerufen.
    func useAccount(_ newCloud: SummaryCloud?) {
        guard newCloud?.userId != cloud?.userId else { return }
        accountGeneration += 1
        cloud = newCloud
        syncError = nil
        directory = newCloud.map { accountDirectory($0.userId) } ?? deviceDirectory
        index = Self.loadIndex(in: directory)
        refreshDeviceCounts()
        requestSync()
    }

    /// Nach dem Löschen des Kontos: die lokalen Kopien dieses Kontos entfernen.
    func removeLocalCopy(forUser userId: UUID) {
        if cloud?.userId == userId { useAccount(nil) }
        try? FileManager.default.removeItem(at: accountDirectory(userId))
    }

    private func accountDirectory(_ userId: UUID) -> URL {
        cloudRoot.appendingPathComponent(userId.uuidString.lowercased(), isDirectory: true)
    }

    private func refreshDeviceCounts() {
        guard isCloudMode, let device = SummaryIndex.loadValidated(from: deviceIndexURL) else {
            deviceFileCount = 0
            deviceFolderCount = 0
            return
        }
        deviceFileCount = device.summaries.count
        deviceFolderCount = device.folders.count
    }

    /// Holt den Gerätebestand per Tipp ins Konto. Absturzsicher: erst kopieren
    /// und den Kontobestand speichern, dann das Original entfernen. Bricht es
    /// dazwischen ab, erkennt der nächste Lauf den Eintrag an seiner ID.
    ///
    /// - Parameter learningFolders: für alte Zuordnungen zu Lern-Ordnern.
    /// - Returns: Anzahl der Dateien, die nicht übernommen werden konnten.
    @discardableResult
    func moveDeviceEntriesToCloud(adopting learningFolders: [Folder]) async -> Int {
        guard isCloudMode, !isMovingToCloud,
              var device = SummaryIndex.loadValidated(from: deviceIndexURL) else { return 0 }
        isMovingToCloud = true
        defer {
            isMovingToCloud = false
            refreshDeviceCounts()
        }
        let generation = accountGeneration
        let accountDir = directory
        device.adoptFolders(from: learningFolders.map { (id: $0.id, name: $0.name) })

        var folderMap: [UUID: UUID] = [:]
        for folder in device.folderList.folders {
            folderMap[folder.id] = index.importDeviceFolder(folder)
        }
        save()

        var failed = 0
        for entry in device.summaries {
            let source = deviceDirectory.appendingPathComponent(entry.fileName)
            if index.summary(entry.id) == nil {
                guard FileManager.default.fileExists(atPath: source.path) else {
                    // Eintrag ohne Datei: nichts zu übernehmen.
                    device.remove(entry.id)
                    device.save(to: deviceIndexURL)
                    continue
                }
                let target = accountDir.appendingPathComponent(entry.fileName)
                do {
                    try await Self.copyFile(from: source, to: target)
                } catch {
                    failed += 1
                    continue
                }
                guard generation == accountGeneration else {
                    try? FileManager.default.removeItem(at: target)
                    return failed
                }
                var moved = entry
                moved.folderId = entry.folderId.flatMap { folderMap[$0] }
                index.add(moved)
                save()
            }
            device.remove(entry.id)
            device.save(to: deviceIndexURL)
            try? FileManager.default.removeItem(at: source)
        }

        if device.summaries.isEmpty {
            SummaryIndex().save(to: deviceIndexURL)
        }
        requestSync()
        return failed
    }

    private nonisolated static func copyFile(from source: URL, to target: URL) async throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: source, to: target)
    }

    // MARK: - Dateien

    /// Kopiert die gewählte Datei in den Speicher und nimmt sie in die Liste
    /// auf, optional gleich in einen Ordner.
    func importFile(from source: URL, folderId: UUID? = nil) async throws {
        let targetDirectory = directory
        var summary = try await Self.copyIntoLibrary(from: source, directory: targetDirectory)
        // Kaltstart übers Teilen-Menü: die Anmeldung kann erst während des
        // Kopierens fertig werden. Die Datei folgt dann dem aktiven Bestand.
        if targetDirectory != directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(
                at: targetDirectory.appendingPathComponent(summary.fileName),
                to: directory.appendingPathComponent(summary.fileName)
            )
        }
        summary.folderId = folderId
        index.add(summary)
        save()
        requestSync()
    }

    /// Die lokale Datei zum Anzeigen, bei Bedarf aus der Cloud geladen.
    func localFile(for summary: Summary) async throws -> URL {
        let target = fileURL(for: summary)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        guard let cloud, index.sync.uploaded.contains(summary.id) else { throw SummaryCloudError.fileMissing }
        downloadingId = summary.id
        defer { downloadingId = nil }
        try await cloud.downloadFile(summaryId: summary.id, to: target)
        return target
    }

    func delete(_ id: UUID) {
        guard let removed = index.remove(id) else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(removed.fileName))
        save()
        requestSync()
    }

    func rename(_ id: UUID, to title: String) {
        index.rename(id, to: title)
        save()
        requestSync()
    }

    func setFolder(_ id: UUID, folderId: UUID?) {
        index.setFolder(id, folderId: folderId)
        save()
        requestSync()
    }

    // MARK: - Ordner

    @discardableResult
    func addFolder(named name: String) -> LocalFolder? {
        let folder = index.addFolder(named: name)
        save()
        requestSync()
        return folder
    }

    @discardableResult
    func renameFolder(_ id: UUID, to name: String) -> Bool {
        let renamed = index.renameFolder(id, to: name)
        save()
        requestSync()
        return renamed
    }

    func deleteFolder(_ id: UUID) {
        index.deleteFolder(id)
        save()
        requestSync()
    }

    /// Alte Zuordnungen zu Lern-Ordnern übernehmen (siehe `adoptFolders`).
    func adoptFolders(from folders: [Folder]) {
        var copy = index
        guard copy.adoptFolders(from: folders.map { (id: $0.id, name: $0.name) }) else { return }
        index = copy
        save()
        requestSync()
    }

    private func save() {
        index.save(to: indexURL)
    }

    // MARK: - Abgleich

    /// Holt offene Änderungen nach, sobald das Netz zurück ist.
    func startNetworkMonitoring() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.requestSync() }
        }
        monitor.start(queue: DispatchQueue(label: "teachvoice.summary-sync"))
        pathMonitor = monitor
    }

    /// Stößt einen Abgleich an. Es läuft immer nur einer; kommt währenddessen
    /// etwas Neues dazu, läuft direkt danach noch einer.
    func requestSync() {
        guard isCloudMode else { return }
        if syncTask != nil {
            syncAgain = true
            return
        }
        syncTask = Task { await runSyncLoop() }
    }

    /// Für Pull-to-refresh: wartet, bis der Abgleich durch ist.
    func syncNow() async {
        requestSync()
        await syncTask?.value
    }

    private func runSyncLoop() async {
        isSyncing = true
        repeat {
            syncAgain = false
            await syncOnce()
        } while syncAgain
        isSyncing = false
        syncTask = nil
    }

    /// Reihenfolge: Serverstand holen, Ordner, neue Dateien (erst Datei, dann
    /// Zeile, damit keine Zeile auf eine fehlende Datei zeigt), Änderungen,
    /// zuletzt Löschungen (erst Datei, dann Zeile, damit bei einem Abbruch der
    /// Merker bleibt und keine Datei unauffindbar liegen bleibt).
    private func syncOnce() async {
        guard let cloud else { return }
        let generation = accountGeneration
        var lastError: Error?

        do {
            let remoteFolders = try await cloud.fetchFolders()
            let remoteSummaries = try await cloud.fetchSummaries()
            guard generation == accountGeneration else { return }
            let removed = index.applyRemote(folders: remoteFolders, summaries: remoteSummaries)
            for entry in removed {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry.fileName))
            }
            save()

            for id in index.sync.dirtyFolders.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard generation == accountGeneration else { return }
                guard let folder = index.folderList.folder(id) else { continue }
                let row = RemoteSummaryFolder(folder)
                do {
                    try await cloud.upsertFolder(row)
                    guard generation == accountGeneration else { return }
                    index.markFolderPushed(row)
                    save()
                } catch {
                    lastError = try Self.continuable(error)
                }
            }

            for entry in index.pendingUploads {
                guard generation == accountGeneration else { return }
                guard let current = index.summary(entry.id), !index.sync.uploaded.contains(entry.id),
                      index.isFolderOnServer(for: current) else { continue }
                let file = directory.appendingPathComponent(current.fileName)
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                let row = index.remoteRow(for: current)
                do {
                    try await cloud.uploadFile(summaryId: row.id, from: file)
                    try await cloud.upsertSummary(row)
                    guard generation == accountGeneration else { return }
                    index.markSummaryPushed(row)
                    save()
                } catch {
                    lastError = try Self.continuable(error)
                }
            }

            for entry in index.pendingMetadata {
                guard generation == accountGeneration else { return }
                guard let current = index.summary(entry.id), index.isFolderOnServer(for: current) else { continue }
                let row = index.remoteRow(for: current)
                do {
                    try await cloud.upsertSummary(row)
                    guard generation == accountGeneration else { return }
                    index.markSummaryPushed(row)
                    save()
                } catch {
                    lastError = try Self.continuable(error)
                }
            }

            for id in index.sync.deletedSummaries.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard generation == accountGeneration else { return }
                do {
                    try await cloud.deleteFile(summaryId: id)
                    try await cloud.deleteSummary(id)
                    guard generation == accountGeneration else { return }
                    index.markSummaryDeletedOnServer(id)
                    save()
                } catch {
                    lastError = try Self.continuable(error)
                }
            }

            for id in index.sync.deletedFolders.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard generation == accountGeneration else { return }
                do {
                    try await cloud.deleteFolder(id)
                    guard generation == accountGeneration else { return }
                    index.markFolderDeletedOnServer(id)
                    save()
                } catch {
                    lastError = try Self.continuable(error)
                }
            }
        } catch {
            lastError = error
        }

        guard generation == accountGeneration else { return }
        syncError = lastError.flatMap { describe($0) }
    }

    /// Vorübergehende Fehler (kein Netz, Server schläft) beenden den Durchlauf,
    /// sonst läuft jede weitere Datei in denselben Timeout. Ein dauerhafter
    /// Fehler betrifft nur diesen Eintrag: die anderen laufen weiter.
    private static func continuable(_ error: Error) throws -> Error {
        if PendingReviewRetry.classify(error) == .retryLater { throw error }
        return error
    }

    /// Ohne Netz und ohne offene Änderungen gibt es nichts zu melden.
    private func describe(_ error: Error) -> String? {
        let pending = index.pendingChangeCount
        if error is URLError {
            guard pending > 0 else { return nil }
            return "Keine Verbindung. Offene Änderungen werden automatisch nachgeholt."
        }
        return "Der Abgleich mit der Cloud hat nicht geklappt. Deine Dateien bleiben auf diesem iPhone, es wird später erneut versucht."
    }

    /// Läuft außerhalb des Main Threads: die Kopie kann eine iCloud-Datei
    /// erst herunterladen.
    private nonisolated static func copyIntoLibrary(from source: URL, directory: URL) async throws -> Summary {
        let id = UUID()
        let originalName = source.lastPathComponent
        let ext = FileImport.fileExtension(forFileName: originalName, fallback: "pdf")
        let target = directory.appendingPathComponent("\(id.uuidString).\(ext)")
        try FileImport.copyPickedFile(from: source, to: target)
        return Summary(
            id: id,
            title: FileImport.defaultTitle(forFileName: originalName, fallback: "Zusammenfassung"),
            fileName: target.lastPathComponent,
            originalFileName: originalName,
            byteSize: FileImport.fileSize(target),
            importedAt: Date(),
            folderId: nil
        )
    }
}
