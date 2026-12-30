import Charts
import SwiftUI

/// Statistik für einen Ordner oder Unterordner: Fortschritt, wie viel du
/// gerade weißt (FSRS-Abrufwahrscheinlichkeit), Prüfungsprognose und
/// Lernverlauf (aus `review_logs`).
struct StatisticsView: View {
    enum Scope {
        case folder(Folder)
        case subfolder(Subfolder)
    }

    let scope: Scope

    @EnvironmentObject private var library: LibraryStore
    @State private var logs: [ReviewLog] = []
    @State private var isLoading = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 54

    private var title: String {
        switch scope {
        case .folder(let folder): return folder.name
        case .subfolder(let subfolder): return subfolder.name
        }
    }

    private var cards: [Flashcard] {
        switch scope {
        case .folder(let folder): return library.allFlashcards(in: folder)
        case .subfolder(let subfolder): return library.flashcards(in: subfolder)
        }
    }

    private var examDate: Date? {
        switch scope {
        case .folder(let folder): return library.folders.first { $0.id == folder.id }?.examAt
        case .subfolder(let subfolder): return library.examDate(forSubfolderId: subfolder.id)
        }
    }

    var body: some View {
        let stats = LearningStats.compute(cards: cards, examDate: examDate)
        let cardIDs = Set(cards.map(\.id))
        let history = LearningHistory.compute(logs: logs.filter { cardIDs.contains($0.flashcardId) })

        return List {
            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Wird geladen…")
                        .foregroundStyle(Color.secondary)
                }
                .listRowBackground(Color.clear)
            }

            knowledgeSection(stats)
            dueSection(stats)
            examSection(stats)
            historySection(history)

