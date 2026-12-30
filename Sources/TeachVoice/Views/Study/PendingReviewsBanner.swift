import SwiftUI

/// Kleiner Hinweis, solange Bewertungen noch nicht gespeichert werden konnten
/// (z.B. kein Netz). Verschwindet von selbst, sobald alles nachgeholt ist.
struct PendingReviewsBanner: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        if library.pendingReviewCount > 0 {
            Label(text, systemImage: "icloud.slash")
                .font(.footnote)
                .foregroundStyle(Color.secondary)
                .padding(.vertical, 10)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                .accessibilityElement(children: .combine)
        }
    }

    private var text: String {
        let count = library.pendingReviewCount
        let subject = count == 1 ? "1 Bewertung wird" : "\(count) Bewertungen werden"
        return "\(subject) nachgeholt, sobald wieder Netz da ist."
    }
}
