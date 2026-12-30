import Foundation

/// Erkennt eine Antwort schon, während sie noch aufgenommen wird. Vorher fing
/// Whisper erst nach dem Abschicken an, und zwar mit der ganzen Aufnahme --
/// das war der größte Teil der Wartezeit bis zur Bewertung.
///
/// `AudioRecorder` liefert bei jeder Sprechpause den abgeschlossenen Teil
/// (`add`), am Ende den Rest (`finish`). Jeder Teil wird sofort erkannt. Kommt
/// danach nichts mehr, ist der Text beim Abschicken schon fertig.
///
/// Kurze Teile werden zusammengelegt und gemeinsam neu erkannt, weil Whisper
/// mit mehr Zusammenhang besser versteht. Erst ein längerer Block steht für
/// sich (`standsAlone`). Es läuft immer nur eine Erkennung gleichzeitig.
@MainActor
final class LiveTranscript {
    typealias Load = @Sendable (URL) async throws -> [Float]
    typealias Decode = @MainActor ([Float]) async throws -> String

    /// Ab so viel gesprochener Zeit (etwa ein ganzer Satz) steht ein Block
    /// für sich ...
    private static let minBlockSpeech: Double = 4
    /// ... wenn auch der nächste Teil genug für eine eigene Erkennung hat.
    private static let minNextSpeech: Double = 1
    /// Whisper verarbeitet 30 s am Stück.
    private static let maxBlockSamples = 28 * SpeechActivity.sampleRate

    private struct Block {
        let samples: [Float]
        let speechSeconds: Double
        let job: Task<String?, Never>
    }

    private let load: Load
    private let decode: Decode

    /// Nimmt die Teile nacheinander entgegen, damit die Reihenfolge stimmt.
    private var intake: Task<Void, Never>?
    private var finishedJobs: [Task<String?, Never>] = []
    /// Der letzte Block. Ein kurzer nächster Teil wird noch angehängt.
    private var openBlock: Block?
    private var lastJob: Task<String?, Never>?
    private var noiseFloor: Float?
    private var isCancelled = false
    /// Ein Teil mit Sprache war nicht lesbar. Dann lieber gar kein Text als
    /// eine Bewertung, der ein Stück der Antwort fehlt.
    private var isIncomplete = false

    init(
        load: @escaping Load = { try WhisperTranscriber.loadSamples(from: $0) },
        decode: @escaping Decode
    ) {
        self.load = load
        self.decode = decode
    }

    /// Ein Teil, der mit einer Sprechpause endet. Kehrt sofort zurück.
    func add(_ url: URL) {
        enqueue(url, heardSpeech: true, isLast: false)
    }

    /// Der Rest der Aufnahme. Liefert den Text der ganzen Antwort oder `nil`,
    /// wenn nichts (oder nicht alles) erkannt werden konnte.
    /// `heardSpeech`: Das Mikrofon hat in diesem Rest noch Sprache gemessen.
    func finish(with url: URL, heardSpeech: Bool) async -> String? {
        enqueue(url, heardSpeech: heardSpeech, isLast: true)
        return await withTaskCancellationHandler {
            await collectText()
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    /// Verwirft alles. `url`: ein Rest, der nicht mehr gebraucht wird.
    func cancel(discarding url: URL? = nil) {
        isCancelled = true
        finishedJobs.forEach { $0.cancel() }
        openBlock?.job.cancel()
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - Teile annehmen

    private func enqueue(_ url: URL, heardSpeech: Bool, isLast: Bool) {
        let previous = intake
        intake = Task {
            await previous?.value
            await take(url, heardSpeech: heardSpeech, isLast: isLast)
        }
    }

    private func take(_ url: URL, heardSpeech: Bool, isLast: Bool) async {
        defer { try? FileManager.default.removeItem(at: url) }
        guard !isCancelled else { return }

        let load = self.load
        let floor = noiseFloor
        let reading = Task.detached(priority: .userInitiated) { () async throws -> ([Float], SpeechActivity.Speech?) in
            let samples = try await load(url)
            return (samples, SpeechActivity.speech(in: samples, knownFloor: floor))
        }
        guard let (samples, speech) = try? await reading.value else {
            if heardSpeech { isIncomplete = true }
            return
        }
        guard !isCancelled else { return }

        if let speech {
            noiseFloor = min(noiseFloor ?? speech.floorDB, speech.floorDB)
            append(speech.samples, speechSeconds: speech.seconds)
        } else if heardSpeech || (isLast && openBlock == nil), !samples.isEmpty {
            // Nicht eindeutig (z.B. laute Umgebung): ungekürzt an Whisper.
            append(samples, speechSeconds: Double(samples.count) / Double(SpeechActivity.sampleRate))
        }
    }

    private func append(_ samples: [Float], speechSeconds: Double) {
        guard let current = openBlock else {
            openBlock = start(samples, speechSeconds: speechSeconds)
            return
        }
        let standsAlone = current.speechSeconds >= Self.minBlockSpeech && speechSeconds >= Self.minNextSpeech
        if standsAlone || current.samples.count + samples.count > Self.maxBlockSamples {
            finishedJobs.append(current.job)
            openBlock = start(samples, speechSeconds: speechSeconds)
        } else {
            current.job.cancel()
            openBlock = start(current.samples + samples, speechSeconds: current.speechSeconds + speechSeconds)
        }
    }

    // MARK: - Erkennen

    private func start(_ samples: [Float], speechSeconds: Double) -> Block {
        let previous = lastJob
        let decode = self.decode
        let job = Task { () -> String? in
            _ = await previous?.value
            for _ in 0..<2 {
                if Task.isCancelled { return nil }
                if let text = try? await decode(samples) { return text }
            }
            return nil
        }
        lastJob = job
        return Block(samples: samples, speechSeconds: speechSeconds, job: job)
    }

    private func collectText() async -> String? {
        await intake?.value
        guard !isCancelled, !isIncomplete, let openBlock else { return nil }
        var texts: [String] = []
        for job in finishedJobs + [openBlock.job] {
            guard let text = await job.value else { return nil }
            if !text.isEmpty { texts.append(text) }
        }
        return texts.joined(separator: " ")
    }
}
