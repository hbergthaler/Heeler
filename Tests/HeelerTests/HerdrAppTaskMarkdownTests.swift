import Foundation
import Testing

@testable import Heeler

/// The shared task markdown vectors, which heeler-bridge's `ops.test.js` checks against the desktop's code.
@Suite struct HerdrAppTaskMarkdownTests {
    private struct Vectors: Decodable {
        struct Subtask: Decodable {
            let text: String
            let done: Bool
        }

        struct Task: Decodable {
            let id: String?
            let title: String
            let note: String
            let subtasks: [Subtask]
        }

        struct Block: Decodable {
            let title: String
            let note: String
            let subtasks: [Subtask]
            let ignored: [String]
        }

        struct Serialize: Decodable {
            let name: String
            let tasks: [Task]
            let markdown: String
        }

        struct Parse: Decodable {
            let name: String
            let markdown: String
            let blocks: [Block?]
        }

        struct Edit: Decodable {
            let name: String
            let tasks: [Task]
            let markdown: String
            let changed: [String: Task]
            let added: [Task]
            let ignored: [String]
        }

        let serialize: [Serialize]
        let parse: [Parse]
        let edit: [Edit]
    }

    private static func vectors() throws -> Vectors {
        let url = try #require(
            Bundle(for: BundleLocator.self).url(forResource: "herdr-app-task-markdown-v1", withExtension: "json"))
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    private final class BundleLocator {}

    private static func subtasks(_ list: [Vectors.Subtask]) -> [HerdrAppShared.Subtask] {
        list.map { HerdrAppShared.Subtask(text: $0.text, done: $0.done) }
    }

    private static func task(_ task: Vectors.Task) -> HerdrAppShared.Task {
        HerdrAppShared.Task(
            id: task.id ?? "", title: task.title, note: task.note, subtasks: subtasks(task.subtasks), icon: nil,
            done: false, doneAt: nil, section: .sidebar, links: [])
    }

    private struct Fields: Equatable {
        let title: String
        let note: String
        let subtasks: [HerdrAppShared.Subtask]
    }

    @Test func serialize() throws {
        let cases = try Self.vectors().serialize
        #expect(!cases.isEmpty)
        for vector in cases {
            #expect(HerdrAppTaskMarkdown.text(of: vector.tasks.map(Self.task)) == vector.markdown, "\(vector.name)")
        }
    }

    @Test func parse() throws {
        let cases = try Self.vectors().parse
        #expect(!cases.isEmpty)
        for vector in cases {
            let expected = vector.blocks.map { block in
                block.map {
                    HerdrAppTaskMarkdown.Block(
                        title: $0.title, note: $0.note, subtasks: Self.subtasks($0.subtasks), ignored: $0.ignored)
                }
            }
            #expect(HerdrAppTaskMarkdown.blocks(in: vector.markdown) == expected, "\(vector.name)")
        }
    }

    @Test func edit() throws {
        let cases = try Self.vectors().edit
        #expect(!cases.isEmpty)
        for vector in cases {
            let edit = HerdrAppTaskMarkdown.edit(vector.markdown, of: vector.tasks.map(Self.task))
            let changed = edit.changed.mapValues { Fields(title: $0.title, note: $0.note, subtasks: $0.subtasks) }
            let expectedChanged = vector.changed.mapValues {
                Fields(title: $0.title, note: $0.note, subtasks: Self.subtasks($0.subtasks))
            }
            #expect(changed == expectedChanged, "\(vector.name)")
            #expect(
                edit.added.map { Fields(title: $0.title, note: $0.note, subtasks: $0.subtasks) }
                    == vector.added.map { Fields(title: $0.title, note: $0.note, subtasks: Self.subtasks($0.subtasks)) },
                "\(vector.name)")
            #expect(edit.ignored == vector.ignored, "\(vector.name)")
        }
    }

    @Test func listKeys() {
        func key(_ typed: String, at location: Int, length: Int = 0, in text: String) -> (NSRange, String)? {
            HerdrAppTaskMarkdown.listKey(typing: typed, over: NSRange(location: location, length: length), in: text)
                .map { ($0.range, $0.text) }
        }
        let at = { (location: Int) in NSRange(location: location, length: 0) }

        #expect(key("-", at: 0, in: "")! == (at(0), "- [ ] "))
        #expect(key("-", at: 2, in: "  ")! == (at(2), "- [ ] "))
        #expect(key("-", at: 2, in: "\t\t")! == (at(2), "- [ ] "))
        #expect(key("-", at: 8, in: "# Title\n")! == (at(8), "- [ ] "))
        #expect(key("-", at: 4, in: "note") == nil)

        #expect(key("\n", at: 18, in: "- [ ] write a test")! == (at(18), "\n- [ ] "))
        #expect(key("\n", at: 10, in: "* [x] done")! == (at(10), "\n- [ ] "))
        #expect(key("\n", at: 11, in: "# T\n\n- [ ] \nnext")! == (NSRange(location: 5, length: 6), ""))
        #expect(key("\n", at: 7, in: "  - [ ]")! == (NSRange(location: 0, length: 7), ""))
        #expect(key("\n", at: 6, in: "- item") == nil)
        #expect(key("\n", at: 5, in: "plain") == nil)

        let emoji = "# 🐄 cow\n- [ ] milk"
        let length = (emoji as NSString).length
        #expect(key("\n", at: length, in: emoji)! == (at(length), "\n- [ ] "))
        #expect(key("-", at: length + 1, in: emoji + "\n")! == (at(length + 1), "- [ ] "))

        #expect(key("x", at: 0, in: "") == nil)
        #expect(key("- ", at: 0, in: "") == nil)
    }
}
