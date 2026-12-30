import SwiftUI

/// Ob die aktuell angezeigten Ordner aus Supabase (Cloud, E-Mail-Login) oder
/// rein lokal (Gastzugang) kommen – rein informativ für Banner/Abmelden-Label,
/// die eigentliche Datenquelle steuert `LibraryStore.useRepository`.
enum LibraryMode {
    case cloud
    case guest
}

/// Startscreen: Der gewählte Ordner als Kartenstapel (`DeckHeroCard`),
/// darunter seine Unterordner und alle Ordner. Der frühere runde
/// "Lernen"-Button mit Mindmap ist auf Simons Wunsch weg (2026-12-30).
struct FolderListView: View {
    let mode: LibraryMode

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var showAddFolder = false
    @State private var renamingFolder: Folder?
    @State private var renameText = ""
    @State private var showMicPermissionNotice = false
    @State private var showProfile = false
    @State private var showFolderManagement = false
    /// Verhindert, dass vor dem ersten Laden kurz "Noch keine Ordner" aufblitzt.
    @State private var hasLoadedFolders = false

    /// Im Dropdown oben links gewählter Ordner (Simons Vorgabe statt eines
    /// festen Titels). `nil` oder gelöscht = der erste Ordner.
    @State private var selectedFolderId: UUID?
    /// Ordner, dessen Karten zuletzt nicht geladen werden konnten.
    /// Unterscheidet auf der Karte "lädt noch" von "hat nicht geklappt".
    @State private var failedFolderId: UUID?

    // Lernen: Der Kartenstapel startet direkt (`studyRequest`), ein
    // Unterordner öffnet erst die Moduswahl (`studyScope`).
    @State private var studyScope: StudyScope?
    @State private var studyRequest: StudySessionRequest?
    @State private var preparation: Preparation?

    /// Wofür gerade Karten frisch geladen werden.
    private enum Preparation: Equatable {
        case start(StudyMode)
        case adjust
        case subfolder(UUID)
    }

    private var selectedFolder: Folder? {
        library.folders.first { $0.id == selectedFolderId } ?? library.folders.first
    }

    var body: some View {
        NavigationStack {
            withStudyDialog(withDeckLoading(withMicrophoneNotice(withFolderAlerts(navigationList, inSheet: false))))
        }
    }

    // MARK: - Aufgesplittete Teilausdrücke (Compiler-Timeout-Workaround)
    //
    // Der komplette Bildschirm in EINEM einzigen verketteten Ausdruck ließ
    // Swifts Type-Checker beim ersten echten Build mit "unable to type-check
    // this expression in reasonable time" scheitern. Aufteilen in mehrere
    // Computed Properties/Methoden mit je eigener, expliziter Signatur behebt
    // das, weil jedes Stück unabhängig typgeprüft wird statt alles auf einmal.

    @ViewBuilder
    private var navigationList: some View {
        mainList
            .navigationDestination(for: Folder.self) { folder in
                SubfolderListView(folder: folder)
            }
            .navigationDestination(item: $studyRequest) { request in
                StudySessionView(request: request)
            }
            // Kein Titel: das Ordner-Dropdown in `mainToolbar` ist der Titel.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { mainToolbar }
            .overlay { emptyStateOverlay }
            .task {
                await library.loadFolders()
                hasLoadedFolders = true
            }
            // Proaktiver Hinweis: die App funktioniert im Kern erst richtig,
            // wenn der Mikrofonzugriff erlaubt ist (STT-Lernmodus).
            .task { showMicPermissionNotice = !MicrophonePermission.isGranted }
            .refreshable { await reload() }
            .sheet(isPresented: $showProfile) {
                ProfileView(mode: mode)
            }
            .sheet(isPresented: $showFolderManagement) {
                folderManagementSheet
            }
    }

