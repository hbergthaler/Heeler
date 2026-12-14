import Foundation
import Testing

@testable import Heeler

/// The desktop's `tickNext()` and `untickLast()`: the lookup, the stack of 20, and skipped changed entries.
@MainActor
@Suite struct HerdrAppTaskTicksTests {
    @MainActor
    private final class Box {
        var values: [String: JSONValue]
        var hosts = [HerdrAppTaskTicksTests.host]
        var running = true
        var refuses = false
        var sent: [HerdrAppBridge.Change] = []
        /// How many times the desktop's values were read.
        var reads = 0
        /// Parks the next read after a change went out in `heldRead`, and only that one.
        var holdsRead = false
        var heldRead: CheckedContinuation<Void, Never>?

        init(values: [String: JSONValue]) {
            self.values = values
        }

        func read() async -> [String: JSONValue] {
            reads += 1
            let read = values
            if holdsRead, !sent.isEmpty {
                holdsRead = false
                await withCheckedContinuation { heldRead = $0 }
            }
            return read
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

    private func store(_ tasks: JSONValue = Self.tasks()) async -> (HerdrAppSharedStore, Box) {
        let box = Box(values: [HerdrAppTaskEdit.key: tasks])
        let store = HerdrAppSharedStore(
            hosts: { box.hosts }, isReachable: { _ in true }, read: { _ in await box.read() },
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

    /// The Agent `t1`, claude in the desktop space `w1`, as its core lists it.
    private static let agentInSpace = json(
        #"""
        {"address":"t1","cwd":"/work/app","state":"live","argv":["/bin/zsh"],"keep":false,"title":"",
         "cols":80,"rows":24,"pid":7,"name":null,"reason":null,"parent":null,
         "foreground":{"pid":40,"name":"claude","argv":["claude"],"cwd":"/work/app"},
         "status":{"state":"working","app":"claude-code"},
         "labels":{"herdr.space":"w1","herdr.tab":"tb1"}}
        """#)

    /// The task `t1` alone, linked to nothing or to the Agent `t1`'s pane in `w1`.
    private static func task(_ subtasks: [(String, Bool)], linked: Bool) -> JSONValue {
        let list = subtasks.map { #"{"text":"\#($0.0)","done":\#($0.1)}"# }.joined(separator: ",")
        let links =
            linked
            ? #"""
            {"link":{"space":"w1","machine":null,"folder":"/work/app","name":"app","named":false},
             "pane":{"pane":null,"terminal":"t1","label":"claude"}}
            """# : ""
        return json(
            #"""
            {"tasks":[
              {"id":"t1","title":"Bridge","note":"","section":"sidebar","done":false,"doneAt":null,"icon":null,
               "subtasks":[\#(list)],"links":[\#(links)]}
            ]}
            """#)
    }

    /// A Console whose core Hosts connect to `core`.
    private static func console(over core: ScriptedCoreTransport) -> ConsoleStore {
        ConsoleStore(
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { throw TransportError.sshUnreachable(detail: "not a Herdr TUI Host") },
                    keepalive: nil)
            },
            connectCore: { _ in throw TransportError.sshUnreachable(detail: "no connection but the session's") },
            makeCoreSession: { _ in HerdrCoreHostSession(connect: { core }, keepalive: nil) },
            coreHostMemory: HerdrCoreHostMemory(
                defaults: UserDefaults(suiteName: "task-ticks-\(UUID().uuidString)") ?? .standard),
            herdrAppRename: false)
    }

    private func waitUntil(
        _ what: String, _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    /// Taps the Agent screen's Tick Next Subtask, which works in the background, and waits for its toast.
    private func tap(
        _ action: AgentDetailHeaderAction?, on store: HerdrAppSharedStore,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> HerdrAppTaskTicks.Notice? {
        store.tickNotice = nil
        try #require(action, sourceLocation: sourceLocation).perform()
        try await waitUntil("the toast", { store.tickNotice != nil }, sourceLocation: sourceLocation)
        return store.tickNotice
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
        ticks.push(Tick(task: "gone", index: 1, text: "b"))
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

    /// A second tap made while the phone reads the desktop back after the first tick, so while it still shows the
    /// read from before that tick, picks its subtask once that read is back: it ticks `c` rather than `a` again,
    /// and its toast names `c`.
    @Test func aQuickSecondTickTicksTheSubtaskAfterTheFirst() async {
        let (store, box) = await store(Self.tasks([("a", false), ("b", true), ("c", false)]))
        box.holdsRead = true
        let first = Task { await store.tickNext(of: "t1") }
        while box.heldRead == nil { await Task.yield() }
        #expect(subtasks(store) == [false, true, false])

        let second = Task { await store.tickNext(of: "t1") }
        for _ in 0..<10 { await Task.yield() }
        box.heldRead?.resume()
        await first.value
        await second.value

        #expect(
            box.sent.map(\.operation.args) == [
                Self.json(#"{"id":"t1","index":0,"done":true}"#), Self.json(#"{"id":"t1","index":2,"done":true}"#),
            ])
        #expect(store.tickNotice == .ticked("c", next: nil))
        #expect(store.ticks.stack.map(\.text) == ["a", "c"])
        #expect(subtasks(store) == [true, true, true])

        // When the first tap ticked the last open subtask, the second finds none and says so.
        let (last, lastBox) = await self.store(Self.tasks([("a", false), ("b", true)]))
        lastBox.holdsRead = true
        let tick = Task { await last.tickNext(of: "t1") }
        while lastBox.heldRead == nil { await Task.yield() }
        let again = Task { await last.tickNext(of: "t1") }
        for _ in 0..<10 { await Task.yield() }
        lastBox.heldRead?.resume()
        await tick.value
        await again.value

        #expect(lastBox.sent.count == 1)
        #expect(last.tickNotice == .noOpenSubtask(task: "Bridge"))
        #expect(last.ticks.stack.map(\.text) == ["a"])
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

    /// Only a tick's toast offers Undo, as on the desktop. Undo on "c · Open again" would run Undo Last Tick again
    /// and reopen `a` rather than tick `c`, so `a` stays for Undo Last Tick in the menus.
    @Test func onlyATicksToastOffersUndo() async {
        let (store, _) = await store()
        await store.tickNext(of: "t1")
        await store.tickNext(of: "t1")
        #expect(store.tickNotice?.offersUndo == true)

        await store.untickLast()
        #expect(store.tickNotice == .reopened("c"))
        #expect(store.tickNotice?.offersUndo == false)
        #expect(store.ticks.stack == [Tick(task: "t1", index: 0, text: "a")])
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

    /// Every notice is a new one for the toast, also one equal to the notice it shows: a second "No task here" or
    /// "Nothing to undo" is read out again and closes 5 s after it, not 5 s after the first.
    @Test func aRepeatedNoticeIsANewOne() async {
        let (store, _) = await store()
        var ids: [UUID] = []
        for _ in 0..<2 {
            await store.tickNext(of: nil)
            #expect(store.tickNotice == .noTask)
            ids.append(store.ticks.noticeID)
        }
        for _ in 0..<2 {
            await store.untickLast()
            #expect(store.tickNotice == .nothingToUndo)
            ids.append(store.ticks.noticeID)
        }
        #expect(Set(ids).count == 4)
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

    /// Ticks are the Home's and user's they were made on. Picking another Home in Settings, or the Home's Host
    /// signing in as another user, empties them and clears the toast, so Undo Last Tick reopens nothing there, not
    /// even a task of the same id, as in a `shared.json` copied from the first Home. Picking the same Home keeps them.
    @Test func anotherHomeOrUserEmptiesTheTicks() async {
        let spark = Host(name: "Spark", address: "spark.local", username: "dev", serverKind: .herdrCore)
        var ops = Self.host
        ops.username = "ops"
        for move in ["another Home", "another user"] {
            let (store, box) = await store()
            box.hosts = [Self.host, spark]
            await store.tickNext(of: "t1")
            store.overrideHostID = Self.host.id
            await store.refresh()
            #expect(store.ticks.stack == [Tick(task: "t1", index: 0, text: "a")], "\(move)")
            #expect(store.tickNotice == .ticked("a", next: "c"), "\(move)")

            if move == "another Home" {
                store.overrideHostID = spark.id
            } else {
                box.hosts = [ops, spark]
            }
            await store.refresh()
            #expect(subtasks(store) == [true, true, false, false], "\(move)")
            #expect(store.ticks.isEmpty, "\(move)")
            #expect(store.tickNotice == nil, "\(move)")

            await store.untickLast()
            #expect(store.tickNotice == .nothingToUndo, "\(move)")
            #expect(subtasks(store) == [true, true, false, false], "\(move)")
            #expect(box.sent.count == 1, "\(move)")
        }
    }

    /// The Agent screen's Tick Next Subtask reads the desktop's tasks before it looks up the pane's task, so a task
    /// the desktop linked to the pane, or a subtask it added, since the phone's last read is what it ticks.
    @Test func tickNextOnTheAgentScreenReadsTheDesktopsTasksFirst() async throws {
        let core = ScriptedCoreTransport(subscribeResults: [
            .object(["seq": .number(1), "channel": .number(1), "terminals": .array([Self.agentInSpace])])
        ])
        let console = Self.console(over: core)
        console.setHosts([Self.host])
        defer { console.setHosts([]) }
        await console.resume()
        try await waitUntil("the Agent") { !console.agents.isEmpty }
        let agent = try #require(console.agents.first { $0.agent.paneID == "t1" })

        // When the phone last read the desktop's tasks, no task was linked to the pane.
        let (store, box) = await store(Self.task([("a", false)], linked: false))
        let tickNext = AgentDetailHeaderAction.taskTicks(
            for: agent, console: console, store: store, keepingTo: console.corePin(on: agent.hostID)
        ).first { $0.id == "tick-next" }

        // The desktop links the task to the pane.
        box.values[HerdrAppTaskEdit.key] = Self.task([("a", false)], linked: true)
        let linked = try await tap(tickNext, on: store)
        #expect(linked == .ticked("a", next: nil))
        #expect(box.sent.last?.operation.args == Self.json(#"{"id":"t1","index":0,"done":true}"#))

        // The desktop adds a subtask to it.
        box.values[HerdrAppTaskEdit.key] = Self.task([("a", true), ("b", false)], linked: true)
        let added = try await tap(tickNext, on: store)
        #expect(added == .ticked("b", next: nil))
        #expect(box.sent.last?.operation.args == Self.json(#"{"id":"t1","index":1,"done":true}"#))
        #expect(box.sent.count == 2)
    }

    /// An Agent screen keeps to the core it opened on (ADR 0031). Once another core serves the Host, and gives the
    /// screen's address to a pane linked to an open task, the screen offers no ticks, and Tick Next Subtask in its
    /// menu from before ticks nothing: that pane is another Agent. A screen opened on the new core offers them.
    @Test func anAgentScreenLeftOnAGoneCoreTicksNothing() async throws {
        let core = ScriptedCoreTransport(subscribeResults: [
            .object(["seq": .number(1), "channel": .number(1), "terminals": .array([Self.agentInSpace])])
        ])
        let console = Self.console(over: core)
        console.setHosts([Self.host])
        defer { console.setHosts([]) }
        await console.resume()
        try await waitUntil("the Agent") { !console.agents.isEmpty }
        let agent = try #require(console.agents.first { $0.agent.paneID == "t1" })
        let pin = console.corePin(on: agent.hostID)
        #expect(pin.joined == "c1")

        let (store, box) = await store(Self.task([("a", false)], linked: true))
        let tickNext = try #require(
            AgentDetailHeaderAction.taskTicks(for: agent, console: console, store: store, keepingTo: pin)
                .first { $0.id == "tick-next" })

        // The core is replaced, and the new one lists its own pane at `t1` in `w1`.
        await core.setCoreID("c2")
        await core.endLink()
        try await waitUntil("the new core's Agent") {
            console.hostCores[agent.hostID] == "c2" && !console.hostsAwaitingSnapshot.contains(agent.hostID)
                && console.agents.contains { $0.agent.paneID == "t1" }
        }
        #expect(console.hasLeftCore(pin, on: agent.hostID))
        #expect(AgentDetailHeaderAction.taskTicks(for: agent, console: console, store: store, keepingTo: pin).isEmpty)
        let newAgent = try #require(console.agents.first { $0.agent.paneID == "t1" })
        let offered = AgentDetailHeaderAction.taskTicks(
            for: newAgent, console: console, store: store, keepingTo: console.corePin(on: agent.hostID))
        #expect(offered.map(\.id) == ["tick-next"])

        // The old screen's menu was open from before: its tap reads the desktop, then ticks nothing.
        let reads = box.reads
        tickNext.perform()
        try await waitUntil("the tap's read") { box.reads > reads }
        try await Task.sleep(for: .milliseconds(200))
        #expect(box.sent.isEmpty)
        #expect(store.tickNotice == nil)
        #expect(subtasks(store) == [false])
    }
}
