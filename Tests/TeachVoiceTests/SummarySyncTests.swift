import XCTest
@testable import TeachVoice

/// Zusammenfassungen in der Cloud: der reine Abgleich und der ganze Ablauf mit
/// zwei "Geräten" (zwei Stores) an derselben, simulierten Cloud.
final class SummarySyncTests: XCTestCase {

    // MARK: - Helfer

    private func entry(_ title: String = "Kapitel", folderId: UUID? = nil, byteSize: Int64 = 1_000) -> Summary {
        let id = UUID()
        return Summary(id: id, title: title, fileName: "\(id.uuidString).pdf", originalFileName: "\(title).pdf",
                       byteSize: byteSize, importedAt: Date(timeIntervalSince1970: 1_000), folderId: folderId)
    }

    private func row(_ id: UUID = UUID(), title: String = "Vom Server", folderId: UUID? = nil) -> RemoteSummary {
        RemoteSummary(id: id, folderId: folderId, title: title, originalFileName: "datei.pdf", fileExtension: "pdf",
                      byteSize: 10, importedAt: Date(timeIntervalSince1970: 2_000))
    }

    private func remoteFolder(_ id: UUID = UUID(), name: String) -> RemoteSummaryFolder {
        RemoteSummaryFolder(id: id, name: name, createdAt: Date(timeIntervalSince1970: 500))
    }

    /// Ein Eintrag, der schon hochgeladen ist.
    private func indexWithUploaded(_ item: Summary) -> SummaryIndex {
        var index = SummaryIndex()
        index.add(item)
        index.markSummaryPushed(index.remoteRow(for: item))
        return index
    }

