import Foundation
import Testing

@testable import Heeler

/// One change through the `heeler-bridge` inbox, over files kept in memory.
@Suite struct HerdrAppBridgeTests {
    /// Counts the sleeps and installs `reply` during the `after`-th one.
    private actor Sleeps {
        private(set) var durations: [Duration] = []
        private let files: InMemoryHostFiles
        private let reply: Data?
        private let after: Int?

        init(files: InMemoryHostFiles, reply: String? = nil, after: Int? = nil) {
            self.files = files
            self.reply = reply.map { Data($0.utf8) }
            self.after = after
        }

        func sleep(_ duration: Duration) async {
            durations.append(duration)
            if durations.count == after { await files.set(HerdrAppBridgeTests.replyPath, reply) }
        }
    }

    private struct Failure: Error {}

    private static let home = "/home/dev"
    fileprivate static let requestPath = "/home/dev/.local/state/heeler-bridge/inbox/c1.json"
    fileprivate static let replyPath = "/home/dev/.local/state/heeler-bridge/inbox/c1.reply.json"
    private static let change = HerdrAppBridge.Change(
        id: "c1",
        operation: .init(
            op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string("b")]),
            value: .array([.string("a"), .string("b")])),
        base: "rev0")

    private func send(_ files: InMemoryHostFiles, _ sleeps: Sleeps) async throws -> HerdrAppBridge.Reply {
        try await HerdrAppBridge.send(Self.change, home: Self.home, over: files) { await sleeps.sleep($0) }
    }

    @Test func theRequestHoldsOnlyIdOpBaseAndArgs() async throws {
        let files = InMemoryHostFiles(home: Self.home)
        _ = try? await send(files, Sleeps(files: files))

        let written = try #require(await files.writes.first)
        #expect(written.path == Self.requestPath)
        let fields = try JSONDecoder().decode([String: JSONValue].self, from: try #require(written.contents))
        #expect(
            fields == [
                "id": .string("c1"), "op": .string("launcher.pin"), "base": .string("rev0"),
                "args": .object(["key": .string("b")]),
            ])
    }

    @Test(arguments: [
        (#"{"id":"c1","ok":true,"revision":"rev1"}"#, HerdrAppBridge.Reply.applied(revision: "rev1")),
        (#"{"id":"c1","ok":false,"error":"stale","conflict":true}"#, .conflict),
        (#"{"id":"c1","ok":false,"error":"no such task"}"#, .conflict),
    ])
    func aReplyAppearingLaterIsReturnedAndBothFilesGo(reply: String, expected: HerdrAppBridge.Reply) async throws {
        let files = InMemoryHostFiles(files: [Self.replyPath: Data(#"{"id":"c1","ok":tr"#.utf8)], home: Self.home)
        let sleeps = Sleeps(files: files, reply: reply, after: 3)

        #expect(try await send(files, sleeps) == expected)

        #expect(await sleeps.durations.count == 3)
        #expect(await files.files.isEmpty)
        let writes = await files.writes
        #expect(writes.map(\.path) == [Self.requestPath, Self.requestPath, Self.replyPath])
        #expect(writes.dropFirst().allSatisfy { $0.contents == nil })
    }

    @Test func aReplyWithoutItsRevisionIsPolledAgain() {
        #expect(HerdrAppBridge.reply(in: Data(#"{"id":"c1","ok":true}"#.utf8)) == nil)
        #expect(HerdrAppBridge.reply(in: Data(#"{"id":"c1","ok":"yes"}"#.utf8)) == nil)
    }

    @Test func withoutAReplyItTimesOutAfterTenSecondsAndRemovesTheRequest() async throws {
        let files = InMemoryHostFiles(home: Self.home)
        let sleeps = Sleeps(files: files)

        await #expect(throws: HerdrAppBridge.TimedOut.self) { try await send(files, sleeps) }

        #expect(await sleeps.durations == Array(repeating: .milliseconds(500), count: 20))
        #expect(await files.files[Self.requestPath] == nil)
    }

    @Test func aReplyDuringTheLastSleepIsReturned() async throws {
        let files = InMemoryHostFiles(home: Self.home)
        let sleeps = Sleeps(files: files, reply: #"{"id":"c1","ok":true,"revision":"rev1"}"#, after: 20)

        #expect(try await send(files, sleeps) == .applied(revision: "rev1"))
        #expect(await files.files.isEmpty)
    }

    @Test func aFailedReadRemovesTheRequestAndIsRethrown() async throws {
        let files = InMemoryHostFiles(home: Self.home)
        await files.onRead(of: Self.replyPath) { _ in throw Failure() }

        await #expect(throws: Failure.self) { try await send(files, Sleeps(files: files)) }

        #expect(await files.files[Self.requestPath] == nil)
    }

    @Test func aRequestLeftByAnEarlierTryIsAnswered() async throws {
        let request = try HerdrAppBridge.request(Self.change)
        let files = InMemoryHostFiles(
            files: [
                Self.requestPath: request,
                Self.replyPath: Data(#"{"id":"c1","ok":true,"revision":"rev1"}"#.utf8),
            ], home: Self.home)

        #expect(try await send(files, Sleeps(files: files)) == .applied(revision: "rev1"))
        #expect(await files.files.isEmpty)
    }
}

/// The Herdr App Home's changes: sent while its desktop app answers, queued on
/// the device while it does not, and replayed in order.
@MainActor
@Suite struct HerdrAppBridgeQueueTests {
    private enum Answer {
        /// Installs the change's value and replies with its revision.
        case apply
        case conflict
        case fail
    }

    @MainActor
    private final class Box {
        var hosts: [Host]
        var reachable: Set<Host.ID>
        var values: [String: JSONValue] = Box.initial
        var reads = 0
        /// Parks the next read, which then answers the values from before it parked.
        var holdsRead = false
        var heldRead: CheckedContinuation<Void, Never>?
        var running = false
        var sent: [HerdrAppBridge.Change] = []
        /// Answers in order; past them every send times out.
        var answers: [Answer] = []

        static let initial: [String: JSONValue] = [
            "launcher.pins": .array([.string("a")]), "space.colors": .object(["sp1": .string("ansi1")]),
        ]

        init(hosts: [Host]) {
            self.hosts = hosts
            reachable = Set(hosts.map(\.id))
        }

        func read() async -> [String: JSONValue] {
            reads += 1
            let values = values
            if holdsRead {
                holdsRead = false
                await withCheckedContinuation { heldRead = $0 }
            }
            return values
        }

        func send(_ change: HerdrAppBridge.Change) throws -> HerdrAppBridge.Reply {
            sent.append(change)
            guard !answers.isEmpty else { throw HerdrAppBridge.TimedOut() }
            switch answers.removeFirst() {
            case .apply:
                values[change.operation.key] = change.operation.value
                return .applied(revision: HerdrAppShared(values: values).revisions[change.operation.key] ?? "")
            case .conflict:
                return .conflict
            case .fail:
                throw Failure()
            }
        }
    }

    private struct Failure: Error {}

    private static let mac = Host(name: "Mac", address: "mac.local", username: "dev", serverKind: .herdrCore)
    private static let spark = Host(name: "Spark", address: "spark.local", username: "dev", serverKind: .herdrCore)
    private static let pinB = HerdrAppBridge.Operation(
        op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string("b")]),
        value: .array([.string("a"), .string("b")]))
    private static let pinC = HerdrAppBridge.Operation(
        op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string("c")]),
        value: .array([.string("a"), .string("b"), .string("c")]))
    private static let color = HerdrAppBridge.Operation(
        op: "space.color", key: "space.colors", args: .object(["space": .string("sp1")]),
        value: .object(["sp1": .string("ansi2")]))

    private let queueFile = FileManager.default.temporaryDirectory
        .appending(path: "herdr-app-queue-\(UUID().uuidString)", directoryHint: .isDirectory)
        .appending(path: "queue.json", directoryHint: .notDirectory)

    private func revision(_ key: String, of values: [String: JSONValue] = Box.initial) -> String? {
        HerdrAppShared(values: values).revisions[key]
    }

    /// A store whose home is the first Host, read once.
    private func store(_ box: Box) async -> HerdrAppSharedStore {
        let store = HerdrAppSharedStore(
            queueFile: queueFile,
            hosts: { box.hosts },
            isReachable: { box.reachable.contains($0) },
            read: { _ in await box.read() },
            desktopAppIsRunning: { _ in box.running },
            send: { _, change in try box.send(change) })
        if let first = box.hosts.first { store.desktopAppsAnswered(on: [first.id]) }
        await store.refresh()
        return store
    }

    @Test func aChangeIsSentOnTheLastReadsRevisionAndReadAgain() async {
        let box = Box(hosts: [Self.mac])
        box.running = true
        box.answers = [.apply]
        let store = await store(box)

        #expect(await store.submit(Self.pinB) == .applied)

        #expect(box.sent.map(\.operation) == [Self.pinB])
        #expect(box.sent.first?.base == revision("launcher.pins"))
        #expect(box.reads == 2)
        #expect(store.shared?.launcherPins == ["a", "b"])
        #expect(store.pending.isEmpty)
    }

    @Test func aReadRunningDuringTheSendIsNotTakenForTheReadAfterIt() async {
        let box = Box(hosts: [Self.mac])
        box.running = true
        box.answers = [.apply]
        let store = await store(box)
        box.holdsRead = true
        let older = Task { await store.refresh() }
        while box.heldRead == nil { await Task.yield() }

        let submit = Task { await store.submit(Self.pinB) }
        while box.sent.isEmpty { await Task.yield() }
        box.heldRead?.resume()
        await older.value

        #expect(await submit.value == .applied)
        #expect(store.shared?.launcherPins == ["a", "b"])
    }

    @Test func aTimedOutChangeFailsWithNothingQueued() async {
        let box = Box(hosts: [Self.mac])
        box.running = true
        let store = await store(box)
        let before = store.shared

        #expect(await store.submit(Self.pinB) == .failed)

        #expect(box.sent.count == 1)
        #expect(store.pending.isEmpty)
        #expect(store.conflicts.isEmpty)
        #expect(store.shared == before)
    }

    @Test func aChangeIsQueuedWhileTheAppDoesNotAnswer() async {
        let box = Box(hosts: [Self.mac])
        let store = await store(box)

        #expect(await store.submit(Self.pinB) == .queued)

        #expect(box.sent.isEmpty)
        #expect(store.pending.map(\.operation) == [Self.pinB])
        #expect(store.pending.first?.base == revision("launcher.pins"))
        #expect(store.shared?.launcherPins == ["a", "b"])
        let relaunched = await self.store(box)
        #expect(relaunched.pending == store.pending)
        #expect(relaunched.shared?.launcherPins == ["a", "b"])
    }

    @Test func aChangeIsQueuedWhileTheHomeIsOutOfReach() async {
        let box = Box(hosts: [Self.mac])
        box.running = true
        let store = await store(box)
        box.reachable = []

        #expect(await store.submit(Self.pinB) == .queued)

        #expect(box.sent.isEmpty)
        #expect(store.pending.map(\.operation) == [Self.pinB])
        #expect(store.shared?.launcherPins == ["a", "b"])
    }

    @Test func theQueueIsReplayedInOrderOnceTheAppAnswers() async {
        let box = Box(hosts: [Self.mac])
        let store = await store(box)
        _ = await store.submit(Self.pinB)
        _ = await store.submit(Self.pinC)
        _ = await store.submit(Self.color)
        let queued = store.pending
        box.running = true
        box.answers = [.apply, .apply, .apply]
        let reads = box.reads

        await store.refresh()

        #expect(box.sent.map(\.id) == queued.map(\.id))
        let afterB = revision("launcher.pins", of: ["launcher.pins": Self.pinB.value])
        #expect(box.sent.map(\.base) == [revision("launcher.pins"), afterB, revision("space.colors")])
        #expect(box.reads == reads + 1)
        #expect(store.pending.isEmpty)
        #expect(store.shared?.launcherPins == ["a", "b", "c"])
    }

    @Test func aSendFailingMidReplayKeepsItAndTheRestPending() async {
        let box = Box(hosts: [Self.mac])
        let store = await store(box)
        _ = await store.submit(Self.pinB)
        _ = await store.submit(Self.pinC)
        _ = await store.submit(Self.color)
        let queued = store.pending
        box.running = true
        box.answers = [.apply, .fail]

        await store.refresh()

        #expect(box.sent.count == 2)
        #expect(store.pending.map(\.id) == queued.dropFirst().map(\.id))
        #expect(store.pending.first?.base == revision("launcher.pins", of: ["launcher.pins": Self.pinB.value]))
    }

    @Test func aConflictDropsItsValuesAndIsListedForRetryOrDiscard() async {
        let box = Box(hosts: [Self.mac])
        let store = await store(box)
        _ = await store.submit(Self.pinB)
        _ = await store.submit(Self.pinC)
        _ = await store.submit(Self.color)
        let queued = store.pending
        box.running = true
        box.answers = [.conflict, .apply]

        await store.refresh()

        #expect(box.sent.map(\.operation) == [Self.pinB, Self.color])
        #expect(store.pending.isEmpty)
        #expect(store.conflicts.map(\.id) == [queued[0].id, queued[1].id])
        #expect(store.shared?.launcherPins == ["a"])
        #expect(store.shared?.spaceColors == ["sp1": "ansi2"])

        store.discard(queued[1].id)
        #expect(store.conflicts.map(\.id) == [queued[0].id])

        box.answers = [.fail]
        #expect(await store.retry(queued[0].id) == .failed)
        #expect(store.conflicts.map(\.id) == [queued[0].id])

        box.values["launcher.pins"] = .array([.string("x")])
        await store.refresh()
        box.answers = [.apply]
        #expect(await store.retry(queued[0].id) == .applied)
        #expect(store.conflicts.isEmpty)
        #expect(box.sent.last?.operation == Self.pinB)
        #expect(box.sent.last?.id != queued[0].id)
        #expect(box.sent.last?.base == revision("launcher.pins", of: ["launcher.pins": .array([.string("x")])]))
    }

    @Test func aSubmitWhileChangesArePendingSendsThemFirst() async {
        let box = Box(hosts: [Self.mac])
        let store = await store(box)
        _ = await store.submit(Self.pinB)
        box.running = true
        box.answers = [.apply, .apply]

        #expect(await store.submit(Self.color) == .applied)

        #expect(box.sent.map(\.operation) == [Self.pinB, Self.color])
        #expect(store.pending.isEmpty)
    }

    @Test func aSubmitOnTopOfAPendingChangeThatConflictsIsNotSent() async {
        let box = Box(hosts: [Self.mac])
        let store = await store(box)
        _ = await store.submit(Self.pinB)
        box.running = true
        box.answers = [.conflict]

        #expect(await store.submit(Self.pinC) == .conflict)

        #expect(box.sent.map(\.operation) == [Self.pinB])
        #expect(store.conflicts.map(\.operation) == [Self.pinB, Self.pinC])
    }

    @Test func twoQuickSubmitsAreSentOneAfterTheOther() async {
        let box = Box(hosts: [Self.mac])
        box.running = true
        box.answers = [.apply, .apply]
        let store = await store(box)

        let first = Task { await store.submit(Self.pinB) }
        let second = Task { await store.submit(Self.pinC) }

        #expect(await first.value == .applied)
        #expect(await second.value == .applied)
        let afterB = revision("launcher.pins", of: ["launcher.pins": Self.pinB.value])
        #expect(box.sent.map(\.base) == [revision("launcher.pins"), afterB])
    }

    @Test func aQueueOfAnotherHomeOrUserIsNeitherShownNorReplayed() async {
        let foreign = [
            HerdrAppBridge.Queue(
                hostID: Self.spark.id, username: "dev",
                pending: [.init(id: "s1", operation: Self.pinB, base: "rev0")], conflicts: []),
            HerdrAppBridge.Queue(
                hostID: Self.mac.id, username: "root",
                pending: [.init(id: "r1", operation: Self.color, base: "rev0")], conflicts: []),
        ]
        HerdrAppBridge.QueueFile(url: queueFile).save(foreign)
        let box = Box(hosts: [Self.mac, Self.spark])
        box.running = true
        let store = await store(box)
        await store.refresh()

        #expect(store.pending.isEmpty)
        #expect(store.shared == HerdrAppShared(values: Box.initial))
        #expect(box.sent.isEmpty)

        box.running = false
        #expect(await store.submit(Self.pinC) == .queued)
        let saved = HerdrAppBridge.QueueFile(url: queueFile).load()
        #expect(saved.count == 3)
        #expect(foreign.allSatisfy { saved.contains($0) })
    }
}
