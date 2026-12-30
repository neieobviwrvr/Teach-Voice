import SwiftUI

/// Der Kartenstapel oben auf dem Startscreen -- ersetzt den früheren runden
/// "Lernen"-Button samt Mindmap (Simon, 2026-12-30).
///
/// Zeigt für den gewählten Ordner, wie viele Karten heute dran sind, und
/// startet die Runde direkt mit "Sprechen" oder "Tippen". Unter der Karte
/// schauen umso mehr Karten hervor, je mehr heute dran ist
/// (`DeckStatus.stackDepth`).
struct DeckHeroCard: View {
    enum Phase: Equatable {
        case loading
        case failed
        case loaded(DeckStatus)
    }

    let phase: Phase
    let examAt: Date?
    /// Dieser Modus wird gerade vorbereitet (Karten werden frisch geladen).
    let startingMode: StudyMode?
    let isDisabled: Bool
    let onStart: (StudyMode) -> Void
    /// Öffnet die Auswahl (alle Karten statt nur die von heute).
    let onAdjust: () -> Void
    let onRetry: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 60
    @State private var isMarked = false

    private var stackDepth: Int {
        guard case .loaded(let status) = phase else { return 0 }
        return status.stackDepth
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            phaseContent
        }
        .cardSurface()
        .background { CardStackEdges(depth: stackDepth) }
        .padding(.bottom, CGFloat(stackDepth) * CardStackEdges.step)
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch phase {
        case .loading:
            loadingContent
        case .failed:
            failedContent
        case .loaded(let status):
            if status.total == 0 {
                emptyContent
            } else if status.heute == 0 {
                doneContent(status)
            } else {
                dueContent(status)
            }
        }
    }

    // MARK: - Karten sind dran

    private func dueContent(_ status: DeckStatus) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Für heute")
            dueNumber(status.heute)
                .padding(.top, 12)
            Text(status.breakdown)
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
                .padding(.top, 6)
            learnedProgress(status)
                .padding(.top, 18)
            startButtons
                .padding(.top, 18)
            Button("Runde anpassen", action: onAdjust)
                .buttonStyle(ActionButtonStyle(kind: .quiet))
                .disabled(isDisabled)
                .padding(.top, 4)
                .padding(.bottom, -8)
        }
    }

    private func header(_ title: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 12)
            if let exam = ExamCountdown.label(for: examAt) {
                Text(exam)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    private func dueNumber(_ count: Int) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 10) {
            Text("\(count)")
                .font(Font.system(size: numberSize, weight: .heavy).width(.expanded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(Theme.onMarker)
                .padding(.horizontal, 12)
                .background { markerStroke }
            Text(count == 1 ? "Karte" : "Karten")
                .font(.title2.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
        .onAppear {
            guard !isMarked else { return }
            withAnimation(reduceMotion ? nil : Animation.easeOut(duration: 0.4).delay(0.15)) {
                isMarked = true
            }
        }
    }

    /// Die Zahl wird beim ersten Erscheinen von links nach rechts markiert.
    /// Die blasse Fläche darunter hält die (immer dunkle) Zahl auch im
    /// Dunkelmodus vom ersten Moment an lesbar.
    private var markerStroke: some View {
        ZStack {
            MarkerStroke()
                .fill(Theme.marker.opacity(0.55))
            MarkerStroke()
                .fill(Theme.marker)
                .scaleEffect(x: isMarked ? 1 : 0.02, anchor: .leading)
        }
        .padding(.vertical, 7)
    }

    private func learnedProgress(_ status: DeckStatus) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ProgressView(value: status.learnedFraction)
                .tint(Theme.accent)
                .accessibilityHidden(true)
            Text("\(status.gelernt) von \(status.total) Karten gelernt")
                .font(.footnote)
                .foregroundStyle(Color.secondary)
        }
    }

    private var startButtons: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            startButton(.sprechen, kind: .primary)
            startButton(.tippen, kind: .secondary)
        }
    }

    private func startButton(_ mode: StudyMode, kind: ActionKind) -> some View {
        Button {
            onStart(mode)
        } label: {
            HStack(spacing: 8) {
                if startingMode == mode {
                    ProgressView()
                        .tint(kind == .primary ? Color.white : Theme.accent)
                } else {
                    Image(systemName: mode.symbol)
                }
                Text(mode.title)
            }
        }
        .buttonStyle(ActionButtonStyle(kind: kind))
        .disabled(isDisabled)
    }

    // MARK: - Andere Zustände

    private func doneContent(_ status: DeckStatus) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Für heute")
            Text("Alles geschafft")
                .font(.title.bold())
                .padding(.top, 12)
            if let nextDue = status.nextDueText() {
                Text(nextDue)
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                    .padding(.top, 4)
            }
            learnedProgress(status)
                .padding(.top, 18)
            Button("Trotzdem üben", action: onAdjust)
                .buttonStyle(ActionButtonStyle(kind: .secondary))
                .disabled(isDisabled)
                .padding(.top, 18)
        }
    }

    private var emptyContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Noch keine Karten")
                .font(.title2.bold())
            Text("Öffne unten den Ordner, um Karten anzulegen, oder lass sie dir von Claude erstellen.")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
        }
    }

    private var loadingContent: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Karten werden geladen…")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    private var failedContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Karten nicht geladen")
                .font(.title2.bold())
            Text("Prüfe deine Internetverbindung und versuch es noch einmal.")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
            Button("Erneut laden", action: onRetry)
                .buttonStyle(ActionButtonStyle(kind: .secondary))
                .padding(.top, 12)
        }
    }
}

/// Die Kanten der Karten unter der obersten Karte.
private struct CardStackEdges: View {
    static let step: CGFloat = 10

    let depth: Int

    var body: some View {
        ZStack {
            // Unterste Karte zuerst, damit die oberen sie überdecken.
            ForEach(Array((0..<Theme.stackEdges.count).reversed()), id: \.self) { index in
                if index < depth {
                    Theme.cardShape
                        .fill(Theme.stackEdges[index])
                        .padding(.horizontal, CGFloat(index + 1) * 13)
                        .offset(y: CGFloat(index + 1) * Self.step)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