    private func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("summary-sync-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    @MainActor
    private func makeStore(root: URL? = nil) -> SummaryStore {
        let base = root ?? tempDirectory()
        return SummaryStore(directory: base.appendingPathComponent("Summaries", isDirectory: true),
                            cloudRoot: base.appendingPathComponent("SummariesCloud", isDirectory: true))
    }

    private func sourceFile(named name: String = "Kapitel 3.pdf", contents: String = "Inhalt") throws -> URL {
        let url = tempDirectory().appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    // MARK: - Regeln

    func testStoragePathIsLowercaseLikeAuthUid() {
        let user = UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
        let file = UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!
        XCTAssertEqual(SummaryCloudRule.storagePath(userId: user, summaryId: file),
                       "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")
    }

    func testOnlyFittingFilesCanBeUploaded() {
        XCTAssertTrue(SummaryCloudRule.canUpload(entry(byteSize: SummaryCloudRule.maxFileBytes)))
        XCTAssertFalse(SummaryCloudRule.canUpload(entry(byteSize: SummaryCloudRule.maxFileBytes + 1)))
        XCTAssertTrue(SummaryCloudRule.isValidExtension("docx"))
        XCTAssertFalse(SummaryCloudRule.isValidExtension("../x"))
        XCTAssertFalse(SummaryCloudRule.isValidExtension(""))
        XCTAssertFalse(SummaryCloudRule.isValidExtension("päf"))
    }

    func testLongTextIsClippedToTheColumnLimit() {
        let long = String(repeating: "ä", count: 400)
        XCTAssertEqual(SummaryCloudRule.clipped(long).unicodeScalars.count, SummaryCloudRule.maxTextLength)
        XCTAssertEqual(SummaryCloudRule.clipped("kurz"), "kurz")
    }

    func testMissingFolderIsSentAsNull() throws {
        let data = try JSONEncoder().encode(row(folderId: nil))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(json.keys.contains("folder_id"), "Sonst bliebe die Datei beim Upsert im alten Ordner")
        XCTAssertTrue(json["folder_id"] is NSNull)
    }

    func testIndexWithoutSyncStateStillLoads() throws {
        let id = UUID()
        let folderId = UUID()
        let json = """
        {"summaries":[{"id":"\(id.uuidString)","title":"Alt","fileName":"alt.pdf","originalFileName":"alt.pdf",\
        "byteSize":1000,"importedAt":"2026-11-20T15:00:00Z","folderId":"\(folderId.uuidString)"}],\
        "folders":{"folders":[{"id":"\(folderId.uuidString)","name":"Statistik","createdAt":"2026-11-20T15:00:00Z"}]}}
        """
        let url = tempDirectory().appendingPathComponent("summaries.json")
        try Data(json.utf8).write(to: url)

        let loaded = try XCTUnwrap(SummaryIndex.loadValidated(from: url), "Sonst wären nach dem Update alle Dateien weg")
        XCTAssertEqual(loaded.items(inFolder: folderId).map(\.id), [id])
        XCTAssertEqual(loaded.sync, SummarySyncState())
    }

    // MARK: - Abgleich

    func testServerEntriesAppearWithoutLocalFile() {
        var index = SummaryIndex()
        let remote = row()
        index.applyRemote(folders: [], summaries: [remote])
        XCTAssertEqual(index.summary(remote.id)?.title, "Vom Server")
        XCTAssertEqual(index.summary(remote.id)?.fileName, "\(remote.id.uuidString).pdf")
        XCTAssertTrue(index.sync.uploaded.contains(remote.id))
    }

    func testLocalChangeBeatsServer() {
        let item = entry("Alt")
        var index = indexWithUploaded(item)
        index.rename(item.id, to: "Lokal geändert")
        index.applyRemote(folders: [], summaries: [row(item.id, title: "Vom Server")])
        XCTAssertEqual(index.summary(item.id)?.title, "Lokal geändert")
        XCTAssertEqual(index.pendingMetadata.map(\.id), [item.id])
    }

    func testServerChangeAppliesWhenNothingChangedLocally() {
        let item = entry("Alt")
        var index = indexWithUploaded(item)
        index.applyRemote(folders: [], summaries: [row(item.id, title: "Vom Server")])
        XCTAssertEqual(index.summary(item.id)?.title, "Vom Server")
    }

    func testUploadedEntryMissingOnServerWasDeletedElsewhere() {
        let item = entry()
        var index = indexWithUploaded(item)
        let removed = index.applyRemote(folders: [], summaries: [])
        XCTAssertEqual(removed.map(\.id), [item.id], "Die lokale Datei muss auch weg")
        XCTAssertNil(index.summary(item.id))
    }

    func testNewLocalEntryMissingOnServerStays() {
        var index = SummaryIndex()
        let item = entry()
        index.add(item)
        let removed = index.applyRemote(folders: [], summaries: [])
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(index.pendingUploads.map(\.id), [item.id])
    }

    func testLocallyDeletedEntryDoesNotComeBack() {
        let item = entry()
        var index = indexWithUploaded(item)
        index.remove(item.id)
        XCTAssertTrue(index.sync.deletedSummaries.contains(item.id))
        index.applyRemote(folders: [], summaries: [row(item.id)])
        XCTAssertNil(index.summary(item.id))
    }

    func testFolderDeletedElsewhereKeepsItsFiles() throws {
        var index = SummaryIndex()
        let folder = try XCTUnwrap(index.addFolder(named: "Statistik"))
        index.markFolderPushed(RemoteSummaryFolder(folder))
        let item = entry(folderId: folder.id)
        index.add(item)
        index.markSummaryPushed(index.remoteRow(for: item))

        index.applyRemote(folders: [], summaries: [row(item.id, title: item.title)])
        XCTAssertTrue(index.folders.isEmpty)
        XCTAssertEqual(index.items(inFolder: nil).map(\.id), [item.id])
    }

    func testSameFolderCreatedOnTwoDevicesIsMerged() throws {
        var index = SummaryIndex()
        let localFolder = try XCTUnwrap(index.addFolder(named: "Statistik"))
        let item = entry(folderId: localFolder.id)
        index.add(item)

        let server = remoteFolder(name: "statistik")
        index.applyRemote(folders: [server], summaries: [])
        XCTAssertEqual(index.folders.map(\.id), [server.id])
        XCTAssertEqual(index.summary(item.id)?.folderId, server.id)
        XCTAssertTrue(index.sync.dirtyFolders.isEmpty)
    }

    func testChangeDuringPushStaysDirty() {
        let item = entry("Alt")
        var index = indexWithUploaded(item)
        index.rename(item.id, to: "Zwischenstand")
        let sent = index.remoteRow(for: index.summary(item.id)!)
        index.rename(item.id, to: "Neuester Stand")
        index.markSummaryPushed(sent)
        XCTAssertTrue(index.sync.dirtySummaries.contains(item.id))
    }

    func testEntryDeletedDuringUploadIsRemovedFromServer() {
        var index = SummaryIndex()
        let item = entry()
        index.add(item)
        let sent = index.remoteRow(for: item)
        index.remove(item.id)
        index.markSummaryPushed(sent)
        XCTAssertTrue(index.sync.deletedSummaries.contains(item.id))
        XCTAssertFalse(index.sync.uploaded.contains(item.id))
    }

    // MARK: - Laden aller Seiten

    func testSelectAllSurvivesALowerServerLimit() async throws {
        URLProtocol.registerClass(PagingStubProtocol.self)
        defer { URLProtocol.unregisterClass(PagingStubProtocol.self) }
        struct Row: Decodable { let id: Int }
        let rows: [Row] = try await SupabaseRestClient.selectAll(table: "paging_test", accessToken: "test")
        XCTAssertEqual(rows.map(\.id), PagingStubProtocol.ids,
                       "Fehlende Zeilen würden beim Abgleich als gelöscht gelten")
    }

    // MARK: - Ganzer Ablauf

    @MainActor
    func testImportReachesOtherDeviceAndDownloadsOnOpen() async throws {
        let cloud = MockSummaryCloud()
        let phone = makeStore()
        let tablet = makeStore()
        phone.useAccount(cloud)
        tablet.useAccount(cloud)

        let folder = try XCTUnwrap(phone.addFolder(named: "Statistik"))
        try await phone.importFile(from: sourceFile(contents: "Mein Inhalt"), folderId: folder.id)
        await phone.syncNow()
        XCTAssertFalse(cloud.sawRowWithoutFile, "Erst die Datei, dann die Zeile")
        XCTAssertEqual(phone.index.pendingChangeCount, 0)

        await tablet.syncNow()
        let onTablet = try XCTUnwrap(tablet.summaries.first)
        XCTAssertEqual(tablet.index.items(inFolder: folder.id).map(\.id), [onTablet.id])
        XCTAssertEqual(tablet.availability(of: onTablet), .inCloud, "Noch nicht geladen, spart Speicher")

        let file = try await tablet.localFile(for: onTablet)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Mein Inhalt")
        XCTAssertEqual(tablet.availability(of: onTablet), .onDevice)
    }

    @MainActor
    func testRenameMoveAndDeleteReachOtherDevice() async throws {
        let cloud = MockSummaryCloud()
        let phone = makeStore()
        let tablet = makeStore()
        phone.useAccount(cloud)
        tablet.useAccount(cloud)
        let folder = try XCTUnwrap(phone.addFolder(named: "Statistik"))
        try await phone.importFile(from: sourceFile(), folderId: folder.id)
        await phone.syncNow()
        let id = try XCTUnwrap(phone.summaries.first?.id)

        phone.rename(id, to: "Neuer Titel")
        phone.setFolder(id, folderId: nil)
        await phone.syncNow()
        await tablet.syncNow()
        XCTAssertEqual(tablet.index.summary(id)?.title, "Neuer Titel")
        XCTAssertNil(tablet.index.summary(id)?.folderId, "Zurück nach Ohne Ordner muss ankommen")

        tablet.delete(id)
        await tablet.syncNow()
        XCTAssertTrue(cloud.rows.isEmpty)
        XCTAssertTrue(cloud.files.isEmpty, "Die Datei darf nicht im Speicher liegen bleiben")
        await phone.syncNow()
        XCTAssertNil(phone.index.summary(id))
    }

    @MainActor
    func testOfflineChangesAreCaughtUp() async throws {
        let cloud = MockSummaryCloud()
        let store = makeStore()
        store.useAccount(cloud)
        await store.syncNow()

        cloud.failure = URLError(.notConnectedToInternet)
        try await store.importFile(from: sourceFile())
        await store.syncNow()
        XCTAssertEqual(store.summaries.count, 1, "Offline bleibt alles auf dem Gerät")
        XCTAssertEqual(store.index.pendingUploads.count, 1)
        XCTAssertNotNil(store.syncError)

        cloud.failure = nil
        await store.syncNow()
        XCTAssertEqual(cloud.rows.count, 1)
        XCTAssertEqual(cloud.files.count, 1)
        XCTAssertNil(store.syncError)
    }

    @MainActor
    func testRenameDuringUploadStillReachesServer() async throws {
        let cloud = MockSummaryCloud()
        let store = makeStore()
        store.useAccount(cloud)
        await store.syncNow()

        cloud.onUpload = { id in store.rename(id, to: "Während des Hochladens") }
        try await store.importFile(from: sourceFile())
        await store.syncNow()
        XCTAssertEqual(cloud.rows.values.first?.title, "Während des Hochladens")
        XCTAssertEqual(store.index.pendingChangeCount, 0)
    }

    @MainActor
    func testDeleteDuringUploadLeavesNothingOnServer() async throws {
        let cloud = MockSummaryCloud()
        let store = makeStore()
        store.useAccount(cloud)
        await store.syncNow()

        cloud.onUpload = { id in store.delete(id) }
        try await store.importFile(from: sourceFile())
        await store.syncNow()
        XCTAssertTrue(cloud.rows.isEmpty)
        XCTAssertTrue(cloud.files.isEmpty)
        XCTAssertEqual(store.index.pendingChangeCount, 0)
    }

    @MainActor
    func testDeviceFilesOnlyMoveWithExplicitTap() async throws {
        let cloud = MockSummaryCloud()
        let root = tempDirectory()
        let store = makeStore(root: root)
        let folder = try XCTUnwrap(store.addFolder(named: "Statistik"))
        try await store.importFile(from: sourceFile(contents: "Gastdatei"), folderId: folder.id)
        let original = try XCTUnwrap(store.summaries.first)

        store.useAccount(cloud)
        await store.syncNow()
        XCTAssertTrue(store.summaries.isEmpty)
        XCTAssertEqual(store.deviceFileCount, 1)
        XCTAssertTrue(cloud.files.isEmpty, "Gastdaten verlassen das Gerät nie von selbst")

        let failed = await store.moveDeviceEntriesToCloud(adopting: [])
        await store.syncNow()
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(store.deviceFileCount, 0)
        XCTAssertEqual(store.deviceFolderCount, 0)
        XCTAssertEqual(store.index.items(inFolder: folder.id).map(\.id), [original.id])
        XCTAssertEqual(cloud.files[original.id], Data("Gastdatei".utf8))
        let oldPath = root.appendingPathComponent("Summaries").appendingPathComponent(original.fileName).path
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldPath))
    }