    @ViewBuilder
    private func withDeckLoading<Content: View>(_ content: Content) -> some View {
        content
            // Die Zahlen auf der Karte brauchen die Karten aller Unterordner.
            .task(id: selectedFolder?.id) {
                if let selectedFolder {
                    await loadDeck(selectedFolder, force: false)
                }
            }
            // Was Claude über den KI-Konnektor angelegt hat, beim Zurück-
            // wechseln in die App sofort zeigen. Nicht während einer
            // Lern-Session, die ihre Karten beim Start mitbekommt.
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, studyRequest == nil else { return }
                Task { await reload() }
            }
    }

    @ViewBuilder
    private func withStudyDialog<Content: View>(_ content: Content) -> some View {
        content
            .studyModeDialog(scope: $studyScope) { request in
                studyRequest = request
            }
    }

    // MARK: - Inhalt

    private var mainList: some View {
        List {
            if library.pendingReviewCount > 0 {
                Section {
                    PendingReviewsBanner()
                        .plainListRow()
                }
            }
            if let folder = selectedFolder {
                heroSection(folder)
                subfolderSection(folder)
                allFoldersSection
            }
            if mode == .guest {
                guestNotice
            }
        }
        .themedScreen()
    }

    private func heroSection(_ folder: Folder) -> some View {
        Section {
            DeckHeroCard(
                phase: heroPhase(for: folder),
                examAt: folder.examAt,
                startingMode: startingMode,
                isDisabled: preparation != nil,
                onStart: { mode in Task { await startToday(folder, mode: mode) } },
                onAdjust: { Task { await openStudySheet(for: folder) } },
                onRetry: { Task { await loadDeck(folder, force: true) } }
            )
            // Neuer Ordner = neue Karte, der Textmarker-Strich läuft wieder.
            .id(folder.id)
            .plainListRow()
        }
    }

    private var startingMode: StudyMode? {
        guard case .start(let mode) = preparation else { return nil }
        return mode
    }

    /// Unterordner des gewählten Ordners. Antippen = genau diesen lernen.
    private func subfolderSection(_ folder: Folder) -> some View {
        Section {
            ForEach(library.subfolders(in: folder)) { subfolder in
                Button {
                    Task { await openStudySheet(for: subfolder) }
                } label: {
                    DeckRow(
                        title: subfolder.name,
                        status: status(of: subfolder),
                        isBusy: preparation == .subfolder(subfolder.id)
                    )
                }
                .disabled(preparation != nil)
                .accessibilityHint("Öffnet die Auswahl des Lernmodus")
            }
            if library.subfolders[folder.id]?.isEmpty == true {
                NavigationLink(value: folder) {
                    Label("Ersten Unterordner anlegen", systemImage: "folder.badge.plus")
                        .foregroundStyle(Theme.accent)
                }
            }
        } header: {
            ListSectionHeader("Unterordner") {
                NavigationLink(value: folder) {
                    HeaderLinkLabel(title: "Ordner öffnen")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var allFoldersSection: some View {
        Section {
            folderRows
        } header: {
            ListSectionHeader("Alle Ordner") {
                Button {
                    showFolderManagement = true
                } label: {
                    HeaderLinkLabel(title: "Verwalten")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var guestNotice: some View {
        Section {
            Label("Gastmodus: Deine Karten sind nur auf diesem Gerät gespeichert.", systemImage: "iphone")
                .font(.footnote)
                .foregroundStyle(Color.secondary)
                .listRowBackground(Color.clear)
        }
    }

    /// Reicht `folderRows` (samt Swipe-Actions/Kontextmenü) unverändert
    /// durch, mit eigenem Titel und eigenem Plus.
    private var folderManagementSheet: some View {
        // Eigener, unabhängiger NavigationStack (Sheet-Präsentation) -- teilt
        // sich KEINE .navigationDestination-Registrierungen mit dem
        // Root-Stack in `navigationList`, deshalb hier eine eigene für
        // `Folder.self` nötig, sonst würde ein Tap auf einen Ordner in
        // diesem Sheet wirkungslos verpuffen.
        NavigationStack {
            withFolderAlerts(folderManagementList, inSheet: true)
        }
    }

    private var folderManagementList: some View {
        List {
            folderRows
        }
        .themedScreen()
        .navigationDestination(for: Folder.self) { folder in
            SubfolderListView(folder: folder)
        }
        .overlay { emptyStateOverlay }
        .navigationTitle("Ordner verwalten")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Fertig") { showFolderManagement = false }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddFolder = true
                } label: {
                    Label("Ordner hinzufügen", systemImage: "plus")
                }
            }
        }
    }

    private var folderRows: some View {
        ForEach(library.folders) { folder in
            NavigationLink(value: folder) {
                HStack(spacing: 12) {
                    IconTile(symbol: "folder.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.name)
                            .lineLimit(2)
                        Text(folder.detailsSummary)
                            .font(.footnote)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .contextMenu {
                Button {
                    startRenaming(folder)
                } label: {
                    Label("Umbenennen", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    Task { await library.deleteFolder(folder) }
                } label: {
                    Label("Löschen", systemImage: "trash")
                }
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    Task { await library.deleteFolder(folder) }
                } label: {
                    Label("Löschen", systemImage: "trash")
                }
                Button {
                    startRenaming(folder)
                } label: {
                    Label("Umbenennen", systemImage: "pencil")
                }
                .tint(Theme.accentFill)
            }
        }
    }

    private func startRenaming(_ folder: Folder) {
        renameText = folder.name
        renamingFolder = folder
    }

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            folderMenu
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showAddFolder = true
            } label: {
                Label("Ordner hinzufügen", systemImage: "plus")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showProfile = true
            } label: {
                Label("Profil", systemImage: "person.crop.circle")
            }
        }
    }

    private var folderMenu: some View {
        Menu {
            ForEach(library.folders) { folder in
                Button {
                    selectedFolderId = folder.id
                } label: {
                    if folder.id == selectedFolder?.id {
                        Label(folder.name, systemImage: "checkmark")
                    } else {
                        Text(folder.name)
                    }
                }
            }
            Divider()
            Button {
                showFolderManagement = true
            } label: {
                Label("Ordner verwalten", systemImage: "folder.badge.gearshape")
            }
        } label: {
            HStack(spacing: 5) {
                Text(selectedFolder?.name ?? "Ordner")
                    .font(.headline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
        }
        .disabled(library.folders.isEmpty)
        .accessibilityLabel("Ordner wechseln, gewählt: \(selectedFolder?.name ?? "keiner")")
    }

    @ViewBuilder
    private var emptyStateOverlay: some View {
        if library.folders.isEmpty && !library.isLoading && hasLoadedFolders {
            ContentUnavailableView {
                Label("Noch keine Ordner", systemImage: "folder")
            } description: {
                Text("Leg für jedes Fach einen Ordner an. Darin kommen Unterordner mit deinen Karten.")
            } actions: {
                Button("Ordner anlegen") { showAddFolder = true }
                    .buttonStyle(ActionButtonStyle())
            }
        }
    }

    // MARK: - Hinweise

    /// Hängt an zwei Stellen (Startscreen und Verwalten-Sheet), weil ein
    /// Alert oder Formular nicht unter einem offenen Sheet hervorkommt. `inSheet` sorgt
    /// dafür, dass immer nur die sichtbare Stelle ihn zeigt.
    @ViewBuilder
    private func withFolderAlerts<Content: View>(_ content: Content, inSheet: Bool) -> some View {
        let isFrontmost = showFolderManagement == inSheet
        content
            .sheet(isPresented: Binding(
                get: { showAddFolder && isFrontmost },
                set: { if !$0 { showAddFolder = false } }
            )) {
                FolderDetailsSheet(hochschulVorschlag: letzteHochschule)
            }
            .alert("Ordner umbenennen", isPresented: Binding(
                get: { renamingFolder != nil && isFrontmost },
                set: { if !$0 { renamingFolder = nil } }
            )) {
                TextField("Name", text: $renameText)
                Button("Abbrechen", role: .cancel) { renamingFolder = nil }
                Button("Speichern") { saveNewFolderName() }
            }
            .alert("Fehler", isPresented: Binding(
                get: { library.errorMessage != nil && isFrontmost },
                set: { if !$0 { library.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(library.errorMessage ?? "")
            }
    }

    @ViewBuilder
    private func withMicrophoneNotice<Content: View>(_ content: Content) -> some View {
        content
            .alert("Mikrofonzugriff benötigt", isPresented: $showMicPermissionNotice) {
                Button("Zugriff erlauben") { MicrophonePermission.requestOrOpenSettings() }
                Button("Später", role: .cancel) {}
            } message: {
                Text("Teach (Voice) funktioniert im Kern erst richtig, wenn du den Mikrofonzugriff erlaubst – ohne ihn kann deine gesprochene Antwort im Lernmodus nicht erkannt werden.")
            }
    }

    private var letzteHochschule: String? {
        library.folders.last { $0.hochschule != nil }?.hochschule
    }

    private func saveNewFolderName() {
        let folder = renamingFolder
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingFolder = nil
        guard let folder, !name.isEmpty else { return }
        Task { await library.renameFolder(folder, to: name) }
    }

    // MARK: - Laden

    private func status(of subfolder: Subfolder) -> DeckStatus? {
        library.flashcards[subfolder.id].map { DeckStatus(cards: $0) }
    }

    private func isDeckLoaded(_ folder: Folder) -> Bool {
        guard let subfolders = library.subfolders[folder.id] else { return false }
        return subfolders.allSatisfy { library.flashcards[$0.id] != nil }
    }

    private func heroPhase(for folder: Folder) -> DeckHeroCard.Phase {
        if isDeckLoaded(folder) {
            return .loaded(DeckStatus(cards: library.allFlashcards(in: folder)))
        }
        return failedFolderId == folder.id ? .failed : .loading
    }

    /// Eigener Task: Verlässt man den Bildschirm oder wechselt den Ordner,
    /// bricht SwiftUI den Aufrufer ab. Ohne die Trennung bräche das die
    /// laufende Anfrage ab und zeigte einen falschen Netzwerkfehler.
    private func loadDeck(_ folder: Folder, force: Bool) async {
        failedFolderId = nil
        await Task { await library.loadAllFlashcards(for: folder, force: force) }.value
        if !isDeckLoaded(folder) { failedFolderId = folder.id }
    }

    private func reload() async {
        await Task { await library.loadFolders() }.value
        if let selectedFolder {
            await loadDeck(selectedFolder, force: true)
        }
    }

    // MARK: - Lernen

    /// Startet die Runde "für heute" über den ganzen Ordner. Lädt die Karten
    /// vorher frisch, damit gerade über Claude angelegte dabei sind.
    private func startToday(_ folder: Folder, mode: StudyMode) async {
        guard let scope = await freshScope(for: folder, preparation: .start(mode)) else { return }
        let request = StudySessionRequest(
            title: scope.title, allCards: scope.cards, mode: mode, nurFaellige: true
        )
        if request.sessionCards.isEmpty {
            // Inzwischen ist nichts mehr dran (z.B. auf einem anderen Gerät
            // gelernt) -> anbieten, trotzdem alle zu üben.
            studyScope = scope
        } else {
            studyRequest = request
        }
    }

    private func openStudySheet(for folder: Folder) async {
        studyScope = await freshScope(for: folder, preparation: .adjust)
    }

    private func openStudySheet(for subfolder: Subfolder) async {
        guard preparation == nil else { return }
        preparation = .subfolder(subfolder.id)
        await library.loadFlashcards(for: subfolder)
        preparation = nil
        studyScope = checkedScope(title: subfolder.name, cards: library.flashcards(in: subfolder))
    }

    private func freshScope(for folder: Folder, preparation step: Preparation) async -> StudyScope? {
        guard preparation == nil else { return nil }
        preparation = step
        await loadDeck(folder, force: true)
        preparation = nil
        return checkedScope(title: folder.name, cards: library.allFlashcards(in: folder))
    }

    private func checkedScope(title: String, cards: [Flashcard]) -> StudyScope? {
        guard !cards.isEmpty else {
            library.errorMessage = "\"\(title)\" hat noch keine Karteikarten. Lege welche an oder lass sie dir von Claude erstellen."
            return nil
        }
        return StudyScope(title: title, cards: cards)
    }
}
