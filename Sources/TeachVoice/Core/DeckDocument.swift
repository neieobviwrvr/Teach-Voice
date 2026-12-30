import Foundation

/// Alle Fragen und Antworten eines Decks als durchgehendes Dokument (Simon,
/// 2026-12-30). Wird bewusst NICHT gespeichert, sondern immer aus den Karten
/// selbst gebaut: So ist es für jede Karte da (Claude, PDF, von Hand,
/// Gastmodus) und kann nie von den Karten abweichen.
enum DeckDocument {
    struct Section: Identifiable, Equatable {
        /// ID des Unterordners.
        let id: UUID
        let title: String
        let cards: [Flashcard]
    }

    /// Ein Abschnitt pro Unterordner, in der Reihenfolge, in der die
    /// Unterordner in `cards` vorkommen. `loaded` ist der aktuelle Stand aus
    /// dem `LibraryStore` und geht vor: Eine Lernrunde kennt nur die Karten
    /// vom Start, das Dokument soll auch Änderungen von danach zeigen.
    static func sections(
        for cards: [Flashcard],
        loaded: [UUID: [Flashcard]] = [:],
        titles: [UUID: String] = [:]
    ) -> [Section] {
        var order: [UUID] = []
        var grouped: [UUID: [Flashcard]] = [:]
        for card in cards {
            if grouped[card.subfolderId] == nil { order.append(card.subfolderId) }
            grouped[card.subfolderId, default: []].append(card)
        }
        return order.compactMap { id in
            let current = loaded[id] ?? grouped[id] ?? []
            guard !current.isEmpty else { return nil }
            return Section(id: id, title: titles[id] ?? "Karten", cards: current)
        }
    }
}
