import CryptoKit
import Foundation

/// The keys of the Herdr desktop app's `shared.json` that Heeler mirrors, read
/// as the desktop's mods read them: every field may be missing or of another
/// type and then takes its default, and every other key is ignored.
///
/// `revisions` holds, per name in `keys`, the lowercase SHA-256 hex of the
/// value's canonical JSON (an absent key as `null`), the contract the write
/// phase's bridge reproduces: no whitespace; object keys ordered by UTF-16 code
/// units, as JavaScript's default `sort()`; strings escaped as `JSON.stringify`
/// does (`\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`, other scalars below U+0020 as
/// lowercase `\u00xx`, everything else verbatim, `/` unescaped); a whole number
/// of magnitude up to 2^53 as its integer digits, any other number as Swift's
/// `description`.
struct HerdrAppShared: Equatable, Sendable {
    /// Two keys are read under their current name first and a former one second.
    static let keys = [
        "tasks.v1", "space.pins", "space.icons", "space.colors", "space.worktrees", "space.handoffs",
        "launcher.pins", "launcher.list", "launcher.icons", "panes.hidden", "hide-pane.hidden", "agents.order",
        "pane-switcher.order",
    ]

    private static let maximumFileSize = 4 << 20

    struct Icon: Equatable, Sendable {
        let text: String?
        let color: String?
        let machine: String?
    }

    struct Subtask: Equatable, Sendable {
        let text: String
        let done: Bool
    }

    enum Section: Equatable, Sendable {
        case sidebar
        case backlog
    }

    struct Pane: Equatable, Sendable {
        let pane: String?
        let terminal: String?
        let label: String
    }

    struct Link: Equatable, Sendable {
        let space: String?
        let machine: String?
        let folder: String
        let name: String
        let named: Bool
        let pane: Pane?
    }

    struct Task: Equatable, Sendable {
        let id: String
        let title: String
        let note: String
        let subtasks: [Subtask]
        let icon: Icon?
        let done: Bool
        let doneAt: Date?
        let section: Section
        let links: [Link]
    }

    struct Pins: Equatable, Sendable {
        let order: [String]
        /// A `nil` neighbour is pinned from the top.
        let after: [String: String?]
    }

    struct LauncherList: Equatable, Sendable {
        struct Entry: Equatable, Sendable {
            let name: String
            let key: String
            let label: String
            /// A project folder's (key `f/…`) comes from `launcher.icons` by that key, any
            /// other entry's from its `spec`, as the desktop's mods read them.
            let icon: Icon?
        }

        let machine: String?
        let home: String
        let entries: [Entry]
    }

    struct HiddenPane: Equatable, Sendable {
        let terminal: String
        let space: String?
        let tab: String?
        let name: String?
        let title: String?
        let programName: String?
        let app: String?
        let cwd: String?
        let hiddenAt: Date?
    }

    struct PaneOrder: Equatable, Sendable {
        let isCustom: Bool
        let keys: [String]
    }

    let tasks: [Task]
    let spacePins: Pins
    let spaceIcons: [String: Icon]
    let spaceColors: [String: String]
    let spaceWorktrees: [String: String]
    let spaceHandoffs: [String: String]
    let launcherPins: [String]
    let launchers: [LauncherList]
    let hiddenPanes: [HiddenPane]
    let paneOrder: PaneOrder
    let revisions: [String: String]

