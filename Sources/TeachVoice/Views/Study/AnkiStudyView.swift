import SwiftUI

/// Tipp-Modus im Anki-Stil (Vorbild: Anki/StudyFlash): Frage lesen, Karte
/// antippen, dann mit Nochmal/Schwer/Gut/Einfach bewerten. Kein Mikrofon,
/// keine KI, keine Kosten. Jede Bewertung geht direkt in FSRS -- dieselben
/// Karten und derselbe Lernstand wie im Sprach-Modus. "Nochmal"-Karten kommen
/// in derselben Runde wieder (`StudyQueue`).
struct AnkiStudyView: View {
    let request: StudySessionRequest

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var speech: SpeechService
    @Environment(\.dismiss) private var dismiss

    @State private var queue: StudyQueue
    @State private var showAnswer = false
    @State private var isSaving = false
    @State private var showDocument = false

    init(request: StudySessionRequest) {
        self.request = request
        _queue = State(initialValue: StudyQueue(cards: request.sessionCards))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                PendingReviewsBanner()
                if let card = queue.current {
                    SessionProgressHeader(queue: queue)
                    cardView(card)
                    countersRow
                } else {
                    SessionSummaryView(
                        queue: queue,
                        onRepeatAll: { restartWithAllCards() },
                        onClose: { close() }
                    )
                }
            }
            .padding()
        }
        .themedScreen()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let card = queue.current {
                actionBar(card)
            }
        }
        .navigationTitle(request.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DeckDocumentButton {
                    speech.stop()
                    showDocument = true
                }
            }
        }
        .sheet(isPresented: $showDocument) {
            DeckDocumentSheet(request: request, currentCardID: queue.current?.id)
        }
        .onDisappear { speech.stop() }
    }

    // MARK: - Ansicht

    /// Fest unten im Daumenbereich, damit die Buttons bei langen Antworten
    /// nicht wegscrollen und beim Umdrehen an derselben Stelle bleiben.
    private func actionBar(_ card: Flashcard) -> some View {
        BottomActionBar {
            if showAnswer {
                HStack(spacing: 8) {
                    ForEach(FSRSRating.allCases, id: \.self) { rating in
                        ratingButton(rating, card: card)
                    }
                }
            } else {
                Button("Antwort zeigen") { flip() }
                    .buttonStyle(ActionButtonStyle())
                // Statt "Beenden" (Simons Wunsch): ohne Umdrehen als falsch
                // werten ("Nochmal"), sofort weiter. Beenden geht über den
                // Zurück-Pfeil oben links.
                SkipCardButton { assess(.again) }
                    .disabled(isSaving)
            }
        }
    }

    /// Neu · Nochmal · Wiederholen, wie die farbigen Zähler in Anki/StudyFlash.
    private var countersRow: some View {
        let counts = queue.counts
        return HStack(spacing: 20) {
            counter(counts.neu, label: "Neu", tone: Theme.neutral)
            counter(counts.nochmal, label: "Nochmal", tone: Theme.falsch)
            counter(counts.wiederholen, label: "Wiederholen", tone: Theme.richtig)
        }
        .frame(maxWidth: .infinity)
    }

    private func counter(_ value: Int, label: String, tone: JudgementTone) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .foregroundStyle(Color.secondary)
            Text("\(value)")
                .fontWeight(.bold)
                .monospacedDigit()
                .foregroundStyle(tone.text)
        }
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    private func cardKind(_ card: Flashcard) -> String {
        if queue.currentIsRepetition { return "Nochmal" }
        return card.fsrsStability == nil ? "Neue Karte" : "Wiederholung"
    }

    private func cardView(_ card: Flashcard) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            CardFaceHeader(cardKind(card)) {
                Button {
                    speech.speak(FlashcardMarkdown.plainText(from: showAnswer ? card.answer : card.question))
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.body)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Vorlesen")
            }

            Text(flashcardMarkdown: card.question)
                .font(showAnswer ? Font.headline : Font.title2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if showAnswer {
                CardLine()
                Text(flashcardMarkdown: card.answer)
                    .font(.title3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 24)
                Text("Antippen zeigt die Antwort")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
        }
        .frame(minHeight: 280, alignment: .top)
        .cardSurface()
        .contentShape(Theme.cardShape)
        .onTapGesture {
            if !showAnswer { flip() }
        }
    }

    /// Einer der vier Bewertungs-Buttons, mit dem Abstand, nach dem FSRS die
    /// Karte bei dieser Bewertung wieder zeigt.
    private func ratingButton(_ rating: FSRSRating, card: Flashcard) -> some View {
        Button {
            assess(rating)
        } label: {
            VStack(spacing: 3) {
                Text(rating.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(library.nextReviewLabel(for: card, rating: rating))
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
        }
        .buttonStyle(JudgementButtonStyle(tone: rating.tone))
        .disabled(isSaving)
    }

    // MARK: - Aktionen

    private func flip() {
        withAnimation(.easeOut(duration: 0.2)) { showAnswer = true }
    }

    private func assess(_ rating: FSRSRating) {
        guard let card = queue.current else { return }
        speech.stop()
        HapticFeedback.play(for: GradingResult.Urteil(rating))
        // Erst die Schlange weiterschalten (sofortige Reaktion), dann im
        // Hintergrund speichern. `isSaving` verhindert Doppel-Taps, die
        // sonst die NÄCHSTE Karte gleich mitbewerten würden.
        isSaving = true
        // Gleicher Zeitpunkt und Prüfungstermin für Runde und Speichern, damit
        // beide exakt denselben FSRS-Zustand berechnen.
        let now = Date()
        queue.record(rating, now: now, examDate: library.examDate(for: card))
        showAnswer = false
        Task {
            await library.recordSpacedRepetitionOutcome(for: card, rating: rating, mode: .tippen, now: now)
            isSaving = false
        }
    }

    private func restartWithAllCards() {
        // "Alle Karten nochmal üben": alle am Stück, mit aktuellem FSRS-Stand.
        let fresh = request.allCards.compactMap { library.currentVersion(of: $0) }
        queue = StudyQueue(cards: fresh)
        showAnswer = false
    }

    private func close() {
        speech.stop()
        dismiss()
    }
}
