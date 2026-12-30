import XCTest
@testable import TeachVoice

final class FolderDetailsTests: XCTestCase {

    // MARK: - Semester

    func testSemesterCodesAndNames() {
        XCTAssertEqual(Semester(code: "2026-WS")?.name, "Wintersemester 2026/27")
        XCTAssertEqual(Semester(code: "2026-WS")?.kurzname, "WS 2026/27")
        XCTAssertEqual(Semester(code: "2027-SS")?.name, "Sommersemester 2027")
        XCTAssertEqual(Semester(code: "2009-WS")?.kurzname, "WS 2009/10")
        XCTAssertEqual(Semester(jahr: 2026, istWinter: true).code, "2026-WS")
        XCTAssertEqual(Semester(jahr: 2026, istWinter: false).code, "2026-SS")
        for falsch in ["", "2026", "WS 2026/27", "2026-ws", "26-WS", "1999-SS", "2026-WS-1"] {
            XCTAssertNil(Semester(code: falsch), falsch)
        }
    }

    func testCurrentSemesterAroundTheTurnOfTheYear() throws {
        XCTAssertEqual(Semester.aktuell(am: try day(2026, 12, 30), kalender: calendar).code, "2026-WS")
        XCTAssertEqual(Semester.aktuell(am: try day(2027, 2, 15), kalender: calendar).code, "2026-WS")
        XCTAssertEqual(Semester.aktuell(am: try day(2027, 3, 20), kalender: calendar).code, "2027-SS")
        XCTAssertEqual(Semester.aktuell(am: try day(2027, 8, 31), kalender: calendar).code, "2027-SS")
        XCTAssertEqual(Semester.aktuell(am: try day(2027, 9, 1), kalender: calendar).code, "2027-WS")
    }

    func testSemesterChoicesAreSortedAndContainTheStoredOne() throws {
        let alt = Semester(jahr: 2011, istWinter: false)
        let liste = Semester.auswahl(enthalten: alt, am: try day(2026, 12, 30), kalender: calendar)
        XCTAssertEqual(liste.first?.code, "2027-SS")
        XCTAssertEqual(liste.last, alt)
        XCTAssertTrue(liste.contains(Semester(jahr: 2026, istWinter: true)))
        XCTAssertEqual(liste, liste.sorted(by: >))
        XCTAssertEqual(Set(liste).count, liste.count)
    }

    // MARK: - Eingaben aufräumen (dieselben Beispiele wie im Konnektor)

    func testTitlesAreRemovedFromNames() {
        XCTAssertEqual(DetailText.person("Prof. Dr. Erika Muster"), "Erika Muster")
        XCTAssertEqual(DetailText.person("Prof. Dr.-Ing. habil. A. Muster"), "A. Muster")
        XCTAssertEqual(DetailText.person("Frau Dr. med. Erika  Muster "), "Erika Muster")
        XCTAssertEqual(DetailText.person("Dipl.-Psych. Max Muster"), "Max Muster")
        XCTAssertEqual(DetailText.person("Muster"), "Muster")
        // Nachnamen, die nur wie ein Titel anfangen.
        XCTAssertEqual(DetailText.person("Profanter"), "Profanter")
        XCTAssertEqual(DetailText.person("Drexler"), "Drexler")
        XCTAssertEqual(DetailText.person("Prof. Dr."), "")
    }

    func testPlaceholdersAreRecognised() {
        for text in ["", "-", "?", "unbekannt", "k.A.", "n/a", "Prof"] {
            XCTAssertTrue(DetailText.istPlatzhalter(text), text)
        }
        for text in ["Sozialpsychologie", "BWL", "IT"] {
            XCTAssertFalse(DetailText.istPlatzhalter(text), text)
        }
    }

    func testModuleDetailsNeedAllFourValues() {
        let semester = Semester(jahr: 2026, istWinter: true)
        let gut = ModuleDetails(
            hochschule: "Hochschule Neu-Ulm", modul: " Sozialpsychologie  I ", professor: "Prof. Dr. Muster", semester: semester
        )
        XCTAssertEqual(gut?.modul, "Sozialpsychologie I")
        XCTAssertEqual(gut?.professor, "Muster")
        XCTAssertNil(ModuleDetails(hochschule: "", modul: "BWL", professor: "Muster", semester: semester))
        XCTAssertNil(ModuleDetails(hochschule: "Hochschule Neu-Ulm", modul: " ", professor: "Muster", semester: semester))
        XCTAssertNil(ModuleDetails(hochschule: "Hochschule Neu-Ulm", modul: "BWL", professor: "Prof. Dr.", semester: semester))
        XCTAssertNil(ModuleDetails(hochschule: "Hochschule Neu-Ulm", modul: "BWL", professor: "unbekannt", semester: semester))
    }

