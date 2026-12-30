import SwiftUI

/// Sprach-Modus (früher "Hands-free mit Eigenbewertung"): Frage wird
/// vorgelesen, das Mikrofon geht danach von selbst an, die KI prüft die
/// Kernthemen der Antwort, und man bewertet sich selbst mit Falsch/Teilweise/
/// Richtig. Die Selbsteinschätzung ist das Spaced-Repetition-Signal, die KI
/// schlägt sie anhand der Zielnote (Profil) nur vor.
///
/// Überarbeitet nach Simons Praxistest:
/// - Längere Denkpause: die Aufnahme endet erst nach `denkpause` Sekunden
///   Stille (vorher 3 s, da wurde man beim Nachdenken abgeschnitten). Wer
///   fertig ist, tippt "Fertig".
/// - Wer noch länger braucht, hält irgendwo auf dem Bildschirm gedrückt
///   (`HoldToThinkButton`, der Kreis springt unter den Finger): solange
///   gehalten wird, beendet Stille die Aufnahme nicht; Loslassen wertet
///   sofort aus. Den Kreis an einen
///   Bildschirmrand ziehen und dort loslassen überspringt die Karte (zählt
///   als falsch) und zeigt die Rückseite mit der Lösung, bis "Weiter".
/// - Nach jeder Antwort, die nicht als richtig gilt, liest die App eine
///   KURZE richtige Antwort vor (`GradingResult.kurzloesung`, 1-2 Sätze).
/// - Wird nichts erkannt oder ist die KI nicht erreichbar, geht die Karte
///   nicht mehr verloren: man sieht die Musterantwort und bewertet selbst.
/// - Falsche Karten kommen in derselben Session wieder (`StudyQueue`).
struct VoiceStudyView: View {
    let request: StudySessionRequest

    /// Sekunden Stille NACH dem ersten Wort, bis die Aufnahme endet.
    private static let denkpause: TimeInterval = 8
    /// Sicherheitsnetz für die ganze Aufnahme (inkl. Nachdenken vor dem
    /// ersten Wort).
    private static let maxAufnahme: TimeInterval = 90
    /// Obergrenze, solange der "Halten zum Nachdenken"-Kreis gedrückt ist.
    private static let maxAufnahmeMitHalten: TimeInterval = 300

    @EnvironmentObject private var auth: AuthManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var transcriber: WhisperTranscriber
    // App-weit geteilte Instanz (siehe TeachVoiceApp), damit nie zwei
    // Ansagen gleichzeitig laufen.
    @EnvironmentObject private var speech: SpeechService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var recorder = AudioRecorder()
    @StateObject private var soundPlayer = SoundEffectPlayer()

    @State private var queue: StudyQueue
    @State private var zielnote = Zielnote.gespeichert
    @State private var phase: Phase = .vorbereiten
    /// Gesetzt, wenn die Vorbereitung (Mikrofon, Spracherkennung) scheitert.
    @State private var preparationError: String?
    @State private var feedback: Feedback?
    @State private var assessmentContinuation: CheckedContinuation<GradingResult.Urteil, Never>?
    /// Der Task, der `runLoop()` antreibt. `startLoop()` bricht einen alten
    /// immer zuerst ab, damit nie zwei Schleifen denselben Recorder teilen.
    @State private var loopTask: Task<Void, Never>?
    /// Der "Halten zum Nachdenken"-Kreis ist gerade gedrückt.
    @State private var isHoldingToThink = false
    /// Fertig und Überspringen starten kein Halten, auch bei langsamem Tipp.
    @State private var holdExclusions = HoldExclusionZones()
    /// Karte umgedreht (Frage angetippt): Rückseite mit Musterantwort und
    /// Selbstbewertung, ohne Aufnahme und ohne KI.
    @State private var isFlipped = false
    /// Auf der Rückseite bewertet, während die Frage noch vorgelesen wurde --
    /// wird übernommen, sobald `runLoop` dort ankommt.
    @State private var pendingUrteil: GradingResult.Urteil?
    /// "Überspringen" getippt: zählt als falsch, sofort weiter.
    @State private var skipRequested = false
    /// Kreis an den Bildschirmrand gezogen: Karte ist umgedreht und zeigt nur
    /// die Lösung mit "Weiter" -- zählt fest als falsch, keine Bewertungswahl.
    @State private var skippedWithSolution = false
    /// Beim Wechsel in den Hintergrund angehalten -- beim Zurückkommen
    /// startet die aktuelle Karte neu (`handleScenePhase`).
    @State private var pausedInBackground = false
    /// Das Dokument mit allen Fragen und Antworten liegt über der Runde.
    @State private var showDocument = false
    /// Für das Dokument angehalten -- nach dem Schließen startet die aktuelle
    /// Karte neu (`openDocument`).
    @State private var pausedForDocument = false

