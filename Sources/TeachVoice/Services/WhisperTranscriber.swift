import Foundation
import WhisperKit

/// Lädt das OpenAI "Whisper-base"-Modell einmalig lokal auf das Gerät (CoreML,
/// über WhisperKit) und transkribiert damit anschließend komplett offline –
/// es geht keine Sprachaufnahme an einen Server.
@MainActor
final class WhisperTranscriber: ObservableObject {
    enum State: Equatable {
        case notLoaded
        case downloading(progress: Double)
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .notLoaded

    private var whisperKit: WhisperKit?
    /// Läuft gerade ein Ladevorgang? Verhindert, dass zwei überlappende
    /// `prepareIfNeeded()`-Aufrufe (z.B. einer aus `RootView.task` beim
    /// Öffnen, einer aus dem ersten `recognize()`, falls der User schneller
    /// ist als der Modell-Download) jeweils ihr eigenes WhisperKit laden.
    private var loadingTask: Task<Void, Never>?

    /// Lädt/initialisiert das Whisper-base-Modell. Idempotent und gegen
    /// überlappende Aufrufe abgesichert – kann sicher mehrfach/parallel
    /// aufgerufen werden.
    func prepareIfNeeded() async {
        guard whisperKit == nil else { return }
        if let loadingTask {
            await loadingTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            self.state = .downloading(progress: 0)
            do {
                // Der (nonisolated, async) WhisperKit-Init läuft trotz des
                // Aufrufs vom Main Actor auf dem globalen Executor, blockiert
                // die App also nicht. Er kann beim ersten Start aber lange
                // dauern (Download + CoreML-Kompilierung) -- deshalb wartet
                // VoiceStudyView in seiner Vorbereitungsphase darauf, statt
                // mit halb geladener Spracherkennung loszulegen.
                let config = WhisperKitConfig(model: "base")
                self.whisperKit = try await WhisperKit(config)
                self.state = .ready
            } catch {
                self.state = .failed(error.localizedDescription)
            }
        }
        loadingTask = task
        await task.value
        loadingTask = nil
    }

    /// Liest eine Aufnahme als 16-kHz-Mono-Samples ein.
    nonisolated static func loadSamples(from url: URL) throws -> [Float] {
        try AudioProcessor.loadAudioAsFloatArray(fromPath: url.path)
    }

    /// Erkennt den Text in `samples` (16 kHz, mono). Wird der umgebende Task
    /// abgebrochen, hört WhisperKit nach dem aktuellen Wort auf.
    func recognize(_ samples: [Float]) async throws -> String {
        await prepareIfNeeded()
        guard let whisperKit else { throw NotLoadedError() }
        // Sprache und Task explizit erzwingen: ohne diese Vorgabe
        // entscheidet WhisperKit selbst per Auto-Erkennung/Task, was dazu
        // führen kann, dass eine deutsche Antwort ins Englische übersetzt
        // statt wortgetreu transkribiert wird. Die App ist für deutsch-
        // sprachige Studierende gedacht, daher hart auf "de" statt auf
        // Geräte-Locale o.ä.
        //
        // Ist sich Whisper unsicher, rechnet es denselben Abschnitt noch
        // einmal mit mehr Zufall, normalerweise bis zu fünfmal. Zwei
        // Wiederholungen reichen: danach wird es vor allem langsam.
        let options = DecodingOptions(task: .transcribe, language: "de", temperatureFallbackCount: 2)
        let results: [TranscriptionResult] = try await whisperKit.transcribe(
            audioArray: Self.padded(samples), decodeOptions: options
        )
        return results.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct NotLoadedError: Error {}

    /// WhisperKit übergeht die letzte Sekunde einer Aufnahme, wenn sie nicht
    /// mehr ins 30-Sekunden-Fenster passt, und Aufnahmen unter 1 s ganz.
    /// Angehängte Stille verhindert, dass dort Wörter verloren gehen.
    nonisolated static func padded(_ samples: [Float]) -> [Float] {
        let second = SpeechActivity.sampleRate
        let missing = samples.count > 29 * second ? second : max(0, second * 3 / 2 - samples.count)
        return samples + [Float](repeating: 0, count: missing)
    }
}
