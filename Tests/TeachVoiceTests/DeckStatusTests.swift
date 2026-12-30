import XCTest
@testable import TeachVoice

/// Zahlen des Kartenstapels auf dem Startscreen.
final class DeckStatusTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    /// 2026-12-30, 12:00 Uhr in Berlin.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12))!
    }

    private func newCard(dueAt: Date? = nil) -> Flashcard {
        Flashcard(
            id: UUID(), subfolderId: UUID(), userId: UUID(),
            question: "Q", answer: "A", position: 0,
            createdAt: Date(), updatedAt: Date(),
            srsDueAt: dueAt
        )
    }

    private func learnedCard(dueInDays days: Double) -> Flashcard {
        Flashcard(
            id: UUID(), subfolderId: UUID(), userId: UUID(),
            question: "Q", answer: "A", position: 0,
            createdAt: Date(), updatedAt: Date(),
            srsDueAt: now.addingTimeInterval(days * 86_400),
            srsLastReviewedAt: now.addingTimeInterval(-5 * 86_400),
            fsrsStability: 5, fsrsDifficulty: 5
        )
    }

    func testCountsNewDueAndLearnedCards() {
        let status = DeckStatus(
            cards: [newCard(), newCard(), learnedCard(dueInDays: -1), learnedCard(dueInDays: 3)],
            now: now
        )
        XCTAssertEqual(status.total, 4)
        XCTAssertEqual(status.neu, 2)
        XCTAssertEqual(status.wiederholen, 1)
        XCTAssertEqual(status.heute, 3)
        XCTAssertEqual(status.gelernt, 2)
        XCTAssertEqual(status.learnedFraction, 0.5, accuracy: 0.0001)
    }

    func testWrongAnsweredCardIsNotLearnedButStaysDue() {
        var card = newCard()
        card.apply(FSRSScheduler.review(card.fsrsState, rating: .again, now: now.addingTimeInterval(-3_600), calendar: calendar).state)
        let status = DeckStatus(cards: [card], now: now)
        XCTAssertEqual(status.gelernt, 0)
        XCTAssertEqual(status.wiederholen, 1)
        XCTAssertEqual(status.neu, 0)
    }

    /// Die Zahl auf dem Startscreen muss genau die Runde sein, die startet --
    /// auch für Karten aus dem alten Box-System (fällig, aber ohne FSRS-Stand).
    func testTodayMatchesTheCardsASessionStartsWith() {
        let cards = [
            newCard(), newCard(dueAt: now), newCard(dueAt: now.addingTimeInterval(86_400)),
            newCard(dueAt: now.addingTimeInterval(-86_400)),
            learnedCard(dueInDays: 0), learnedCard(dueInDays: -2), learnedCard(dueInDays: 1),
        ]
        XCTAssertEqual(
            DeckStatus(cards: cards, now: now).heute,
            SpacedRepetition.sessionCards(cards, now: now).count
        )
    }

    func testEmptyDeck() {
        let status = DeckStatus(cards: [], now: now)
        XCTAssertEqual(status.heute, 0)
        XCTAssertEqual(status.learnedFraction, 0)
        XCTAssertEqual(status.stackDepth, 0)
        XCTAssertNil(status.nextDue)
        XCTAssertNil(status.nextDueText(now: now, calendar: calendar))
    }

    func testStackGetsThickerWithMoreCards() {
        func depth(_ count: Int) -> Int {
            DeckStatus(cards: (0..<count).map { _ in newCard() }, now: now).stackDepth
        }
        XCTAssertEqual(depth(0), 0)
        XCTAssertEqual(depth(1), 1)
        XCTAssertEqual(depth(15), 1)
        XCTAssertEqual(depth(16), 2)
        XCTAssertEqual(depth(40), 2)
        XCTAssertEqual(depth(41), 3)
    }

    func testBreakdownUsesSingularAndSkipsZero() {
        XCTAssertEqual(DeckStatus(cards: [newCard()], now: now).breakdown, "1 neue")
        XCTAssertEqual(
            DeckStatus(cards: [learnedCard(dueInDays: -1), newCard(), newCard()], now: now).breakdown,
            "1 Wiederholung · 2 neue"
        )
        XCTAssertEqual(
            DeckStatus(cards: [learnedCard(dueInDays: -1), learnedCard(dueInDays: -3)], now: now).breakdown,
            "2 Wiederholungen"
        )
    }

    func testNextDueTextUsesTheEarliestFutureCard() {
        let status = DeckStatus(cards: [learnedCard(dueInDays: 6), learnedCard(dueInDays: 3)], now: now)
        XCTAssertEqual(status.nextDueText(now: now, calendar: calendar), "Die nächste Karte ist in 3 Tagen dran.")

        let tomorrow = DeckStatus(cards: [learnedCard(dueInDays: 1)], now: now)
        XCTAssertEqual(tomorrow.nextDueText(now: now, calendar: calendar), "Die nächste Karte ist morgen dran.")

        let soon = DeckStatus(cards: [learnedCard(dueInDays: 0.01)], now: now)
        XCTAssertEqual(soon.nextDueText(now: now, calendar: calendar), "Die nächste Karte ist heute noch einmal dran.")
    }

    func testExamCountdown() {
        func label(_ days: Double) -> String? {
            ExamCountdown.label(for: now.addingTimeInterval(days * 86_400), now: now, calendar: calendar)
        }
        XCTAssertNil(ExamCountdown.label(for: nil, now: now, calendar: calendar))
        XCTAssertNil(label(-1))
        XCTAssertEqual(label(0), "Prüfung heute")
        XCTAssertEqual(label(1), "Prüfung morgen")
        XCTAssertEqual(label(12), "Prüfung in 12 Tagen")
    }
}
