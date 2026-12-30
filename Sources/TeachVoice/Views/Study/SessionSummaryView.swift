import SwiftUI

/// Gemeinsamer End-Screen für beide Lernmodi: wie viele Karten auf Anhieb
/// richtig/teilweise/falsch waren (als Balken), wie oft wiederholt wurde,
/// aufklappbare Liste aller Antworten, und "Alle Karten nochmal üben".
struct SessionSummaryView: View {
    let queue: StudyQueue
    let onRepeatAll: () -> Void
    let onClose: () -> Void

    @State private var showDetails = false

    private var total: Int { queue.firstAttempts.count }

    private var summaryText: String {
        guard total > 0 else { return "Heute war nichts zu lernen." }
        var text = "\(queue.count(of: .richtig)) von \(total) Karten auf Anhieb richtig"
        if queue.repetitions > 0 {
            text += ", dazu \(queue.repetitions) Wiederholung\(queue.repetitions == 1 ? "" : "en"), bis alles saß"
        }
        return text + "."
    }

    var body: some View {
        VStack(spacing: 12) {
            resultCard
            if total > 0 {
                detailsCard
            }
            VStack(spacing: 10) {
                Button("Fertig") { onClose() }
                    .buttonStyle(ActionButtonStyle())
                Button("Alle Karten nochmal üben") { onRepeatAll() }
                    .buttonStyle(ActionButtonStyle(kind: .secondary))
            }
            .padding(.top, 12)
        }
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(total > 0 ? "Stapel geschafft" : "Nichts zu tun")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text(summaryText)
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
                .padding(.top, 4)
            if total > 0 {
                ResultBar(queue: queue, order: Self.order)
                    .padding(.top, 22)
                legend
                    .padding(.top, 14)
            }
        }
        .cardSurface(padding: 22)
    }

    private static let order: [GradingResult.Urteil] = [.richtig, .teilweise, .falsch]

    private var legend: some View {
        HStack(spacing: 0) {
            ForEach(Self.order, id: \.self) { urteil in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(queue.count(of: urteil))")
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(urteil.tone.text)
                    Text(urteil.label)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var detailsCard: some View {
        DisclosureGroup(isExpanded: $showDetails) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(queue.firstAttempts) { attempt in
                    attemptRow(attempt)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
        } label: {
            Text("Alle Antworten ansehen")
                .font(.body.weight(.medium))
                .foregroundStyle(Color.primary)
        }
        .cardSurface(padding: 18)
    }

    private func attemptRow(_ attempt: StudyQueue.Attempt) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: attempt.urteil.symbol)
                .foregroundStyle(attempt.urteil.tone.text)
            VStack(alignment: .leading, spacing: 2) {
                Text(FlashcardMarkdown.plainText(from: attempt.card.question))
                    .font(.subheadline)
                    .lineLimit(2)
                Text(detailText(for: attempt))
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func detailText(for attempt: StudyQueue.Attempt) -> String {
        guard let percent = attempt.percent else { return attempt.urteil.label }
        return "\(attempt.urteil.label) – \(Int(percent.rounded())) % der Kernthemen"
    }
}

/// Richtig / teilweise / falsch als ein Balken, Längen = Anteil der Karten.
private struct ResultBar: View {
    let queue: StudyQueue
    let order: [GradingResult.Urteil]

    private static let spacing: CGFloat = 3

    var body: some View {
        let visible = order.filter { queue.count(of: $0) > 0 }
        let total = CGFloat(max(1, queue.firstAttempts.count))
        GeometryReader { geometry in
            let gaps = CGFloat(max(0, visible.count - 1)) * Self.spacing
            let usable = max(0, geometry.size.width - gaps)
            HStack(spacing: Self.spacing) {
                ForEach(visible, id: \.self) { urteil in
                    Rectangle()
                        .fill(urteil.tone.fill)
                        .frame(width: usable * CGFloat(queue.count(of: urteil)) / total)
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}
