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
}