    @MainActor
    func testInterruptedMoveDoesNotDuplicate() async throws {
        let cloud = MockSummaryCloud()
        let root = tempDirectory()
        let item = entry("Abgebrochen")
        let deviceDir = root.appendingPathComponent("Summaries", isDirectory: true)
        let accountDir = root.appendingPathComponent("SummariesCloud", isDirectory: true)
            .appendingPathComponent(cloud.userId.uuidString.lowercased(), isDirectory: true)
        // Stand nach einem Absturz: im Konto gespeichert, Original noch da.
        for directory in [deviceDir, accountDir] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("Inhalt".utf8).write(to: directory.appendingPathComponent(item.fileName))
            var index = SummaryIndex()
            index.add(item)
            index.save(to: directory.appendingPathComponent("summaries.json"))
        }

        let store = makeStore(root: root)
        store.useAccount(cloud)
        await store.moveDeviceEntriesToCloud(adopting: [])
        await store.syncNow()
        XCTAssertEqual(store.summaries.map(\.id), [item.id])
        XCTAssertEqual(store.deviceFileCount, 0)
        XCTAssertEqual(cloud.rows.count, 1)
    }

    @MainActor
    func testAccountsStaySeparate() async throws {
        let first = MockSummaryCloud()
        let second = MockSummaryCloud()
        let store = makeStore()
        store.useAccount(first)
        try await store.importFile(from: sourceFile())
        await store.syncNow()

        store.useAccount(second)
        await store.syncNow()
        XCTAssertTrue(store.summaries.isEmpty)
        XCTAssertTrue(second.rows.isEmpty, "Dateien des ersten Kontos dürfen nie im zweiten landen")

        store.useAccount(nil)
        XCTAssertTrue(store.summaries.isEmpty, "Der Gastmodus sieht keine Konto-Dateien")
        store.useAccount(first)
        XCTAssertEqual(store.summaries.count, 1)
    }

    @MainActor
    func testDeletedAccountLeavesNoLocalCopy() async throws {
        let cloud = MockSummaryCloud()
        let root = tempDirectory()
        let store = makeStore(root: root)
        store.useAccount(cloud)
        try await store.importFile(from: sourceFile())
        await store.syncNow()

        store.removeLocalCopy(forUser: cloud.userId)
        let accountDir = root.appendingPathComponent("SummariesCloud")
            .appendingPathComponent(cloud.userId.uuidString.lowercased())
        XCTAssertFalse(store.isCloudMode)
        XCTAssertFalse(FileManager.default.fileExists(atPath: accountDir.path))
    }
}

