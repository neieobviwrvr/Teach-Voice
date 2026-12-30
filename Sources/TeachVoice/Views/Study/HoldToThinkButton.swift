import SwiftUI
import UIKit

/// Wie der "Halten zum Nachdenken"-Kreis losgelassen wurde.
enum HoldRelease: Equatable {
    /// Nur kurz angetippt -- zählt nicht, Aufnahme läuft normal weiter.
    case tap
    /// Lange genug gehalten -> sofort auswerten (wie "Fertig").
    case submit
    /// An einen Bildschirmrand gezogen -> Karte überspringen (zählt als
    /// falsch) und die Rückseite mit der Lösung zeigen.
    case skipWithSolution
}

/// Reine Entscheidungslogik des Kreises, ohne View -- testbar
/// (`HoldReleaseRuleTests`).
enum HoldReleaseRule {
    /// Kürzer gehalten = nur angetippt (zählt nicht).
    /// 1,2 statt anfangs 0,5 s (Simon, 2026-11-22): seit man überall drücken
    /// kann, soll ein versehentlicher Druck keine Antwort abgeben.
    static let minimumHold: TimeInterval = 1.2
    /// So nah (pt) muss der Finger an einen Bildschirmrand, damit Loslassen
    /// überspringt.
    static let edgeMargin: CGFloat = 28
    /// Mindestweg (pt) seit dem Drücken. Der Kreis sitzt schon nah am unteren
    /// Rand -- ohne Mindestweg würde ein leichtes Abrutschen des Fingers beim
    /// Nachdenken die Karte überspringen und die Antwort verwerfen.
    static let minimumTravel: CGFloat = 50
    /// Außerhalb des Kreises wird ein Druck erst nach dieser Zeit zum Halten.
    /// Kürzere Tipps (Karte umdrehen) und Wischen (Scrollen) bleiben normal.
    static let anywherePressDelay: TimeInterval = 0.25

    /// Liegt der Punkt (Fensterkoordinaten) am Rand des Fensters?
    static func isNearEdge(_ location: CGPoint, bounds: CGRect) -> Bool {
        guard bounds.width > 0, bounds.height > 0 else { return false }
        return location.x <= bounds.minX + edgeMargin
            || location.x >= bounds.maxX - edgeMargin
            || location.y <= bounds.minY + edgeMargin
            || location.y >= bounds.maxY - edgeMargin
    }

    /// Liegt der Finger im Überspringen-Bereich an einem der vier Ränder?
    /// `hasLeftEdge`: Seit man überall drücken kann, kann ein Druck schon am
    /// Rand beginnen. Dann zählt der Rand erst, wenn der Finger ihn einmal
    /// verlassen hat -- sonst würde Abrutschen am Rand die Antwort verwerfen.
    static func isInSkipZone(location: CGPoint, start: CGPoint, bounds: CGRect,
                             hasLeftEdge: Bool = true) -> Bool {
        guard hasLeftEdge, isNearEdge(location, bounds: bounds) else { return false }
        return hypot(location.x - start.x, location.y - start.y) >= minimumTravel
    }

    /// Auf dem Kreis selbst gilt ein Druck sofort, überall sonst nach
    /// `anywherePressDelay`.
    static func pressDelay(at location: CGPoint, circleFrame: CGRect) -> TimeInterval {
        guard !circleFrame.isEmpty else { return anywherePressDelay }
        let distance = hypot(location.x - circleFrame.midX, location.y - circleFrame.midY)
        return distance <= circleFrame.width / 2 ? 0 : anywherePressDelay
    }

    /// Verschiebung, die die Mitte des Kreises genau unter den Finger setzt.
    static func offset(toFinger location: CGPoint, circleFrame: CGRect) -> CGSize {
        guard !circleFrame.isEmpty else { return .zero }
        return CGSize(width: location.x - circleFrame.midX, height: location.y - circleFrame.midY)
    }

    /// Rand schlägt Haltedauer: auch ein schnelles Wegwischen an den Rand
    /// überspringt.
    static func release(heldFor seconds: TimeInterval, inSkipZone: Bool,
                        minimumHold: TimeInterval = HoldReleaseRule.minimumHold) -> HoldRelease {
        if inSkipZone { return .skipWithSolution }
        return seconds >= minimumHold ? .submit : .tap
    }
}

