import Foundation

/// Findet in einer Aufnahme die Stelle, an der gesprochen wird, und schneidet
/// die Stille davor und danach ab. Whisper versucht sich sonst an der Stille
/// (WhisperKit erkennt "hier spricht niemand" nicht), braucht dafür mehrere
/// Durchgänge und erfindet manchmal Text.
///
/// Im Zweifel bleibt mehr stehen: lieber etwas Rauschen mitschicken als ein
/// leises Wort verlieren.
enum SpeechActivity {
    static let sampleRate = 16_000

    /// 50 ms.
    private static let frameLength = 800
    private static let frameSeconds = 0.05
    /// So viel lauter als das Grundrauschen muss Sprache sein.
    private static let marginDB: Float = 8
    /// Leiser wird das Grundrauschen nicht angesetzt (z.B. bei reinen Nullen
    /// am Aufnahmestart), sonst gälte jedes Rascheln als Sprache.
    private static let minFloorDB: Float = -65
    /// Ein einzelnes Klicken ist noch keine Sprache.
    private static let minSpeechFrames = 3
    /// 0,6 s bleiben vor und nach dem Sprechen stehen. Deutlich unter 1 s,
    /// weil WhisperKit für einen längeren Rest einen weiteren Durchgang startet.
    private static let padding = 9_600
    /// Ab dieser Länge enthält ein Teil genug Lücken, um sein Grundrauschen
    /// selbst zu bestimmen. Kürzere nehmen auch das der früheren Teile.
    private static let minFramesForOwnFloor = 60

    struct Speech: Equatable {
        /// Die Aufnahme ohne Stille am Anfang und Ende.
        let samples: [Float]
        /// Wie lange darin tatsächlich gesprochen wird.
        let seconds: Double
        let floorDB: Float
    }

    /// `nil`: hier spricht niemand, soweit erkennbar.
    static func speech(in samples: [Float], knownFloor: Float?) -> Speech? {
        let levels = frameLevels(of: samples)
        guard !levels.isEmpty else { return nil }

        var floor = levels.sorted()[levels.count / 10]
        if levels.count < minFramesForOwnFloor, let knownFloor {
            floor = min(floor, knownFloor)
        }
        floor = max(floor, minFloorDB)

        let threshold = floor + marginDB
        let active = levels.indices.filter { levels[$0] > threshold }
        guard active.count >= minSpeechFrames, let first = active.first, let last = active.last else { return nil }

        let start = max(0, first * frameLength - padding)
        let end = min(samples.count, (last + 1) * frameLength + padding)
        return Speech(
            samples: Array(samples[start..<end]),
            seconds: Double(active.count) * frameSeconds,
            floorDB: floor
        )
    }

    private static func frameLevels(of samples: [Float]) -> [Float] {
        var levels: [Float] = []
        levels.reserveCapacity(samples.count / frameLength + 1)
        var start = 0
        while start < samples.count {
            let end = min(start + frameLength, samples.count)
            var sum: Float = 0
            for index in start..<end {
                sum += samples[index] * samples[index]
            }
            let power = max(sum / Float(end - start), 1e-10)
            levels.append(10 * log10(power))
            start = end
        }
        return levels
    }
}

/// Wann `AudioRecorder` den bisherigen Teil abschließt, damit er schon
/// erkannt werden kann, während der User nachdenkt oder weiterspricht: nach
/// einer echten Sprechpause. Rein, damit ohne Mikrofon testbar.
struct SpeechPauseRule {
    /// Messungen in Folge (je 0,2 s), die leise sein müssen: 0,8 s.
    static let quietReadings = 4
    /// So viel leiser als die lauteste Stelle muss es sein. Liegt die
    /// Stille-Schwelle zu hoch (weil in der ersten Sekunde schon gesprochen
    /// wurde), würde sonst mitten im Satz getrennt.
    static let dropDB: Float = 10

    private var loudest: Float = -160
    private var quiet = 0
    private var hasSpeech = false

    /// `true` genau einmal pro Pause, und nur wenn davor gesprochen wurde.
    mutating func isPause(level: Float, threshold: Float) -> Bool {
        if level >= threshold {
            hasSpeech = true
            loudest = max(loudest, level)
            quiet = 0
            return false
        }
        guard hasSpeech, level <= loudest - Self.dropDB else {
            quiet = 0
            return false
        }
        quiet += 1
        guard quiet >= Self.quietReadings else { return false }
        quiet = 0
        hasSpeech = false
        return true
    }
}
