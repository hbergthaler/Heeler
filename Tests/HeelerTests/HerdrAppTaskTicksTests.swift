import Foundation
import Testing

@testable import Heeler

/// The desktop's `tickNext()` and `untickLast()`: the lookup, the stack of 20, and skipped changed entries.
@MainActor
@Suite struct HerdrAppTaskTicksTests {
    @MainActor
    private final class Box {
        var values: [String: JSONValue]
        var running = true
        var refuses = false
        var sent: [HerdrAppBridge.Change] = []

        init(values: [String: JSONValue]) {
            self.values = values
        }

        func send(_ change: HerdrAppBridge.Change) -> HerdrAppBridge.Reply {
            sent.append(change)
            if refuses { return .conflict }
            values[change.operation.key] = change.operation.value
            return .applied(revision: HerdrAppShared(values: values).revisions[change.operation.key] ?? "")
        }
    }

    private typealias Tick = HerdrAppTaskTicks.Tick

    private static let host = Host(name: "Mac", address: "mac.local", username: "dev", serverKind: .herdrCore)

    private static func tasks(_ subtasks: [(String, Bool)] = [("a", false), ("b", true), ("c", false), ("d", false)])
        -> JSONValue
    {
        let list = subtasks.map { #"{"text":"\#($0.0)","done":\#($0.1)}"# }.joined(separator: ",")
        let text = #"""
            {"tasks":[
              {"id":"t1","title":"Bridge","note":"","section":"sidebar","done":false,"doneAt":null,"icon":null,
               "subtasks":[\#(list)],
               "links":[{"link":{"space":"w1","machine":null,"folder":"/src/heeler","name":"heeler","named":true},"pane":null}]},
              {"id":"t2","title":"Later","note":"","section":"sidebar","done":false,"doneAt":null,"icon":null,"subtasks":[],
               "links":[{"link":{"space":"w1","machine":null,"folder":"/src/heeler","name":"heeler","named":true},"pane":null}]}
            ]}
            """#
        return (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
    }

    private static func decoded(_ value: JSONValue = tasks()) -> [HerdrAppShared.Task] {
        HerdrAppShared(values: [HerdrAppTaskEdit.key: value]).tasks
    }

    private func store() async -> (HerdrAppSharedStore, Box) {
        let box = Box(values: [HerdrAppTaskEdit.key: Self.tasks()])
        let store = HerdrAppSharedStore(
            hosts: { [Self.host] }, isReachable: { _ in true }, read: { _ in box.values },
            desktopAppIsRunning: { _ in box.running }, send: { _, change in box.send(change) })
        store.desktopAppsAnswered(on: [Self.host.id])
        await store.refresh()
        return (store, box)
    }

    private func subtasks(_ store: HerdrAppSharedStore) -> [Bool]? {
        store.shared?.tasks.first { $0.id == "t1" }?.subtasks.map(\.done)
    }

    private static func json(_ text: String) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
    }

    @Test func theNextIsTheFirstOpenSubtaskWithTheOpenOneAfterIt() throws {
        let all = Self.decoded()
        let t1 = try #require(all.first { $0.id == "t1" })
        let next = try #require(HerdrAppTaskTicks.next(in: t1))
        #expect(next.tick == Tick(task: "t1", index: 0, text: "a"))
        #expect(next.following == "c")

        let skipping = try #require(Self.decoded(Self.tasks([("a", true), ("b", true), ("c", false), ("d", false)])).first)
        #expect(HerdrAppTaskTicks.next(in: skipping)?.tick == Tick(task: "t1", index: 2, text: "c"))
        #expect(HerdrAppTaskTicks.next(in: skipping)?.following == "d")

        let last = try #require(Self.decoded(Self.tasks([("a", true), ("d", false)])).first)
        #expect(HerdrAppTaskTicks.next(in: last)?.tick.index == 1)
        #expect(HerdrAppTaskTicks.next(in: last)?.following == nil)

        let none = try #require(Self.decoded(Self.tasks([("a", true)])).first)
        #expect(HerdrAppTaskTicks.next(in: none) == nil)
        #expect(HerdrAppTaskTicks.next(in: try #require(all.last)) == nil)
    }

    @Test func theStackKeepsTheNewestTwenty() {
        var ticks = HerdrAppTaskTicks()
        for index in 0..<21 { ticks.push(Tick(task: "t1", index: index, text: "\(index)")) }
        #expect(ticks.stack.count == 20)
        #expect(ticks.stack.first?.index == 1)
        #expect(ticks.stack.last?.index == 20)
    }

    @Test func changedEntriesAreSkippedAndDropped() {
        var ticks = HerdrAppTaskTicks()
        ticks.push(Tick(task: "t1", index: 1, text: "b"))
        ticks.push(Tick(task: "gone", index: 0, text: "a"))
        ticks.push(Tick(task: "t1", index: 9, text: "z"))
        ticks.push(Tick(task: "t1", index: 1, text: "B"))
        ticks.push(Tick(task: "t1", index: 0, text: "a"))

        #expect(ticks.popUnchanged(in: Self.decoded()) == Tick(task: "t1", index: 1, text: "b"))
        #expect(ticks.isEmpty)
        #expect(ticks.popUnchanged(in: Self.decoded()) == nil)
    }

    @Test func tickNextTicksEachOpenSubtaskInTurn() async {
        let (store, box) = await store()

        await store.tickNext(of: "t1")
        #expect(box.sent.last?.operation.op == "task.tick")
        #expect(box.sent.last?.operation.args == Self.json(#"{"id":"t1","index":0,"done":true}"#))
        #expect(store.tickNotice == .ticked("a", next: "c"))

        await store.tickNext(of: "t1")
        #expect(box.sent.last?.operation.args == Self.json(#"{"id":"t1","index":2,"done":true}"#))
        #expect(store.tickNotice == .ticked("c", next: "d"))

        await store.tickNext(of: "t1")
        #expect(store.tickNotice == .ticked("d", next: nil))
        #expect(subtasks(store) == [true, true, true, true])
        #expect(store.ticks.stack.map(\.index) == [0, 2, 3])

        await store.tickNext(of: "t1")
        #expect(store.tickNotice == .noOpenSubtask(task: "Bridge"))
        await store.tickNext(of: "t2")
        #expect(store.tickNotice == .noOpenSubtask(task: "Later"))
        await store.tickNext(of: nil)
        #expect(store.tickNotice == .noTask)
        await store.tickNext(of: "gone")
        #expect(store.tickNotice == .noTask)
        #expect(box.sent.count == 3)
    }

    @Test func untickLastReopensTheTicksNewestFirst() async {
        let (store, box) = await store()
        await store.tickNext(of: "t1")
        await store.tickNext(of: "t1")

        await store.untickLast()
        #expect(box.sent.last?.operation.args == Self.json(#"{"id":"t1","index":2,"done":false}"#))
        #expect(store.tickNotice == .reopened("c"))

        await store.untickLast()
        #expect(box.sent.last?.operation.args == Self.json(#"{"id":"t1","index":0,"done":false}"#))
        #expect(store.tickNotice == .reopened("a"))
        #expect(subtasks(store) == [false, true, false, false])

        await store.untickLast()
        #expect(store.tickNotice == .nothingToUndo)
        #expect(box.sent.count == 4)
    }

    @Test func anUndoSkipsASubtaskTheDesktopChanged() async {
        for changed in [("c", false), ("c edited", true)] {
            let (store, box) = await store()
            await store.tickNext(of: "t1")
            await store.tickNext(of: "t1")
            box.values[HerdrAppTaskEdit.key] = Self.tasks([("a", true), ("b", true), changed, ("d", false)])
            await store.refresh()

            await store.untickLast()
            #expect(box.sent.last?.operation.args == Self.json(#"{"id":"t1","index":0,"done":false}"#))
            #expect(store.tickNotice == .reopened("a"))
            #expect(store.ticks.isEmpty)
        }
    }

    @Test func aQueuedTickIsUndoneOnTheDevice() async {
        let (store, box) = await store()
        box.running = false

        await store.tickNext(of: "t1")
        #expect(store.tickNotice == .ticked("a", next: "c"))
        #expect(subtasks(store) == [true, true, false, false])

        await store.untickLast()
        #expect(store.tickNotice == .reopened("a"))
        #expect(subtasks(store) == [false, true, false, false])
        #expect(box.sent.isEmpty)
    }

    @Test func aRefusedUndoKeepsTheTick() async {
        let (store, box) = await store()
        await store.tickNext(of: "t1")
        box.refuses = true

        await store.untickLast()
        #expect(store.tickNotice == .notApplied(.conflict))
        #expect(store.ticks.stack == [Tick(task: "t1", index: 0, text: "a")])
    }
}