/// Bereiche, in denen ein Druck NICHT zum Halten wird (Fertig, Überspringen),
/// damit ein etwas langsamer Tipp dort nicht verschluckt wird. Bewusst eine
/// Klasse ohne `@Published`: die Rahmen ändern sich bei jedem Scrollen und
/// sollen die Ansicht dabei nicht neu zeichnen.
final class HoldExclusionZones {
    private var frames: [String: CGRect] = [:]

    func update(_ key: String, frame: CGRect) {
        frames[key] = frame
    }

    func contains(_ point: CGPoint) -> Bool {
        frames.values.contains { $0.contains(point) }
    }
}

extension View {
    /// Meldet den Rahmen der Ansicht in Fensterkoordinaten.
    func trackGlobalFrame(_ update: @escaping (CGRect) -> Void) -> some View {
        background(
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Color.clear
                    .onAppear { update(frame) }
                    .onChange(of: frame) { _, newFrame in update(newFrame) }
            }
        )
    }
}

/// Erkennt das Gedrückthalten auf dem ganzen Bildschirm. UIKit statt SwiftUI:
/// der Recognizer hängt am Fenster, liefert die Fingerposition schon beim
/// Start und lässt kurze Tipps und das Scrollen unberührt. Solange die Ansicht
/// da ist (nur beim Zuhören), ist er aktiv.
private struct HoldAnywhereGesture: UIViewRepresentable {
    let circleFrame: CGRect
    let exclusions: HoldExclusionZones
    let onBegan: (_ location: CGPoint, _ bounds: CGRect, _ delay: TimeInterval) -> Void
    let onMoved: (CGPoint) -> Void
    let onEnded: (_ cancelled: Bool) -> Void

    final class AnchorView: UIView {
        var onWindowChange: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: HoldAnywhereGesture
        weak var anchor: UIView?
        private let recognizer = UILongPressGestureRecognizer(target: nil, action: nil)