/// Die Cloud im Speicher, wie sie ein echter Server sich verhalten würde.
private final class MockSummaryCloud: SummaryCloud {
    let userId = UUID()
    var folders: [UUID: RemoteSummaryFolder] = [:]
    var rows: [UUID: RemoteSummary] = [:]
    var files: [UUID: Data] = [:]
    /// Lässt jeden Aufruf scheitern (z.B. kein Netz).
    var failure: Error?
    /// Läuft einmal mitten im Hochladen: "der Nutzer ändert währenddessen".
    var onUpload: (@MainActor (UUID) -> Void)?
    private(set) var sawRowWithoutFile = false

    private func failIfNeeded() throws {
        if let failure { throw failure }
    }

    func fetchFolders() async throws -> [RemoteSummaryFolder] {
        try failIfNeeded()
        return Array(folders.values)
    }

    func fetchSummaries() async throws -> [RemoteSummary] {
        try failIfNeeded()
        return Array(rows.values)
    }

    func upsertFolder(_ folder: RemoteSummaryFolder) async throws {
        try failIfNeeded()
        folders[folder.id] = folder
    }

    func deleteFolder(_ id: UUID) async throws {
        try failIfNeeded()
        folders[id] = nil
        for key in rows.keys where rows[key]?.folderId == id {
            rows[key]?.folderId = nil
        }
    }

