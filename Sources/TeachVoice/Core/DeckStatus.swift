import Foundation

/// Stand eines Kartenstapels (Ordner oder Unterordner) für Startscreen und
/// Listen: Was ist heute dran, was ist schon gelernt?
///
/// `heute` zählt exakt die Karten, mit denen eine Spaced-Repetition-Runde
/// startet (`SpacedRepetition.sessionCards`) -- `DeckStatusTests` hält beides
/// zusammen.
struct DeckStatus: Equatable {
    let total: Int
    /// Heute dran und noch nie bewertet.
    let neu: Int
    /// Heute dran und schon einmal abgefragt (fällig oder überfällig).
    let wiederholen: Int
    /// Schon abgefragt und zuletzt gewusst (nicht "Falsch").
    let gelernt: Int
    /// Wann die nächste noch nicht fällige Karte dran ist.
    let nextDue: Date?

    var heute: Int { neu + wiederholen }

    var learnedFraction: Double {
        total == 0 ? 0 : Double(gelernt) / Double(total)
    }

    /// Wie viele Karten unter der obersten Karte hervorschauen: je mehr heute
    /// dran ist, desto dicker der Stapel.
    var stackDepth: Int {
        switch heute {
        case 0: return 0
        case ...15: return 1
        case ...40: return 2
        default: return 3
        }
    }

    init(cards: [Flashcard], now: Date = Date()) {
        var neu = 0
        var wiederholen = 0
        var gelernt = 0
        var nextDue: Date?
        for card in cards {
            let state = card.fsrsState
            let isNew = state.isNew
            if !isNew && !state.isForgotten { gelernt += 1 }
            if let due = card.srsDueAt, due > now {
                nextDue = min(nextDue ?? due, due)
            } else if isNew {
                neu += 1
            } else {
                wiederholen += 1
            }
        }
        total = cards.count
        self.neu = neu
        self.wiederholen = wiederholen
        self.gelernt = gelernt
        self.nextDue = nextDue
    }

    /// "16 Wiederholungen · 7 neue".
    var breakdown: String {
        var parts: [String] = []
        if wiederholen > 0 { parts.append(wiederholen == 1 ? "1 Wiederholung" : "\(wiederholen) Wiederholungen") }
        if neu > 0 { parts.append(neu == 1 ? "1 neue" : "\(neu) neue") }
        return parts.joined(separator: " · ")
    }

    /// Wann es weitergeht, gerechnet in Lerntagen (Grenze 4 Uhr) wie FSRS.
    func nextDueText(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let nextDue else { return nil }
        let days = FSRSScheduler.learningDay(nextDue, calendar: calendar) - FSRSScheduler.learningDay(now, calendar: calendar)
        switch days {
        case ...0: return "Die nächste Karte ist heute noch einmal dran."
        case 1: return "Die nächste Karte ist morgen dran."
        default: return "Die nächste Karte ist in \(days) Tagen dran."
        }
    }
}

/// Kurztext zum Prüfungstermin eines Ordners.
enum ExamCountdown {
    /// `nil` ohne Termin oder wenn die Prüfung vorbei ist.
    static func label(for exam: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let exam else { return nil }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: exam)
        ).day ?? 0
        switch days {
        case ..<0: return nil
        case 0: return "Prüfung heute"
        case 1: return "Prüfung morgen"
        default: return "Prüfung in \(days) Tagen"
        }
    }
}
