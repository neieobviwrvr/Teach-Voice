import SwiftUI

/// Formular für einen neuen Ordner oder für die Pflichtangaben eines
/// bestehenden: Hochschule, Modul, Professor und Semester, oder ausdrücklich
/// "Kein Uni-Modul" (siehe `FolderDetails`).
struct FolderDetailsSheet: View {
    /// `nil` = neuer Ordner.
    private let folder: Folder?

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var istUniModul: Bool
    @State private var name = ""
    @State private var modul: String
    @State private var hochschule: String
    @State private var professor: String
    @State private var semester: Semester
    @State private var isSaving = false
    @State private var errorText: String?

    /// `hochschulVorschlag`: Wer schon einen Ordner hat, studiert meist an
    /// derselben Hochschule weiter.
    init(folder: Folder? = nil, hochschulVorschlag: String? = nil) {
        self.folder = folder
        let bisher = folder?.details?.modul
        _istUniModul = State(initialValue: folder?.details != .keinUniModul)
        _modul = State(initialValue: bisher?.modul ?? folder?.name ?? "")
        _hochschule = State(initialValue: bisher?.hochschule ?? hochschulVorschlag ?? "")
        _professor = State(initialValue: bisher?.professor ?? "")
        _semester = State(initialValue: bisher?.semester ?? Semester.aktuell())
    }

    var body: some View {
        NavigationStack {
            Form {
                artSection
                if istUniModul {
                    modulSection
                }
                if folder == nil {
                    nameSection
                }
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.falsch.text)
                    }
                }
            }
            .themedScreen()
            .navigationTitle(folder == nil ? "Neuer Ordner" : "Angaben zum Modul")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(folder == nil ? "Erstellen" : "Speichern") { save() }
                        .disabled(!canSave)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    // MARK: - Abschnitte

    private var artSection: some View {
        Section {
            Picker("Art des Ordners", selection: $istUniModul) {
                Text("Uni-Modul").tag(true)
                Text("Kein Uni-Modul").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var modulSection: some View {
        Section {
            TextField("Modul, z. B. Sozialpsychologie", text: $modul)
            NavigationLink {
                HochschulePicker(auswahl: $hochschule)
            } label: {
                hochschulLabel
            }
            TextField("Professor oder Dozent", text: $professor)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            Picker("Semester", selection: $semester) {
                ForEach(Semester.auswahl(enthalten: semester), id: \.self) { eintrag in
                    Text(eintrag.name).tag(eintrag)
                }
            }
        } header: {
            ListSectionHeader("Modul")
        } footer: {
            Text("Alle vier Angaben sind Pflicht. Beim Professor reicht der Name, möglichst mit Vornamen und ohne Titel.")
        }
    }

    private var hochschulLabel: some View {
        HStack {
            Text(hochschule.isEmpty ? "Hochschule wählen" : hochschule)
                .foregroundStyle(hochschule.isEmpty ? Color.secondary : Color.primary)
            Spacer(minLength: 0)
        }
    }

    private var nameSection: some View {
        Section {
            TextField(istUniModul ? "Name (optional)" : "Name", text: $name)
        } header: {
            ListSectionHeader("Ordnername")
        } footer: {
            if istUniModul {
                Text("Ohne eigenen Namen heißt der Ordner wie das Modul.")
            }
        }
    }

    // MARK: - Speichern

    private var details: FolderDetails? {
        guard istUniModul else { return .keinUniModul }
        return ModuleDetails(hochschule: hochschule, modul: modul, professor: professor, semester: semester)
            .map { FolderDetails.uniModul($0) }
    }

    private var ordnername: String {
        let eigener = DetailText.kompakt(name)
        return eigener.isEmpty && istUniModul ? DetailText.kompakt(modul) : eigener
    }

    private var canSave: Bool {
        guard !isSaving, details != nil else { return false }
        return folder != nil || !ordnername.isEmpty
    }

    private func save() {
        guard let details, canSave else { return }
        let neuerName = ordnername
        isSaving = true
        errorText = nil
        Task {
            if let folder {
                errorText = await library.setDetails(details, for: folder)
            } else {
                errorText = await library.addFolder(name: neuerName, details: details)
            }
            isSaving = false
            if errorText == nil { dismiss() }
        }
    }
}

/// Auswahl aus der Liste der deutschen Hochschulen. Freitext nur als Ausweg,
/// sonst stünde dieselbe Hochschule unter mehreren Namen in der Datenbank.
private struct HochschulePicker: View {
    @Binding var auswahl: String

    @Environment(\.dismiss) private var dismiss
    @State private var suchtext = ""

    private var eigeneEingabe: String { DetailText.kompakt(suchtext) }
    private var zeigtEigeneEingabe: Bool {
        !DetailText.istPlatzhalter(eigeneEingabe) && !Hochschule.istBekannt(eigeneEingabe)
    }

    var body: some View {
        let treffer = Hochschule.suche(suchtext)
        List {
            Section {
                ForEach(treffer) { hochschule in
                    Button {
                        waehle(hochschule.name)
                    } label: {
                        zeile(hochschule.name)
                    }
                }
            }
            if zeigtEigeneEingabe {
                Section {
                    Button("\u{201E}\(eigeneEingabe)\u{201C} übernehmen") { waehle(eigeneEingabe) }
                } footer: {
                    Text("Nur wenn deine Hochschule nicht in der Liste steht, zum Beispiel im Ausland.")
                }
            }
        }
        .themedScreen()
        .searchable(
            text: $suchtext,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Name oder Kürzel, z. B. HNU"
        )
        .autocorrectionDisabled()
        .navigationTitle("Hochschule")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func zeile(_ name: String) -> some View {
        HStack(spacing: 12) {
            Text(name)
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if name == auswahl {
                Image(systemName: "checkmark")
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("Ausgewählt")
            }
        }
    }

    private func waehle(_ name: String) {
        auswahl = name
        dismiss()
    }
}