    init(values: [String: JSONValue]) {
        tasks = Self.elements(values["tasks.v1"]?["tasks"]).compactMap(Self.task)
        let pins = values["space.pins"]
        var after: [String: String?] = [:]
        for (space, neighbour) in Self.fields(pins?["after"]) {
            switch neighbour {
            case .null: after[space] = .some(nil)
            case .string(let id): after[space] = id
            default: continue
            }
        }
        spacePins = Pins(order: Self.strings(pins?["order"]), after: after)
        spaceIcons = Self.fields(values["space.icons"]).compactMapValues { Self.icon($0, withMachine: true) }
        spaceColors = Self.stringFields(values["space.colors"])
        spaceWorktrees = Self.stringFields(values["space.worktrees"])
        spaceHandoffs = Self.stringFields(values["space.handoffs"])
        launcherPins = Self.strings(values["launcher.pins"])
        let folderIcons = Self.fields(values["launcher.icons"])
        launchers = Self.elements(values["launcher.list"]?["lists"]).compactMap {
            Self.launcherList($0, folderIcons: folderIcons)
        }
        hiddenPanes = Self.elements(Self.current(values, "panes.hidden", else: "hide-pane.hidden"))
            .compactMap(Self.hiddenPane)
        let order = Self.current(values, "agents.order", else: "pane-switcher.order")
        paneOrder = PaneOrder(
            isCustom: order?["mode"]?.stringValue == "custom", keys: Self.strings(order?["keys"]))
        revisions = Dictionary(
            uniqueKeysWithValues: Self.keys.map { ($0, Self.revision(of: values[$0] ?? .null)) })
    }

    /// The mirrored keys of a `shared.json`. A file that is not a JSON object throws.
    static func values(in file: Data) throws -> [String: JSONValue] {
        let all = try JSONDecoder().decode([String: JSONValue].self, from: file)
        return all.filter { keys.contains($0.key) }
    }

    /// The mirrored keys of `<home>/.config/herdr-app/shared.json`, nil when there is no such file.
    static func read(home: String, over files: any HarnessConfigFileAccess) async throws -> [String: JSONValue]? {
        let slice = try await files.readHostFileRange(
            RemoteFileRange(path: "\(home)/.config/herdr-app/shared.json", offset: 0, maxBytes: maximumFileSize))
        guard let length = slice.length else { return nil }
        guard length <= UInt64(maximumFileSize), UInt64(slice.data.count) == length else {
            throw ReadError.incomplete
        }
        return try values(in: slice.data)
    }

    // MARK: Fields

    private static func current(_ values: [String: JSONValue], _ name: String, else former: String) -> JSONValue? {
        switch values[name] {
        case nil, .null?: values[former]
        case let value?: value
        }
    }

    private static func task(_ value: JSONValue) -> Task? {
        guard let id = value["id"]?.stringValue else { return nil }
        let links: [Link]
        if case .array(let entries)? = value["links"] {
            links = entries.compactMap { link($0["link"], pane: $0["pane"]) }
        } else {
            links = link(value["link"], pane: value["pane"]).map { [$0] } ?? []
        }
        return Task(
            id: id, title: value["title"]?.stringValue ?? "", note: value["note"]?.stringValue ?? "",
            subtasks: elements(value["subtasks"]).compactMap { subtask in
                guard case .object = subtask else { return nil }
                return Subtask(text: subtask["text"]?.stringValue ?? "", done: bool(subtask["done"]))
            },
            icon: icon(value["icon"], withMachine: false), done: bool(value["done"]),
            doneAt: date(value["doneAt"]),
            section: value["section"]?.stringValue == "backlog" ? .backlog : .sidebar, links: links)
    }

    private static func link(_ value: JSONValue?, pane: JSONValue?) -> Link? {
        guard let value, case .object = value else { return nil }
        var linkedPane: Pane?
        if let pane, case .object = pane {
            linkedPane = Pane(
                pane: pane["pane"]?.stringValue, terminal: pane["terminal"]?.stringValue,
                label: pane["label"]?.stringValue ?? "")
        }
        return Link(
            space: value["space"]?.stringValue, machine: value["machine"]?.stringValue,
            folder: value["folder"]?.stringValue ?? "", name: value["name"]?.stringValue ?? "",
            named: bool(value["named"]), pane: linkedPane)
    }

    private static func icon(_ value: JSONValue?, withMachine: Bool) -> Icon? {
        guard let value, case .object = value else { return nil }
        return Icon(
            text: value["text"]?.stringValue, color: value["color"]?.stringValue,
            machine: withMachine ? value["machine"]?.stringValue : nil)
    }

