import SwiftUI

// Wiederverwendbare Bausteine im Stil von `Theme`.

// MARK: - Buttons

enum ActionKind {
    /// Die eine wichtigste Aktion eines Bildschirms.
    case primary
    case secondary
    /// Nur Text, für Nebensachen.
    case quiet
}

/// Aussehen eines Aktions-Buttons. Als Modifier, damit auch das Label eines
/// `Menu` genauso aussehen kann (`actionSurface`).
private struct ActionSurface: ViewModifier {
    let kind: ActionKind

    private var foreground: Color {
        kind == .primary ? .white : Theme.accent
    }

    private var fill: Color {
        switch kind {
        case .primary: return Theme.accentFill
        case .secondary: return Theme.accentSoft
        case .quiet: return .clear
        }
    }

    func body(content: Content) -> some View {
        content
            .font(kind == .quiet ? Font.subheadline.weight(.semibold) : Font.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: kind == .quiet ? 44 : 52)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
    }
}

extension View {
    func actionSurface(_ kind: ActionKind) -> some View {
        modifier(ActionSurface(kind: kind))
    }
}

/// Breiter Aktions-Button. In einer Liste nötig statt des Standard-Stils:
/// nur mit eigenem Stil reagiert jeder Button einer Zeile einzeln.
struct ActionButtonStyle: ButtonStyle {
    var kind: ActionKind = .primary

    func makeBody(configuration: Configuration) -> some View {
        PressFeedback(isPressed: configuration.isPressed) {
            configuration.label.actionSurface(kind)
        }
    }
}

/// Bewertungs-Button (Falsch/Teilweise/Richtig bzw. Nochmal … Einfach).
/// `isProminent` = von der KI vorgeschlagen, gefüllt statt getönt.
struct JudgementButtonStyle: ButtonStyle {
    let tone: JudgementTone
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        PressFeedback(isPressed: configuration.isPressed) {
            configuration.label
                .multilineTextAlignment(.center)
                .foregroundStyle(isProminent ? tone.onFill : tone.text)
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 62)
                .background(isProminent ? tone.fill : tone.fill.opacity(0.16), in: shape)
                .contentShape(shape)
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
    }
}

/// Große antippbare Fläche (z.B. die Kacheln der Moduswahl), ohne eigene Optik.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressFeedback(isPressed: configuration.isPressed) { configuration.label }
    }
}

/// Gemeinsame Reaktion auf Drücken und Deaktiviert-Sein. Eigene View, weil
/// `isEnabled` nur in einer View zuverlässig aus der Umgebung kommt.
private struct PressFeedback<Label: View>: View {
    let isPressed: Bool
    let label: Label

    @Environment(\.isEnabled) private var isEnabled

    init(isPressed: Bool, @ViewBuilder label: () -> Label) {
        self.isPressed = isPressed
        self.label = label()
    }

    var body: some View {
        label
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: isPressed)
    }
}

// MARK: - Textmarker

/// Ein Strich mit dem Textmarker: leicht schräg, Enden nicht ganz gerade.
struct MarkerStroke: Shape {
    func path(in rect: CGRect) -> Path {
        let slant = min(rect.height * 0.12, rect.width * 0.12)
        let bow = rect.height * 0.04
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + slant, y: rect.minY + bow * 2))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.midX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - slant, y: rect.maxY - bow * 2))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY),
            control: CGPoint(x: rect.midX, y: rect.maxY)
        )
        path.closeSubpath()
        return path
    }
}

/// Kleine markierte Zahl: so viele Karten sind heute dran.
struct DueChip: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.subheadline.weight(.bold).monospacedDigit())
            .foregroundStyle(Theme.onMarker)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(minWidth: 34)
            .background { MarkerStroke().fill(Theme.marker) }
            .accessibilityLabel(count == 1 ? "1 Karte heute dran" : "\(count) Karten heute dran")
    }
}

// MARK: - Zeilen

/// Wie viel von einem Kartenstapel schon gelernt ist.
struct LearnedRing: View {
    let fraction: Double

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 32

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.track, lineWidth: 5)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(2.5)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Zeile für einen Unterordner: Lernfortschritt, Name, Kartenzahl und wie
/// viele Karten heute dran sind. `status` nil = Karten noch nicht geladen.
struct DeckRow: View {
    let title: String
    let status: DeckStatus?
    var isBusy = false

