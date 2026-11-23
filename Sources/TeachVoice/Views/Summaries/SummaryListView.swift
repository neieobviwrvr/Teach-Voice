import SwiftUI
import QuickLook
import UniformTypeIdentifiers

/// Tab "Zusammenfassungen" (Simons Wunsch 2026-11-20): fertige
/// Zusammenfassungen als Dateien (PDF, Word, PowerPoint, Text, Bilder) aus
/// der Dateien-App übernehmen und in der App ansehen. Mit Konto auf allen
/// Geräten abrufbar, im Gastmodus nur auf diesem Gerät (`SummaryStore`).
/// Anzeige über QuickLook -- dort gibt es auch Teilen, Suchen im PDF und
/// Markieren. Eigene Ordner nur für diesen Tab (`LocalFolder`, Simon 2026-11-22).
///
/// Import und Vorschau hängen EINMAL am Stack, nicht an jedem Bildschirm:
/// mehrere `.fileImporter` in derselben Hierarchie stören sich.
struct SummaryListView: View {
    @EnvironmentObject private var summaries: SummaryStore
    @EnvironmentObject private var library: LibraryStore

    @State private var showImporter = false
    /// Ordner, in den der laufende Import gehört (`nil` = "Ohne Ordner").
    @State private var importFolderId: UUID?
    @State private var importCount = 0
    @State private var importError: String?
    @State private var previewURL: URL?
    @State private var openError: String?

    /// Was QuickLook zeigen kann und wofür man Zusammenfassungen braucht.
    private static let importTypes: [UTType] = [
        .pdf, .text, .plainText, .rtf, .image, .presentation, .spreadsheet,
        UTType("org.openxmlformats.wordprocessingml.document"),
        UTType("com.microsoft.word.doc"),
        UTType("org.openxmlformats.presentationml.presentation"),
        UTType("com.microsoft.powerpoint.ppt"),
        UTType("com.apple.iwork.pages.sffpages"),
        UTType("com.apple.iwork.keynote.sffkey"),
        UTType("net.daringfireball.markdown"),
    ].compactMap { $0 }

    var body: some View {
        NavigationStack {
            screen(folderId: nil)
                .navigationDestination(for: LocalFolder.self) { folder in
                    screen(folderId: folder.id)
                }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: Self.importTypes,
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .quickLookPreview($previewURL)
        .alert("Import fehlgeschlagen", isPresented: hasImportError) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .alert("Datei konnte nicht geöffnet werden", isPresented: hasOpenError) {
            Button("OK", role: .cancel) { openError = nil }
        } message: {
            Text(openError ?? "")
        }
        .overlay(alignment: .top) { downloadHint }
        .animation(.easeOut(duration: 0.2), value: summaries.downloadingId)
        // Alte Zuordnungen zu Lern-Ordnern bleiben als eigene Ordner erhalten.
        .task(id: library.folders) { summaries.adoptFolders(from: library.folders) }
    }

    @ViewBuilder
    private var downloadHint: some View {
        if summaries.downloadingId != nil {
            HStack(spacing: 10) {
                ProgressView()
                Text("Datei wird geladen…")
                    .font(.footnote)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 4)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func screen(folderId: UUID?) -> some View {
        SummaryFolderScreen(
            folderId: folderId,
            importCount: importCount,
            onImport: {
                importFolderId = folderId
                showImporter = true
            },
            onOpen: { summary in openSummary(summary) },
            onMoveToCloud: { moveToCloud() }
        )
    }

    /// Dateien von anderen Geräten werden erst hier geladen.
    private func openSummary(_ summary: Summary) {
        guard summaries.downloadingId == nil else { return }
        Task {
            do {
                previewURL = try await summaries.localFile(for: summary)
            } catch {
                openError = error.localizedDescription
            }
        }
    }

    private func moveToCloud() {
        Task {
            let failed = await summaries.moveDeviceEntriesToCloud(adopting: library.folders)
            if failed > 0 {
                importError = failed == 1
                    ? "1 Datei konnte nicht übernommen werden. Sie bleibt auf diesem iPhone."
                    : "\(failed) Dateien konnten nicht übernommen werden. Sie bleiben auf diesem iPhone."
            }
        }
    }

    private var hasImportError: Binding<Bool> {
        Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })
    }

    private var hasOpenError: Binding<Bool> {
        Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            importError = error.localizedDescription
        case .success(let urls):
            guard !urls.isEmpty else { return }
            importCount = urls.count
            let targetFolder = importFolderId
            Task {
                var failures: [String] = []
                for url in urls {
                    do {
                        try await summaries.importFile(from: url, folderId: targetFolder)
                    } catch {
                        failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    }
                    importCount = max(0, importCount - 1)
                }
                importCount = 0
                if !failures.isEmpty { importError = failures.joined(separator: "\n") }
            }
        }
    }
}

