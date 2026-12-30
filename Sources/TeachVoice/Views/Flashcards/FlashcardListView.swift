import SwiftUI

struct FlashcardListView: View {
    let subfolder: Subfolder

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAddCard = false
    @State private var editingCard: Flashcard?
    @State private var studyScope: StudyScope?
    @State private var studyRequest: StudySessionRequest?

    private var cards: [Flashcard] { library.flashcards(in: subfolder) }

    var body: some View {
        List {
            if !cards.isEmpty {
                Section {
                    summaryCard
                        .plainListRow()
                }
                Section {
                    NavigationLink {
                        DeckDocumentView(title: subfolder.name, cards: cards)
                    } label: {
                        IconRowLabel(DeckDocumentView.label, symbol: DeckDocumentView.symbol)
                    }
                    NavigationLink {
                        StatisticsView(scope: .subfolder(subfolder))
                    } label: {
                        IconRowLabel("Statistik", symbol: "chart.bar.fill")
                    }
                }
            }

            Section {
                ForEach(cards) { card in
                    Button {
                        editingCard = card
                    } label: {
                        cardRow(card)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await library.deleteFlashcard(card) }
                        } label: {
                            Label("Löschen", systemImage: "trash")
                        }
                        Button {
                            editingCard = card
                        } label: {
                            Label("Bearbeiten", systemImage: "pencil")
                        }
                        .tint(Theme.accentFill)
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        let card = cards[index]
                        Task { await library.deleteFlashcard(card) }
                    }
                }
            } header: {
                if !cards.isEmpty { ListSectionHeader("Karten") }
            } footer: {
                if !cards.isEmpty {
                    Text("Tippe auf eine Karte, um Frage oder Antwort zu ändern.")
                }
            }
        }
        .themedScreen()
        .navigationTitle(subfolder.name)
        .navigationDestination(item: $studyRequest) { request in
            StudySessionView(request: request)
        }
        .studyModeDialog(scope: $studyScope) { request in
            studyRequest = request
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddCard = true
                } label: {
                    Label("Karteikarte hinzufügen", systemImage: "plus")
                }
            }
        }
        .overlay {
            if cards.isEmpty {
                ContentUnavailableView(
                    "Noch keine Karteikarten",
                    systemImage: "rectangle.on.rectangle",
                    description: Text("Tippe auf das Plus-Symbol, um Frage und Antwort einzugeben.")
                )
            }
        }
        .task { await library.loadFlashcards(for: subfolder) }
        .refreshable { await library.loadFlashcards(for: subfolder) }
        // Karten, die Claude über den KI-Konnektor angelegt hat, sofort
        // zeigen, wenn man in die App zurückwechselt. Nicht während einer
        // laufenden Lernsession, die ihre Karten beim Start mitbekommt.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, studyRequest == nil else { return }
            Task { await library.loadFlashcards(for: subfolder) }
        }
        .sheet(isPresented: $showAddCard) {
            AddFlashcardSheet { question, answer in
                await library.addFlashcard(question: question, answer: answer, to: subfolder)
            }
        }
        .sheet(item: $editingCard) { card in
            AddFlashcardSheet(editing: card) { question, answer in
                await library.updateFlashcard(card, question: question, answer: answer)
            }
        }
    }

    /// Stand dieses Unterordners und der Start der Lernrunde.
    private var summaryCard: some View {
        let status = DeckStatus(cards: cards)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if status.heute > 0 {
                    DueChip(count: status.heute)
                    Text("heute dran")
                } else {
                    Label("Für heute fertig", systemImage: "checkmark")
                        .foregroundStyle(Theme.richtig.text)
                }
                Spacer(minLength: 0)
            }
            .font(.headline)
            VStack(alignment: .leading, spacing: 7) {
                ProgressView(value: status.learnedFraction)
                    .tint(Theme.accent)
                    .accessibilityHidden(true)
                Text("\(status.gelernt) von \(status.total) Karten gelernt")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
            Button("Lernen") {
                studyScope = StudyScope(title: subfolder.name, cards: cards)
            }
            .buttonStyle(ActionButtonStyle())
        }
        .cardSurface()
    }

    private func cardRow(_ card: Flashcard) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(flashcardMarkdown: card.question)
                .font(.body)
            Text(flashcardMarkdown: card.answer)
                .font(.footnote)
                .foregroundStyle(Color.secondary)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
