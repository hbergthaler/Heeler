import SwiftUI
import UIKit

/// Draws a `HerdrAppTile` as the desktop's 18 px tile beside its 12.8 px text, at body size.
struct Tile: View {
    let tile: HerdrAppTile

    @ScaledMetric(relativeTo: .body) private var side = 24.0

    var body: some View {
        let isEmoji = tile.isEmoji
        let scale: Double = isEmoji ? 15 : tile.text.count < 2 ? 10.5 : 8.5
        Text(verbatim: tile.text)
            .font(.system(size: side * scale / 18, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(
                RoundedRectangle(cornerRadius: side * 5 / 18)
                    .fill(isEmoji ? Color.clear : background))
            .accessibilityHidden(true)
    }

    private var background: Color {
        if case .color(let hex) = tile.fill, let color = Color(hex: hex) { return color }
        return Color(uiColor: .systemGray)
    }
}