    private static func launcherList(_ value: JSONValue, folderIcons: [String: JSONValue]) -> LauncherList? {
        guard case .object = value else { return nil }
        let machine = value["machine"]?.stringValue
        return LauncherList(
            machine: machine, home: value["home"]?.stringValue ?? "",
            entries: elements(value["entries"]).compactMap { entry in
                guard let name = entry["name"]?.stringValue else { return nil }
                let key = entry["extra"]?["key"]?.stringValue ?? "l/\(machine ?? "")/\(name)"
                let stored = key.hasPrefix("f/") ? folderIcons[key] : entry["spec"]?["icon"]
                return LauncherList.Entry(
                    name: name, key: key, label: entry["spec"]?["label"]?.stringValue ?? name,
                    icon: icon(stored, withMachine: false))
            })
    }

    private static func hiddenPane(_ value: JSONValue) -> HiddenPane? {
        guard let terminal = value["terminal"]?.stringValue else { return nil }
        return HiddenPane(
            terminal: terminal, space: value["space"]?.stringValue, tab: value["tab"]?.stringValue,
            name: value["name"]?.stringValue, title: value["title"]?.stringValue,
            programName: value["program"]?["name"]?.stringValue, app: value["app"]?.stringValue,
            cwd: value["cwd"]?.stringValue, hiddenAt: date(value["hidden_at"]))
    }

    private static func elements(_ value: JSONValue?) -> [JSONValue] {
        guard case .array(let elements)? = value else { return [] }
        return elements
    }

    private static func fields(_ value: JSONValue?) -> [String: JSONValue] {
        guard case .object(let fields)? = value else { return [:] }
        return fields
    }

    private static func strings(_ value: JSONValue?) -> [String] {
        elements(value).compactMap(\.stringValue)
    }

    private static func stringFields(_ value: JSONValue?) -> [String: String] {
        fields(value).compactMapValues(\.stringValue)
    }

    private static func bool(_ value: JSONValue?) -> Bool {
        guard case .bool(let flag)? = value else { return false }
        return flag
    }

    /// Milliseconds since 1970, as `Date.now()` writes them.
    private static func date(_ value: JSONValue?) -> Date? {
        guard case .number(let milliseconds)? = value else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    // MARK: Revisions

    private static func revision(of value: JSONValue) -> String {
        var text = ""
        canonical(value, into: &text)
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func canonical(_ value: JSONValue, into text: inout String) {
        switch value {
        case .null: text += "null"
        case .bool(let flag): text += flag ? "true" : "false"
        case .number(let number):
            if number.rounded() == number, abs(number) <= 9_007_199_254_740_992 {
                text += String(Int64(number))
            } else {
                text += number.description
            }
        case .string(let string): escape(string, into: &text)
        case .array(let elements):
            text += "["
            for (index, element) in elements.enumerated() {
                if index > 0 { text += "," }
                canonical(element, into: &text)
            }
            text += "]"
        case .object(let fields):
            text += "{"
            let names = fields.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
            for (index, name) in names.enumerated() {
                if index > 0 { text += "," }
                escape(name, into: &text)
                text += ":"
                if let field = fields[name] { canonical(field, into: &text) }
            }
            text += "}"
        }
    }

    private static func escape(_ string: String, into text: inout String) {
        text += "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": text += "\\\""
            case "\\": text += "\\\\"
            case "\u{08}": text += "\\b"
            case "\u{0C}": text += "\\f"
            case "\n": text += "\\n"
            case "\r": text += "\\r"
            case "\t": text += "\\t"
            case _ where scalar.value < 0x20: text += String(format: "\\u%04x", scalar.value)
            default: text.unicodeScalars.append(scalar)
            }
        }
        text += "\""
    }

    private enum ReadError: Error {
        case incomplete
    }
}
