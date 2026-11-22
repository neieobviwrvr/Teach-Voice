import SwiftUI

/// Was gerade mit einem lokalen Ordner (Podcasts/Zusammenfassungen) passieren
/// soll. `movingItem`: dieser Eintrag kommt direkt in den neuen Ordner.
enum LocalFolderRequest: Equatable {
    case create(movingItem: UUID?)
    case rename(LocalFolder)
    case delete(LocalFolder)
}

/// Zeile eines Ordners in der Liste.
struct LocalFolderRow: View {
    let name: String
    let countLabel: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                    .lineLimit(2)
                Text(countLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Kontextmenü "In Ordner verschieben", inklusive neuem Ordner.
struct LocalFolderMoveMenu: View {
    let folders: [LocalFolder]
    let currentFolderId: UUID?
    let onMove: (UUID?) -> Void
    let onCreate: () -> Void

    /// Ein Ordner, den es nicht mehr gibt, zählt als "Ohne Ordner".
    private var isUnfiled: Bool {
        guard let currentFolderId else { return true }
        return !folders.contains { $0.id == currentFolderId }
    }

    var body: some View {
        Menu {
            Button(action: onCreate) {
                Label("Neuer Ordner…", systemImage: "folder.badge.plus")
            }
            Divider()
            Button {
                onMove(nil)
            } label: {
                if isUnfiled {
                    Label("Ohne Ordner", systemImage: "checkmark")
                } else {
                    Text("Ohne Ordner")
                }
            }
            ForEach(folders) { folder in
                Button {
                    onMove(folder.id)
                } label: {
                    if folder.id == currentFolderId {
                        Label(folder.name, systemImage: "checkmark")
                    } else {
                        Text(folder.name)
                    }
                }
            }
        } label: {
            Label("In Ordner verschieben", systemImage: "folder")
        }
    }
}

/// Dialoge zum Anlegen, Umbenennen und Löschen eines lokalen Ordners.
/// Löschen entfernt nur den Ordner, die Dateien darin bleiben erhalten.
struct LocalFolderDialogs: ViewModifier {
    @Binding var request: LocalFolderRequest?
    /// z.B. "Die Podcasts" -- für den Text beim Löschen.
    let itemsLabel: String
    let isNameTaken: (String, UUID?) -> Bool
    let onCreate: (String, UUID?) -> Void
    let onRename: (UUID, String) -> Void
    let onDelete: (UUID) -> Void

    @State private var draft: String?
    @State private var takenName: String?

    private struct CreatePayload {
        let movingItem: UUID?
    }

    private var createPayload: CreatePayload? {
        if case .create(let movingItem)? = request { return CreatePayload(movingItem: movingItem) }
        return nil
    }

    private var folderToRename: LocalFolder? {
        if case .rename(let folder)? = request { return folder }
        return nil
    }

    private var folderToDelete: LocalFolder? {
        if case .delete(let folder)? = request { return folder }
        return nil
    }

    func body(content: Content) -> some View {
        content
            .alert("Neuer Ordner", isPresented: isCreating, presenting: createPayload) { payload in
                TextField("Name", text: nameBinding(initial: ""))
                Button("Abbrechen", role: .cancel) { close() }
                Button("Anlegen") {
                    let name = draft ?? ""
                    close()
                    onCreate(name, payload.movingItem)
                }
            }
            .alert("Ordner umbenennen", isPresented: isRenaming, presenting: folderToRename) { folder in
                TextField("Name", text: nameBinding(initial: folder.name))
                Button("Abbrechen", role: .cancel) { close() }
                Button("Speichern") { submitRename(folder) }
            }
            .confirmationDialog(
                "Ordner löschen?",
                isPresented: isDeleting,
                titleVisibility: .visible,
                presenting: folderToDelete
            ) { folder in
                Button("Ordner löschen", role: .destructive) {
                    close()
                    onDelete(folder.id)
                }
                Button("Abbrechen", role: .cancel) { close() }
            } message: { folder in
                Text("„\(folder.name)“ wird gelöscht. \(itemsLabel) darin bleiben erhalten und stehen danach unter „Ohne Ordner“.")
            }
            .alert("Name schon vergeben", isPresented: hasTakenName) {
                Button("OK", role: .cancel) { takenName = nil }
            } message: {
                Text("Einen Ordner „\(takenName ?? "")“ gibt es schon.")
            }
    }

    private func submitRename(_ folder: LocalFolder) {
        let name = (draft ?? folder.name).trimmingCharacters(in: .whitespacesAndNewlines)
        close()
        guard !name.isEmpty else { return }
        guard isNameTaken(name, folder.id) else {
            onRename(folder.id, name)
            return
        }
        // Erst nach dem Schließen des Eingabe-Dialogs, sonst verschluckt
        // SwiftUI die zweite Meldung.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            takenName = name
        }
    }

    private func close() {
        draft = nil
        request = nil
    }

    private func nameBinding(initial: String) -> Binding<String> {
        Binding(get: { draft ?? initial }, set: { draft = $0 })
    }

    private var isCreating: Binding<Bool> {
        Binding(get: { createPayload != nil }, set: { if !$0 { request = nil } })
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { folderToRename != nil }, set: { if !$0 { request = nil } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { folderToDelete != nil }, set: { if !$0 { request = nil } })
    }

    private var hasTakenName: Binding<Bool> {
        Binding(get: { takenName != nil }, set: { if !$0 { takenName = nil } })
    }
}
