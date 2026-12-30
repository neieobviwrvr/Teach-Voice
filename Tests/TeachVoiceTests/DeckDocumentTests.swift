import XCTest
@testable import TeachVoice

/// Dokument mit allen Fragen und Antworten eines Decks.
final class DeckDocumentTests: XCTestCase {
    private let first = UUID()
    private let second = UUID()

    private func card(_ question: String, in subfolder: UUID) -> Flashcard {
        Flashcard(
            id: UUID(), subfolderId: subfolder, userId: UUID(),
            question: question, answer: "A", position: 0,
            createdAt: Date(), updatedAt: Date()
        )
    }

    func testOneSectionPerSubfolderInOrder() {
        let cards = [card("1", in: first), card("2", in: first), card("3", in: second)]
        let sections = DeckDocument.sections(for: cards, titles: [first: "Kapitel 1", second: "Kapitel 2"])
        XCTAssertEqual(sections.map(\.id), [first, second])
        XCTAssertEqual(sections.map(\.title), ["Kapitel 1", "Kapitel 2"])
        XCTAssertEqual(sections.flatMap(\.cards), cards)
    }

    /// Während der Runde geänderte und neue Karten stehen im Dokument.
    func testLoadedCardsWinOverSessionSnapshot() {
        let old = card("alt", in: first)
        var edited = old
        edited.question = "neu"
        let added = card("dazu", in: first)
        let sections = DeckDocument.sections(for: [old], loaded: [first: [edited, added]])
        XCTAssertEqual(sections.flatMap(\.cards).map(\.question), ["neu", "dazu"])
    }

    func testEmptySubfoldersAreLeftOut() {
        XCTAssertTrue(DeckDocument.sections(for: []).isEmpty)
        XCTAssertTrue(DeckDocument.sections(for: [card("1", in: first)], loaded: [first: []]).isEmpty)
    }
}
