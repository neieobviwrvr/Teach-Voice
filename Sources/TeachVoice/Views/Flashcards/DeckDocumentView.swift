import SwiftUI

/// Dokument mit allen Fragen und Antworten eines Unterordners oder Ordners
/// (siehe `DeckDocument`), zum Durchlesen und Nachschlagen.
struct DeckDocumentView: View {
    static let label = "Alle Fragen und Antworten"
    static let symbol = "doc.text.fill"

    let title: String
    let cards: [Flashcard]
    /// In einer Lernrunde die gerade gefragte Karte: Das Dokument öffnet dort.
    var currentCardID: UUID? = nil

    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let allSubfolders = library.subfolders.values.flatMap { $0 }
        let titles = Dictionary(allSubfolders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let sections = DeckDocument.sections(for: cards, loaded: library.flashcards, titles: titles)

        return ScrollViewReader { proxy in
            List {
                if let modul = moduleDetails(in: allSubfolders) {
                    Section {
                        moduleHeader(modul)
                    }
                }
                ForEach(sections) { section in
                    Section {
                        ForEach(Array(section.cards.enumerated()), id: \.element.id) { index, card in
                            entry(card, number: index + 1)
                                .id(card.id)
                        }
                    } header: {
                        ListSectionHeader(section.title)
                    }
                }
            }
            .themedScreen()
            .overlay {
                if sections.isEmpty {
                    ContentUnavailableView("Keine Karteikarten", systemImage: "doc.text")
                }
            }
            .task {
                guard let currentCardID else { return }
                // Die Liste muss einmal ausgelegt sein, sonst geht der Sprung
                // ins Leere.
                try? await Task.sleep(nanoseconds: 100_000_000)
                proxy.scrollTo(currentCardID, anchor: .top)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Die Pflichtangaben des Ordners, zu dem die Karten gehören.
    private func moduleDetails(in subfolders: [Subfolder]) -> ModuleDetails? {
        guard let subfolderID = cards.first?.subfolderId,
              let folderID = subfolders.first(where: { $0.id == subfolderID })?.folderId
        else { return nil }
        return library.folders.first { $0.id == folderID }?.details?.modul
    }

    private func moduleHeader(_ modul: ModuleDetails) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(modul.modul)
                .font(.headline)
            Text("\(modul.professor), \(modul.semester.name)")
            Text(modul.hochschule)
        }
        .font(.subheadline)
        .foregroundStyle(Color.secondary)
        .padding(.vertical, 4)
    }

    private func entry(_ card: Flashcard, number: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(card.id == currentCardID ? "Frage \(number), gerade dran" : "Frage \(number)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(card.id == currentCardID ? Theme.accent : Color.secondary)
            Text(flashcardMarkdown: card.question)
                .font(.headline)
            Text(flashcardMarkdown: card.answer)
                .font(.body)
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

/// Das Dokument zum Aufklappen während einer Lernrunde. Als Sheet, damit die
/// Runde darunter bestehen bleibt.
struct DeckDocumentSheet: View {
    let request: StudySessionRequest
    let currentCardID: UUID?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DeckDocumentView(title: request.title, cards: request.allCards, currentCardID: currentCardID)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Schließen") { dismiss() }
                    }
                }
        }
    }
}

/// Knopf oben rechts in beiden Lernmodi.
struct DeckDocumentButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(DeckDocumentView.label, systemImage: "doc.text")
        }
    }
}
