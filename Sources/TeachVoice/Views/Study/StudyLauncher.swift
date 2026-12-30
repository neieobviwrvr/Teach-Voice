import SwiftUI

/// Die zwei Lernmodi der App (Simons MVP-Entscheidung):
/// - `sprechen`: Frage wird vorgelesen, man antwortet laut, die KI prüft die
///   Kernthemen nach der Zielnote, danach bewertet man sich selbst
///   (`VoiceStudyView`).
/// - `tippen`: Anki-Stil ohne Mikrofon und ohne KI – Frage lesen, "Antwort
///   zeigen", selbst bewerten (`AnkiStudyView`).
enum StudyMode: String, Hashable, Codable {
    case sprechen
    case tippen

    /// Wert für `review_logs.mode`.
    var logValue: String {
        switch self {
        case .sprechen: return "sprechen"
        case .tippen: return "tippen"
        }
    }

    /// Name und Symbol auf Buttons.
    var title: String {
        switch self {
        case .sprechen: return "Sprechen"
        case .tippen: return "Tippen"
        }
    }

    var symbol: String {
        switch self {
        case .sprechen: return "waveform"
        case .tippen: return "rectangle.on.rectangle.angled"
        }
    }
}

/// Was abgefragt werden soll, bevor der Modus gewählt ist: ein Unterordner
/// oder ein ganzer Ordner (alle Unterordner zusammen).
struct StudyScope: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let cards: [Flashcard]
}

/// Eine gestartete Lern-Session – Navigationsziel für beide Modi.
struct StudySessionRequest: Identifiable, Hashable {
    let id = UUID()
    let title: String
    /// Alle Karten des gewählten Bereichs.
    let allCards: [Flashcard]
    let mode: StudyMode
    /// `true` = Spaced Repetition: nur fällige und neue Karten, am längsten
    /// überfällige zuerst. `false` = alle Karten am Stück in der normalen
    /// Reihenfolge. In beiden Fällen fließt jede Bewertung in FSRS ein (FSRS
    /// rechnet vorgezogene Wiederholungen korrekt mit ein).
    let nurFaellige: Bool

    /// Die Karten, mit denen die Runde startet.
    var sessionCards: [Flashcard] {
        nurFaellige ? SpacedRepetition.sessionCards(allCards) : allCards
    }
}

/// Zielansicht für eine `StudySessionRequest`, je nach Modus.
struct StudySessionView: View {
    let request: StudySessionRequest

    var body: some View {
        Group {
            switch request.mode {
            case .sprechen:
                VoiceStudyView(request: request)
            case .tippen:
                AnkiStudyView(request: request)
            }
        }
        // Kein Tab-Wechsel mitten in der Abfrage (Tab-Leiste, MainTabView).
        .toolbar(.hidden, for: .tabBar)
    }
}

extension View {
    /// Fragt für einen gewählten Bereich (`scope`) den Lernmodus ab und
    /// meldet die fertige Session über `onStart`. Zeigt dabei, wie viele
    /// Karten heute dran sind. Ist nichts dran, werden alle Karten geübt.
    func studyModeDialog(
        scope: Binding<StudyScope?>,
        onStart: @escaping (StudySessionRequest) -> Void
    ) -> some View {
        modifier(StudyModeDialog(scope: scope, onStart: onStart))
    }
}

private struct StudyModeDialog: ViewModifier {
    @Binding var scope: StudyScope?
    let onStart: (StudySessionRequest) -> Void

    /// Erst merken, dann nach dem Schließen starten: ein Push, während das
    /// Sheet noch offen ist, geht sonst verloren.
    @State private var pendingRequest: StudySessionRequest?

    func body(content: Content) -> some View {
        content.sheet(item: $scope, onDismiss: startPendingRequest) { selected in
            StudySheet(scope: selected) { request in
                pendingRequest = request
                scope = nil
            }
        }
    }

    private func startPendingRequest() {
        guard let request = pendingRequest else { return }
        pendingRequest = nil
        onStart(request)
    }
}

/// "Wie willst du lernen?": Umfang wählen (für heute / alle), dann Sprechen
/// oder Tippen antippen -- das startet die Runde sofort.
private struct StudySheet: View {
    let scope: StudyScope
    let onSelect: (StudySessionRequest) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var nurFaellige: Bool
    private let heute: Int

    init(scope: StudyScope, onSelect: @escaping (StudySessionRequest) -> Void) {
        self.scope = scope
        self.onSelect = onSelect
        let heute = SpacedRepetition.sessionCards(scope.cards).count
        self.heute = heute
        _nurFaellige = State(initialValue: heute > 0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                titleBlock
                if heute > 0 {
                    scopePicker
                }
                tiles
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Theme.background)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(scope.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(summary)
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
        }
    }

    private var summary: String {
        let total = scope.cards.count
        if heute == 0 {
            return total == 1
                ? "Heute ist nichts mehr dran. Du kannst die Karte trotzdem üben."
                : "Heute ist nichts mehr dran. Du kannst trotzdem alle \(total) Karten üben."
        }
        return nurFaellige
            ? "Fällige Wiederholungen und neue Karten."
            : "Alle Karten der Reihe nach, auch die noch nicht fälligen."
    }

    private var scopePicker: some View {
        Picker("Umfang", selection: $nurFaellige) {
            Text("Für heute (\(heute))").tag(true)
            Text("Alle (\(scope.cards.count))").tag(false)
        }
        .pickerStyle(.segmented)
    }

    private var tiles: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            tile(.sprechen, detail: "Laut antworten, die KI prüft mit Zielnote \(Zielnote.gespeichert.anzeige).")
            tile(.tippen, detail: "Karte umdrehen und dich selbst bewerten.")
        }
        // Beide Kacheln gleich hoch, egal welcher Text länger ist.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ mode: StudyMode, detail: String) -> some View {
        let isPrimary = mode == .sprechen
        return Button {
            onSelect(StudySessionRequest(
                title: scope.title, allCards: scope.cards, mode: mode, nurFaellige: nurFaellige
            ))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: mode.symbol)
                    .font(.title2.weight(.semibold))
                    .frame(height: 34)
                    .padding(.bottom, 10)
                Text(mode.title)
                    .font(.headline)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(isPrimary ? Color.white.opacity(0.88) : Color.secondary)
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(isPrimary ? Color.white : Color.primary)
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isPrimary ? Theme.accentFill : Theme.card, in: Theme.cardShape)
            .contentShape(Theme.cardShape)
        }
        .buttonStyle(TileButtonStyle())
    }
}
