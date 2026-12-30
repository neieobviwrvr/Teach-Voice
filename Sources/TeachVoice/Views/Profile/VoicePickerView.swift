import SwiftUI
import AVFoundation
import UIKit

/// Liste aller DIESER APP von iOS gemeldeten deutschen TTS-Stimmen (siehe
/// `SpeechService.preferredVoice`) -- inklusive Enhanced-/Premium-Stimmen,
/// falls unter Einstellungen -> Bedienungshilfen -> Gesprochener Inhalt ->
/// Stimmen heruntergeladen UND von `AVSpeechSynthesisVoice.speechVoices()`
/// an Drittanbieter-Apps überhaupt weitergegeben (siehe `diagnosticVoiceList`
/// unten -- bei Simon werden z.B. die "Siri-Stimme 1-4"-Personas trotz
/// Download NIE gemeldet, bestätigt über alle 181 vom System gemeldeten
/// Stimmen aller Sprachen, nicht nur Deutsch: eine harte Apple-Grenze, kein
/// Bug hier). Jede Zeile hat einen Anhören-Button mit Beispielsatz, damit
/// der User selbst hört, bevor er wählt. Auswahl ist rein lokal
/// (`VoicePreference`, UserDefaults) -- gilt unabhängig vom Login-/
/// Gastmodus, wie das Vorlesen selbst.
struct VoicePickerView: View {
    // App-weit geteilte Instanz (siehe TeachVoiceApp) statt eine eigene --
    // sonst hätten zwei unabhängige AVSpeechSynthesizer-Instanzen (diese
    // Vorschau + z.B. eine parallel noch nachklingende Frage aus StudyView)
    // tatsächlich gleichzeitig hörbar sein können.
    @EnvironmentObject private var previewSpeech: SpeechService
    @EnvironmentObject private var auth: AuthManager
    @State private var selectedIdentifier: String? = VoicePreference.selectedIdentifier
    /// App-weite Wahl Google- oder iPhone-Stimme (`VoicePreference.source`).
    @AppStorage(VoicePreference.sourceKey) private var source: SpeechSource = .google
    /// Gewählte Google-Stimme (`VoicePreference.googleVoice`, gespeichert als ID).
    @AppStorage(VoicePreference.googleVoiceKey) private var googleVoiceID: String = CloudVoice.standard.id
    /// Sprechtempo für alle Stimmen (`VoicePreference.speakingRate`).
    @AppStorage(VoicePreference.speakingRateKey) private var speakingRate: Double = 1.0
    // Getrennt von `previewSpeech.isSpeaking` (das ist nur EIN gemeinsamer
    // Bool für den ganzen Service) -- ohne dieses Feld würden beim Abspielen
    // EINER Stimme ALLE Zeilen gleichzeitig das "spielt ab"-Icon zeigen.
    @State private var playingIdentifier: String?

    // `AVSpeechSynthesisVoice.speechVoices()` cached auf iOS bekanntermaßen
    // INNERHALB eines laufenden App-Prozesses -- eine gerade in den
    // Einstellungen heruntergeladene Stimme taucht oft erst nach einem
    // ECHTEN Neustart der App auf, nicht schon beim bloßen Zurückkehren aus
    // dem Hintergrund. `voices`/`resolvedAutomaticVoiceName` rufen die API
    // zwar bei JEDEM `body`-Durchlauf frisch auf (kein eigenes Caching
    // dieser View), aber SwiftUI ruft `body` nur neu auf, wenn sich
    // beobachteter State ändert -- `refreshTrigger` erzwingt genau das, über
    // `.id(refreshTrigger)` auf der Liste, sowohl beim Zurückkehren aus dem
    // Hintergrund (`scenePhase`) als auch manuell (Pull-to-Refresh + Button).
    @State private var refreshTrigger = UUID()
    @Environment(\.scenePhase) private var scenePhase

    private let sampleText = "So klingt diese Stimme beim Vorlesen deiner Karteikarten."

