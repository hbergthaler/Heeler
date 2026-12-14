import Foundation
import Testing

@testable import Heeler

/// The desktop's tile kit: emoji detection, tile text and colour, and the
/// resolution order of a space's, a task's and a launcher entry's tile.
@Suite struct HerdrAppTileTests {
    private static func shared(_ json: String) throws -> HerdrAppShared {
        HerdrAppShared(values: try HerdrAppShared.values(in: Data(json.utf8)))
    }

    private static func task(icon: HerdrAppShared.Icon?, title: String = "write") -> HerdrAppShared.Task {
        HerdrAppShared.Task(
            id: "t9", title: title, note: "", subtasks: [], icon: icon, done: false, doneAt: nil, section: .sidebar,
            links: [])
    }

    private static func entry(icon: HerdrAppShared.Icon?) -> HerdrAppShared.LauncherList.Entry {
        HerdrAppShared.LauncherList.Entry(name: "box", key: "l//box", label: "box", icon: icon)
    }

    private static let launchers = """
        "launcher.list": {"lists": [
          {"machine": null, "entries": [
            {"name": "box", "spec": {"icon": {"text": "Bx", "color": "ctp-peach"}}}]},
          {"machine": "far", "entries": [
            {"name": "box", "spec": {"icon": {"text": "Fr", "color": "navy"}}}]}]}
        """

    // MARK: Emoji and text

    @Test func leadingEmojiTakesTheWholeGlyph() {
        #expect(HerdrAppTile.leadingEmoji(of: "😊 notes") == "😊")
        #expect(HerdrAppTile.leadingEmoji(of: "\u{1F5A5} server") == "\u{1F5A5}")
        #expect(HerdrAppTile.leadingEmoji(of: "\u{2764}\u{FE0F} x") == "\u{2764}\u{FE0F}")
        #expect(HerdrAppTile.leadingEmoji(of: "\u{2764} x") == nil)
        #expect(HerdrAppTile.leadingEmoji(of: "\u{231A} timers") == "\u{231A}")
        #expect(HerdrAppTile.leadingEmoji(of: "\u{231A}\u{FE0E} timers") == nil)
        #expect(HerdrAppTile.leadingEmoji(of: "😊\u{FE0E} notes") == nil)
        #expect(HerdrAppTile.leadingEmoji(of: "\u{1F5A5}\u{FE0E} server") == nil)
        #expect(HerdrAppTile.leadingEmoji(of: "1\u{FE0F}\u{20E3} one") == "1\u{FE0F}\u{20E3}")
        #expect(HerdrAppTile.leadingEmoji(of: "1\u{FE0E}\u{20E3} one") == nil)
        #expect(HerdrAppTile.leadingEmoji(of: "1 one") == nil)
        #expect(HerdrAppTile.leadingEmoji(of: "🇦🇹 at") == "🇦🇹")
        #expect(HerdrAppTile.leadingEmoji(of: "👩\u{200D}💻 dev") == "👩\u{200D}💻")
        #expect(HerdrAppTile.leadingEmoji(of: "\u{261D}\u{1F3FD} up") == "\u{261D}\u{1F3FD}")
        for text in ["abc", "#1", "©", ""] {
            #expect(HerdrAppTile.leadingEmoji(of: text) == nil)
        }
    }

    @Test func textIsAnEmojiOrTwoCharactersAsTyped() {
        #expect(HerdrAppTile.text("  ab c ") == "ab")
        #expect(HerdrAppTile.text("x") == "x")
        #expect(HerdrAppTile.text("🚀 go") == "🚀")
        #expect(HerdrAppTile.text(nil) == nil)
        #expect(HerdrAppTile.text("") == nil)
        #expect(HerdrAppTile.text("  ") == nil)
        #expect(HerdrAppTile.avatar(of: "dotfiles") == "D")
        #expect(HerdrAppTile.avatar(of: "🚀 ship") == "🚀")
        #expect(HerdrAppTile.avatar(of: "\u{231A}\u{FE0E} timers") == "\u{231A}")
        #expect(HerdrAppTile.avatar(of: "") == "?")
    }

    @Test func textIsCutByCodePointsAsOnTheDesktop() {
        // The desktop's `[...s]` keeps two code points, not two glyphs: a letter and its mark are already two.
        #expect(HerdrAppTile.text("e\u{301}x") == "e\u{301}")
        #expect(HerdrAppTile.text("\u{915}\u{93F}\u{924}\u{93E}") == "\u{915}\u{93F}")
        #expect(HerdrAppTile.text("a👩\u{200D}💻") == "a👩")
        #expect(HerdrAppTile.text("\u{231A}\u{FE0E} timers") == "\u{231A}\u{FE0E}")
        #expect(HerdrAppTile.avatar(of: "U\u{308}bungen") == "U")
    }