    func upsertSummary(_ row: RemoteSummary) async throws {
        try failIfNeeded()
        if files[row.id] == nil { sawRowWithoutFile = true }
        rows[row.id] = row
    }

    func deleteSummary(_ id: UUID) async throws {
        try failIfNeeded()
        rows[id] = nil
    }

    func uploadFile(summaryId: UUID, from fileURL: URL) async throws {
        try failIfNeeded()
        files[summaryId] = try Data(contentsOf: fileURL)
        if let hook = onUpload {
            onUpload = nil
            await hook(summaryId)
        }
    }

    func downloadFile(summaryId: UUID, to target: URL) async throws {
        try failIfNeeded()
        guard let data = files[summaryId] else { throw APIError.server(status: 404, message: "Nicht gefunden") }
        try data.write(to: target, options: .atomic)
    }

    func deleteFile(summaryId: UUID) async throws {
        try failIfNeeded()
        files[summaryId] = nil
    }
}

/// Ein Server, der höchstens zwei Zeilen pro Anfrage liefert.
private final class PagingStubProtocol: URLProtocol {
    static let ids = [1, 2, 3, 4, 5]

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path.hasSuffix("/paging_test") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let offset = Int(items.first { $0.name == "offset" }?.value ?? "0") ?? 0
        let page = Self.ids.dropFirst(offset).prefix(2).map { ["id": $0] }
        let body = (try? JSONEncoder().encode(page)) ?? Data("[]".utf8)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
