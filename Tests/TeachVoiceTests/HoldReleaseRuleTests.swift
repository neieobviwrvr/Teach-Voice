import XCTest
import CoreGraphics
@testable import TeachVoice

/// Kreis an den Rand ziehen = überspringen mit Lösung -- aber ein leichtes
/// Abrutschen beim Nachdenken darf nie die Antwort verwerfen.
final class HoldReleaseRuleTests: XCTestCase {

    /// iPhone-Fenster in Punkten; der Kreis sitzt unten in der Mitte.
    private let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
    private let circleCenter = CGPoint(x: 196, y: 762)

    func testReleasingInTheMiddleIsNotASkip() {
        let moved = CGPoint(x: 196, y: 400)
        XCTAssertFalse(HoldReleaseRule.isInSkipZone(location: moved, start: circleCenter, bounds: bounds))
    }

    func testEveryEdgeCounts() {
        let edges = [
            CGPoint(x: 5, y: 500),     // links
            CGPoint(x: 390, y: 500),   // rechts
            CGPoint(x: 196, y: 10),    // oben
            CGPoint(x: 196, y: 845),   // unten
        ]
        for point in edges {
            XCTAssertTrue(HoldReleaseRule.isInSkipZone(location: point, start: circleCenter, bounds: bounds),
                          "Rand bei \(point) muss überspringen")
        }
    }

    func testSmallSlipNearTheBottomIsNotASkip() {
        // Kreis unten angefasst und beim Nachdenken ein Stück abgerutscht.
        let start = CGPoint(x: 196, y: 805)
        let slipped = CGPoint(x: 200, y: 840)
        XCTAssertFalse(HoldReleaseRule.isInSkipZone(location: slipped, start: start, bounds: bounds))
    }

    func testUnknownWindowNeverSkips() {
        XCTAssertFalse(HoldReleaseRule.isInSkipZone(location: CGPoint(x: 1, y: 1), start: circleCenter, bounds: .zero))
    }

    // MARK: - Überall gedrückt halten

    func testPressStartedAtTheEdgeNeedsToLeaveItFirst() {
        // Daumen liegt schon am rechten Rand und rutscht daran entlang.
        let start = CGPoint(x: 385, y: 400)
        let slid = CGPoint(x: 388, y: 500)
        XCTAssertFalse(HoldReleaseRule.isInSkipZone(location: slid, start: start, bounds: bounds, hasLeftEdge: false),
                       "Am Rand begonnen: Abrutschen darf die Antwort nicht verwerfen")
        XCTAssertTrue(HoldReleaseRule.isInSkipZone(location: slid, start: start, bounds: bounds, hasLeftEdge: true),
                      "Einmal weg vom Rand und zurück zählt")
    }

    func testCircleJumpsExactlyUnderTheFinger() {
        let circle = CGRect(x: 136, y: 702, width: 120, height: 120)
        let finger = CGPoint(x: 80, y: 300)
        let offset = HoldReleaseRule.offset(toFinger: finger, circleFrame: circle)
        XCTAssertEqual(circle.midX + offset.width, finger.x)
        XCTAssertEqual(circle.midY + offset.height, finger.y)
        XCTAssertEqual(HoldReleaseRule.offset(toFinger: finger, circleFrame: .zero), .zero,
                       "Ungemessener Kreis springt nicht irgendwohin")
    }

    func testPressOnTheCircleIsInstantElsewhereDelayed() {
        let circle = CGRect(x: 136, y: 702, width: 120, height: 120)
        XCTAssertEqual(HoldReleaseRule.pressDelay(at: CGPoint(x: 196, y: 762), circleFrame: circle), 0)
        XCTAssertEqual(HoldReleaseRule.pressDelay(at: CGPoint(x: 196, y: 300), circleFrame: circle),
                       HoldReleaseRule.anywherePressDelay, "Sonst würde jeder Tipp auf die Karte zum Halten")
        XCTAssertEqual(HoldReleaseRule.pressDelay(at: CGPoint(x: 137, y: 703), circleFrame: circle),
                       HoldReleaseRule.anywherePressDelay, "Ecke des Rahmens liegt außerhalb des Kreises")
    }

    func testButtonsAreExcludedFromHolding() {
        let zones = HoldExclusionZones()
        zones.update("fertig", frame: CGRect(x: 16, y: 500, width: 360, height: 50))
        XCTAssertTrue(zones.contains(CGPoint(x: 100, y: 520)))
        XCTAssertFalse(zones.contains(CGPoint(x: 100, y: 300)))
        zones.update("fertig", frame: CGRect(x: 16, y: 200, width: 360, height: 50))
        XCTAssertFalse(zones.contains(CGPoint(x: 100, y: 520)), "Nach dem Scrollen gilt der neue Rahmen")
    }

    func testReleaseDecision() {
        XCTAssertEqual(HoldReleaseRule.release(heldFor: 2, inSkipZone: false), .submit)
        XCTAssertEqual(HoldReleaseRule.release(heldFor: 1.2, inSkipZone: false), .submit)
        XCTAssertEqual(HoldReleaseRule.release(heldFor: 1.0, inSkipZone: false), .tap,
                       "Versehentlicher Druck unter 1,2 s gibt nichts ab")
        XCTAssertEqual(HoldReleaseRule.release(heldFor: 0.2, inSkipZone: false), .tap,
                       "Kurzes Antippen gibt nichts ab")
        XCTAssertEqual(HoldReleaseRule.release(heldFor: 0.3, inSkipZone: true), .skipWithSolution,
                       "Schnelles Wegwischen an den Rand überspringt auch")
        XCTAssertEqual(HoldReleaseRule.release(heldFor: 30, inSkipZone: true), .skipWithSolution)
    }
}
