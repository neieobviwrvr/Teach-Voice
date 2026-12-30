import XCTest
@testable import TeachVoice

/// Stille abschneiden und Sprechpausen erkennen (Grundlage für die
/// Erkennung schon während der Aufnahme).
final class SpeechActivityTests: XCTestCase {

    /// Töne statt Sprache: für die Lautstärke-Rechnung zählt nur der Pegel.
    private func tone(_ seconds: Double, amplitude: Float) -> [Float] {
        (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? amplitude : -amplitude }
    }

    private func seconds(_ samples: [Float]) -> Double { Double(samples.count) / 16_000 }

    func testCutsSilenceBeforeAndAfterSpeech() throws {
        let recording = tone(20, amplitude: 0.001) + tone(4, amplitude: 0.1) + tone(8, amplitude: 0.001)
        let speech = try XCTUnwrap(SpeechActivity.speech(in: recording, knownFloor: nil))
        XCTAssertEqual(speech.seconds, 4, accuracy: 0.11)
        XCTAssertEqual(seconds(speech.samples), 4 + 2 * 0.6, accuracy: 0.11)
    }

    func testKeepsPausesInsideTheSpeech() throws {
        let recording = tone(2, amplitude: 0.001) + tone(2, amplitude: 0.1) + tone(3, amplitude: 0.001)
            + tone(2, amplitude: 0.1) + tone(2, amplitude: 0.001)
        let speech = try XCTUnwrap(SpeechActivity.speech(in: recording, knownFloor: nil))
        XCTAssertEqual(seconds(speech.samples), 7 + 2 * 0.6, accuracy: 0.11)
        XCTAssertEqual(speech.seconds, 4, accuracy: 0.11)
    }

    func testSilenceAndSingleClicksAreNoSpeech() {
        XCTAssertNil(SpeechActivity.speech(in: [], knownFloor: nil))
        XCTAssertNil(SpeechActivity.speech(in: tone(8, amplitude: 0.001), knownFloor: nil))
        XCTAssertNil(SpeechActivity.speech(in: [Float](repeating: 0, count: 80_000), knownFloor: nil))
        let click = tone(4, amplitude: 0.001) + tone(0.05, amplitude: 0.3) + tone(4, amplitude: 0.001)
        XCTAssertNil(SpeechActivity.speech(in: click, knownFloor: nil))
    }

    /// Ein kurzer Rest, der ganz aus Sprache besteht, hat keine eigene Stille
    /// zum Vergleichen -- dafür zählt das Grundrauschen der früheren Teile.
    func testShortPieceWithoutSilenceUsesTheKnownFloor() {
        let word = tone(0.6, amplitude: 0.05)
        XCTAssertNil(SpeechActivity.speech(in: word, knownFloor: nil))
        XCTAssertEqual(SpeechActivity.speech(in: word, knownFloor: -60)?.samples.count, word.count)
    }

    func testPauseIsReportedOnceAfterSpeech() {
        var rule = SpeechPauseRule()
        let levels: [Float] = [-60, -60, -30, -28, -60, -60, -60, -60, -60, -60, -60, -60, -60]
        let pauses = levels.map { rule.isPause(level: $0, threshold: -45) }
        XCTAssertEqual(pauses.firstIndex(of: true), 7, "nach vier leisen Messungen (0,8 s)")
        XCTAssertEqual(pauses.filter { $0 }.count, 1)
    }

    func testShortGapsBetweenWordsAreNoPause() {
        var rule = SpeechPauseRule()
        for _ in 0..<10 {
            for level: Float in [-30, -60, -60, -60] {
                XCTAssertFalse(rule.isPause(level: level, threshold: -45))
            }
        }
    }

    /// Wer sofort losspricht, hebt die Stille-Schwelle an. Etwas leiseres
    /// Weitersprechen darf dann nicht als Pause gelten.
    func testSlightlyQuieterSpeechIsNoPause() {
        var rule = SpeechPauseRule()
        XCTAssertFalse(rule.isPause(level: -19, threshold: -20))
        for _ in 0..<20 {
            XCTAssertFalse(rule.isPause(level: -26, threshold: -20))
        }
    }

    /// WhisperKit überspringt sehr kurze Aufnahmen und den Rest hinter dem
    /// letzten 30-Sekunden-Fenster, wenn er unter 1 s lang ist.
    func testPaddingKeepsShortAndLongRecordingsComplete() {
        XCTAssertEqual(WhisperTranscriber.padded(tone(0.5, amplitude: 0.1)).count, 24_000)
        XCTAssertEqual(WhisperTranscriber.padded(tone(10, amplitude: 0.1)).count, 160_000)
        XCTAssertEqual(WhisperTranscriber.padded(tone(30.5, amplitude: 0.1)).count, 504_000)
    }
}