        init(parent: HoldAnywhereGesture) {
            self.parent = parent
            super.init()
            recognizer.addTarget(self, action: #selector(handle(_:)))
            recognizer.delegate = self
            recognizer.minimumPressDuration = HoldReleaseRule.anywherePressDelay
        }

        func attach(to window: UIWindow?) {
            guard recognizer.view !== window else { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }

        @objc private func handle(_ recognizer: UILongPressGestureRecognizer) {
            guard let window = recognizer.view as? UIWindow else { return }
            let location = recognizer.location(in: window)
            switch recognizer.state {
            case .began:
                parent.onBegan(location, window.bounds, recognizer.minimumPressDuration)
            case .changed:
                parent.onMoved(location)
            case .ended:
                parent.onMoved(location)
                parent.onEnded(false)
            case .cancelled:
                parent.onEnded(true)
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // Ein zweiter Finger während des Haltens bleibt frei, z.B. für "Fertig".
            guard recognizer.state == .possible, let window = recognizer.view as? UIWindow else { return false }
            let location = touch.location(in: window)
            guard !parent.exclusions.contains(location),
                  !isInNavigationBar(touch.view),
                  !isCoveredByPresentation else { return false }
            recognizer.minimumPressDuration = HoldReleaseRule.pressDelay(at: location, circleFrame: parent.circleFrame)
            return true
        }

        /// Scrollen darf parallel starten (bewegt sich der Finger früh, gilt
        /// es nicht als Halten). Die Zurück-Wischgeste vom linken Rand nicht:
        /// sie würde beim Ziehen des Kreises die Lern-Session verlassen.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIScreenEdgePanGestureRecognizer)
        }

        private func isInNavigationBar(_ view: UIView?) -> Bool {
            var current = view
            while let candidate = current {
                if candidate is UINavigationBar { return true }
                current = candidate.superview
            }
            return false
        }

        /// Liegt ein Dialog oder Sheet über dem Lern-Bildschirm?
        private var isCoveredByPresentation: Bool {
            guard let anchor else { return false }
            let controller = sequence(first: anchor as UIResponder, next: { $0.next })
                .first { $0 is UIViewController } as? UIViewController
            return controller?.presentedViewController != nil
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        let coordinator = context.coordinator
        coordinator.anchor = view
        view.onWindowChange = { [weak coordinator] window in coordinator?.attach(to: window) }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        uiView.onWindowChange = nil
        coordinator.attach(to: nil)
    }
}

/// Runder "Halten zum Nachdenken"-Button für den Sprach-Modus (Simons Idee):
/// Solange man gedrückt hält, endet die Aufnahme nicht durch Stille -- man
/// kann in Ruhe nachdenken und dabei schon sprechen. Gedrückt halten geht
/// ÜBERALL auf dem Bildschirm (Simon, 2026-11-22): der Kreis springt von
/// seinem Platz direkt unter den Finger und folgt ihm. Loslassen wertet sofort
/// aus (wie "Fertig" bzw. die abgelaufene Denkpause), danach federt der Kreis
/// an seinen Platz zurück.
///
/// An einen Bildschirmrand gezogen (egal welcher, Simons Wunsch 2026-11-20)
/// wird der Kreis rot; Loslassen dort überspringt die Karte (zählt als
/// falsch) und zeigt die Rückseite mit der Lösung. Zurückziehen bricht das ab.
///
/// Kurzes Antippen (unter `HoldReleaseRule.minimumHold`) zählt bewusst nicht, damit keine
/// Antwort aus Versehen abgegeben wird -- dann erscheint nur der Hinweis
/// "Gedrückt halten" und die Aufnahme läuft normal weiter.
struct HoldToThinkButton: View {
    /// 120 statt anfangs 96 pt (Simon, 2026-11-20: "größer").
    static let diameter: CGFloat = 120

    let exclusions: HoldExclusionZones
    let onHoldStart: () -> Void
    let onHoldEnd: (HoldRelease) -> Void

    /// Wo der Finger gerade ist, `nil` = nicht gedrückt.
    @State private var fingerLocation: CGPoint?
    @State private var pressOrigin: CGPoint = .zero
    /// Siehe `HoldReleaseRule.isInSkipZone`.
    @State private var hasLeftEdge = true
    @State private var pressStart: Date?
    @State private var windowBounds: CGRect = .zero
    /// Fester Platz des Kreises in Fensterkoordinaten.
    @State private var homeFrame: CGRect = .zero
    @State private var showTapHint = false
    @State private var hintTask: Task<Void, Never>?

    private var isPressed: Bool { fingerLocation != nil }

    private var inSkipZone: Bool {
        guard let fingerLocation else { return false }
        return HoldReleaseRule.isInSkipZone(location: fingerLocation, start: pressOrigin,
                                            bounds: windowBounds, hasLeftEdge: hasLeftEdge)
    }

    private var fingerOffset: CGSize {
        guard let fingerLocation else { return .zero }
        return HoldReleaseRule.offset(toFinger: fingerLocation, circleFrame: homeFrame)
    }

    private var caption: String {
        if showTapHint { return "Gedrückt halten" }
        if inSkipZone { return "Loslassen = überspringen + Lösung" }
        return isPressed ? "Loslassen = auswerten" : "Überall gedrückt halten zum Nachdenken"
    }

    private var circleColor: Color {
        if inSkipZone { return Theme.falsch.fill }
        return isPressed ? Theme.marker : Theme.accentFill
    }

    private var symbolColor: Color {
        if inSkipZone { return Theme.falsch.onFill }
        return isPressed ? Theme.onMarker : .white
    }

    private var captionColor: Color {
        if showTapHint { return Theme.teilweise.text }
        return inSkipZone ? Theme.falsch.text : Color.secondary
    }

    var body: some View {
        VStack(spacing: 18) {
            Text(caption)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(captionColor)
                .multilineTextAlignment(.center)
            circle
        }
        .frame(maxWidth: .infinity)
        .background(
            HoldAnywhereGesture(
                circleFrame: homeFrame,
                exclusions: exclusions,
                onBegan: { location, bounds, delay in pressStarted(at: location, bounds: bounds, delay: delay) },
                onMoved: { location in fingerMoved(to: location) },
                onEnded: { cancelled in pressEnded(cancelled: cancelled) }
            )
        )
    }

    private var circle: some View {
        ZStack {
            Circle()
                .fill(circleColor)
                .shadow(color: .black.opacity(isPressed ? 0.25 : 0), radius: 12, y: 4)
            VStack(spacing: 2) {
                if inSkipZone {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 36, weight: .semibold))
                    Text("Überspringen")
                        .font(.caption.bold())
                } else {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 40, weight: .semibold))
                        .symbolEffect(.pulse, isActive: isPressed)
                    if isPressed, let pressStart {
                        TimelineView(.periodic(from: pressStart, by: 1)) { context in
                            Text(Self.elapsedLabel(context.date.timeIntervalSince(pressStart)))
                                .font(.subheadline.monospacedDigit().bold())
                        }
                    }
                }
            }
            .foregroundStyle(symbolColor)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        // Heller Ring nur in Ruhe; negatives Padding ändert die Größe nicht.
        .background {
            Circle()
                .fill(Theme.accentSoft)
                .padding(-10)
                .opacity(isPressed ? 0 : 1)
        }
        .scaleEffect(isPressed ? 1.12 : 1)
        // Die Animationen stehen bewusst VOR dem Offset: der Sprung unter den
        // Finger und das Mitziehen laufen ohne Verzögerung, nur das
        // Zurückfedern wird in `pressEnded` animiert.
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isPressed)
        .animation(.easeOut(duration: 0.15), value: inSkipZone)
        .offset(fingerOffset)
        // Nach dem Offset: misst den festen Platz, nicht die Fingerposition.
        .trackGlobalFrame { homeFrame = $0 }
        .sensoryFeedback(.impact(weight: .medium), trigger: isPressed)
        // Spürbar, sobald Loslassen überspringen würde -- auch wer beim
        // Nachdenken nicht hinschaut, merkt es.
        .sensoryFeedback(.warning, trigger: inSkipZone) { _, entered in entered }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Halten zum Nachdenken")
        .accessibilityHint("Solange du irgendwo auf dem Bildschirm hältst, endet die Aufnahme nicht durch Stille. Beim Loslassen wird ausgewertet. An den Bildschirmrand gezogen wird die Karte übersprungen und die Lösung gezeigt.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Überspringen und Lösung zeigen") {
            onHoldEnd(.skipWithSolution)
        }
    }

    /// `delay`: so lange lag der Finger schon, bevor das Halten erkannt wurde.
    /// Zählt zur Haltedauer, damit überall dieselbe Mindestzeit gilt.
    private func pressStarted(at location: CGPoint, bounds: CGRect, delay: TimeInterval) {
        hintTask?.cancel()
        showTapHint = false
        pressStart = Date().addingTimeInterval(-delay)
        windowBounds = bounds
        pressOrigin = location
        hasLeftEdge = !HoldReleaseRule.isNearEdge(location, bounds: bounds)
        // Ohne Animation: der Kreis springt direkt unter den Finger.
        withTransaction(Transaction(animation: nil)) {
            fingerLocation = location
        }
        onHoldStart()
    }

    private func fingerMoved(to location: CGPoint) {
        if !HoldReleaseRule.isNearEdge(location, bounds: windowBounds) { hasLeftEdge = true }
        fingerLocation = location
    }

    /// `cancelled`: das System hat die Geste abgebrochen (z.B. Anruf). Dann
    /// wird nichts abgegeben, die Aufnahme läuft normal weiter.
    private func pressEnded(cancelled: Bool) {
        let held = pressStart.map { Date().timeIntervalSince($0) } ?? 0
        let inZone = inSkipZone
        pressStart = nil
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
            fingerLocation = nil
        }
        guard !cancelled else {
            onHoldEnd(.tap)
            return
        }
        let release = HoldReleaseRule.release(heldFor: held, inSkipZone: inZone)
        onHoldEnd(release)
        guard release == .tap else { return }
        showTapHint = true
        hintTask?.cancel()
        hintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { showTapHint = false }
        }
    }

    /// "0:07", "1:23". `nonisolated`, damit Tests sie direkt aufrufen können
    /// (Views sind seit dem iOS-18-SDK MainActor-gebunden).
    nonisolated static func elapsedLabel(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