    private var subtitle: String {
        guard let status else { return "00 Karten" }
        switch status.total {
        case 0: return "Noch keine Karten"
        case 1: return "1 Karte"
        default: return "\(status.total) Karten"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            LearnedRing(fraction: status?.learnedFraction ?? 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .redacted(reason: status == nil ? .placeholder : [])
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var trailing: some View {
        if isBusy {
            ProgressView()
        } else if let status, status.heute > 0 {
            DueChip(count: status.heute)
        } else if let status, status.total > 0 {
            Image(systemName: "checkmark")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Theme.richtig.text)
                .accessibilityLabel("Für heute fertig")
        }
    }
}

/// Symbol in einer getönten Kachel, für Zeilen in Listen.
struct IconTile: View {
    let symbol: String
    var isMuted = false

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 38

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(isMuted ? Color.secondary : Theme.accent)
            .frame(width: size, height: size)
            .background(
                isMuted ? Color.secondary.opacity(0.12) : Theme.accentSoft,
                in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// Symbolkachel + Text, für Zeilen in Einstellungen.
struct IconRowLabel: View {
    let title: String
    let symbol: String
    var isMuted = false

    init(_ title: String, symbol: String, isMuted: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.isMuted = isMuted
    }

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: symbol, isMuted: isMuted)
            Text(title)
                .foregroundStyle(isMuted ? Color.secondary : Color.primary)
        }
    }
}

/// Überschrift eines Listenabschnitts, wahlweise mit einem Link rechts.
struct ListSectionHeader<Trailing: View>: View {
    let title: String
    let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(Color.primary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing
        }
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))
    }
}

extension ListSectionHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

/// Beschriftung für den Link in einem `ListSectionHeader`.
struct HeaderLinkLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

// MARK: - Lernansichten

/// Fortschritt einer Runde: dünner Balken und "Karte 4 von 14".
struct SessionProgressHeader: View {
    let queue: StudyQueue

    private var fraction: Double {
        guard queue.cardCount > 0 else { return 0 }
        return min(1, Double(queue.seenCount) / Double(queue.cardCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: fraction)
                .tint(Theme.accent)
                .accessibilityHidden(true)
            Text(queue.progressText)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Color.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Kopfzeile einer Karteikarte mit der Linie darunter, wie auf Papier.
struct CardFaceHeader<Trailing: View>: View {
    let title: String
    let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                Spacer(minLength: 0)
                trailing
                    .font(.footnote)
            }
            .foregroundStyle(Color.secondary)
            CardLine()
        }
    }
}

extension CardFaceHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

/// Feine Tintenlinie auf einer Karte.
struct CardLine: View {
    var body: some View {
        Rectangle()
            .fill(Theme.accent.opacity(0.22))
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// Leiste unten im Daumenbereich für die Aktionen einer Lernansicht.
struct BottomActionBar<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 6) { content }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background(Theme.background)
    }
}

extension GradingResult.Urteil {
    var tone: JudgementTone {
        switch self {
        case .richtig: return Theme.richtig
        case .teilweise: return Theme.teilweise
        case .falsch: return Theme.falsch
        }
    }

    var symbol: String {
        switch self {
        case .richtig: return "checkmark.circle.fill"
        case .teilweise: return "circle.lefthalf.filled"
        case .falsch: return "xmark.circle.fill"
        }
    }
}

extension GradingResult.Punkt.Status {
    var tone: JudgementTone {
        switch self {
        case .getroffen: return Theme.richtig
        case .teilweise: return Theme.teilweise
        case .fehlt: return Theme.falsch
        }
    }
}

extension FSRSRating {
    var tone: JudgementTone {
        switch self {
        case .again: return Theme.falsch
        case .hard: return Theme.teilweise
        case .good: return Theme.neutral
        case .easy: return Theme.richtig
        }
    }
}

// MARK: - Hinweise

/// Schwebender Hinweis oben, solange etwas im Hintergrund läuft.
struct ProgressCapsule: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 4)
        .padding(.horizontal)
    }
}

// MARK: - Kartenstapel als Bild

/// Kleiner Kartenstapel mit Symbol, z.B. im Podcast-Player und beim Anmelden.
struct CardStackArtwork: View {
    let symbol: String
    var size: CGFloat = 132
    var isAnimating = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
        ZStack {
            shape
                .fill(Theme.stackEdges[1])
                .frame(width: size * 0.8, height: size)
                .offset(y: size * 0.14)
            shape
                .fill(Theme.stackEdges[0])
                .frame(width: size * 0.9, height: size)
                .offset(y: size * 0.07)
            shape
                .fill(Theme.accentFill)
                .frame(width: size, height: size)
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.variableColor.iterative, isActive: isAnimating)
        }
        .padding(.bottom, size * 0.14)
        .accessibilityHidden(true)
    }
}
