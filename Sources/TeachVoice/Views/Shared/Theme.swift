import SwiftUI
import UIKit

/// Farben und Maße der App an EINEM Ort (Redesign, Simon 2026-12-30).
///
/// Idee: Füllertinte und Textmarker auf Karteikarten.
/// - `accent`/`accentFill` (Königsblau) = alles, was man antippen kann.
/// - `marker` (Textmarker-Gelb) = heißt überall "heute dran", sonst nirgends
///   (einzige Ausnahme: der gedrückte Nachdenk-Kreis).
/// - Rot/Bernstein/Grün nur für Bewertungen.
///
/// Bewusst im Code statt in einem Asset-Katalog: das Projekt hat keinen, und
/// der erste Build läuft blind in der CI. `Color.accentColor` liest den
/// `.tint` der App NICHT, deshalb überall `Theme.accent` benutzen.
enum Theme {
    /// Für Text, Symbole und dünne Linien. Im Dunkelmodus hell.
    static let accent = Color(light: 0x2438C9, dark: 0xA5B0FF)
    /// Für gefüllte Flächen mit weißer Schrift (Kontrast in beiden Modi > 4,5).
    static let accentFill = Color(light: 0x2438C9, dark: 0x4C5FEF)
    /// Getönte Fläche hinter Symbolen und zweitrangigen Buttons.
    static let accentSoft = accent.opacity(0.12)
    /// Leere Strecke von Fortschrittsringen.
    static let track = accent.opacity(0.18)

    static let background = Color(light: 0xEEF0F7, dark: 0x0C0E16)
    /// Dieselbe Farbe wie die Zeilen einer gruppierten Liste -- dadurch
    /// passen Karten und Listen ohne `listRowBackground` zusammen.
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    /// Die Karten unter der obersten Karte eines Stapels, von oben nach unten.
    static let stackEdges = [
        Color(light: 0xDBE0F1, dark: 0x2B2E3D),
        Color(light: 0xCAD1E9, dark: 0x232634),
        Color(light: 0xBAC2E0, dark: 0x1B1E2A),
    ]

    static let marker = Color(light: 0xFFE04A, dark: 0xF7D63E)
    static let onMarker = Color(light: 0x14172A, dark: 0x14172A)

    static let richtig = JudgementTone(
        text: Color(light: 0x0E6630, dark: 0x4FD483),
        fill: Color(light: 0x137A39, dark: 0x4FD483),
        onFill: Color(light: 0xFFFFFF, dark: 0x0C0E16)
    )
    static let teilweise = JudgementTone(
        text: Color(light: 0x8F4B00, dark: 0xFFB45C),
        fill: Color(light: 0xF2A93B, dark: 0xFFB45C),
        onFill: Color(light: 0x14172A, dark: 0x0C0E16)
    )
    static let falsch = JudgementTone(
        text: Color(light: 0xAD1A1A, dark: 0xFF8A80),
        fill: Color(light: 0xC62828, dark: 0xFF8A80),
        onFill: Color(light: 0xFFFFFF, dark: 0x0C0E16)
    )
    static let neutral = JudgementTone(text: accent, fill: accentFill, onFill: .white)

    static let cardRadius: CGFloat = 26
    static let controlRadius: CGFloat = 18

    static var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
    }
}

/// Eine Bewertungsfarbe in ihren drei Rollen.
struct JudgementTone {
    /// Schrift und Symbole auf Karte oder Hintergrund.
    let text: Color
    /// Gefüllte Fläche.
    let fill: Color
    /// Schrift auf `fill`.
    let onFill: Color
}

private extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor(light: light, dark: dark))
    }
}

private extension UIColor {
    convenience init(light: UInt32, dark: UInt32) {
        self.init(dynamicProvider: { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension View {
    /// Hintergrund der App für Listen, Formulare und Scroll-Ansichten.
    func themedScreen() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.background)
    }

    /// Eine Karteikarte: weiße (bzw. dunkelgraue) Fläche mit großen Rundungen.
    func cardSurface(padding: CGFloat = 20) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: Theme.cardShape)
    }

    /// Listenzeile ohne Zeilen-Optik, für Karten und Buttons in einer Liste.
    func plainListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}
