import XCTest
@testable import TeachVoice

/// Erkennung schon während der Aufnahme: nichts doppelt, nichts verloren,
/// richtige Reihenfolge. Statt Whisper antwortet eine Attrappe mit den
/// Buchstaben der Teile, die sie bekommen hat.
@MainActor
final class LiveTranscriptTests: XCTestCase {

    private var decoded: [String] = []
    private var failures = 0

    private struct Unreadable: Error {}
    private struct DecodeFailed: Error {}

    /// A, B, C unterscheiden sich nur in der Lautstärke.
    private nonisolated static let amplitudes: [(letter: String, value: Float)] = [("A", 0.1), ("B", 0.2), ("C", 0.3)]

    private nonisolated static func tone(_ seconds: Double, _ amplitude: Float) -> [Float] {
        (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? amplitude : -amplitude }
    }

    /// Legt eine Datei an, deren Name den Inhalt beschreibt: "A-3" = 3 s
    /// Sprache A mit Stille davor und danach, "leise-8" = nur Stille.
    private func piece(_ description: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(description)
        try Data().write(to: url)
        return url
    }

    private nonisolated static func samples(of url: URL) throws -> [Float] {
        let parts = url.lastPathComponent.split(separator: "-").map(String.init)
        guard parts.count == 2, let seconds = Double(parts[1]) else { throw Unreadable() }
        guard let speech = amplitudes.first(where: { $0.letter == parts[0] }) else { return tone(seconds, 0.001) }
        return tone(1, 0.001) + tone(seconds, speech.value) + tone(1, 0.001)
    }

    private nonisolated static func letters(in samples: [Float]) -> String {
        var result = ""
        for sample in samples {
            guard let match = amplitudes.first(where: { abs(abs(sample) - $0.value) < 0.01 }) else { continue }
            if !result.hasSuffix(match.letter) { result += match.letter }
        }
        return result.isEmpty ? "Stille" : result
    }

    private func makeLive() -> LiveTranscript {
        LiveTranscript(
            load: { try LiveTranscriptTests.samples(of: $0) },
            decode: { samples in
                if self.failures > 0 {
                    self.failures -= 1
                    throw DecodeFailed()
                }
                let text = LiveTranscriptTests.letters(in: samples)
                self.decoded.append(text)
                return text
            }
        )
    }

    /// Der häufigste Fall: Antwort, dann 8 s Stille. Für die Stille wird
    /// Whisper nicht mehr gebraucht.
    func testSilentRestNeedsNoRecognition() async throws {
        let live = makeLive()
        live.add(try piece("A-5"))
        let text = await live.finish(with: try piece("leise-8"), heardSpeech: false)
        XCTAssertEqual(text, "A")
        XCTAssertEqual(decoded, ["A"])
    }

    func testAnswerWithoutPauseIsRecognizedAtTheEnd() async throws {
        let text = await makeLive().finish(with: try piece("A-5"), heardSpeech: true)
        XCTAssertEqual(text, "A")
    }

    func testShortPiecesAreRecognizedTogether() async throws {
        let live = makeLive()
        live.add(try piece("A-3"))
        let text = await live.finish(with: try piece("B-2"), heardSpeech: true)
        XCTAssertEqual(text, "AB")
        XCTAssertEqual(decoded.last, "AB")
    }

    func testLongBlockIsNotRecognizedAgain() async throws {
        let live = makeLive()
        live.add(try piece("A-10"))
        live.add(try piece("B-3"))
        let text = await live.finish(with: try piece("C-2"), heardSpeech: true)
        XCTAssertEqual(text, "A BC")
        XCTAssertEqual(decoded.first, "A")
        XCTAssertEqual(decoded.last, "BC")
    }

    /// Ein einzelnes kurzes Wort allein versteht Whisper schlecht.
    func testTinyRestIsRecognizedWithTheBlockBefore() async throws {
        let live = makeLive()
        live.add(try piece("A-10"))
        let text = await live.finish(with: try piece("B-0.5"), heardSpeech: true)
        XCTAssertEqual(text, "AB")
    }

    /// Vielleicht hat jemand sehr leise gesprochen: ohne jeden anderen Teil
    /// geht auch eine scheinbar stille Aufnahme an Whisper, ungekürzt.
    func testSeeminglySilentRecordingIsStillTried() async throws {
        let text = await makeLive().finish(with: try piece("leise-3"), heardSpeech: false)
        XCTAssertEqual(text, "Stille")
    }

    func testFailedRecognitionIsRetriedOnce() async throws {
        failures = 1
        let retried = await makeLive().finish(with: try piece("A-3"), heardSpeech: true)
        XCTAssertEqual(retried, "A")

        failures = 2
        let failed = await makeLive().finish(with: try piece("A-3"), heardSpeech: true)
        XCTAssertNil(failed)
    }

    /// Lieber keine Bewertung als eine, der ein Stück der Antwort fehlt.
    func testUnreadablePieceGivesNoText() async throws {
        let live = makeLive()
        live.add(try piece("kaputt"))
        let text = await live.finish(with: try piece("B-3"), heardSpeech: true)
        XCTAssertNil(text)
    }

    func testCancelStopsAndRemovesTheRecordings() async throws {
        let live = makeLive()
        let first = try piece("A-3"), rest = try piece("B-3"), unused = try piece("C-3")
        live.add(first)
        live.cancel(discarding: unused)
        let text = await live.finish(with: rest, heardSpeech: true)
        XCTAssertNil(text)
        XCTAssertEqual(decoded, [])
        for url in [first, rest, unused] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }
}
