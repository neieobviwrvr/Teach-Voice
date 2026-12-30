import AVFoundation

/// Nimmt die gesprochene Antwort des Users als 16kHz-Mono-WAV auf
/// (das Format, das Whisper/WhisperKit erwartet) und legt sie temporär ab.
@MainActor
final class AudioRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published var permissionDenied = false

    private var recorder: AVAudioRecorder?
    private(set) var lastRecordingURL: URL?
    /// Manueller Fallback für `recordUntilSilence`, falls die Umgebungslautstärke
    /// die automatische Stille-Erkennung unzuverlässig macht (z.B. schwankender
    /// Lärmpegel) – z.B. per "Lösung abgeben"-Button gesetzt.
    private var manualStopRequested = false
    /// Wurde im letzten Teil der Aufnahme (seit der letzten Sprechpause, die
    /// an `onPiece` ging) ein Pegel über der Stille-Schwelle gemessen?
    private(set) var lastPieceDetectedSpeech = false
    /// "Halten zum Nachdenken" (`HoldToThinkButton`): solange gehalten wird,
    /// beendet Stille die Aufnahme nicht. Wird zu Beginn jeder Aufnahme
    /// zurückgesetzt, damit ein hängengebliebener Zustand nie in die nächste
    /// Frage rutscht.
    private var holdActive = false

    func requestManualStop() {
        manualStopRequested = true
    }

    /// Kreis gedrückt: Stille zählt ab jetzt nicht mehr.
    func beginHold() {
        holdActive = true
    }

    /// Kreis losgelassen. `submit` (lange genug gehalten) beendet die
    /// Aufnahme sofort -- derselbe Weg wie "Fertig". Ohne `submit` (nur kurz
    /// angetippt) läuft die Aufnahme normal weiter, die Stille zählt neu.
    func endHold(submit: Bool) {
        holdActive = false
        if submit { requestManualStop() }
    }

    func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private func beginRecording() async -> Bool {
        guard await requestPermission() else {
            permissionDenied = true
            return false
        }

        // Einheitlich über AudioSessionCoordinator statt einer eigenen
        // Kategorie/Modus.
        AudioSessionCoordinator.activate()

        do {
            let newRecorder = try makeRecorder()
            recorder = newRecorder
            newRecorder.record()
            lastRecordingURL = newRecorder.url
            isRecording = true
            return true
        } catch {
            isRecording = false
            return false
        }
    }

    private func makeRecorder() throws -> AVAudioRecorder {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("answer-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false
        ]

        let newRecorder = try AVAudioRecorder(url: url, settings: settings)
        newRecorder.isMeteringEnabled = true
        return newRecorder
    }

    /// Schließt den bisherigen Teil ab und nimmt sofort in einer neuen Datei
    /// weiter auf (eine laufende Aufnahme lässt sich nicht zuverlässig
    /// mitlesen). Klappt das nicht, läuft der bisherige Teil einfach weiter
    /// (`nil`) -- es geht nie etwas verloren.
    private func startNextPiece() -> URL? {
        guard let finished = recorder, let next = try? makeRecorder() else { return nil }
        next.prepareToRecord()
        finished.pause()
        guard next.record() else {
            next.deleteRecording()
            finished.record()
            return nil
        }
        finished.stop()
        recorder = next
        lastRecordingURL = next.url
        return finished.url
    }

    func startRecording() async {
        _ = await beginRecording()
    }

    /// Stoppt die Aufnahme und liefert die Datei-URL für die Transkription.
    func stopRecording() -> URL? {
        recorder?.stop()
        isRecording = false
        return lastRecordingURL
    }

    /// Für den Hands-free-Modus: nimmt auf, bis der User `silenceTimeout`
    /// Sekunden am Stück still war (kurze Formulierungspausen darunter zählen
    /// nicht), oder bis `maxDuration` als Sicherheitsnetz erreicht ist (falls
    /// z.B. Hintergrundgeräusche eine echte Stille verhindern).
    ///
    /// Die Stille-Schwelle ist bewusst NICHT fest, sondern wird zu Beginn
    /// jeder Aufnahme aus der tatsächlichen Umgebungslautstärke berechnet
    /// (Kalibrierungsfenster + Sicherheitsabstand) – ein fixer Wert würde in
    /// lauten Umgebungen (Café, Bahn, WG-Küche) nie "Stille" erkennen, weil
    /// die Umgebung selbst schon lauter als jeder sinnvolle feste Schwellwert
    /// wäre.
    ///
    /// Wichtig: `silenceTimeout` zählt erst NACH dem ersten tatsächlich
    /// erkannten Sprechen (Pegel über der Schwelle). Eine Denkpause direkt
    /// am Anfang, bevor der User überhaupt zu sprechen beginnt, darf die
    /// Aufnahme nicht vorzeitig beenden – sonst würde ein kurzes
    /// `silenceTimeout` (z.B. 3s) genau die Leute abschneiden, die sich vor
    /// der Antwort noch kurz sammeln. `maxDuration` bleibt als Sicherheitsnetz
    /// für den Fall, dass gar nie gesprochen wird.
    ///
    /// Bewusst wieder die EINFACHE Version, ohne Sonderfälle für gleichzeitig
    /// laufendes TTS: Simons Entscheidung, echtes Sprach-Barge-in (Aufnahme
    /// UND Ansage gleichzeitig) wieder aufzugeben -- ohne Echo-Unterdrückung
    /// ließ sich die eigene Stimme der App nicht zuverlässig von Umgebungs-
    /// lärm (z.B. vorbeifahrende Autos) unterscheiden. Aufrufer starten die
    /// Aufnahme jetzt erst, NACHDEM die Ansage komplett durchgelaufen ist
    /// (siehe VoiceStudyView).
    ///
    /// "Halten zum Nachdenken" (`beginHold`/`endHold`): solange gehalten
    /// wird, beendet Stille die Aufnahme nie, und statt `maxDuration` gilt
    /// `maxHoldDuration` als Obergrenze. Loslassen beendet sie sofort
    /// (siehe `RecordingStopRule`).
    ///
    /// `onPiece` bekommt bei jeder Sprechpause (`SpeechPauseRule`) den
    /// abgeschlossenen Teil, damit er schon erkannt werden kann; zurück kommt
    /// dann nur der Rest. Ohne `onPiece` bleibt es bei einer Datei.
    func recordUntilSilence(
        calibrationDuration: TimeInterval = 1.0,
        silenceMargin: Float = 12.0,
        minSilenceThresholdDB: Float = -50.0,
        maxSilenceThresholdDB: Float = -20.0,
        silenceTimeout: TimeInterval = 3.0,
        maxDuration: TimeInterval = 45.0,
        maxHoldDuration: TimeInterval = 300.0,
        onPiece: ((URL) -> Void)? = nil
    ) async -> URL? {
        manualStopRequested = false
        holdActive = false
        lastPieceDetectedSpeech = false
        guard await beginRecording() else { return nil }

        let pollInterval: TimeInterval = 0.2
        var silenceElapsed: TimeInterval = 0
        var totalElapsed: TimeInterval = 0
        var ambientSamples: [Float] = []
        var silenceThresholdDB: Float?
        // Wird erst true, sobald der Pegel einmal über der Stille-Schwelle
        // lag – erst dann darf `silenceElapsed` überhaupt zum Timeout führen.
        var hasDetectedSpeech = false
        var pauseRule = SpeechPauseRule()

        while isRecording {
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
            guard let recorder, recorder.isRecording else { break }

            // Wenn der umgebende Task abgebrochen wurde (z.B. weil ein
            // "Beenden"/"Anderen Unterordner wählen"-Button eine noch
            // laufende Sprachschleife explizit gecancelt hat), sofort
            // aufhören statt bis zur natürlichen Stille-/Timeout-Grenze
            // weiterzuhören.
            if Task.isCancelled { break }

            if manualStopRequested {
                manualStopRequested = false
                break
            }

            recorder.updateMeters()
            let level = recorder.averagePower(forChannel: 0)
            totalElapsed += pollInterval

            if totalElapsed <= calibrationDuration {
                // Kalibrierungsfenster: noch keine Stille-Erkennung, nur die
                // Umgebungslautstärke sammeln (Annahme: die ersten ~1s sind
                // noch kein Sprechbeginn, sondern Raumgeräusch).
                ambientSamples.append(level)
                continue
            }

            if silenceThresholdDB == nil {
                let ambientFloor = ambientSamples.isEmpty
                    ? minSilenceThresholdDB
                    : ambientSamples.reduce(0, +) / Float(ambientSamples.count)
                silenceThresholdDB = min(maxSilenceThresholdDB, max(minSilenceThresholdDB, ambientFloor + silenceMargin))
            }

            guard let threshold = silenceThresholdDB else { continue }

            if level >= threshold {
                // User spricht gerade (oder beginnt jetzt zu sprechen).
                hasDetectedSpeech = true
                lastPieceDetectedSpeech = true
                silenceElapsed = 0
            } else if hasDetectedSpeech {
                // Stille zählt nur, nachdem der User schon mal wirklich
                // gesprochen hat – eine Denkpause vor dem ersten Wort zählt
                // bewusst nicht mit.
                silenceElapsed += pollInterval
            }

            // Beim Halten zählt keine Stille -- nach einem nur kurzen Antippen
            // beginnt die Denkpause dadurch von vorn.
            if holdActive { silenceElapsed = 0 }

            if RecordingStopRule.shouldStop(
                hasDetectedSpeech: hasDetectedSpeech,
                silenceElapsed: silenceElapsed,
                silenceTimeout: silenceTimeout,
                totalElapsed: totalElapsed,
                maxDuration: maxDuration,
                holding: holdActive,
                maxHoldDuration: maxHoldDuration
            ) {
                break
            }

            // Auch beim Halten: gerade dort wird viel nachgedacht.
            if let onPiece, pauseRule.isPause(level: level, threshold: threshold), let piece = startNextPiece() {
                lastPieceDetectedSpeech = false
                onPiece(piece)
            }
        }

        return stopRecording()
    }
}

/// Wann `AudioRecorder.recordUntilSilence` von selbst aufhört (ohne
/// "Fertig"/Loslassen). Eigene reine Funktion, damit sie ohne Mikrofon
/// testbar ist (`RecordingStopRuleTests`).
enum RecordingStopRule {
    static func shouldStop(
        hasDetectedSpeech: Bool,
        silenceElapsed: TimeInterval,
        silenceTimeout: TimeInterval,
        totalElapsed: TimeInterval,
        maxDuration: TimeInterval,
        holding: Bool,
        maxHoldDuration: TimeInterval
    ) -> Bool {
        if holding {
            // Gehalten: nur die (großzügige) Obergrenze, nie die Stille.
            return totalElapsed >= maxHoldDuration
        }
        // Stille zählt erst nach dem ersten Wort; `maxDuration` als Netz.
        return (hasDetectedSpeech && silenceElapsed >= silenceTimeout) || totalElapsed >= maxDuration
    }
}
