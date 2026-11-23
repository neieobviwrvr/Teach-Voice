import Foundation

/// Ein eigener Ordner eines Tabs. Podcasts und Zusammenfassungen haben jeweils
/// ihre EIGENEN Ordner (Simons Entscheidung 2026-11-22), unabhängig von den
/// Lern-Ordnern. Podcast-Ordner bleiben auf dem iPhone, die Ordner der
/// Zusammenfassungen werden im Cloud-Modus mitsynchronisiert (`SummaryStore`).
struct LocalFolder: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    let createdAt: Date
}

/// Die Ordner eines Tabs als reiner Wert (`LocalFolderTests`).
struct LocalFolderList: Codable, Equatable {
    private(set) var folders: [LocalFolder] = []

    /// Alphabetisch, Zahlen natürlich sortiert ("Kapitel 2" vor "Kapitel 10").
    var sorted: [LocalFolder] {
        folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func contains(_ id: UUID) -> Bool {
        folders.contains { $0.id == id }
    }

    func folder(_ id: UUID) -> LocalFolder? {
        folders.first { $0.id == id }
    }

    /// Gleicher Name ohne Rücksicht auf Groß/Klein und Leerzeichen außen.
    func isNameTaken(_ name: String, excluding id: UUID? = nil) -> Bool {
        let wanted = Self.clean(name)
        return folders.contains { $0.id != id && $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// Legt den Ordner an. Gibt es den Namen schon, kommt der vorhandene
    /// zurück (keine Doppelten). `nil` bei leerem Namen.
    @discardableResult
    mutating func add(named name: String, at date: Date = Date()) -> LocalFolder? {
        let cleaned = Self.clean(name)
        guard !cleaned.isEmpty else { return nil }
        if let existing = folders.first(where: { $0.name.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            return existing
        }
        let folder = LocalFolder(id: UUID(), name: cleaned, createdAt: date)
        folders.append(folder)
        return folder
    }

    /// `false` bei leerem oder schon vergebenem Namen -- dann bleibt alles.
    @discardableResult
    mutating func rename(_ id: UUID, to name: String) -> Bool {
        let cleaned = Self.clean(name)
        guard !cleaned.isEmpty, !isNameTaken(cleaned, excluding: id),
              let index = folders.firstIndex(where: { $0.id == id }) else { return false }
        folders[index].name = cleaned
        return true
    }

    mutating func remove(_ id: UUID) {
        folders.removeAll { $0.id == id }
    }

    /// Übernimmt einen Ordner mit fester ID. Nur für alte Zuordnungen aus der
    /// Zeit, als Podcasts/Zusammenfassungen auf Lern-Ordner zeigten.
    mutating func adopt(id: UUID, name: String, at date: Date = Date()) {
        guard !contains(id) else { return }
        folders.append(LocalFolder(id: id, name: name, createdAt: date))
    }

    /// Übernimmt einen Stand vom Server. Ohne Namensprüfung: zwei Geräte
    /// können offline denselben Namen vergeben haben.
    mutating func upsert(_ folder: LocalFolder) {
        if let index = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[index] = folder
        } else {
            folders.append(folder)
        }
    }

    /// Einträge eines Ordners. `nil` = "Ohne Ordner", dazu zählen auch
    /// Einträge, deren Ordner es nicht (mehr) gibt.
    func items<Item>(_ all: [Item], inFolder id: UUID?, folderId: (Item) -> UUID?) -> [Item] {
        all.filter { item in
            guard let itemFolder = folderId(item), contains(itemFolder) else { return id == nil }
            return itemFolder == id
        }
    }

    private static func clean(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
