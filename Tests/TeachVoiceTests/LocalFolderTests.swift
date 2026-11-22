import XCTest
@testable import TeachVoice

/// Eigene Ordner in Podcasts und Zusammenfassungen -- und vor allem: Dateien,
/// die schon vor den Ordnern importiert wurden, dürfen nicht verschwinden.
final class LocalFolderTests: XCTestCase {

    private func podcast(folderId: UUID? = nil) -> Podcast {
        Podcast(id: UUID(), title: "Folge", fileName: "\(UUID().uuidString).m4a", duration: 1800,
                byteSize: 1_000, importedAt: Date(), wasCompressed: false,
                position: 0, finishedAt: nil, folderId: folderId)
    }

    private func summary(folderId: UUID? = nil) -> Summary {
        Summary(id: UUID(), title: "Kapitel", fileName: "\(UUID().uuidString).pdf", originalFileName: "Kapitel.pdf",
                byteSize: 1_000, importedAt: Date(), folderId: folderId)
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("index-\(UUID().uuidString).json")
    }

    // MARK: - Ordnerliste

    func testNamesAreTrimmedAndNeverDuplicated() {
        var list = LocalFolderList()
        let first = list.add(named: "  Statistik ")
        XCTAssertEqual(first?.name, "Statistik")
        XCTAssertEqual(list.add(named: "statistik")?.id, first?.id, "Gleicher Name = derselbe Ordner")
        XCTAssertNil(list.add(named: "   "))
        XCTAssertEqual(list.folders.count, 1)
    }

    func testSortsNumbersNaturally() {
        var list = LocalFolderList()
        list.add(named: "Kapitel 10")
        list.add(named: "Kapitel 2")
        XCTAssertEqual(list.sorted.map(\.name), ["Kapitel 2", "Kapitel 10"])
    }

    func testRenameRefusesEmptyAndTakenNames() throws {
        var list = LocalFolderList()
        let a = try XCTUnwrap(list.add(named: "A"))
        list.add(named: "B")
        XCTAssertFalse(list.rename(a.id, to: "b"))
        XCTAssertFalse(list.rename(a.id, to: "  "))
        XCTAssertEqual(list.folder(a.id)?.name, "A")
        XCTAssertTrue(list.rename(a.id, to: "a"), "Nur Groß/Klein am eigenen Namen ändern geht")
        XCTAssertEqual(list.folder(a.id)?.name, "a")
    }

    // MARK: - Einträge in Ordnern

    func testItemsAreFiledByFolder() throws {
        var index = PodcastIndex()
        let folder = try XCTUnwrap(index.addFolder(named: "Statistik"))
        let inside = podcast(folderId: folder.id)
        let loose = podcast()
        let unknownFolder = podcast(folderId: UUID())
        index.add(inside)
        index.add(loose)
        index.add(unknownFolder)

        XCTAssertEqual(index.items(inFolder: folder.id).map(\.id), [inside.id])
        XCTAssertEqual(Set(index.items(inFolder: nil).map(\.id)), [loose.id, unknownFolder.id],
                       "Ein unbekannter Ordner zählt als ohne Ordner, nichts verschwindet")
    }

    func testDeletingAFolderKeepsItsItems() throws {
        var index = SummaryIndex()
        let folder = try XCTUnwrap(index.addFolder(named: "Statistik"))
        let item = summary(folderId: folder.id)
        index.add(item)

        index.deleteFolder(folder.id)
        XCTAssertTrue(index.folders.isEmpty)
        XCTAssertNotNil(index.summary(item.id))
        XCTAssertNil(index.summary(item.id)?.folderId)
        XCTAssertEqual(index.items(inFolder: nil).map(\.id), [item.id])
    }

    func testOldLearningFolderAssignmentsAreAdopted() {
        var index = PodcastIndex()
        let learningFolder = UUID()
        let item = podcast(folderId: learningFolder)
        index.add(item)

        XCTAssertTrue(index.adoptFolders(from: [(id: learningFolder, name: "Lernpsychologie")]))
        XCTAssertEqual(index.folders.map(\.name), ["Lernpsychologie"])
        XCTAssertEqual(index.items(inFolder: learningFolder).map(\.id), [item.id])
        XCTAssertFalse(index.adoptFolders(from: [(id: learningFolder, name: "Lernpsychologie")]),
                       "Zweiter Lauf ändert nichts")
    }

    // MARK: - Speichern und ältere Dateien

    func testFoldersSurviveSavingAndLoading() throws {
        var index = SummaryIndex()
        let folder = try XCTUnwrap(index.addFolder(named: "Statistik"))
        index.add(summary(folderId: folder.id))
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }

        index.save(to: url)
        let loaded = try XCTUnwrap(SummaryIndex.loadValidated(from: url))
        XCTAssertEqual(loaded.folders.map(\.name), ["Statistik"])
        XCTAssertEqual(loaded.items(inFolder: folder.id).count, 1)
    }

    func testPodcastFileFromBeforeFoldersStillLoads() throws {
        let id = UUID()
        let json = """
        {"podcasts":[{"id":"\(id.uuidString)","title":"Alt","fileName":"alt.m4a","duration":1800,\
        "byteSize":1000,"importedAt":"2026-11-20T15:00:00Z","wasCompressed":false,"position":42}]}
        """
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(json.utf8).write(to: url)

        let loaded = try XCTUnwrap(PodcastIndex.loadValidated(from: url), "Sonst wären nach dem Update alle Podcasts weg")
        XCTAssertEqual(loaded.podcast(id)?.position, 42)
        XCTAssertTrue(loaded.folders.isEmpty)
    }

    func testSummaryFileFromBeforeFoldersStillLoads() throws {
        let id = UUID()
        let json = """
        {"summaries":[{"id":"\(id.uuidString)","title":"Alt","fileName":"alt.pdf","originalFileName":"alt.pdf",\
        "byteSize":1000,"importedAt":"2026-11-20T15:00:00Z"}]}
        """
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(json.utf8).write(to: url)

        let loaded = try XCTUnwrap(SummaryIndex.loadValidated(from: url), "Sonst wären nach dem Update alle Dateien weg")
        XCTAssertEqual(loaded.summary(id)?.title, "Alt")
        XCTAssertTrue(loaded.folders.isEmpty)
    }
}