    /// `vorbereiten`: Bevor die erste Frage kommt, ist alles bereit --
    /// Mikrofonzugriff geklärt, Spracherkennung geladen, Stimme für die
    /// ersten Fragen vorgeladen. Vorher startete der Ablauf sofort, und wer
    /// direkt nach dem App-Start lernte, bekam Stille, eine nicht
    /// verarbeitete Antwort und danach mehrere Ansagen auf einmal.
    private enum Phase {
        case vorbereiten, vorlesen, zuhoeren, transkribieren, bewerten, selbstbewertung, fertig
    }

    /// Wie viele kommende Fragen vor dem Start bzw. während des Antwortens
    /// schon als Audio vorgeladen werden.
    private static let vorladenAnzahl = 2
    /// Länger als so wartet die Vorbereitung nicht auf das Vorladen der
    /// Stimme (langsames Netz) -- dann wird die erste Frage eben normal geladen.
    private static let maxVorladeWartezeit: Double = 6

    /// Was nach einer Antwort angezeigt wird.
    private struct Feedback {
        let card: Flashcard
        /// Was Whisper verstanden hat (`nil`, wenn nichts erkannt wurde).
        let transcript: String?
        /// KI-Bewertung (`nil`, wenn nichts erkannt wurde oder die KI nicht
        /// erreichbar war – dann bewertet man nur anhand der Musterantwort).
        let result: GradingResult?
        let hinweis: String?
    }

