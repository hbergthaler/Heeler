import CryptoKit
import Foundation
import Testing

@testable import Heeler

/// The Herdr desktop app's `shared.json`, read from a fixture written in the
/// shapes the desktop's mods write.
@Suite struct HerdrAppSharedTests {
    private static func fixture() throws -> HerdrAppShared {
        HerdrAppShared(values: try HerdrAppShared.values(in: ChatFixture.data("herdr-app-shared-v1.json")))
    }

    private static func shared(_ json: String) throws -> HerdrAppShared {
        HerdrAppShared(values: try HerdrAppShared.values(in: Data(json.utf8)))
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @Test func tasksKeepTheirOrderAndFields() throws {
        let tasks = try Self.fixture().tasks
        #expect(tasks.map(\.id) == ["t1", "t2", "t3", "t4"])

        let linked = tasks[0]
        #expect(linked.title == "Ship the parser")
        #expect(linked.section == .sidebar)
        #expect(!linked.done)
        #expect(linked.icon == nil)
        #expect(
            linked.links == [
                HerdrAppShared.Link(
                    space: "sp2a", machine: nil, folder: "/home/dev/src/app", name: "app", named: true,
                    pane: HerdrAppShared.Pane(pane: "p3", terminal: "t1aa", label: "tab 1 · pi")),
                HerdrAppShared.Link(
                    space: "spark/sp9c", machine: "spark", folder: "/home/dev/src/api", name: "api", named: false,
                    pane: nil),
            ])

        let done = tasks[1]
        #expect(done.section == .backlog)
        #expect(done.done)
        #expect(done.doneAt == Date(timeIntervalSince1970: 1_796_327_916.406))
        #expect(done.subtasks == [.init(text: "Outline", done: true), .init(text: "Draft", done: false)])
        #expect(done.icon == HerdrAppShared.Icon(text: "D", color: "ctp-mauve", machine: nil))
        #expect(done.links.isEmpty)
    }