    // Nur deutsche Sprachvarianten (de-DE/de-AT/de-CH) -- die App liest
    // ausschließlich deutschsprachige Karteikarten vor, eine komplette
    // Geräte-weite Sprachenliste würde hier nur unnötig Auswahl erschweren.
    private var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("de") }
            .sorted { lhs, rhs in
                let lhsRank = qualityRank(lhs.quality)
                let rhsRank = qualityRank(rhs.quality)
                if lhsRank != rhsRank { return lhsRank > rhsRank }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    /// Zeigt an, welche Stimme "Automatisch" GERADE konkret bedeutet -- ruft
    /// exakt dieselbe Kaskade wie `SpeechService.preferredVoice` auf (ohne
    /// die manuelle Auswahl, die ist hier ja explizit nicht aktiv). Macht
    /// sichtbar, ob eine neu heruntergeladene Stimme schon erkannt wird,
    /// statt raten zu müssen.
    private var resolvedAutomaticVoiceName: String {
        let languageCode = Locale.preferredLanguages.first ?? "de-DE"
        return SpeechService.automaticVoice(languageCode: languageCode)?.name ?? "Standardstimme"
    }

    var body: some View {
        List {
            sourceSection
            googleVoicesSection

            Section {
                automaticRow
            } header: {
                Text("iPhone-Stimme")
            } footer: {
                Text(source == .iphone
                     ? "Diese Stimme liest überall in der App vor. „Automatisch“ nimmt die beste Enhanced-/Premium-Stimme, die iOS dieser App meldet."
                     : "Gilt nur als Ersatz, wenn die Google-Stimme nicht erreichbar ist (z.B. ohne Internet). „Automatisch“ nimmt die beste Enhanced-/Premium-Stimme, die iOS dieser App meldet.")
            }

            Section {
                ForEach(voices, id: \.identifier) { voice in
                    voiceRow(voice)
                }
            } header: {
                Text("Deutsche Stimmen auf diesem Gerät")
            } footer: {
                Text("Fehlt eine gerade heruntergeladene Stimme? Zieh die Liste nach unten zum Aktualisieren -- hilft das nicht, starte die App einmal KOMPLETT neu (aus der App-Übersicht wegwischen, nicht nur in den Hintergrund schicken). iOS aktualisiert die Stimmenliste manchmal erst dann.")
            }

            Section {
                DisclosureGroup("Alle vom System gemeldeten Stimmen (Diagnose)") {
                    diagnosticVoiceList
                }
            } footer: {
                Text("Zeigt ALLES, was iOS dieser App gerade als Stimme meldet -- über alle Sprachen hinweg, ungefiltert. Hilft zu klären, ob eine fehlende Stimme (z.B. eine Siri-Stimme) wirklich nicht gemeldet wird, oder ob sie da ist und nur falsch gefiltert wird.")
            }

            Section {
                Button {
                    openSettings()
                } label: {
                    Label("Einstellungen öffnen", systemImage: "gear")
                }
            } footer: {
                // Ehrlich formuliert statt einen direkten Sprung zu
                // versprechen: Apple erlaubt Drittanbieter-Apps öffentlich
                // NUR den Sprung zur eigenen App-Einstellungsseite, keinen
                // direkten Deep-Link zu einem bestimmten System-Untermenü
                // wie "Bedienungshilfen -> Gesprochener Inhalt -> Stimmen".
                // Ein inoffizieller Deep-Link-Trick wäre nicht zuverlässig
                // testbar (kein Gerät/Simulator hier verfügbar) und könnte
                // je nach iOS-Version einfach ins Leere laufen.
                Text("Öffnet die App-Einstellungsseite. Weitere Stimmen lädst du von dort über Einstellungen -> Bedienungshilfen -> Gesprochener Inhalt -> Stimmen herunter (Apple erlaubt Apps keinen direkten Sprung zu diesem Untermenü).")
            }
        }
        .themedScreen()
        .id(refreshTrigger)
        .navigationTitle("Vorlesestimme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    refreshTrigger = UUID()
                } label: {
                    Label("Aktualisieren", systemImage: "arrow.clockwise")
                }
            }
        }
        .refreshable {
            await auth.refreshPaidStatus()
            refreshTrigger = UUID()
        }
        .task { await auth.refreshPaidStatus() }
        .onChange(of: scenePhase) { _, newPhase in
            // Fängt den Fall ab, in dem der User über "Einstellungen öffnen"
            // (s.u.) eine Stimme herunterlädt und per App-Wechsler zurückkommt
            // (kein kompletter Neustart) -- ob das reicht, damit iOS die
            // Stimmenliste wirklich aktualisiert, ließ sich hier ohne Gerät
            // nicht verifizieren, daher zusätzlich Pull-to-Refresh + Button.
            if newPhase == .active { refreshTrigger = UUID() }
        }
        .onDisappear {
            previewSpeech.stop()
            AudioSessionCoordinator.deactivate()
        }
    }

    /// Der app-weite Schalter Google- oder iPhone-Stimme und der Tempo-Regler
    /// (gilt für beide), plus "Anhören" mit genau der aktuellen Einstellung.
    private var sourceSection: some View {
        Section {
            Picker("Vorlesen mit", selection: $source) {
                ForEach(SpeechSource.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 4) {
                Text("Tempo: \(VoicePreference.rateLabel(speakingRate))")
                Slider(
                    value: $speakingRate,
                    in: VoicePreference.minSpeakingRate...VoicePreference.maxSpeakingRate,
                    step: VoicePreference.speakingRateStep
                ) {
                    Text("Tempo")
                } minimumValueLabel: {
                    Image(systemName: "tortoise")
                } maximumValueLabel: {
                    Image(systemName: "hare")
                }
            }

            Button {
                playingIdentifier = "aktuell"
                previewSpeech.speak(sampleText)
            } label: {
                let isPlaying = previewSpeech.isSpeaking && playingIdentifier == "aktuell"
                Label("Aktuelle Einstellung anhören", systemImage: isPlaying ? "speaker.wave.2.fill" : "play.circle")
            }
        } header: {
            Text("Vorlesen mit")
        } footer: {
            Text(source == .google
                 ? "Google-Stimme: über das Internet, kostet pro Zeichen. Ohne Internet springt die iPhone-Stimme ein. Das Tempo gilt für beide (1,00× = normal)."
                 : "iPhone-Stimme: kostenlos, funktioniert offline und startet ohne Ladepause. Das Tempo gilt für beide (1,00× = normal).")
        }
    }

    /// Alle Google-Stimmen, die der Server kennt (`CloudVoice.alle`), mit
    /// Vorschau im eingestellten Tempo. Ohne Freischaltung sind die HD-Stimmen
    /// gesperrt und stehen unter den nutzbaren.
    private var googleVoicesSection: some View {
        Section {
            ForEach(googleVoices) { voice in
                if voice.istHD && !auth.isPaidUser {
                    lockedGoogleVoiceRow(voice)
                } else {
                    googleVoiceRow(voice)
                }
            }
        } header: {
            Text("Google-Stimme")
        } footer: {
            Text(auth.isPaidUser
                 ? "Chirp 3 HD ist die neueste, natürlichste Google-Generation (kostet pro Zeichen etwa siebenmal so viel wie WaveNet). Einmal vorgelesene Fragen speichert die App zwischen, getrennt nach Stimme und Tempo."
                 : "Die Stimmen mit Schloss (Chirp 3 HD) klingen am natürlichsten. Es gibt sie nur für freigeschaltete Konten.")
        }
    }

    private var googleVoices: [CloudVoice] {
        guard !auth.isPaidUser else { return CloudVoice.alle }
        return CloudVoice.alle.filter { !$0.istHD } + CloudVoice.alle.filter { $0.istHD }
    }

    /// Die Stimme, die gerade wirklich vorliest (eine gewählte, aber gesperrte
    /// HD-Stimme zählt nicht).
    private var activeGoogleVoice: CloudVoice {
        (CloudVoice.mitID(googleVoiceID) ?? .standard).erlaubt(hdFrei: auth.isPaidUser)
    }

    private func googleVoiceRow(_ voice: CloudVoice) -> some View {
        HStack {
            Button {
                googleVoiceID = voice.id
            } label: {
                HStack {
                    googleVoiceLabel(voice)
                    Spacer()
                    if activeGoogleVoice.id == voice.id {
                        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                playingIdentifier = voice.id
                previewSpeech.speak(sampleText, source: .google, googleVoice: voice)
            } label: {
                let isPlaying = previewSpeech.isSpeaking && playingIdentifier == voice.id
                Image(systemName: isPlaying ? "speaker.wave.2.fill" : "play.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
        }
    }

    private func lockedGoogleVoiceRow(_ voice: CloudVoice) -> some View {
        HStack {
            googleVoiceLabel(voice)
            Spacer()
            Image(systemName: "lock.fill").foregroundStyle(Color.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(voice.name), \(voice.beschreibung), gesperrt")
    }

    private func googleVoiceLabel(_ voice: CloudVoice) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(voice.name).font(.body)
            Text(voice.beschreibung).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private var automaticRow: some View {
        Button {
            selectedIdentifier = nil
            VoicePreference.selectedIdentifier = nil
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatisch (empfohlen)").font(.body)
                    Text("Aktuell: \(resolvedAutomaticVoiceName)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selectedIdentifier == nil {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func voiceRow(_ voice: AVSpeechSynthesisVoice) -> some View {
        HStack {
            Button {
                selectedIdentifier = voice.identifier
                VoicePreference.selectedIdentifier = voice.identifier
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.name).font(.body)
                        Text("\(qualityLabel(voice.quality)) · \(voice.language)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selectedIdentifier == voice.identifier {
                        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                playingIdentifier = voice.identifier
                previewSpeech.speak(sampleText, voice: voice)
            } label: {
                let isPlayingThis = previewSpeech.isSpeaking && playingIdentifier == voice.identifier
                Image(systemName: isPlayingThis ? "speaker.wave.2.fill" : "play.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
        }
    }

    /// Roh-Dump ALLER von `AVSpeechSynthesisVoice.speechVoices()` gemeldeten
    /// Stimmen, unabhängig von Sprache/Filter -- reine Diagnose, um zu sehen
    /// was iOS der App WIRKLICH meldet, statt der gefilterten `voices`-Liste
    /// oben blind vertrauen zu müssen.
    @ViewBuilder
    private var diagnosticVoiceList: some View {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let germanCount = all.filter { $0.language.hasPrefix("de") }.count
        Text("\(all.count) Stimmen insgesamt gemeldet, davon \(germanCount) mit Sprachcode \"de*\".")
            .font(.caption)
            .foregroundStyle(.secondary)
        ForEach(all, id: \.identifier) { voice in
            VStack(alignment: .leading, spacing: 1) {
                Text("\(voice.name) — \(voice.language) — \(qualityLabel(voice.quality))")
                    .font(.caption2)
                Text(voice.identifier)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func qualityLabel(_ quality: AVSpeechSynthesisVoiceQuality) -> String {
        switch quality {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Standard"
        }
    }

    private func qualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium: return 3
        case .enhanced: return 2
        default: return 1
        }
    }
}