    init(request: StudySessionRequest) {
        self.request = request
        _queue = State(initialValue: StudyQueue(cards: request.sessionCards))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                PendingReviewsBanner()
                if let preparationError {
                    preparationFailedView(preparationError)
                } else if phase == .vorbereiten {
                    preparationView
                } else if queue.isFinished {
                    SessionSummaryView(
                        queue: queue,
                        onRepeatAll: { restartWithAllCards() },
                        onClose: { stopEverythingAndClose() }
                    )
                } else if let card = shownCard {
                    questionHeader(card)
                    statusArea
                    if phase == .selbstbewertung, let feedback {
                        feedbackPanel(feedback)
                    }
                    // In der Selbstbewertung bzw. auf der Rückseite gibt es
                    // ohnehin "Falsch". Beenden: Zurück-Pfeil oben links.
                    if !isFlipped, phase != .selbstbewertung {
                        SkipCardButton { skipCard() }
                            .disabled(!canInterrupt)
                            .trackGlobalFrame { holdExclusions.update("skip", frame: $0) }
                    }
                }
            }
            .padding()
        }
        .themedScreen()
        // Beim Halten nie mitscrollen, auch wenn der Finger über die Seite fährt.
        .scrollDisabled(isHoldingToThink)
        // Außerhalb des Scroll-Inhalts: der Kreis verdeckt am festen Platz
        // nichts. Das Halten selbst erkennt er auf dem ganzen Bildschirm.
        .safeAreaInset(edge: .bottom) {
            if showsHoldButton {
                HoldToThinkButton(
                    exclusions: holdExclusions,
                    onHoldStart: {
                        isHoldingToThink = true
                        recorder.beginHold()
                    },
                    onHoldEnd: { release in
                        isHoldingToThink = false
                        switch release {
                        case .submit:
                            recorder.endHold(submit: true)
                        case .tap:
                            recorder.endHold(submit: false)
                        case .skipWithSolution:
                            recorder.endHold(submit: false)
                            skipShowingSolution()
                        }
                    }
                )
                .padding(.bottom, 14)
            } else if phase == .selbstbewertung, !isFlipped, let feedback {
                // Fest unten, damit man bei langen Lösungen nicht erst
                // scrollen muss, um zu bewerten.
                assessmentBar(feedback)
            }
        }
        // Endet das Zuhören anders (z.B. "Fertig" mit einem zweiten Finger),
        // verschwindet der Kreis evtl. noch gedrückt -- Zustand aufräumen.
        .onChange(of: phase) { _, newPhase in
            if newPhase != .zuhoeren { isHoldingToThink = false }
        }
        .onChange(of: scenePhase) { _, newPhase in handleScenePhase(newPhase) }
        .navigationTitle(request.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DeckDocumentButton { openDocument() }
                    .disabled(!canOpenDocument)
            }
        }
        .sheet(isPresented: $showDocument, onDismiss: { resumeAfterDocument() }) {
            DeckDocumentSheet(request: request, currentCardID: shownCard?.id)
        }
        .task { startLoop() }
        .onDisappear { stopEverything() }
        .alert("Mikrofonzugriff benötigt", isPresented: $recorder.permissionDenied) {
            Button("Zugriff erlauben") { MicrophonePermission.requestOrOpenSettings() }
            Button("Später", role: .cancel) {}
        } message: {
            Text("Ohne Mikrofonzugriff kann deine gesprochene Antwort nicht aufgenommen werden.")
        }
    }

    // MARK: - Ansicht

    private var shownCard: Flashcard? { feedback?.card ?? queue.current }

    private var showsHoldButton: Bool {
        phase == .zuhoeren && !isFlipped && preparationError == nil && !queue.isFinished
    }

    /// Umdrehen und Überspringen gehen, solange vorgelesen oder zugehört
    /// wird (danach dauert es nur noch Sekunden bis zur Bewertung).
    private var canInterrupt: Bool {
        !isFlipped && !skipRequested && (phase == .vorlesen || phase == .zuhoeren)
    }

    /// Nicht während Erkennung und KI-Prüfung: die dauern nur Sekunden, und
    /// Anhalten würde die gerade gesprochene Antwort verwerfen.
    private var canOpenDocument: Bool {
        switch phase {
        case .vorbereiten, .transkribieren, .bewerten: return false
        case .vorlesen, .zuhoeren: return !skipRequested && !isHoldingToThink
        case .selbstbewertung, .fertig: return true
        }
    }

    private var preparationView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .padding(.bottom, 6)
            Text(preparationStatusText)
                .font(.headline)
            Text("Beim allerersten Start lädt die App einmalig die Spracherkennung herunter. Das kann bis zu einer Minute dauern, danach geht es in Sekunden.")
                .font(.footnote)
                .foregroundStyle(Color.secondary)
            Button("Abbrechen", role: .cancel) { stopEverythingAndClose() }
                .buttonStyle(ActionButtonStyle(kind: .secondary))
                .padding(.top, 10)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .cardSurface()
    }

    private var preparationStatusText: String {
        switch transcriber.state {
        case .ready:
            return "Stimme wird vorbereitet…"
        default:
            return "Spracherkennung wird geladen…"
        }
    }

    private func preparationFailedView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Das hat nicht geklappt", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(Theme.teilweise.text)
            Text(message)
            Button("Erneut versuchen") {
                preparationError = nil
                startLoop()
            }
            .buttonStyle(ActionButtonStyle())
            .padding(.top, 6)
            Button("Zurück") { stopEverythingAndClose() }
                .buttonStyle(ActionButtonStyle(kind: .secondary))
        }
        .cardSurface()
    }

    private func questionHeader(_ card: Flashcard) -> some View {
        VStack(spacing: 14) {
            SessionProgressHeader(queue: queue)
            FlipCard(angle: isFlipped ? 180 : 0) {
                cardFront(card)
            } back: {
                cardBack(card)
            }
        }
    }

    /// Vorderseite: die Frage. Antippen dreht die Karte um (Simons Wunsch,
    /// wie bei StudyFlash) -- das Vorlesen läuft dabei bewusst weiter.
    private func cardFront(_ card: Flashcard) -> some View {
        let hint: String = canInterrupt ? "Dreht die Karte um und zeigt die Antwort." : ""
        let traits: AccessibilityTraits = canInterrupt ? .isButton : []
        return VStack(alignment: .leading, spacing: 16) {
            CardFaceHeader("Frage") {
                if canInterrupt {
                    Text("Antippen zeigt die Antwort")
                }
            }
            // Kein pauschales .bold(): sonst geht die im Editor gesetzte
            // Fett-Markierung unter.
            Text(flashcardMarkdown: card.question)
                .font(phase == .selbstbewertung ? Font.title3 : Font.title2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardSurface()
        .contentShape(Theme.cardShape)
        .onTapGesture { flipCard() }
        .accessibilityAddTraits(traits)
        .accessibilityHint(hint)
    }

    /// Rückseite: Musterantwort und Selbstbewertung. Wird nicht vorgelesen.
    /// Nach dem Wegziehen des Kreises (`skippedWithSolution`) steht dort statt
    /// der Bewertung nur "Weiter" -- die Karte zählt dann fest als falsch.
    private func cardBack(_ card: Flashcard) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            CardFaceHeader("Antwort")
            Text(flashcardMarkdown: card.answer)
                .font(.title3)
                .frame(maxWidth: .infinity, alignment: .leading)
            CardLine()
            if skippedWithSolution {
                Text("Übersprungen, zählt als falsch")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .frame(maxWidth: .infinity)
                Button("Weiter") { assess(.falsch, haptic: false) }
                    .buttonStyle(ActionButtonStyle())
                    .disabled(pendingUrteil != nil)
            } else {
                Text("Wusstest du es?")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .frame(maxWidth: .infinity)
                assessmentButtons(vorschlag: nil, card: card)
                    .disabled(pendingUrteil != nil)
            }
        }
        .cardSurface()
    }

    @ViewBuilder
    private var statusArea: some View {
        switch phase {
        case .vorbereiten, .vorlesen:
            statusLabel("Frage wird vorgelesen…", symbol: "speaker.wave.2.fill", color: Color.secondary)
                .padding(.top, 8)
        case .zuhoeren:
            listeningArea
        case .transkribieren:
            busyLabel("Antwort wird erkannt…")
        case .bewerten:
            busyLabel("KI prüft die Kernthemen…")
        case .selbstbewertung, .fertig:
            EmptyView()
        }
    }

    private func statusLabel(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            .symbolEffect(.variableColor.iterative, isActive: true)
            .frame(maxWidth: .infinity)
    }

    private func busyLabel(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text)
                .font(.body.weight(.semibold))
        }
        .foregroundStyle(Color.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private var listeningArea: some View {
        VStack(spacing: 8) {
            if isHoldingToThink {
                statusLabel("Denk in Ruhe nach", symbol: "waveform", color: Color.primary)
                listeningHint("Lass los, wenn du fertig bist. Weißt du es nicht? Zieh den Kreis an einen Bildschirmrand, bis er rot wird, und lass los: Dann siehst du die Lösung, die Karte zählt als falsch.")
            } else {
                statusLabel("Ich höre zu, lass dir Zeit", symbol: "waveform", color: Theme.accent)
                listeningHint("Endet nach \(Int(Self.denkpause)) Sekunden Stille. Brauchst du länger, halte irgendwo gedrückt. Fertig oder weißt es nicht? Tipp auf Fertig.")
            }
            Button("Fertig") { recorder.requestManualStop() }
                .buttonStyle(ActionButtonStyle())
                .trackGlobalFrame { holdExclusions.update("fertig", frame: $0) }
                .padding(.top, 8)
        }
        .padding(.top, 8)
    }

    private func listeningHint(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Color.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private func kiVorschlag(for feedback: Feedback) -> GradingResult.Urteil? {
        feedback.result.map { zielnote.urteil(fromDeckungProzent: $0.deckungProzent) }
    }

    /// Auswertung einer gesprochenen Antwort. Bewertet wird unten in der
    /// `assessmentBar`.
    private func feedbackPanel(_ feedback: Feedback) -> some View {
        let kurzloesung = feedback.result?.kurzloesung?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return VStack(alignment: .leading, spacing: 18) {
            if let hinweis = feedback.hinweis {
                Label(hinweis, systemImage: "info.circle")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
            }
            if let result = feedback.result, let vorschlag = kiVorschlag(for: feedback) {
                scoreBlock(percent: result.deckungProzent, vorschlag: vorschlag)
            }
            pointsBlock(feedback.result)
            if !kurzloesung.isEmpty {
                shortAnswerBlock(kurzloesung)
            }
            modelAnswerBlock(feedback.card, isCollapsed: !kurzloesung.isEmpty)
            if let transcript = feedback.transcript {
                Text("Erkannt: \(transcript)")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
        }
        .cardSurface()
    }

    private func scoreBlock(percent: Double, vorschlag: GradingResult.Urteil) -> some View {
        // Als String gebaut (nicht als LocalizedStringKey-Literal), damit das
        // "%" nie als Format-Platzhalter gelesen wird.
        let prozent = "\(Int(percent.rounded())) %"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(prozent)
                    .font(.largeTitle.bold().monospacedDigit())
                Spacer(minLength: 12)
                Label(vorschlag.label, systemImage: vorschlag.symbol)
                    .font(.headline)
                    .foregroundStyle(vorschlag.tone.text)
            }
            ProgressView(value: min(max(percent / 100, 0), 1))
                .tint(vorschlag.tone.fill)
                .accessibilityHidden(true)
            Text("der Kontrollpunkte getroffen, KI-Vorschlag bei Zielnote \(zielnote.anzeige)")
                .font(.footnote)
                .foregroundStyle(Color.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func pointsBlock(_ result: GradingResult?) -> some View {
        if let punkte = result?.punkte, !punkte.isEmpty {
            kontrollpunkteListe(punkte)
        } else if let fehlend = result?.fehlendeElemente, !fehlend.isEmpty {
            // Ältere Server-Version ohne Einzelurteile.
            VStack(alignment: .leading, spacing: 6) {
                blockTitle("Gefehlt hat")
                ForEach(fehlend, id: \.self) { element in
                    Label(element, systemImage: "circle").font(.subheadline)
                }
            }
        }
    }

    private func blockTitle(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.secondary)
    }

    private func shortAnswerBlock(_ kurzloesung: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                blockTitle("Kurz gesagt")
                Spacer()
                Button {
                    speech.speak(kurzloesung)
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Vorlesen")
            }
            Text(kurzloesung)
                .font(.title3)
        }
    }

    @ViewBuilder
    private func modelAnswerBlock(_ card: Flashcard, isCollapsed: Bool) -> some View {
        if isCollapsed {
            DisclosureGroup {
                Text(flashcardMarkdown: card.answer)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            } label: {
                Text("Ganze Musterantwort")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                blockTitle("Musterantwort")
                Text(flashcardMarkdown: card.answer)
            }
        }
    }

    /// Checkliste aller Kontrollpunkte mit dem Einzelurteil der KI -- so ist
    /// nachvollziehbar, woher die Prozentzahl kommt.
    private func kontrollpunkteListe(_ punkte: [GradingResult.Punkt]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(punkte.enumerated()), id: \.offset) { _, punkt in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: punkt.status.symbol)
                        .foregroundStyle(punkt.status.tone.text)
                    Text(punkt.text)
                        .foregroundStyle(punkt.status == .getroffen ? Color.secondary : Color.primary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(punkt.status.accessibilityText): \(punkt.text)")
            }
        }
        .font(.subheadline)
    }

    private func assessmentBar(_ feedback: Feedback) -> some View {
        BottomActionBar {
            Text("Wie war deine Antwort?")
                .font(.footnote)
                .foregroundStyle(Color.secondary)
            assessmentButtons(vorschlag: kiVorschlag(for: feedback), card: feedback.card)
        }
    }

    private func assessmentButtons(vorschlag: GradingResult.Urteil?, card: Flashcard) -> some View {
        HStack(spacing: 8) {
            assessmentButton(.falsch, vorschlag: vorschlag, card: card)
            assessmentButton(.teilweise, vorschlag: vorschlag, card: card)
            assessmentButton(.richtig, vorschlag: vorschlag, card: card)
        }
    }

    /// Der von der KI vorgeschlagene Button ist gefüllt, die anderen nur
    /// getönt – ein Tap auf irgendeinen zählt.
    private func assessmentButton(_ urteil: GradingResult.Urteil, vorschlag: GradingResult.Urteil?, card: Flashcard) -> some View {
        Button {
            assess(urteil)
        } label: {
            VStack(spacing: 3) {
                Text(urteil.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                // Wann FSRS die Karte bei dieser Bewertung wieder zeigt.
                Text(library.nextReviewLabel(for: queue.current ?? card, urteil: urteil))
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
        }
        .buttonStyle(JudgementButtonStyle(tone: urteil.tone, isProminent: vorschlag == urteil))
    }

    // MARK: - Ablauf

    private func runLoop() async {
        guard await prepare(), !Task.isCancelled else { return }

        while !Task.isCancelled, let card = queue.current {
            feedback = nil
            isFlipped = false
            pendingUrteil = nil
            skipRequested = false
            skippedWithSolution = false

            // `nil`: abgebrochen (Ansicht verlassen o.ä.) -- dann NICHTS speichern.
            guard let outcome = await ask(card) else { return }

            // Gleicher Zeitpunkt und Prüfungstermin für Runde und Speichern,
            // damit beide exakt denselben FSRS-Zustand berechnen.
            let now = Date()
            queue.record(outcome.urteil, percent: outcome.percent, now: now, examDate: library.examDate(for: card))
            await library.recordSpacedRepetitionOutcome(
                for: card, urteil: outcome.urteil, mode: .sprechen, percent: outcome.percent, now: now
            )
        }

        if !Task.isCancelled, queue.isFinished {
            feedback = nil
            phase = .fertig
            await speech.speakAndWait(summarySentence())
        }
    }

    private struct CardOutcome {
        let urteil: GradingResult.Urteil
        /// Deckung laut KI, nur bei gesprochener (und bewerteter) Antwort.
        let percent: Double?
    }

    /// Fragt eine Karte ab: vorlesen, zuhören, erkennen, KI-Bewertung,
    /// Selbstbewertung. Umdrehen oder Überspringen während des Vorlesens bzw.
    /// Zuhörens kürzt das ab (`interruptedOutcome`). `nil` = abgebrochen.
    private func ask(_ card: Flashcard) async -> CardOutcome? {
        phase = .vorlesen
        // Umdrehen unterbricht das Vorlesen bewusst NICHT (Simons Wunsch):
        // die Frage läuft zu Ende, bis man auf der Rückseite bewertet.
        await speech.speakAndWait(spokenQuestion(card))
        if Task.isCancelled { return nil }
        if let urteil = await interruptedOutcome() {
            return Task.isCancelled ? nil : CardOutcome(urteil: urteil, percent: nil)
        }

        await soundPlayer.play(.ready)
        if Task.isCancelled { return nil }
        if let urteil = await interruptedOutcome() {
            return Task.isCancelled ? nil : CardOutcome(urteil: urteil, percent: nil)
        }

        // Während der User antwortet, schon die nächsten Fragen als
        // Audio holen -- dann startet die nächste Ansage ohne Pause.
        let upcoming = queue.upcoming(Self.vorladenAnzahl + 1).dropFirst().map(spokenQuestion)
        Task { await speech.prefetch(Array(upcoming)) }

        // Sicherheitsnetz: nie aufnehmen, solange noch etwas vorgelesen wird.
        speech.stop()
        phase = .zuhoeren
        // Whisper arbeitet schon in den Sprechpausen mit, damit nach dem
        // Abschicken höchstens noch der letzte Teil zu erkennen ist.
        let whisper = transcriber
        let live = LiveTranscript(decode: { try await whisper.recognize($0) })
        defer { live.cancel() }
        let url = await recorder.recordUntilSilence(
            silenceTimeout: Self.denkpause,
            maxDuration: Self.maxAufnahme,
            maxHoldDuration: Self.maxAufnahmeMitHalten,
            onPiece: { live.add($0) }
        )
        if Task.isCancelled || skipRequested || isFlipped { live.cancel(discarding: url) }
        if Task.isCancelled || recorder.permissionDenied { return nil }
        // Umgedreht/übersprungen während der Aufnahme: Aufnahme verwerfen,
        // keine Erkennung, keine KI-Kosten.
        if let urteil = await interruptedOutcome() {
            return Task.isCancelled ? nil : CardOutcome(urteil: urteil, percent: nil)
        }

        var transcript: String?
        if let url {
            phase = .transkribieren
            transcript = await live.finish(with: url, heardSpeech: recorder.lastPieceDetectedSpeech)
            if Task.isCancelled { return nil }
        }

        let newFeedback: Feedback
        if let transcript, !transcript.isEmpty {
            phase = .bewerten
            newFeedback = await grade(card: card, transcript: transcript)
            if Task.isCancelled { return nil }
        } else {
            newFeedback = Feedback(
                card: card, transcript: nil, result: nil,
                hinweis: "Keine Antwort erkannt – hier ist die Musterantwort."
            )
        }

        let urteil = await waitForSelfAssessment(newFeedback)
        // Beim Verlassen der Ansicht wird die offene Bewertung nur
        // aufgelöst, damit der Task endet -- dann NICHTS speichern.
        if Task.isCancelled { return nil }
        return CardOutcome(urteil: urteil, percent: newFeedback.result?.deckungProzent)
    }

    /// Wurde die Karte übersprungen (-> falsch) oder umgedreht? Bei
    /// umgedrehter Karte gilt die Bewertung auf der Rückseite -- schon
    /// getippt (`pendingUrteil`) oder es wird darauf gewartet. `nil`: weder
    /// noch, normal weiter.
    private func interruptedOutcome() async -> GradingResult.Urteil? {
        if skipRequested { return .falsch }
        guard isFlipped else { return nil }
        if let urteil = pendingUrteil { return urteil }
        phase = .selbstbewertung
        return await withCheckedContinuation { continuation in
            assessmentContinuation = continuation
        }
    }

    /// Macht vor der ersten Frage alles startklar und zeigt solange die
    /// Vorbereitungs-Ansicht: Mikrofonzugriff klären, Spracherkennung laden
    /// (beim ersten App-Start inkl. Download), die ersten Fragen als Audio
    /// vorladen. Liefert `false`, wenn es ohne Mikrofon oder Spracherkennung
    /// nicht weitergeht (`preparationError` erklärt dann warum).
    private func prepare() async -> Bool {
        phase = .vorbereiten
        preparationError = nil

        // Stimme parallel vorladen, während Mikrofon und Whisper geklärt werden.
        let firstQuestions = queue.upcoming(Self.vorladenAnzahl).map(spokenQuestion)
        let prefetchTask = Task { await speech.prefetch(firstQuestions) }

        guard await recorder.requestPermission() else {
            prefetchTask.cancel()
            recorder.permissionDenied = true
            preparationError = "Ohne Mikrofonzugriff kann der Sprach-Modus deine Antwort nicht hören. Erlaube den Zugriff in den Einstellungen oder lerne im Tipp-Modus."
            return false
        }
        if Task.isCancelled { return false }

        await transcriber.prepareIfNeeded()
        if Task.isCancelled { return false }
        if case .failed = transcriber.state {
            prefetchTask.cancel()
            preparationError = "Die Spracherkennung konnte nicht geladen werden. Prüfe deine Internetverbindung (nur beim ersten Mal nötig) und versuche es erneut."
            return false
        }

        await waitAtMost(Self.maxVorladeWartezeit, for: prefetchTask)
        return !Task.isCancelled
    }

    /// Wartet auf `task`, aber höchstens `seconds` Sekunden. Der Task selbst
    /// läuft danach im Hintergrund weiter.
    private func waitAtMost(_ seconds: Double, for task: Task<Void, Never>) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await task.value }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Genau der Text, der vorgelesen wird -- muss für Vorladen und Ansage
    /// identisch sein, sonst greift der Audio-Cache nicht.
    private func spokenQuestion(_ card: Flashcard) -> String {
        FlashcardMarkdown.plainText(from: card.question)
    }

    private func grade(card: Flashcard, transcript: String) async -> Feedback {
        // Kernelemente-Cache aus dem aktuellen Stand der Karte lesen: die
        // Kopie in der Warteschlange kennt einen in dieser Session gerade erst
        // gespeicherten Cache noch nicht (sonst zahlt jede Wiederholung die
        // Extraktion erneut).
        let cacheSource = library.currentVersion(of: card) ?? card
        let currentHash = TextHash.sha256(card.answer)
        let cacheStillValid = cacheSource.kernelementeSourceHash == currentHash

        do {
            let token = await auth.validAccessToken()
            let (kernelemente, result) = try await GradingService.grade(
                question: card.question,
                answer: card.answer,
                cachedKernelemente: cacheStillValid ? cacheSource.kernelemente : nil,
                sttText: transcript,
                accessToken: token
            )
            if !cacheStillValid {
                await library.cacheKernelemente(kernelemente, for: cacheSource, sourceHash: currentHash)
            }
            return Feedback(card: card, transcript: transcript, result: result, hinweis: nil)
        } catch {
            return Feedback(
                card: card, transcript: transcript, result: nil,
                hinweis: "KI-Bewertung gerade nicht erreichbar – vergleiche selbst mit der Musterantwort."
            )
        }
    }

    /// Zeigt das Feedback, liest bei nicht-richtiger Antwort die Kurzlösung
    /// vor und wartet auf den Tap auf Falsch/Teilweise/Richtig.
    private func waitForSelfAssessment(_ newFeedback: Feedback) async -> GradingResult.Urteil {
        feedback = newFeedback
        phase = .selbstbewertung

        if let result = newFeedback.result {
            let kurzloesung = result.kurzloesung?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if zielnote.urteil(fromDeckungProzent: result.deckungProzent) != .richtig, !kurzloesung.isEmpty {
                // Bewusst nicht abwarten: die Buttons sind sofort antippbar,
                // ein Tap bricht das Vorlesen ab.
                speech.speak(kurzloesung)
            } else {
                HapticFeedback.play(for: .richtig)
            }
        } else if newFeedback.transcript == nil {
            speech.speak("Keine Antwort erkannt.")
        }

        return await withCheckedContinuation { continuation in
            assessmentContinuation = continuation
        }
    }

    /// `haptic: false` bei "Weiter" nach dem Wegziehen -- das "falsch"-Signal
    /// kam dort schon beim Loslassen.
    private func assess(_ urteil: GradingResult.Urteil, haptic: Bool = true) {
        // Beendet auch das noch laufende Vorlesen der Frage, wenn auf der
        // Rückseite bewertet wird -- dann kommt direkt die nächste Frage.
        speech.stop()
        if haptic { HapticFeedback.play(for: urteil) }
        if let continuation = assessmentContinuation {
            assessmentContinuation = nil
            continuation.resume(returning: urteil)
        } else if isFlipped, pendingUrteil == nil {
            // `runLoop` wartet noch auf das Vorlesen bzw. die Aufnahme und
            // übernimmt die Bewertung, sobald es dort ankommt.
            pendingUrteil = urteil
            // Bedingungslos: auch wenn die Aufnahme gerade erst startet. Ein
            // überzähliger Wunsch wird beim nächsten Aufnahmestart verworfen.
            recorder.requestManualStop()
        }
    }

    /// Frage angetippt: Karte umdrehen. Das Vorlesen läuft weiter, eine
    /// laufende Aufnahme wird beendet und verworfen.
    private func flipCard() {
        guard canInterrupt else { return }
        withAnimation(.easeInOut(duration: 0.5)) { isFlipped = true }
        recorder.requestManualStop()
    }

    /// Karte überspringen: zählt als falsch, sofort zur nächsten Frage.
    private func skipCard() {
        guard canInterrupt else { return }
        skipRequested = true
        HapticFeedback.play(for: .falsch)
        speech.stop()
        recorder.requestManualStop()
    }

    /// Kreis an den Bildschirmrand gezogen: Karte überspringen, aber dieses
    /// Mal die Rückseite mit der Lösung zeigen (Simons Wunsch 2026-11-20).
    /// Zählt fest als falsch; weiter geht es erst mit "Weiter". Die Aufnahme
    /// wird verworfen -- keine Erkennung, keine KI. Läuft danach über denselben
    /// Weg wie das Umdrehen (`interruptedOutcome` wartet auf "Weiter").
    private func skipShowingSolution() {
        guard canInterrupt else { return }
        skippedWithSolution = true
        HapticFeedback.play(for: .falsch)
        withAnimation(.easeInOut(duration: 0.5)) { isFlipped = true }
        recorder.requestManualStop()
    }

    private func summarySentence() -> String {
        let clause = StudySessionSummarySpeech.statsClause(
            richtig: queue.count(of: .richtig),
            teilweise: queue.count(of: .teilweise),
            falsch: queue.count(of: .falsch)
        )
        guard let clause else { return "Fertig!" }
        return "Fertig! Auf Anhieb hast du \(clause) beantwortet."
    }

    // MARK: - Steuerung

    private func startLoop() {
        loopTask?.cancel()
        loopTask = Task { await runLoop() }
    }

    private func stopEverything() {
        loopTask?.cancel()
        loopTask = nil
        speech.stop()
        if recorder.isRecording { _ = recorder.stopRecording() }
        AudioSessionCoordinator.deactivate()
        // Offene Bewertung auflösen, damit der abgebrochene Task endet. Weil
        // der Task schon gecancelt ist, speichert `runLoop` dafür nichts.
        assessmentContinuation?.resume(returning: .falsch)
        assessmentContinuation = nil
    }

    /// Seit Podcasts bei gesperrtem Bildschirm weiterlaufen dürfen
    /// (`UIBackgroundModes: audio`), liefe sonst auch die Abfrage im
    /// Hintergrund weiter -- inklusive Whisper, das dort nicht rechnen darf.
    /// Deshalb im Hintergrund anhalten (die offene Karte wird NICHT gewertet)
    /// und beim Zurückkommen die aktuelle Karte von vorn starten.
    private func handleScenePhase(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            guard loopTask != nil, !queue.isFinished, preparationError == nil else { return }
            stopEverything()
            pausedInBackground = true
        case .active:
            guard pausedInBackground else { return }
            pausedInBackground = false
            feedback = nil
            if showDocument {
                // Nicht unter dem offenen Dokument vorlesen oder aufnehmen.
                phase = .vorbereiten
                pausedForDocument = true
            } else {
                startLoop()
            }
        default:
            break
        }
    }

    /// Öffnet das Dokument mitten in der Runde. Solange die Frage noch offen
    /// ist, hält die Runde an (sonst liefe die Aufnahme darunter weiter); die
    /// Karte wird NICHT gewertet und startet nach dem Schließen neu. Ist die
    /// Karte schon umgedreht oder ausgewertet, bleibt alles stehen, wie es ist.
    private func openDocument() {
        guard canOpenDocument else { return }
        if !isFlipped, phase == .vorlesen || phase == .zuhoeren {
            stopEverything()
            phase = .vorbereiten
            pausedForDocument = true
        } else {
            speech.stop()
        }
        showDocument = true
    }

    private func resumeAfterDocument() {
        guard pausedForDocument else { return }
        pausedForDocument = false
        startLoop()
    }

    private func stopEverythingAndClose() {
        stopEverything()
        dismiss()
    }

    private func restartWithAllCards() {
        stopEverything()
        // "Alle Karten nochmal üben": alle am Stück, mit aktuellem FSRS-Stand.
        let fresh = request.allCards.compactMap { library.currentVersion(of: $0) }
        queue = StudyQueue(cards: fresh)
        feedback = nil
        phase = .vorbereiten
        startLoop()
    }
}

extension GradingResult.Punkt.Status {
    var symbol: String {
        switch self {
        case .getroffen: return "checkmark.circle.fill"
        case .teilweise: return "circle.lefthalf.filled"
        case .fehlt: return "xmark.circle"
        }
    }

    var accessibilityText: String {
        switch self {
        case .getroffen: return "Getroffen"
        case .teilweise: return "Teilweise"
        case .fehlt: return "Fehlt"
        }
    }
}

extension GradingResult.Urteil {
    var label: String {
        switch self {
        case .richtig: return "Richtig"
        case .teilweise: return "Teilweise"
        case .falsch: return "Falsch"
        }
    }
}
