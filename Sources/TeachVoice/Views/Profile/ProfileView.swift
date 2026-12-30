import SwiftUI

/// Ersetzt den früheren direkten "Abmelden"-Button im Toolbar von
/// `FolderListView`: statt einer sofortigen destruktiven Aktion oben links
/// gibt es jetzt einen Profil-Einstieg, unter dem sowohl die Vorlesestimme
/// gewählt (`VoicePickerView`) als auch abgemeldet werden kann.
struct ProfileView: View {
    let mode: LibraryMode

    @EnvironmentObject private var auth: AuthManager
    @EnvironmentObject private var summaries: SummaryStore
    @Environment(\.dismiss) private var dismiss

    // Simon: "einen Button hin, der diesen speziellen User komplett löscht.
    // Frage beim klicken nach 'Willst du wirklich alles unwiederuflich
    // löschen?' hin." -- nur im Cloud-Modus gezeigt, Gastmodus hat keinen
    // Server-Account (dort reicht "Ordner verwalten" -> alle Ordner löschen
    // für denselben "alles weg"-Effekt, siehe ON DELETE CASCADE).
    @State private var showDeleteAccountConfirmation = false
    @State private var isDeletingAccount = false
    @State private var deleteAccountError: String?

    /// Strenge der KI-Bewertung im Sprach-Modus (siehe `Zielnote`). Wird
    /// beim Start jeder Sprach-Session über `Zielnote.gespeichert` gelesen.
    @AppStorage(Zielnote.speicherSchluessel) private var zielnoteWert = Zielnote.standardWert
    /// Nur zur Anzeige, gewählt wird in `VoicePickerView`.
    @AppStorage(VoicePreference.sourceKey) private var speechSource: SpeechSource = .google
    @AppStorage(VoicePreference.googleVoiceKey) private var googleVoiceID: String = CloudVoice.standard.id

    private var voiceSummary: String {
        switch speechSource {
        case .google:
            let voice = CloudVoice.mitID(googleVoiceID) ?? .standard
            return "Google · \(voice.erlaubt(hdFrei: auth.isPaidUser).name)"
        case .iphone: return "iPhone-Stimme"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        VoicePickerView()
                    } label: {
                        LabeledContent {
                            Text(voiceSummary)
                        } label: {
                            IconRowLabel("Vorlesestimme", symbol: "waveform")
                        }
                    }
                }

                Section {
                    Stepper(
                        value: $zielnoteWert,
                        in: Zielnote.minWert...Zielnote.maxWert,
                        step: Zielnote.schrittweite
                    ) {
                        IconRowLabel("Zielnote \(Zielnote(zielnoteWert).anzeige)", symbol: "graduationcap.fill")
                    }
                } header: {
                    Text("Bewertung im Sprach-Modus")
                } footer: {
                    Text("\(Zielnote(zielnoteWert).beschreibung) Wie du die Kernthemen formulierst, ist egal – auch umgangssprachlich ohne Fachwort zählt.")
                }

                // Claude-Konnektor: nur mit Konto, weil Gast-Karten
                // ausschließlich auf dem Gerät liegen und der Konnektor
                // (supabase/functions/teach-mcp) nur in Supabase schreiben kann.
                Section {
                    if mode == .cloud {
                        NavigationLink {
                            ConnectorView()
                        } label: {
                            IconRowLabel("KI-Konnektor (Claude)", symbol: "sparkles")
                        }
                    } else {
                        IconRowLabel("KI-Konnektor (Claude)", symbol: "sparkles", isMuted: true)
                    }
                } footer: {
                    if mode == .guest {
                        Text("Nur mit Konto verfügbar: Im Gastmodus liegen deine Karten nur auf diesem iPhone, dort kann Claude nicht hineinschreiben.")
                    }
                }

                Section {
                    Button(mode == .guest ? "Gastmodus verlassen" : "Abmelden", role: .destructive) {
                        auth.leaveCurrentSession()
                        dismiss()
                    }
                }

                if mode == .cloud {
                    Section {
                        Button(role: .destructive) {
                            showDeleteAccountConfirmation = true
                        } label: {
                            if isDeletingAccount {
                                HStack {
                                    ProgressView()
                                    Text("Wird gelöscht…")
                                }
                            } else {
                                Text("Account löschen")
                            }
                        }
                        .disabled(isDeletingAccount)
                    } footer: {
                        Text("Löscht deinen Account und ALLE deine Ordner, Unterordner und Karteikarten unwiderruflich vom Server.")
                    }
                }
            }
            .themedScreen()
            .navigationTitle("Profil")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .alert("Account löschen", isPresented: $showDeleteAccountConfirmation) {
                Button("Abbrechen", role: .cancel) {}
                Button("Löschen", role: .destructive) {
                    Task { await deleteAccount() }
                }
            } message: {
                Text("Willst du wirklich alles unwiderruflich löschen?")
            }
            .alert("Fehler", isPresented: Binding(
                get: { deleteAccountError != nil },
                set: { if !$0 { deleteAccountError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(deleteAccountError ?? "")
            }
        }
    }

    private func deleteAccount() async {
        isDeletingAccount = true
        defer { isDeletingAccount = false }
        // Vor dem Löschen merken: danach gibt es keine Sitzung mehr.
        let userId = auth.session?.userId
        do {
            try await auth.deleteAccount()
            if let userId { summaries.removeLocalCopy(forUser: userId) }
            dismiss()
        } catch let error as APIError {
            deleteAccountError = error.errorDescription
        } catch {
            deleteAccountError = error.localizedDescription
        }
    }
}
