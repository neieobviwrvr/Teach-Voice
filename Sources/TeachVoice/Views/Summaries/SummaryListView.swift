import SwiftUI
import QuickLook
import UniformTypeIdentifiers

/// Tab "Zusammenfassungen" (Simons Wunsch 2026-11-20): fertige
/// Zusammenfassungen als Dateien (PDF, Word, PowerPoint, Text, Bilder) aus
/// der Dateien-App übernehmen und in der App ansehen. Nur auf diesem iPhone
/// (`SummaryStore`), kein Supabase. Anzeige über QuickLook -- dort gibt es
/// auch Teilen, Suchen im PDF und Markieren. Eigene Ordner nur für diesen
/// Tab (`LocalFolder`, Simon 2026-11-22).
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
        // Alte Zuordnungen zu Lern-Ordnern bleiben als eigene Ordner erhalten.
        .task(id: library.folders) { summaries.adoptFolders(from: library.folders) }
    }

    private func screen(folderId: UUID?) -> some View {
        SummaryFolderScreen(
            folderId: folderId,
            importCount: importCount,
            onImport: {
                importFolderId = folderId
                showImporter = true
            },
            onOpen: { summary in
                previewURL = summaries.fileURL(for: summary)
            }
        )
    }

    private var hasImportError: Binding<Bool> {
        Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })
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
        .overlay { emptyState }
    }

    @ViewBuilder
    private var emptyState: some View {
        if importCount == 0 {
            if isSearching, items.isEmpty, visibleFolders.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if isRoot, !isSearching, summaries.summaries.isEmpty, allFolders.isEmpty {
                ContentUnavailableView {
                    Label("Noch keine Zusammenfassungen", systemImage: "doc.text")
                } description: {
                    Text("Tippe auf +, um fertige Zusammenfassungen aus der Dateien-App zu übernehmen – PDF, Word, PowerPoint, Text oder Bilder. Sie liegen nur auf diesem iPhone.")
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
        return "Belegt: \(size). Nur auf diesem iPhone."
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
        let base = "\(summary.kind.label) · \(size) · \(date)"
        guard isRoot, isSearching, let id = summary.folderId,
              let folder = summaries.index.folderList.folder(id) else { return base }
        return "\(folder.name) · \(base)"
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
                Text("„\(summary.title)“ wird von diesem iPhone gelöscht. Das Original in der Dateien-App bleibt erhalten.")
            }
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
}