/// Ein Bildschirm des Tabs: oben die Ordner + "Ohne Ordner" (`folderId` nil)
/// oder der Inhalt eines Ordners. Die Suche auf der obersten Ebene geht über
/// alle Ordner, in einem Ordner nur über dessen Inhalt.
private struct SummaryFolderScreen: View {
    let folderId: UUID?
    let importCount: Int
    let onImport: () -> Void
    let onOpen: (Summary) -> Void
    let onMoveToCloud: () -> Void

    @EnvironmentObject private var summaries: SummaryStore

    @State private var searchText = ""
    @State private var renaming: Summary?
    @State private var renameText = ""
    @State private var deleting: Summary?
    @State private var folderRequest: LocalFolderRequest?

    private var isRoot: Bool { folderId == nil }
    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !query.isEmpty }
    private var allFolders: [LocalFolder] { summaries.index.folders }

    private var visibleFolders: [LocalFolder] {
        guard isRoot else { return [] }
        guard isSearching else { return allFolders }
        return allFolders.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var items: [Summary] {
        guard isSearching else { return summaries.index.items(inFolder: folderId) }
        let matches = summaries.index.matching(query)
        guard let folderId else { return matches }
        return matches.filter { $0.folderId == folderId }
    }

    private var title: String {
        guard let folderId else { return "Zusammenfassungen" }
        return summaries.index.folderList.folder(folderId)?.name ?? "Zusammenfassungen"
    }

    var body: some View {
        withDialogs(list)
            .navigationTitle(title)
            .searchable(text: $searchText, prompt: "Titel suchen")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isRoot {
                        Button {
                            folderRequest = .create(movingItem: nil)
                        } label: {
                            Image(systemName: "folder.badge.plus")
                        }
                        .accessibilityLabel("Neuer Ordner")
                    }
                    Button(action: onImport) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Zusammenfassung importieren")
                }
            }
    }

    // MARK: - Liste

    @ViewBuilder
    private var list: some View {
        List {
            if importCount > 0 {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(importCount == 1 ? "Datei wird importiert…" : "\(importCount) Dateien werden importiert…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            cloudNotices
            if !visibleFolders.isEmpty {
                Section("Ordner") {
                    ForEach(visibleFolders) { folder in
                        folderRow(folder)
                    }
                }
            }
            if !items.isEmpty {
                Section {
                    ForEach(items) { summary in
                        row(summary)
                    }
                } header: {
                    if isRoot, !isSearching, !allFolders.isEmpty { Text("Ohne Ordner") }
                }
            }
            if isRoot, !isSearching, !summaries.summaries.isEmpty {
                Section {
                    EmptyView()
                } footer: {
                    Text(storageFooter)
                }
            }
        }
        .refreshable { await summaries.syncNow() }
        .overlay { emptyState }
    }

    /// Hinweise oben in der Liste, nur auf der obersten Ebene.
    @ViewBuilder
    private var cloudNotices: some View {
        if isRoot, !isSearching {
            if summaries.isCloudMode, summaries.hasDeviceEntries {
                Section {
                    deviceEntriesBanner
                }
            }
            if let problem = summaries.syncError {
                Section {
                    Label(problem, systemImage: "exclamationmark.icloud")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Dateien aus der Zeit vor der Cloud oder aus dem Gastmodus gehen nie von
    /// selbst ins Konto, nur mit diesem Tipp.
    private var deviceEntriesBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(deviceEntriesTitle, systemImage: "iphone")
                .font(.subheadline.weight(.semibold))
            Text("Übernimm sie in dein Konto, dann sind sie auf all deinen Geräten abrufbar.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(action: onMoveToCloud) {
                if summaries.isMovingToCloud {
                    ProgressView()
                } else {
                    Text("In die Cloud übernehmen")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(summaries.isMovingToCloud)
        }
        .padding(.vertical, 4)
    }

    private var deviceEntriesTitle: String {
        let files = summaries.deviceFileCount
        if files == 1 { return "1 Datei liegt nur auf diesem iPhone" }
        if files > 1 { return "\(files) Dateien liegen nur auf diesem iPhone" }
        let folders = summaries.deviceFolderCount
        return folders == 1 ? "1 Ordner liegt nur auf diesem iPhone" : "\(folders) Ordner liegen nur auf diesem iPhone"
    }

    private var emptyStateHint: String {
        let base = "Tippe auf +, um fertige Zusammenfassungen aus der Dateien-App zu übernehmen – PDF, Word, PowerPoint, Text oder Bilder."
        return summaries.isCloudMode
            ? "\(base) Sie sind danach auf all deinen Geräten abrufbar."
            : "\(base) Sie liegen nur auf diesem iPhone."
    }

    @ViewBuilder
    private var emptyState: some View {
        if importCount == 0 {
            if isSearching, items.isEmpty, visibleFolders.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if isRoot, !isSearching, summaries.summaries.isEmpty, allFolders.isEmpty, !summaries.hasDeviceEntries {
                ContentUnavailableView {
                    Label("Noch keine Zusammenfassungen", systemImage: "doc.text")
                } description: {
                    Text(emptyStateHint)
                } actions: {
                    Button("Datei importieren", action: onImport)
                        .buttonStyle(.borderedProminent)
                    Button("Ordner anlegen") { folderRequest = .create(movingItem: nil) }
                        .buttonStyle(.bordered)
                }
            } else if !isRoot, !isSearching, items.isEmpty {
                ContentUnavailableView {
                    Label("Ordner ist leer", systemImage: "folder")
                } description: {
                    Text("Tippe auf +, um Dateien direkt hier zu importieren, oder verschiebe vorhandene: lange auf eine Datei drücken.")
                }
            }
        }
    }

    private var storageFooter: String {
        let size = ByteCountFormatter.string(fromByteCount: summaries.totalBytes, countStyle: .file)
        guard summaries.isCloudMode else { return "Belegt: \(size). Nur auf diesem iPhone." }
        let waiting = summaries.index.pendingUploads.count
        let base = "Insgesamt \(size), auf all deinen Geräten abrufbar."
        guard waiting > 0 else { return base }
        return waiting == 1 ? "\(base) 1 Datei wird noch hochgeladen." : "\(base) \(waiting) Dateien werden noch hochgeladen."
    }

    private func folderRow(_ folder: LocalFolder) -> some View {
        let count = summaries.index.items(inFolder: folder.id).count
        return NavigationLink(value: folder) {
            LocalFolderRow(name: folder.name, countLabel: count == 1 ? "1 Datei" : "\(count) Dateien")
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                folderRequest = .delete(folder)
            } label: {
                Label("Löschen", systemImage: "trash")
            }
            Button {
                folderRequest = .rename(folder)
            } label: {
                Label("Umbenennen", systemImage: "pencil")
            }
        }
        .contextMenu {
            Button {
                folderRequest = .rename(folder)
            } label: {
                Label("Umbenennen", systemImage: "pencil")
            }
            Button(role: .destructive) {
                folderRequest = .delete(folder)
            } label: {
                Label("Ordner löschen", systemImage: "trash")
            }
        }
    }

    /// In den Suchergebnissen steht dabei, in welchem Ordner die Datei liegt.
    private func detailText(for summary: Summary) -> String {
        let size = ByteCountFormatter.string(fromByteCount: summary.byteSize, countStyle: .file)
        let date = summary.importedAt.formatted(date: .numeric, time: .omitted)
        let isLocalOnly = summaries.availability(of: summary) == .tooLargeForCloud
        let base = "\(summary.kind.label) · \(size) · \(date)" + (isLocalOnly ? " · nur auf diesem iPhone" : "")
        guard isRoot, isSearching, let id = summary.folderId,
              let folder = summaries.index.folderList.folder(id) else { return base }
        return "\(folder.name) · \(base)"
    }

    /// Wo die Datei liegt: Cloud, offline verfügbar, wartet aufs Hochladen.
    @ViewBuilder
    private func statusIcon(for summary: Summary) -> some View {
        if summaries.downloadingId == summary.id {
            ProgressView()
        } else {
            let availability = summaries.availability(of: summary)
            if let symbol = availability.symbol {
                Image(systemName: symbol)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(availability.label)
            }
        }
    }

    private func row(_ summary: Summary) -> some View {
        Button {
            onOpen(summary)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: summary.kind.symbol)
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(detailText(for: summary))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                statusIcon(for: summary)
            }
            .padding(.vertical, 2)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleting = summary
            } label: {
                Label("Löschen", systemImage: "trash")
            }
        }
        .contextMenu {
            Button {
                renameText = summary.title
                renaming = summary
            } label: {
                Label("Umbenennen", systemImage: "pencil")
            }
            LocalFolderMoveMenu(
                folders: allFolders,
                currentFolderId: summary.folderId,
                onMove: { summaries.setFolder(summary.id, folderId: $0) },
                onCreate: { folderRequest = .create(movingItem: summary.id) }
            )
            Button(role: .destructive) {
                deleting = summary
            } label: {
                Label("Löschen", systemImage: "trash")
            }
        }
    }

    // MARK: - Dialoge

    /// Ausgelagert, damit der Type-Checker die Modifier-Kette in `body`
    /// nicht in einem Stück prüfen muss (siehe FolderListView).
    @ViewBuilder
    private func withDialogs<Content: View>(_ content: Content) -> some View {
        content
            .modifier(LocalFolderDialogs(
                request: $folderRequest,
                itemsLabel: "Die Dateien",
                isNameTaken: { name, id in summaries.index.folderList.isNameTaken(name, excluding: id) },
                onCreate: { name, movingItem in
                    guard let folder = summaries.addFolder(named: name), let movingItem else { return }
                    summaries.setFolder(movingItem, folderId: folder.id)
                },
                onRename: { id, name in summaries.renameFolder(id, to: name) },
                onDelete: { id in summaries.deleteFolder(id) }
            ))
            .alert("Umbenennen", isPresented: isRenaming) {
                TextField("Titel", text: $renameText)
                Button("Abbrechen", role: .cancel) { renaming = nil }
                Button("Speichern") {
                    if let renaming { summaries.rename(renaming.id, to: renameText) }
                    renaming = nil
                }
            }
            .confirmationDialog(
                "Zusammenfassung löschen?",
                isPresented: isDeleting,
                titleVisibility: .visible,
                presenting: deleting
            ) { summary in
                Button("Löschen", role: .destructive) {
                    summaries.delete(summary.id)
                    deleting = nil
                }
                Button("Abbrechen", role: .cancel) { deleting = nil }
            } message: { summary in
                Text(summaries.isCloudMode
                     ? "„\(summary.title)“ wird auf all deinen Geräten gelöscht. Das Original in der Dateien-App bleibt erhalten."
                     : "„\(summary.title)“ wird von diesem iPhone gelöscht. Das Original in der Dateien-App bleibt erhalten.")
            }
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
}