    @Test func textSizeCountsCodePointsUnlessItIsAnEmoji() {
        #expect(HerdrAppTile(text: "W", fill: .dim).textSize == 10.5)
        #expect(HerdrAppTile(text: "ab", fill: .dim).textSize == 8.5)
        #expect(HerdrAppTile(text: "e\u{301}", fill: .dim).textSize == 8.5)
        #expect(HerdrAppTile(text: "\u{231A}\u{FE0E}", fill: .dim).textSize == 8.5)
        #expect(HerdrAppTile(text: "🚀", fill: .dim).textSize == 15)
        #expect(HerdrAppTile(text: "👩\u{200D}💻", fill: .dim).textSize == 15)
    }

    @Test func colorReadsNamesMarkKeysAndHex() {
        #expect(HerdrAppTile.color("Teal") == "#22a99a")
        #expect(HerdrAppTile.color("ansi3") == "#e3814f")
        #expect(HerdrAppTile.color("pink") == "#d9649a")
        #expect(HerdrAppTile.color("ctp-pink") == "#ea76cb")
        #expect(HerdrAppTile.color("red") == "#d6534e")
        #expect(HerdrAppTile.color("ctp-mauve") == "#8839ef")
        #expect(HerdrAppTile.color("#FF8800") == "#ff8800")
        for stored in ["#fff", "accent", ""] {
            #expect(HerdrAppTile.color(stored) == nil)
        }
        #expect(HerdrAppTile.color(nil) == nil)
    }

    // MARK: Spaces

    @Test func ownIconWinsOverTheLauncherEntry() throws {
        let shared = try Self.shared(
            #"{"space.icons": {"s1": {"text": "Ow", "color": "lime"}}, \#(Self.launchers)}"#)
        #expect(
            HerdrAppTile.space(id: "s1", name: "box", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "Ow", fill: .color("#7aa82a")))
    }

