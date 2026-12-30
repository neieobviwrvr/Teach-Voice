import SwiftUI

struct SubfolderListView: View {
    let folder: Folder

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var showAddSubfolder = false
    @State private var newSubfolderName = ""
    @State private var renamingSubfolder: Subfolder?
    @State private var renameText = ""
    @State private var showPDFImport = false
    @State private var studyScope: StudyScope?
    @State private var studyRequest: StudySessionRequest?
    @State private var isPreparingStudy = false
    @State private var showDetails = false

    /// Aktueller Stand des Ordners aus dem Store (z.B. mit gerade geändertem
    /// Prüfungstermin) -- `folder` ist nur der Stand beim Öffnen.
    private var currentFolder: Folder {
        library.folders.first { $0.id == folder.id } ?? folder
    }

    var body: some View {
        List {
            // Fehlen die Angaben noch, stehen sie oben, sonst ganz unten.
            if currentFolder.details == nil { detailsSection }
            actionsSection
            subfolderSection
            documentSection
            planningSection
            if currentFolder.details != nil { detailsSection }
        }
        .themedScreen()
        .navigationDestination(for: Subfolder.self) { subfolder in
            FlashcardListView(subfolder: subfolder)
        }
        .navigationDestination(item: $studyRequest) { request in
            StudySessionView(request: request)
        }
        .studyModeDialog(scope: $studyScope) { request in
            studyRequest = request
        }
        .navigationTitle(folder.name)
        // Lädt auch die Karten aller Unterordner, damit die Kartenzahlen
        // stimmen und "Ganzen Ordner lernen" alles kennt.
        .task { await library.loadAllFlashcards(for: folder, force: true) }
        .refreshable { await library.loadAllFlashcards(for: folder, force: true) }
        // Was Claude über den KI-Konnektor angelegt hat, sofort zeigen, wenn
        // man in die App zurückwechselt. Nicht während einer Lern-Session.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, studyRequest == nil else { return }
            Task { await library.loadAllFlashcards(for: folder, force: true) }
        }
        .alert("Neuer Unterordner", isPresented: $showAddSubfolder) {
            TextField("Name", text: $newSubfolderName)
            Button("Abbrechen", role: .cancel) { newSubfolderName = "" }
            Button("Erstellen") {
                let name = newSubfolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task { await library.addSubfolder(name: name, to: folder) }
                newSubfolderName = ""
            }
        }
        .alert("Unterordner umbenennen", isPresented: Binding(
            get: { renamingSubfolder != nil },
            set: { if !$0 { renamingSubfolder = nil } }
        )) {
            TextField("Name", text: $renameText)
            Button("Abbrechen", role: .cancel) { renamingSubfolder = nil }
            Button("Speichern") {
                if let subfolder = renamingSubfolder {
                    let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty {
                        Task { await library.renameSubfolder(subfolder, to: name) }
                    }
                }
                renamingSubfolder = nil
            }
        }
        .sheet(isPresented: $showPDFImport) {
            PDFImportView(folder: folder)
        }
        .sheet(isPresented: $showDetails) {
            FolderDetailsSheet(folder: currentFolder, hochschulVorschlag: letzteHochschule)
        }
    }

    // MARK: - Abschnitte

    private var subfolders: [Subfolder] { library.subfolders(in: folder) }

    private var actionsSection: some View {
        Section {
            VStack(spacing: 10) {
                if subfolders.count > 1 {
                    Button {
                        Task { await startWholeFolder() }
                    } label: {
                        HStack(spacing: 10) {
                            if isPreparingStudy { ProgressView().tint(.white) }
                            Text("Ganzen Ordner lernen")
                        }
                    }
                    .buttonStyle(ActionButtonStyle())
                    .disabled(isPreparingStudy)
                }
                addMenu
            }
            .plainListRow()
        }
    }

    /// Bewusst mittig über der Liste statt oben rechts im Toolbar (Simons
    /// Entscheidung) – der Haupt-Einstiegspunkt für neue Unterordner, sowohl
    /// manuell als auch per PDF-Import (der einen KOMPLETTEN neuen Unterordner
    /// samt Karten erstellt).
    private var addMenu: some View {
        Menu {
            Button {
                showAddSubfolder = true
            } label: {
                Label("Manuell erstellen", systemImage: "folder.badge.plus")
            }
            Button {
                showPDFImport = true
            } label: {
                Label("Aus PDF erstellen", systemImage: "doc.text.magnifyingglass")
            }
        } label: {
            Label("Unterordner hinzufügen", systemImage: "plus")
                .actionSurface(subfolders.isEmpty ? .primary : .secondary)
        }
    }

    @ViewBuilder
    private var subfolderSection: some View {
        if subfolders.isEmpty {
            // Als Zeile INNERHALB der Liste statt als `.overlay`: ein Overlay
            // würde den Button darüber verdecken.
            Section {
                ContentUnavailableView(
                    "Noch keine Unterordner",
                    systemImage: "folder",
                    description: Text("Leg einen für jedes Kapitel oder Thema an, von Hand oder aus einer PDF.")
                )
                .listRowBackground(Color.clear)
            }
        } else {
            Section {
                ForEach(subfolders) { subfolder in
                    subfolderRow(subfolder)
                }
            } header: {
                ListSectionHeader("Unterordner")
            }
        }
    }

    /// Alle Karten des Ordners zum Nachlesen, nach Unterordnern gegliedert.
    @ViewBuilder
    private var documentSection: some View {
        let cards = library.allFlashcards(in: folder)
        if !cards.isEmpty {
            Section {
                NavigationLink {
                    DeckDocumentView(title: folder.name, cards: cards)
                } label: {
                    IconRowLabel(DeckDocumentView.label, symbol: DeckDocumentView.symbol)
                }
            }
        }
    }

    private func subfolderRow(_ subfolder: Subfolder) -> some View {
        NavigationLink(value: subfolder) {
            DeckRow(
                title: subfolder.name,
                status: library.flashcards[subfolder.id].map { DeckStatus(cards: $0) }
            )
        }
        .contextMenu {
            Button {
                startRenaming(subfolder)
            } label: {
                Label("Umbenennen", systemImage: "pencil")
            }
            Button(role: .destructive) {
                Task { await library.deleteSubfolder(subfolder) }
            } label: {
                Label("Löschen", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                Task { await library.deleteSubfolder(subfolder) }
            } label: {
                Label("Löschen", systemImage: "trash")
            }
            Button {
                startRenaming(subfolder)
            } label: {
                Label("Umbenennen", systemImage: "pencil")
            }
            .tint(Theme.accentFill)
        }
    }

    private func startRenaming(_ subfolder: Subfolder) {
        renameText = subfolder.name
        renamingSubfolder = subfolder
    }

    // MARK: - Angaben zum Modul

    private var letzteHochschule: String? {
        library.folders.last { $0.hochschule != nil }?.hochschule
    }

    private var detailsSection: some View {
        Section {
            detailRows
            Button(currentFolder.details == nil ? "Angaben ergänzen" : "Angaben ändern") {
                showDetails = true
            }
            .foregroundStyle(Theme.accent)
        } header: {
            ListSectionHeader("Modul")
        } footer: {
            if currentFolder.details == nil {
                Text("Über den KI-Konnektor lassen sich in diesem Ordner erst danach neue Karten anlegen.")
            }
        }
    }

    @ViewBuilder
    private var detailRows: some View {
        if let modul = currentFolder.details?.modul {
            LabeledContent("Modul", value: modul.modul)
            LabeledContent("Hochschule", value: modul.hochschule)
            LabeledContent("Professor", value: modul.professor)
            LabeledContent("Semester", value: modul.semester.name)
        } else if currentFolder.details == .keinUniModul {
            Text("Gehört zu keinem Uni-Modul.")
                .foregroundStyle(Color.secondary)
        } else {
            Text("Hochschule, Modul, Professor und Semester fehlen noch.")
        }
    }

    // MARK: - Statistik und Prüfungstermin

    /// Optionaler Prüfungstermin für diesen Ordner. FSRS zieht Wiederholungen,
    /// die erst danach fällig wären, vor (siehe `FSRSScheduler`).
    private var planningSection: some View {
        Section {
            if !subfolders.isEmpty {
                NavigationLink {
                    StatisticsView(scope: .folder(currentFolder))
                } label: {
                    IconRowLabel("Statistik", symbol: "chart.bar.fill")
                }
            }

            Toggle(isOn: Binding(
                get: { currentFolder.examAt != nil },
                set: { enabled in
                    let date = enabled ? Self.normalizedExamDate(Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()) : nil
                    Task { await library.setExamDate(date, for: currentFolder) }
                }
            )) {
                IconRowLabel("Prüfungstermin", symbol: "calendar")
            }
            .tint(Theme.accentFill)

            if let examAt = currentFolder.examAt {
                DatePicker(
                    "Datum",
                    selection: Binding(
                        get: { examAt },
                        set: { newDate in
                            Task { await library.setExamDate(Self.normalizedExamDate(newDate), for: currentFolder) }
                        }
                    ),
                    in: Calendar.current.startOfDay(for: Date())...,
                    displayedComponents: .date
                )
            }
        } header: {
            ListSectionHeader("Planung")
        } footer: {
            Text(examFooter)
        }
    }

    private var examFooter: String {
        guard let examAt = currentFolder.examAt else {
            return "Optional: Mit Prüfungstermin plant die App so, dass jede Karte vor der Prüfung noch mindestens einmal drankommt."
        }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: examAt)).day ?? 0
        if days < 0 {
            return "Die Prüfung ist vorbei – es wird wieder ganz normal mit FSRS geplant."
        }
        if days == 0 {
            return "Die Prüfung ist heute. Viel Erfolg!"
        }
        return "Noch \(days) Tag\(days == 1 ? "" : "e"). Wiederholungen, die erst nach der Prüfung dran wären, zieht die App vor – je näher die Prüfung, desto kürzer die Abstände."
    }

    /// Prüfungen liegen tagsüber: auf 12 Uhr setzen, damit der Termin sicher
    /// auf den gewählten Lerntag fällt (Tagesgrenze 4 Uhr, siehe FSRSScheduler).
    private static func normalizedExamDate(_ date: Date) -> Date {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
    }

    private func startWholeFolder() async {
        isPreparingStudy = true
        await library.loadAllFlashcards(for: folder, force: true)
        isPreparingStudy = false
        let cards = library.allFlashcards(in: folder)
        guard !cards.isEmpty else {
            library.errorMessage = "In \"\(folder.name)\" gibt es noch keine Karteikarten."
            return
        }
        studyScope = StudyScope(title: folder.name, cards: cards)
    }
}