    @Test func legacyLinksBecomeLinks() throws {
        let tasks = try Self.fixture().tasks
        #expect(
            tasks[2].links == [
                HerdrAppShared.Link(
                    space: "sp2b", machine: nil, folder: "/home/dev/src/web", name: "web", named: true,
                    pane: HerdrAppShared.Pane(pane: "p1", terminal: "t1bb", label: "tab 2 · shell"))
            ])
        #expect(tasks[3].links.isEmpty)
    }

    @Test func spacePins() throws {
        let pins = try Self.fixture().spacePins
        #expect(pins.order == ["sp2a", "spark/sp9c"])
        let after: [String: String?] = ["sp2a": nil, "spark/sp9c": "sp2a"]
        #expect(pins.after == after)
    }

    @Test func spaceIcons() throws {
        #expect(
            try Self.fixture().spaceIcons == [
                "sp2a": HerdrAppShared.Icon(text: "A", color: "ctp-blue", machine: nil),
                "spark/sp9c": HerdrAppShared.Icon(text: "🚀", color: "#ff8800", machine: "spark"),
            ])
    }

    @Test func spaceColorsWorktreesAndHandoffs() throws {
        let shared = try Self.fixture()
        #expect(shared.spaceColors == ["sp2a": "ansi2", "sp2b": "ansi5"])
        #expect(shared.spaceWorktrees == ["sp2c": "sp2a"])
        #expect(shared.spaceHandoffs == ["sp2a": "review"])
    }

    @Test func launcherPins() throws {
        #expect(try Self.fixture().launcherPins == ["l//app", "l/spark/api"])
    }

    @Test func launcherLists() throws {
        let lists = try Self.fixture().launchers
        #expect(lists.map(\.machine) == [nil, "spark"])
        #expect(lists[0].home == "/home/dev")
        #expect(
            lists[0].entries == [
                .init(name: "app", key: "l//app", label: "App", icon: nil),
                .init(
                    name: "notes", key: "f/notes", label: "notes",
                    icon: HerdrAppShared.Icon(text: "N", color: "ctp-green", machine: nil)),
            ])
        #expect(lists[1].entries == [.init(name: "api", key: "l/spark/api", label: "api", icon: nil)])
    }

    @Test func hiddenPanes() throws {
        #expect(
            try Self.fixture().hiddenPanes == [
                HerdrAppShared.HiddenPane(
                    terminal: "t1cc", space: "sp2a", tab: "tb4", name: nil, title: "build", programName: "Pi",
                    app: nil, cwd: "/home/dev/src/app", hiddenAt: Date(timeIntervalSince1970: 1_796_327_900))
            ])
    }

    @Test func paneOrder() throws {
        #expect(try Self.fixture().paneOrder == HerdrAppShared.PaneOrder(isCustom: true, keys: ["t1aa", "t1bb"]))
    }

    @Test func onlyMirroredKeysAreKept() throws {
        let values = try HerdrAppShared.values(in: ChatFixture.data("herdr-app-shared-v1.json"))
        #expect(!values.isEmpty)
        #expect(values.keys.allSatisfy(HerdrAppShared.keys.contains))
        #expect(values["layout"] == nil)
        #expect(values["usage.accounts"] == nil)
    }

    @Test func aFileThatIsNoObjectThrows() {
        #expect(throws: (any Error).self) { try HerdrAppShared.values(in: Data("[1,2]".utf8)) }
    }

    @Test func formerNamesAreReadWhenTheCurrentOnesAreAbsent() throws {
        let former = try Self.shared(
            #"{"hide-pane.hidden":[{"terminal":"t9"}],"pane-switcher.order":{"mode":"custom","keys":["t9"]}}"#)
        #expect(former.hiddenPanes.map(\.terminal) == ["t9"])
        #expect(former.paneOrder == HerdrAppShared.PaneOrder(isCustom: true, keys: ["t9"]))

        let both = try Self.shared(
            #"{"panes.hidden":[{"terminal":"t1"}],"hide-pane.hidden":[{"terminal":"t9"}],"#
                + #""agents.order":{"mode":"state","keys":["t1"]},"pane-switcher.order":{"mode":"custom","keys":["t9"]}}"#)
        #expect(both.hiddenPanes.map(\.terminal) == ["t1"])
        #expect(both.paneOrder == HerdrAppShared.PaneOrder(isCustom: false, keys: ["t1"]))
    }

    @Test func anEmptyDocumentHasARevisionForEveryKey() {
        let empty = HerdrAppShared(values: [:])
        #expect(empty.tasks.isEmpty)
        #expect(empty.launchers.isEmpty)
        #expect(empty.paneOrder == HerdrAppShared.PaneOrder(isCustom: false, keys: []))
        #expect(empty.revisions == Dictionary(uniqueKeysWithValues: HerdrAppShared.keys.map { ($0, Self.sha256("null")) }))
    }

    @Test func revisionsHashCanonicalJSON() throws {
        let shared = try Self.shared(
            #"{"space.pins":{"b":1,"a":{"sp2f":1,"sp22":2,"Z":3}},"#
                + #""launcher.pins":["a\nb\tc\/d\"e\u001bé"],"#
                + #""tasks.v1":{"doneAt":1796327916406,"x":1.5,"y":[true,null]}}"#)
        #expect(shared.revisions["space.pins"] == Self.sha256(#"{"a":{"Z":3,"sp22":2,"sp2f":1},"b":1}"#))
        #expect(shared.revisions["launcher.pins"] == Self.sha256(#"["a\nb\tc/d\"e\u001bé"]"#))
        #expect(shared.revisions["tasks.v1"] == Self.sha256(#"{"doneAt":1796327916406,"x":1.5,"y":[true,null]}"#))
    }

    @Test func aChangedKeyChangesOnlyItsRevision() throws {
        let first = try Self.shared(#"{"space.colors":{"sp1":"ansi1"},"launcher.pins":["a"]}"#)
        let second = try Self.shared(#"{"space.colors":{"sp1":"ansi2"},"launcher.pins":["a"]}"#)
        let changed = HerdrAppShared.keys.filter { first.revisions[$0] != second.revisions[$0] }
        #expect(changed == ["space.colors"])
    }

    @Test func readsTheFileFromTheHomeFolder() async throws {
        let data = try ChatFixture.data("herdr-app-shared-v1.json")
        let missing = InMemoryHostFiles(home: "/home/dev")
        #expect(try await HerdrAppShared.read(home: "/home/dev", over: missing) == nil)

        let files = InMemoryHostFiles(files: ["/home/dev/.config/herdr-app/shared.json": data], home: "/home/dev")
        #expect(try await HerdrAppShared.read(home: "/home/dev", over: files) == HerdrAppShared.values(in: data))
    }
}
