import Foundation

/// A space's, task's or launcher entry's tile, as the Herdr desktop app's tile kit resolves it.
struct HerdrAppTile: Equatable, Sendable {
    enum Fill: Equatable, Sendable {
        case color(String)
        case dim
    }

    let text: String
    let fill: Fill

    var isEmoji: Bool { Self.leadingEmoji(of: text) != nil }

    /// The text's size on the desktop's 18 px tile, as its `tileSize`: an emoji fills most of the tile, and two code
    /// points (its `[...text]`) take a smaller size than one, even when they draw one glyph.
    var textSize: Double { isEmoji ? 15 : text.unicodeScalars.count < 2 ? 10.5 : 8.5 }

    static let mark: [String: String] = [
        "ansi6": "#22a99a", "ansi3": "#e3814f", "ansi4": "#5b8def", "ansi5": "#8b7cf6", "ansi2": "#3fae6a",
        "ansi1": "#d9649a",
        "red": "#d6534e", "yellow": "#c99a1e", "cyan": "#1f9fc4", "indigo": "#5f6ad3", "gray": "#7b8794",
        "brown": "#a26b45", "lime": "#7aa82a", "navy": "#2f4b8f",
        "ctp-rosewater": "#dc8a78", "ctp-flamingo": "#dd7878", "ctp-pink": "#ea76cb", "ctp-mauve": "#8839ef",
        "ctp-red": "#d20f39", "ctp-maroon": "#e64553", "ctp-peach": "#fe640b", "ctp-yellow": "#df8e1d",
        "ctp-green": "#40a02b", "ctp-teal": "#179299", "ctp-sky": "#04a5e5", "ctp-sapphire": "#209fb5",
        "ctp-blue": "#1e66f5", "ctp-lavender": "#7287fd",
    ]

    /// The colour names that are not their own `mark` key.
    static let colorNames: [String: String] = [
        "teal": "ansi6", "orange": "ansi3", "blue": "ansi4", "purple": "ansi5", "green": "ansi2", "pink": "ansi1",
    ]

    private static let teal = "#22a99a"

    /// A stored colour as lowercase `#rrggbb`, nil when unknown.
    static func color(_ stored: String?) -> String? {
        guard let stored, !stored.isEmpty else { return nil }
        let key = stored.lowercased()
        if key.count == 7, key.hasPrefix("#"), key.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) { return key }
        return mark[colorNames[key] ?? key]
    }

    /// The text's first glyph when it is an emoji; nil when it carries U+FE0E, the text-presentation selector.
    static func leadingEmoji(of text: String) -> String? {
        guard let character = text.first, !character.unicodeScalars.contains("\u{FE0E}") else { return nil }
        let scalars = Array(character.unicodeScalars)
        let first = scalars[0]
        let second = scalars.count > 1 ? scalars[1] : nil
        let isEmoji: Bool
        if "#*0123456789".unicodeScalars.contains(first) {
            isEmoji = scalars.last == "\u{20E3}"
        } else if first.isASCII {
            isEmoji = false
        } else {
            let properties = first.properties
            isEmoji =
                properties.isEmojiPresentation
                || (properties.isEmoji && (0x1F000...0x1FFFF).contains(first.value))
                || (properties.isEmoji && second == "\u{FE0F}")
                || (properties.isEmojiModifierBase && second?.properties.isEmojiModifier == true)
        }
        return isEmoji ? String(character) : nil
    }

    /// A name's leading emoji, else its first code point uppercased, as the desktop's `[...name][0]`.
    static func avatar(of name: String) -> String {
        leadingEmoji(of: name) ?? name.unicodeScalars.first.map { String($0).uppercased() } ?? "?"
    }

    /// An own tile text as shown: a leading emoji, else its first two code points, as the desktop's
    /// `[...s].slice(0, 2)`; nil when empty.
    static func text(_ own: String?) -> String? {
        let trimmed = own?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        return leadingEmoji(of: trimmed) ?? String(trimmed.unicodeScalars.prefix(2))
    }

    static func space(id: String, name: String, isNamed: Bool, machine: String?, in shared: HerdrAppShared)
        -> HerdrAppTile
    {
        let own = shared.spaceIcons[id]
        var entry: HerdrAppShared.Icon?
        if isNamed {
            for list in shared.launchers where list.machine == machine {
                for candidate in list.entries where candidate.label == name {
                    if let icon = candidate.icon { entry = icon }
                }
            }
        }
        let stored = [own?.color, entry?.color].compactMap { $0 }.first { !$0.isEmpty }
        let fill = color(stored) ?? color(shared.spaceColors[id] ?? "ansi6") ?? teal
        return HerdrAppTile(
            text: text(own?.text) ?? text(entry?.text) ?? avatar(of: name), fill: .color(fill))
    }

    /// `firstSpace` is the tile of the open space the task's first link points at.
    static func task(_ task: HerdrAppShared.Task, firstSpace: HerdrAppTile?) -> HerdrAppTile {
        let fill = color(task.icon?.color).map(Fill.color) ?? firstSpace?.fill ?? .dim
        return HerdrAppTile(text: text(task.icon?.text) ?? avatar(of: task.title), fill: fill)
    }

    static func launcher(_ entry: HerdrAppShared.LauncherList.Entry) -> HerdrAppTile? {
        guard let icon = entry.icon, text(icon.text) != nil || color(icon.color) != nil else { return nil }
        return HerdrAppTile(
            text: text(icon.text) ?? avatar(of: entry.label), fill: .color(color(icon.color) ?? teal))
    }
}