    // MARK: - Ordner

    func testOldFoldersWithoutDetailsStayReadable() throws {
        // So sehen Gast-Speicherstände und Antworten von vor Migration 0018 aus.
        let folder = try decodeFolder(extra: "")
        XCTAssertNil(folder.details)
        XCTAssertEqual(folder.detailsSummary, "Modulangaben fehlen")
    }

    func testFolderDetailsFromServer() throws {
        let uni = try decodeFolder(extra: """
        , "hochschule": "Hochschule Neu-Ulm", "modul": "Sozialpsychologie", "professor": "Muster", \
        "semester": "2026-WS", "kein_uni_modul": false
        """)
        XCTAssertEqual(uni.details?.modul?.modul, "Sozialpsychologie")
        XCTAssertEqual(uni.detailsSummary, "Hochschule Neu-Ulm, WS 2026/27")

        let offen = try decodeFolder(extra: """
        , "hochschule": null, "modul": null, "professor": null, "semester": null, "kein_uni_modul": false
        """)
        XCTAssertNil(offen.details)

        let privat = try decodeFolder(extra: """
        , "hochschule": null, "modul": null, "professor": null, "semester": null, "kein_uni_modul": true
        """)
        XCTAssertEqual(privat.details, .keinUniModul)
    }

    func testSwitchingToPrivateClearsTheModule() throws {
        var folder = try decodeFolder(extra: "")
        let modul = try XCTUnwrap(ModuleDetails(
            hochschule: "Hochschule Neu-Ulm", modul: "BWL", professor: "Muster", semester: Semester(jahr: 2026, istWinter: true)
        ))
        folder.setDetails(.uniModul(modul))
        XCTAssertEqual(folder.details, .uniModul(modul))
        XCTAssertEqual(folder.semester, "2026-WS")

        folder.setDetails(.keinUniModul)
        XCTAssertEqual(folder.details, .keinUniModul)
        XCTAssertNil(folder.hochschule)
        XCTAssertNil(folder.professor)

        // Gast-Modus: übersteht Speichern und Laden.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(Folder.self, from: encoder.encode(folder)).details, .keinUniModul)
    }

    // MARK: - Hochschulen

    func testUniversitySearch() {
        XCTAssertEqual(Hochschule.suche("HNU").first?.name, "Hochschule Neu-Ulm")
        XCTAssertEqual(Hochschule.suche("hs neu-ulm").first?.name, "Hochschule Neu-Ulm")
        XCTAssertEqual(Hochschule.suche("LMU").first?.name, "Ludwig-Maximilians-Universität München")
        XCTAssertEqual(Hochschule.suche("Uni Gött").map(\.name), ["Georg-August-Universität Göttingen"])
        XCTAssertEqual(Hochschule.suche("  ").count, Hochschule.alle.count)
        XCTAssertTrue(Hochschule.suche("Universität Wien").isEmpty)
        XCTAssertTrue(Hochschule.istBekannt("hnu"))
        XCTAssertFalse(Hochschule.istBekannt("Universität Wien"))
    }

    func testUniversityListMatchesConnector() throws {
        // App und Konnektor müssen dieselben Namen speichern. Liest die Liste
        // des Konnektors direkt aus dem Repository.
        let datei = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("supabase/functions/_shared/hochschulen.ts")
        let quelltext = try String(contentsOf: datei, encoding: .utf8)
        let anfang = try XCTUnwrap(quelltext.range(of: "const LISTE = `\n"))
        let ende = try XCTUnwrap(quelltext.range(of: "\n`;", range: anfang.upperBound..<quelltext.endIndex))
        let konnektor = quelltext[anfang.upperBound..<ende.lowerBound].split(separator: "\n").map(String.init)
        let app = Hochschule.alle.map { ([$0.name] + $0.kurznamen).joined(separator: "|") }
        XCTAssertEqual(app, konnektor)
        XCTAssertEqual(Set(Hochschule.alle.map(\.name)).count, app.count)
    }

    // MARK: - Hilfen

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }

    private func decodeFolder(extra: String) throws -> Folder {
        let json = """
        {"id": "11111111-1111-4111-8111-111111111111", "user_id": "22222222-2222-4222-8222-222222222222",
         "name": "Sozialpsychologie", "position": 0,
         "created_at": "2026-12-30T10:00:00Z", "updated_at": "2026-12-30T10:00:00Z"\(extra)}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Folder.self, from: Data(json.utf8))
    }
}
