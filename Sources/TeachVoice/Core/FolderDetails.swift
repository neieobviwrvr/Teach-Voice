import Foundation

/// Semester, in dem eine Veranstaltung läuft (nicht das Fachsemester).
/// Gespeichert als "2026-SS" bzw. "2026-WS" (Jahr des Beginns), siehe
/// `supabase/migrations/0018_folder_module_details.sql`.
struct Semester: Hashable, Comparable {
    let jahr: Int
    let istWinter: Bool

    init(jahr: Int, istWinter: Bool) {
        self.jahr = jahr
        self.istWinter = istWinter
    }

    init?(code: String) {
        let teile = code.split(separator: "-")
        guard teile.count == 2, teile[0].count == 4,
              let jahr = Int(teile[0]), (2000...2099).contains(jahr),
              teile[1] == "SS" || teile[1] == "WS" else { return nil }
        self.init(jahr: jahr, istWinter: teile[1] == "WS")
    }

    var code: String { "\(jahr)-\(istWinter ? "WS" : "SS")" }

    /// "Wintersemester 2026/27"
    var name: String { "\(istWinter ? "Wintersemester" : "Sommersemester") \(jahrText)" }
    /// "WS 2026/27"
    var kurzname: String { "\(istWinter ? "WS" : "SS") \(jahrText)" }

    private var jahrText: String {
        guard istWinter else { return String(jahr) }
        return "\(jahr)/" + String(format: "%02d", (jahr + 1) % 100)
    }

    /// Fortlaufende Nummer, damit "ein Semester weiter" einfach +1 ist.
    private var nummer: Int { jahr * 2 + (istWinter ? 1 : 0) }

    static func < (lhs: Semester, rhs: Semester) -> Bool { lhs.nummer < rhs.nummer }

    /// Nur die Vorauswahl im Formular: März bis August zählt als
    /// Sommersemester, September bis Februar als Wintersemester.
    static func aktuell(am datum: Date = Date(), kalender: Calendar = .current) -> Semester {
        let teile = kalender.dateComponents([.year, .month], from: datum)
        let jahr = teile.year ?? 2026
        let monat = teile.month ?? 1
        if monat < 3 { return Semester(jahr: jahr - 1, istWinter: true) }
        return Semester(jahr: jahr, istWinter: monat > 8)
    }

    /// Auswahl im Formular, neuestes zuerst: vom nächsten Semester sieben
    /// Jahre zurück. `enthalten` ist immer dabei (z.B. ein älteres, das schon
    /// gespeichert ist).
    static func auswahl(enthalten: Semester, am datum: Date = Date(), kalender: Calendar = .current) -> [Semester] {
        let start = aktuell(am: datum, kalender: kalender).nummer + 1
        var liste = (0...14).map { abstand -> Semester in
            let nummer = start - abstand
            return Semester(jahr: nummer / 2, istWinter: nummer % 2 == 1)
        }
        if !liste.contains(enthalten) { liste.append(enthalten) }
        return liste.sorted(by: >)
    }
}

/// Die vier Pflichtangaben eines Uni-Moduls. Entsteht nur vollständig und
/// aufgeräumt, halb ausgefüllt gibt es nicht.
struct ModuleDetails: Hashable {
    let hochschule: String
    let modul: String
    let professor: String
    let semester: Semester

    init?(hochschule: String, modul: String, professor: String, semester: Semester) {
        let hochschule = DetailText.kompakt(hochschule)
        let modul = DetailText.kompakt(modul)
        let professor = DetailText.person(professor)
        for text in [hochschule, modul, professor] where DetailText.istPlatzhalter(text) { return nil }
        // Dieselben Obergrenzen wie der CHECK in der Datenbank.
        guard hochschule.count <= 200, modul.count <= 150, professor.count <= 150 else { return nil }
        self.hochschule = hochschule
        self.modul = modul
        self.professor = professor
        self.semester = semester
    }
}

/// Wozu ein Ordner gehört (Simon, 2026-12-30). Pflicht beim Anlegen.
/// Ordner von vor dieser Regel haben noch keine Angaben (`Folder.details == nil`).
enum FolderDetails: Hashable {
    case uniModul(ModuleDetails)
    case keinUniModul

    var modul: ModuleDetails? {
        if case .uniModul(let modul) = self { return modul }
        return nil
    }
}

/// Regeln zum Aufräumen der Eingaben. Dieselben wie im Konnektor
/// (`supabase/functions/_shared/folderDetails.ts`).
enum DetailText {
    static func kompakt(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let titel: Set<String> = [
        "prof", "professor", "professorin", "dr", "dres", "pd", "apl", "herr", "frau", "h.c.", "hc", "habil", "habil.",
        "med.", "rer.", "nat.", "phil.", "jur.", "iur.", "oec.", "pol.", "soc.", "psych.", "ing.", "paed.", "theol.",
        "mult.", "publ.", "msc", "m.sc.", "m.a.", "mba", "ph.d.", "phd"
    ]
    private static let titelAnfang: [String] = [
        "prof.", "dr.", "dipl.", "dipl-", "priv.", "jun.", "juniorprof", "apl.", "dres."
    ]

    /// Titel und Anrede am Anfang weglassen, damit "Prof. Dr. Muster" und
    /// "Muster" nicht als zwei Personen gelten.
    static func person(_ text: String) -> String {
        var woerter = kompakt(text).components(separatedBy: " ").filter { !$0.isEmpty }
        while let erstes = woerter.first?.lowercased() {
            let istTitel = titel.contains(erstes) || titelAnfang.contains { erstes.hasPrefix($0) }
            guard istTitel else { break }
            woerter.removeFirst()
        }
        return woerter.joined(separator: " ")
    }

    private static let platzhalter: Set<String> = [
        "unbekannt", "unknown", "nicht bekannt", "nicht angegeben", "keine angabe", "k a", "n a", "keine", "keiner",
        "kein", "professor", "prof", "dozent", "modul", "test", "tbd", "todo", "xxx", "offen", "egal", "siehe folien"
    ]

    /// Erkennt Verlegenheitsangaben wie "unbekannt" oder "-".
    static func istPlatzhalter(_ text: String) -> Bool {
        let kern = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return kern.count < 2 || platzhalter.contains(kern)
    }
}

extension Folder {
    /// `nil` = noch nicht ausgefüllt.
    var details: FolderDetails? {
        if keinUniModul == true { return .keinUniModul }
        guard let hochschule, let modul, let professor,
              let code = semester, let zeitraum = Semester(code: code),
              let angaben = ModuleDetails(hochschule: hochschule, modul: modul, professor: professor, semester: zeitraum)
        else { return nil }
        return .uniModul(angaben)
    }

    mutating func setDetails(_ details: FolderDetails) {
        hochschule = details.modul?.hochschule
        modul = details.modul?.modul
        professor = details.modul?.professor
        semester = details.modul?.semester.code
        keinUniModul = details == .keinUniModul
    }

    /// Kurzfassung für Ordnerlisten.
    var detailsSummary: String {
        switch details {
        case .some(.uniModul(let modul)): return "\(modul.hochschule), \(modul.semester.kurzname)"
        case .some(.keinUniModul): return "Kein Uni-Modul"
        case .none: return "Modulangaben fehlen"
        }
    }
}