    @Test func ownIconFieldsFallToTheEntryOneByOne() throws {
        let shared = try Self.shared(
            #"{"space.icons": {"s1": {"text": "Ow"}, "s2": {"text": "", "color": "lime"}}, \#(Self.launchers)}"#)
        #expect(
            HerdrAppTile.space(id: "s1", name: "box", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "Ow", fill: .color("#fe640b")))
        #expect(
            HerdrAppTile.space(id: "s2", name: "box", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "Bx", fill: .color("#7aa82a")))
    }

    @Test func aNamedSpaceTakesTheEntryOfItsNameOnItsMachine() throws {
        let shared = try Self.shared("{\(Self.launchers)}")
        #expect(
            HerdrAppTile.space(id: "s1", name: "box", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "Bx", fill: .color("#fe640b")))
        #expect(
            HerdrAppTile.space(id: "far/s1", name: "box", isNamed: true, machine: "far", in: shared)
                == HerdrAppTile(text: "Fr", fill: .color("#2f4b8f")))
        #expect(
            HerdrAppTile.space(id: "near/s1", name: "box", isNamed: true, machine: "near", in: shared)
                == HerdrAppTile(text: "B", fill: .color("#22a99a")))
        #expect(
            HerdrAppTile.space(id: "s1", name: "box", isNamed: false, machine: nil, in: shared)
                == HerdrAppTile(text: "B", fill: .color("#22a99a")))
    }

    @Test func aSpaceMatchesEntriesByLabelAndTheLastIconWins() throws {
        // Three layouts open their space as `box`: the last of them with an icon counts, as the desktop's
        // `Map.set`, and no space takes an entry by the entry's own name.
        let shared = try Self.shared(
            """
            {"launcher.list": {"lists": [
              {"machine": null, "entries": [
                {"name": "build1", "spec": {"label": "box", "icon": {"text": "A1", "color": "red"}}},
                {"name": "build2", "spec": {"label": "box", "icon": {"text": "B2", "color": "navy"}}},
                {"name": "build3", "spec": {"label": "box"}}]}]}}
            """)
        #expect(
            HerdrAppTile.space(id: "s1", name: "box", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "B2", fill: .color("#2f4b8f")))
        #expect(
            HerdrAppTile.space(id: "s2", name: "build1", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "B", fill: .color("#22a99a")))
    }

    @Test func withoutAnIconTheNameTakesItsAutomaticColour() throws {
        let shared = try Self.shared(#"{"space.colors": {"s1": "ansi5"}}"#)
        #expect(
            HerdrAppTile.space(id: "s1", name: "web", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "W", fill: .color("#8b7cf6")))
        #expect(
            HerdrAppTile.space(id: "s2", name: "web", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "W", fill: .color("#22a99a")))
    }

    @Test func anUnknownOwnColourFallsToTheAutomaticColour() throws {
        let shared = try Self.shared(
            #"{"space.icons": {"s1": {"color": "accent"}}, "space.colors": {"s1": "ansi2"}, \#(Self.launchers)}"#)
        #expect(
            HerdrAppTile.space(id: "s1", name: "box", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "Bx", fill: .color("#3fae6a")))
    }

    @Test func anEmojiNameGivesAnEmojiTile() throws {
        let shared = try Self.shared("{}")
        #expect(HerdrAppTile.space(id: "s1", name: "🚀 ship", isNamed: true, machine: nil, in: shared).isEmoji)
        #expect(!HerdrAppTile.space(id: "s1", name: "ship", isNamed: true, machine: nil, in: shared).isEmoji)
    }

    @Test func aTextPresentationSelectorIsNoEmoji() throws {
        let shared = try Self.shared(#"{"space.icons": {"s1": {"text": "\u231A\uFE0E", "color": "red"}}}"#)
        let own = HerdrAppTile.space(id: "s1", name: "box", isNamed: true, machine: nil, in: shared)
        #expect(own == HerdrAppTile(text: "\u{231A}\u{FE0E}", fill: .color("#d6534e")))
        #expect(!own.isEmoji)
        // A name falls back to its first code point, as the desktop's `[...name][0]`: a bare watch, an emoji.
        let named = HerdrAppTile.space(
            id: "s2", name: "\u{231A}\u{FE0E} timers", isNamed: true, machine: nil, in: shared)
        #expect(named == HerdrAppTile(text: "\u{231A}", fill: .color("#22a99a")))
        #expect(named.isEmoji)
    }

    // MARK: Tasks

    @Test func aTaskTakesItsOwnIconFirst() {
        let space = HerdrAppTile(text: "S", fill: .color("#5b8def"))
        let own = Self.task(icon: HerdrAppShared.Icon(text: "Tk", color: "red", machine: nil))
        let expected = HerdrAppTile(text: "Tk", fill: .color("#d6534e"))
        #expect(HerdrAppTile.task(own, firstSpace: space) == expected)
        #expect(HerdrAppTile.task(own, firstSpace: nil) == expected)
    }

    @Test func withoutAnIconATaskTakesItsFirstSpacesFillOrDim() {
        let space = HerdrAppTile(text: "S", fill: .color("#5b8def"))
        let plain = Self.task(icon: nil)
        #expect(HerdrAppTile.task(plain, firstSpace: space) == HerdrAppTile(text: "W", fill: .color("#5b8def")))
        #expect(HerdrAppTile.task(plain, firstSpace: nil) == HerdrAppTile(text: "W", fill: .dim))

        let textOnly = Self.task(icon: HerdrAppShared.Icon(text: "Tk", color: nil, machine: nil))
        #expect(HerdrAppTile.task(textOnly, firstSpace: space) == HerdrAppTile(text: "Tk", fill: .color("#5b8def")))
        let colorOnly = Self.task(icon: HerdrAppShared.Icon(text: nil, color: "red", machine: nil))
        #expect(HerdrAppTile.task(colorOnly, firstSpace: space) == HerdrAppTile(text: "W", fill: .color("#d6534e")))
    }

    // MARK: Launcher entries

    @Test func aLauncherEntryHasATileOnlyWithAnIcon() {
        #expect(
            HerdrAppTile.launcher(Self.entry(icon: HerdrAppShared.Icon(text: "Lx", color: "navy", machine: nil)))
                == HerdrAppTile(text: "Lx", fill: .color("#2f4b8f")))
        #expect(
            HerdrAppTile.launcher(Self.entry(icon: HerdrAppShared.Icon(text: "Lx", color: nil, machine: nil)))
                == HerdrAppTile(text: "Lx", fill: .color("#22a99a")))
        #expect(
            HerdrAppTile.launcher(Self.entry(icon: HerdrAppShared.Icon(text: nil, color: "navy", machine: nil)))
                == HerdrAppTile(text: "B", fill: .color("#2f4b8f")))
        #expect(HerdrAppTile.launcher(Self.entry(icon: nil)) == nil)
        #expect(
            HerdrAppTile.launcher(Self.entry(icon: HerdrAppShared.Icon(text: "", color: "accent", machine: nil)))
                == nil)
    }

    // MARK: Editor

    @Test func swatchesAreTheEditorsNamesInOrderAndEachResolves() {
        // The desktop's `TILE_COLORS` keys in order, one line per row of the seven-wide grid.
        #expect(
            HerdrAppTile.swatches == [
                "teal", "orange", "blue", "purple", "green", "pink", "red",
                "yellow", "cyan", "indigo", "gray", "brown", "lime", "navy",
                "ctp-rosewater", "ctp-flamingo", "ctp-pink", "ctp-mauve", "ctp-red", "ctp-maroon", "ctp-peach",
                "ctp-yellow", "ctp-green", "ctp-teal", "ctp-sky", "ctp-sapphire", "ctp-blue", "ctp-lavender",
            ])
        for name in HerdrAppTile.swatches {
            #expect(HerdrAppTile.color(name) != nil, "\(name)")
        }
    }

    @Test func theEditorSavesLettersAndAColourButNoColourForAnEmoji() {
        let letters = HerdrAppTile(text: "W", fill: .color("#22a99a"))
        #expect(
            HerdrAppTile.icon(typed: " Lab ", color: "red", over: letters)
                == HerdrAppShared.Icon(text: "La", color: "red", machine: nil))
        #expect(
            HerdrAppTile.icon(typed: "🚀", color: "red", over: letters)
                == HerdrAppShared.Icon(text: "🚀", color: nil, machine: nil))
        #expect(
            HerdrAppTile.icon(typed: "", color: "navy", over: letters)
                == HerdrAppShared.Icon(text: nil, color: "navy", machine: nil))
        #expect(HerdrAppTile.icon(typed: "  ", color: nil, over: letters) == nil)
        let emoji = HerdrAppTile(text: "🚀", fill: .color("#22a99a"))
        #expect(HerdrAppTile.icon(typed: "", color: "navy", over: emoji) == nil)
    }

    @Test func theEditorsPreviewFallsToTheAutomaticTile() {
        let automatic = HerdrAppTile(text: "W", fill: .color("#22a99a"))
        #expect(
            HerdrAppTile.edited(typed: "Lab", color: nil, over: automatic)
                == HerdrAppTile(text: "La", fill: .color("#22a99a")))
        #expect(
            HerdrAppTile.edited(typed: "", color: "navy", over: automatic)
                == HerdrAppTile(text: "W", fill: .color("#2f4b8f")))
        #expect(HerdrAppTile.edited(typed: "", color: nil, over: automatic) == automatic)
    }

    @Test func theAutomaticTileLeavesOutTheOwnIcon() throws {
        let shared = try Self.shared(
            #"{"space.icons": {"s1": {"text": "Ow", "color": "lime"}}, \#(Self.launchers)}"#)
        #expect(
            HerdrAppTile.space(id: "s1", name: "box", isNamed: true, machine: nil, in: shared, withOwnIcon: false)
                == HerdrAppTile(text: "Bx", fill: .color("#fe640b")))
        let space = HerdrAppTile(text: "S", fill: .color("#5b8def"))
        let own = Self.task(icon: HerdrAppShared.Icon(text: "Tk", color: "red", machine: nil))
        #expect(
            HerdrAppTile.task(own, firstSpace: space, withOwnIcon: false)
                == HerdrAppTile(text: "W", fill: .color("#5b8def")))
    }

    // MARK: Fixture

    @Test func theFixturesTiles() throws {
        let shared = HerdrAppShared(
            values: try HerdrAppShared.values(in: ChatFixture.data("herdr-app-shared-v1.json")))
        #expect(
            HerdrAppTile.space(id: "sp2a", name: "app", isNamed: true, machine: nil, in: shared)
                == HerdrAppTile(text: "A", fill: .color("#1e66f5")))
        let api = HerdrAppTile.space(id: "spark/sp9c", name: "api", isNamed: false, machine: "spark", in: shared)
        #expect(api.text == "🚀")
        #expect(api.isEmoji)
        let done = try #require(shared.tasks.first { $0.id == "t2" })
        #expect(HerdrAppTile.task(done, firstSpace: nil) == HerdrAppTile(text: "D", fill: .color("#8839ef")))
    }
}
