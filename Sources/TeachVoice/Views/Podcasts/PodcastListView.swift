import SwiftUI
import UniformTypeIdentifiers

/// Tab "Podcasts" (Simons Wunsch 2026-11-20): eigene Audiodateien, z.B. die
/// NotebookLM-Podcasts zu den Folien, zwischenspeichern und anhören. Alles
/// nur auf diesem iPhone (`PodcastStore`), kein Supabase. Eigene Ordner nur
/// für diesen Tab (`LocalFolder`, Simon 2026-11-22).
///
/// Import, Player und Mini-Player hängen EINMAL am Stack, nicht an jedem
/// Bildschirm: mehrere `.fileImporter` in derselben Hierarchie stören sich.
struct PodcastListView: View {
    @EnvironmentObject private var podcasts: PodcastStore
    @EnvironmentObject private var player: PodcastPlayer
    @EnvironmentObject private var library: LibraryStore

    @State private var showImporter = false
    /// Ordner, in den der laufende Import gehört (`nil` = "Ohne Ordner").
    @State private var importFolderId: UUID?
    @State private var importCount = 0
    @State private var importError: String?
    @State private var showPlayer = false

    var body: some View {
        NavigationStack {
            screen(folderId: nil)
                .navigationDestination(for: LocalFolder.self) { folder in
                    screen(folderId: folder.id)
                }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .safeAreaInset(edge: .bottom) { miniPlayer }
        .sheet(isPresented: $showPlayer) {
            PodcastPlayerView()
        }
        .alert("Import fehlgeschlagen", isPresented: hasImportError) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        // Alte Zuordnungen zu Lern-Ordnern bleiben als eigene Ordner erhalten.
        .task(id: library.folders) { podcasts.adoptFolders(from: library.folders) }
    }

    private func screen(folderId: UUID?) -> some View {
        PodcastFolderScreen(
            folderId: folderId,
            importCount: importCount,
            onImport: {
                importFolderId = folderId
                showImporter = true
            },
            onOpen: { podcast in
                player.play(podcast)
                showPlayer = true
            }
        )
    }

    private var hasImportError: Binding<Bool> {
        Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })
    }

    // MARK: - Mini-Player

    @ViewBuilder
    private var miniPlayer: some View {
        if let current = player.currentPodcast {
            HStack(spacing: 12) {
                Image(systemName: "waveform")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(current.title)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Text("\(PodcastProgress.clockLabel(player.currentTime)) / \(PodcastProgress.clockLabel(player.duration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Abspielen")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onTapGesture { showPlayer = true }
            .padding(.horizontal)
            .padding(.bottom, 6)
        }
    }

    // MARK: - Import

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            importError = error.localizedDescription
        case .success(let urls):
            guard !urls.isEmpty else { return }
            importCount = urls.count
            let directory = podcasts.directory
            let targetFolder = importFolderId
            Task {
                var failures: [String] = []
                for url in urls {
                    do {
                        var podcast = try await PodcastImporter.importFile(from: url, into: directory)
                        podcast.folderId = targetFolder
                        podcasts.add(podcast)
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
/// oder der Inhalt eines Ordners.
private struct PodcastFolderScreen: View {
    let folderId: UUID?
    let importCount: Int
    let onImport: () -> Void
    let onOpen: (Podcast) -> Void

    @EnvironmentObject private var podcasts: PodcastStore
    @EnvironmentObject private var player: PodcastPlayer
    @AppStorage(PodcastPlayer.autoDeleteKey) private var autoDeleteFinished = false

    @State private var renaming: Podcast?
    @State private var renameText = ""
    @State private var deleting: Podcast?
    @State private var folderRequest: LocalFolderRequest?

    private var isRoot: Bool { folderId == nil }
    private var folders: [LocalFolder] { podcasts.index.folders }
    private var items: [Podcast] { podcasts.index.items(inFolder: folderId) }

    private var title: String {
        guard let folderId else { return "Podcasts" }
        return podcasts.index.folderList.folder(folderId)?.name ?? "Podcasts"
    }

    var body: some View {
        withDialogs(list)
            .navigationTitle(title)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isRoot {
                        Menu {
                            Toggle("Gehörte automatisch löschen", isOn: $autoDeleteFinished)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Einstellungen")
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
                    .accessibilityLabel("Podcast importieren")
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
                        Text(importCount == 1 ? "Podcast wird importiert…" : "\(importCount) Podcasts werden importiert…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if isRoot, !folders.isEmpty {
                Section("Ordner") {
                    ForEach(folders) { folder in
                        folderRow(folder)
                    }
                }
            }
            if !items.isEmpty {
                Section {
                    ForEach(items) { podcast in
                        row(podcast)
                    }
                } header: {
                    if isRoot, !folders.isEmpty { Text("Ohne Ordner") }
                }
            }
            if isRoot, !podcasts.podcasts.isEmpty {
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
            if isRoot, podcasts.podcasts.isEmpty, folders.isEmpty {
                ContentUnavailableView {
                    Label("Noch keine Podcasts", systemImage: "headphones")
                } description: {
                    Text("Tippe auf +, um Audiodateien aus der Dateien-App zu importieren – zum Beispiel deine NotebookLM-Podcasts. Sie bleiben nur auf diesem iPhone.")
                } actions: {
                    Button("Podcast importieren", action: onImport)
                        .buttonStyle(.borderedProminent)
                    Button("Ordner anlegen") { folderRequest = .create(movingItem: nil) }
                        .buttonStyle(.bordered)
                }
            } else if !isRoot, items.isEmpty {
                ContentUnavailableView {
                    Label("Ordner ist leer", systemImage: "folder")
                } description: {
                    Text("Tippe auf +, um Podcasts direkt hier zu importieren, oder verschiebe vorhandene: lange auf einen Podcast drücken.")
                }
            }
        }
    }

    private var storageFooter: String {
        let size = ByteCountFormatter.string(fromByteCount: podcasts.totalBytes, countStyle: .file)
        return "Belegt: \(size). Nur auf diesem iPhone, nicht im iCloud-Backup."
    }

    private func folderRow(_ folder: LocalFolder) -> some View {
        let count = podcasts.index.items(inFolder: folder.id).count
        return NavigationLink(value: folder) {
            LocalFolderRow(name: folder.name, countLabel: count == 1 ? "1 Podcast" : "\(count) Podcasts")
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

    private func row(_ podcast: Podcast) -> some View {
        let isCurrent = player.currentId == podcast.id
        let size = ByteCountFormatter.string(fromByteCount: podcast.byteSize, countStyle: .file)
        let details = "\(PodcastProgress.durationLabel(podcast.duration)) · \(PodcastProgress.statusLabel(for: podcast)) · \(size)"
        let showsProgress = podcast.finishedAt == nil && podcast.position >= 1 && podcast.duration > 0
        let symbol = isCurrent && player.isPlaying ? "speaker.wave.2.fill" : (podcast.finishedAt != nil ? "checkmark.circle" : "play.circle")

        return Button {
            onOpen(podcast)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(podcast.finishedAt != nil && !isCurrent ? Color.secondary : Color.accentColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(podcast.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if showsProgress {
                        ProgressView(value: min(podcast.position / podcast.duration, 1))
                            .tint(.accentColor)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleting = podcast
            } label: {
                Label("Löschen", systemImage: "trash")
            }
        }
        .contextMenu {
            Button {
                renameText = podcast.title
                renaming = podcast
            } label: {
                Label("Umbenennen", systemImage: "pencil")
            }
            LocalFolderMoveMenu(
                folders: folders,
                currentFolderId: podcast.folderId,
                onMove: { podcasts.setFolder(podcast.id, folderId: $0) },
                onCreate: { folderRequest = .create(movingItem: podcast.id) }
            )
            Button(role: .destructive) {
                deleting = podcast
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
                itemsLabel: "Die Podcasts",
                isNameTaken: { name, id in podcasts.index.folderList.isNameTaken(name, excluding: id) },
                onCreate: { name, movingItem in
                    guard let folder = podcasts.addFolder(named: name), let movingItem else { return }
                    podcasts.setFolder(movingItem, folderId: folder.id)
                },
                onRename: { id, name in podcasts.renameFolder(id, to: name) },
                onDelete: { id in podcasts.deleteFolder(id) }
            ))
            .alert("Podcast umbenennen", isPresented: isRenaming) {
                TextField("Titel", text: $renameText)
                Button("Abbrechen", role: .cancel) { renaming = nil }
                Button("Speichern") {
                    if let renaming { podcasts.rename(renaming.id, to: renameText) }
                    renaming = nil
                }
            }
            .confirmationDialog(
                "Podcast löschen?",
                isPresented: isDeleting,
                titleVisibility: .visible,
                presenting: deleting
            ) { podcast in
                Button("Löschen", role: .destructive) {
                    player.stopIfPlaying(podcast.id)
                    podcasts.delete(podcast.id)
                    deleting = nil
                }
                Button("Abbrechen", role: .cancel) { deleting = nil }
            } message: { podcast in
                Text("„\(podcast.title)“ wird von diesem iPhone gelöscht. Das Original in NotebookLM bzw. in der Dateien-App bleibt erhalten.")
            }
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
}