            if case .folder(let folder) = scope, library.subfolders(in: folder).count > 1 {
                subfolderSection(folder)
            }
        }
        .themedScreen()
        .navigationTitle("Statistik")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    // MARK: - Abschnitte

    private func knowledgeSection(_ stats: LearningStats) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.headline)
                Text("Du weißt gerade etwa")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                    .padding(.top, 2)
                Text(Self.percent(stats.knownNow))
                    .font(Font.system(size: numberSize, weight: .heavy).width(.expanded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.top, 4)
                if let learnedOnly = stats.knownNowLearned, stats.learned < stats.total {
                    Text("Von den \(stats.learned) gelernten Karten sind es \(Self.percent(learnedOnly)). Neue und zuletzt falsch beantwortete Karten zählen als 0 %.")
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                }
                learnedBar(stats)
                    .padding(.top, 20)
            }
            .cardSurface()
            .plainListRow()
        } footer: {
            Text("Als gelernt zählt eine Karte, wenn du sie zuletzt gewusst hast. FSRS schätzt für jede gelernte Karte, wie wahrscheinlich du sie genau jetzt noch weißt – je länger die letzte Wiederholung her ist und je weniger stabil die Karte sitzt, desto niedriger.")
        }
    }

    private func learnedBar(_ stats: LearningStats) -> some View {
        let fraction = stats.total == 0 ? 0 : Double(stats.learned) / Double(stats.total)
        let forgotten = stats.forgotten == 0 ? "" : ", \(stats.forgotten) zuletzt falsch"
        let new = stats.new == 0 ? "" : ", \(stats.new) noch neu"
        return VStack(alignment: .leading, spacing: 7) {
            ProgressView(value: fraction)
                .tint(Theme.accent)
                .accessibilityHidden(true)
            Text("\(stats.learned) von \(stats.total) Karten gelernt\(forgotten)\(new)")
                .font(.footnote)
                .foregroundStyle(Color.secondary)
        }
    }

    @ViewBuilder
    private func examSection(_ stats: LearningStats) -> some View {
        if let exam = stats.exam {
            Section {
                LabeledContent("Wenn du nach Plan lernst") {
                    Text(Self.percent(exam.withPlan))
                        .font(.title3.bold().monospacedDigit())
                        .foregroundStyle(Color.primary)
                }
                LabeledContent("Ohne weiteres Lernen") {
                    Text(Self.percent(exam.withoutReview))
                        .font(.title3.bold().monospacedDigit())
                }
                LabeledContent("Termin", value: "\(exam.examDate.formatted(date: .abbreviated, time: .omitted)), noch \(exam.daysLeft) Tag\(exam.daysLeft == 1 ? "" : "e")")
            } header: {
                ListSectionHeader("So viel weißt du in der Prüfung")
            } footer: {
                Text("Annahme für „nach Plan“: Du wiederholst jede Karte, sobald sie fällig ist, und weißt sie dann (Bewertung „Gut“). Neue Karten lernst du ab heute. Die echte Zahl hängt davon ab, wie gut du die Karten tatsächlich weißt.")
            }
        } else if examDate == nil {
            Section {
                Text("Leg in der Ordner-Ansicht einen Prüfungstermin fest, dann siehst du hier, wie viel du am Prüfungstag voraussichtlich weißt.")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
            } header: {
                ListSectionHeader("Prüfung")
            }
        }
    }

    private func dueSection(_ stats: LearningStats) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return Section {
            layout {
                statTile("\(stats.dueToday)", label: "heute fällig", isMarked: stats.dueToday > 0)
                statTile("\(stats.dueNext7Days)", label: "in 7 Tagen")
                statTile("\(stats.new)", label: "noch neu")
            }
            .fixedSize(horizontal: false, vertical: true)
            .plainListRow()
        }
    }

    private func statTile(_ value: String, label: String, isMarked: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(isMarked ? Theme.onMarker : Color.primary)
                .padding(.horizontal, isMarked ? 8 : 0)
                .background {
                    if isMarked { MarkerStroke().fill(Theme.marker) }
                }
            Text(label)
                .font(.footnote)
                .foregroundStyle(Color.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func historySection(_ history: LearningHistory) -> some View {
        Section {
            LabeledContent("Serie", value: "\(history.streak) Tag\(history.streak == 1 ? "" : "e") am Stück")
            LabeledContent("Lerntage (\(history.windowDays) Tage)", value: "\(history.activeDays)")
            LabeledContent("Heute bewertet", value: "\(history.reviewsToday) Karten")

            Chart(history.perDay) { day in
                BarMark(
                    x: .value("Tag", day.date, unit: .day),
                    y: .value("Bewertungen", day.reviews)
                )
                .foregroundStyle(Theme.accent)
                .cornerRadius(4)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
                }
            }
            .frame(height: 140)
            .padding(.vertical, 4)
        } header: {
            ListSectionHeader("Lernverlauf")
        } footer: {
            Text("Bewertungen pro Tag in den letzten 14 Tagen. Ein Lerntag beginnt um 4 Uhr. Der Verlauf wird ab diesem Update aufgezeichnet.")
        }
    }

    private func subfolderSection(_ folder: Folder) -> some View {
        Section {
            ForEach(library.subfolders(in: folder)) { subfolder in
                subfolderRow(subfolder)
            }
        } header: {
            ListSectionHeader("Unterordner")
        }
    }

    private func subfolderRow(_ subfolder: Subfolder) -> some View {
        let subStats = LearningStats.compute(cards: library.flashcards(in: subfolder), examDate: nil)
        let fraction = subStats.total == 0 ? 0 : Double(subStats.learned) / Double(subStats.total)
        return NavigationLink {
            StatisticsView(scope: .subfolder(subfolder))
        } label: {
            HStack(spacing: 12) {
                LearnedRing(fraction: fraction)
                VStack(alignment: .leading, spacing: 2) {
                    Text(subfolder.name)
                        .font(.body.weight(.medium))
                    Text("\(subStats.learned) von \(subStats.total) gelernt, weißt du zu \(Self.percent(subStats.knownNow))")
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                }
            }
        }
    }

    // MARK: - Laden

    private func load() async {
        isLoading = true
        switch scope {
        case .folder(let folder):
            await library.loadAllFlashcards(for: folder, force: true)
        case .subfolder(let subfolder):
            await library.loadFlashcards(for: subfolder)
        }
        let since = Calendar.current.date(byAdding: .day, value: -40, to: Date()) ?? Date()
        logs = await library.reviewLogs(since: since)
        isLoading = false
    }

    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded())) %"
    }
}
