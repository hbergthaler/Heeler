import SwiftUI
import UIKit

/// Draws a `HerdrAppTile` as the desktop's 18 px tile beside its 12.8 px text, at body size.
struct Tile: View {
    let tile: HerdrAppTile

    @ScaledMetric(relativeTo: .body) private var side = 24.0

    var body: some View {
        let isEmoji = tile.isEmoji
        Text(verbatim: tile.text)
            .font(.system(size: side * tile.textSize / 18, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(
                RoundedRectangle(cornerRadius: side * 5 / 18)
                    .fill(isEmoji ? Color.clear : tile.fill.color))
            .accessibilityHidden(true)
    }
}

extension HerdrAppTile.Fill {
    /// The colour a tile and the tile editor's Automatic swatch draw: system grey when dim or not a readable hex.
    var color: Color {
        if case .color(let hex) = self, let color = Color(hex: hex) { return color }
        return Color(uiColor: .systemGray)
    }
}
