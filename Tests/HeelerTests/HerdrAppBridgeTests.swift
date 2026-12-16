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

    @Test func aFailedReadLeavesTheRequestForTheNextTry() async throws {
        let files = InMemoryHostFiles(home: Self.home)
        await files.onRead(of: Self.replyPath) { _ in throw Failure() }

        await #expect(throws: HerdrAppBridge.RequestMayRemain.self) { try await send(files, Sleeps(files: files)) }

        #expect(await files.files[Self.requestPath] == (try HerdrAppBridge.request(Self.change)))
        await files.set(Self.replyPath, Data(#"{"id":"c1","ok":true,"revision":"rev1"}"#.utf8))
        #expect(try await send(files, Sleeps(files: files)) == .applied(revision: "rev1"))
        #expect(await files.files.isEmpty)
    }

    @Test func aRequestWriteWhoseAnswerIsLostIsRemoved() async throws {
        let files = InMemoryHostFiles(home: Self.home)
        let sleeps = Sleeps(files: files)
        await files.loseNextReplaceAnswer(TransportError.hostFileTimedOut)

        await #expect(throws: TransportError.hostFileTimedOut) { try await send(files, sleeps) }

        #expect(await files.files[Self.requestPath] == nil)
        #expect(await files.writes.map(\.path) == [Self.requestPath, Self.requestPath])
        #expect(await sleeps.durations.isEmpty)
    }

    @Test func aRequestThatCannotBeRemovedMayRemain() async throws {
        let files = InMemoryHostFiles(home: Self.home)
        await files.loseNextReplaceAnswer(TransportError.hostFileTimedOut, andConnection: true)

        await #expect(throws: HerdrAppBridge.RequestMayRemain.self) { try await send(files, Sleeps(files: files)) }

        #expect(await files.files[Self.requestPath] != nil)
    }

    /// As before the mod makes its inbox folder: the write and its removal both
    /// meet SFTP's "no such file", so the request never landed.
    @Test func aRequestWithoutItsInboxFolderFailsWithTheWritesError() async throws {
        let files = InMemoryHostFiles(home: Self.home)
        let sleeps = Sleeps(files: files)
        await files.setReplaceFailure(TransportError.hostFileUnreadable(status: 2))

        await #expect(throws: TransportError.hostFileUnreadable(status: 2)) { try await send(files, sleeps) }

        #expect(await sleeps.durations.isEmpty)
    }

    @Test func aTimeoutWhoseRemovalFailsMayRemain() async throws {
        let files = InMemoryHostFiles(home: Self.home)

        await #expect(throws: HerdrAppBridge.RequestMayRemain.self) {
            try await HerdrAppBridge.send(Self.change, home: Self.home, over: files) { _ in
                await files.setReplaceFailure(Failure())
            }
        }

        #expect(await files.files[Self.requestPath] != nil)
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
        /// Applies the change, a `launcher.pin` to the pins the desktop has as
        /// the bridge does and any other by installing its value, and replies
        /// with `desktop-<sends so far>`, a revision no hash the device computes
        /// matches, as when the desktop stores what the device cannot predict,
        /// such as a done time.
        case apply
        case conflict
        case fail
        /// Throws as a send that cannot tell whether its request is still in the inbox.
        case mayRemain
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
        /// Parks the next send, as a desktop app whose bridge mod does not
        /// answer keeps it waiting out its 10 s, then answers it as above.
        var holdsSend = false
        var heldSend: CheckedContinuation<Void, Never>?
        /// Runs inside the next send before it answers, as something the user
        /// does while a change is on its way.
        var duringNextSend: (@MainActor () -> Void)?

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

        func send(_ change: HerdrAppBridge.Change) async throws -> HerdrAppBridge.Reply {
            sent.append(change)
            if holdsSend {
                holdsSend = false
                await withCheckedContinuation { heldSend = $0 }
            }
            if let hook = duringNextSend {
                duringNextSend = nil
                hook()
            }
            guard !answers.isEmpty else { throw HerdrAppBridge.TimedOut() }
            switch answers.removeFirst() {
            case .apply:
                values[change.operation.key] = applied(change.operation)
                return .applied(revision: "desktop-\(sent.count)")
            case .conflict:
                return .conflict
            case .fail:
                throw Failure()
            case .mayRemain:
                throw HerdrAppBridge.RequestMayRemain()
            }
        }

        /// A `launcher.pin` adds its key to the pins the desktop has, as `ops.js`
        /// does, whatever list the device sent as the copy to show.
        private func applied(_ operation: HerdrAppBridge.Operation) -> JSONValue {
            guard operation.op == "launcher.pin", let key = operation.args["key"],
                case .array(let pins)? = values[operation.key]
            else { return operation.value }
            return .array(pins.contains(key) ? pins : pins + [key])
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
            send: { _, change in try await box.send(change) })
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

    @Test func aSendThatMayHaveLeftItsRequestKeepsTheChangePending() async {
        let box = Box(hosts: [Self.mac])
        box.running = true
        box.answers = [.mayRemain]
        let store = await store(box)

        #expect(await store.submit(Self.pinB) == .queued)

        #expect(store.pending.map(\.operation) == [Self.pinB])
        #expect(store.conflicts.isEmpty)
        #expect(store.shared?.launcherPins == ["a", "b"])

        box.answers = [.apply]
        await store.refresh()

        #expect(box.sent.count == 2)
        #expect(Set(box.sent.map(\.id)).count == 1)
        #expect(store.pending.isEmpty)
        #expect(store.shared?.launcherPins == ["a", "b"])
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

    @Test func anUnreadableQueueFileIsNotWrittenOverAndLoadsOnceReadable() async throws {
        let box = Box(hosts: [Self.mac])
        let store = await store(box)
        #expect(await store.submit(Self.pinB) == .queued)
        let kept = try Data(contentsOf: queueFile)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: queueFile.path)
        #expect(HerdrAppBridge.QueueFile(url: queueFile).load() == nil)

        let relaunched = await self.store(box)
        #expect(relaunched.pending.isEmpty)
        #expect(await relaunched.submit(Self.color) == .failed)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: queueFile.path)
        #expect(try Data(contentsOf: queueFile) == kept)

        await relaunched.refresh()
        #expect(relaunched.pending.map(\.operation) == [Self.pinB])
        #expect(relaunched.shared?.launcherPins == ["a", "b"])

        #expect(await relaunched.submit(Self.color) == .queued)
        #expect(
            HerdrAppBridge.QueueFile(url: queueFile).load()?.first?.pending.map(\.operation) == [Self.pinB, Self.color])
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
        // C goes out on the revision B's reply named, not on a hash of B's value.
        #expect(box.sent.map(\.base) == [revision("launcher.pins"), "desktop-1", revision("space.colors")])
        // Read before the replay, and again after it got its replies.
        #expect(box.reads == reads + 2)
        #expect(store.pending.isEmpty)
        #expect(store.shared?.launcherPins == ["a", "b", "c"])
    }

    /// A desktop app that runs while its bridge mod does not answer keeps each
    /// send waiting out its 10 s: a refresh reads the home before it sends what
    /// is pending, so the list shows what changed on the desktop at once, and
    /// the unanswered change stays pending.
    @Test func aRefreshReadsTheHomeBeforeItWaitsForTheAppToAnswer() async {
        let box = Box(hosts: [Self.mac])
        let store = await store(box)
        _ = await store.submit(Self.pinB)
        let queued = store.pending
        // The desktop app runs again with its bridge mod silent, and a space
        // was recolored on the desktop meanwhile.
        box.running = true
        box.holdsSend = true
        box.values["space.colors"] = .object(["sp1": .string("ansi3")])
        let reads = box.reads

        let refresh = Task { await store.refresh() }
        while box.heldSend == nil { await Task.yield() }

        #expect(box.reads == reads + 1)
        #expect(store.shared?.spaceColors == ["sp1": "ansi3"])
        box.heldSend?.resume()
        await refresh.value

        #expect(box.sent.map(\.id) == queued.map(\.id))
        #expect(store.pending == queued)
        #expect(box.reads == reads + 1)
        #expect(store.shared?.launcherPins == ["a", "b"])
        #expect(store.shared?.spaceColors == ["sp1": "ansi3"])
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
        #expect(store.pending.first?.base == "desktop-1")
    }

    @Test func aConflictDropsItsValuesAndIsListedForRetryOrDiscard() async throws {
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
        // The pin goes out again with the list as read now as its copy to show,
        // not the list it was made on.
        #expect(
            box.sent.last?.operation
                == .init(op: Self.pinB.op, key: Self.pinB.key, args: Self.pinB.args, value: .array([.string("x")])))
        #expect(box.sent.last?.id != queued[0].id)
        #expect(box.sent.last?.base == revision("launcher.pins", of: ["launcher.pins": .array([.string("x")])]))

        // Refused again, the desktop changes the list to `y` and its app stops
        // answering. A pin of `d` made here meanwhile and the retried pin wait:
        // the list shows the desktop's with `d`, also after a relaunch, never
        // the list the refused pin was made on, until the pins apply to it.
        box.answers = [.conflict]
        #expect(await store.submit(Self.pinC) == .conflict)
        let refused = try #require(store.conflicts.first)
        box.values["launcher.pins"] = .array([.string("y")])
        await store.refresh()
        box.running = false
        let pinD = HerdrAppBridge.Operation(
            op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string("d")]),
            value: .array([.string("y"), .string("d")]))
        #expect(await store.submit(pinD) == .queued)
        #expect(await store.retry(refused.id) == .queued)
        #expect(store.conflicts.isEmpty)
        #expect(store.shared?.launcherPins == ["y", "d"])
        #expect(await self.store(box).shared?.launcherPins == ["y", "d"])

        box.running = true
        box.answers = [.apply, .apply]
        await store.refresh()
        #expect(store.pending.isEmpty)
        #expect(store.shared?.launcherPins == ["y", "d", "c"])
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

    @Test func aSubmitMadeWhileTheChangeBeforeItIsOnItsWayIsRefusedWithIt() async {
        let box = Box(hosts: [Self.mac])
        box.running = true
        box.answers = [.conflict, .apply]
        let store = await store(box)
        box.values["launcher.pins"] = .array([.string("x")])
        box.holdsSend = true

        let first = Task { await store.submit(Self.pinB) }
        while box.heldSend == nil { await Task.yield() }
        let second = Task { await store.submit(Self.pinC) }
        for _ in 0..<10 { await Task.yield() }
        box.heldSend?.resume()

        #expect(await first.value == .conflict)
        #expect(await second.value == .conflict)
        #expect(box.sent.map(\.operation) == [Self.pinB])
        #expect(store.conflicts.map(\.operation) == [Self.pinB, Self.pinC])
        #expect(store.pending.isEmpty)
        #expect(store.shared?.launcherPins == ["x"])
    }

    @Test func aChangeMadeWhileARefusedChangeIsReadBackIsRefusedToo() async {
        let box = Box(hosts: [Self.mac])
        box.running = true
        box.answers = [.conflict, .apply]
        let store = await store(box)
        box.values["launcher.pins"] = .array([.string("x")])
        box.duringNextSend = { box.holdsRead = true }

        let first = Task { await store.submit(Self.pinB) }
        while box.heldRead == nil { await Task.yield() }
        let second = Task { await store.change("launcher.pins") { _ in Self.pinC } }
        for _ in 0..<10 { await Task.yield() }
        box.heldRead?.resume()

        #expect(await first.value == .conflict)
        #expect(await second.value == .conflict)
        #expect(box.sent.map(\.operation) == [Self.pinB])
        #expect(store.conflicts.map(\.operation) == [Self.pinB, Self.pinC])
        #expect(store.pending.isEmpty)
        #expect(store.shared?.launcherPins == ["x"])
    }

    @Test(arguments: [false, true])
    func anUnlinkMadeWhileTheUnlinkBeforeItFailsOrIsRefusedIsNotSent(refused: Bool) async throws {
        let box = Box(hosts: [Self.mac])
        box.running = true
        box.answers = [refused ? .conflict : .fail, .apply]
        let spaces = ["w1", "w2", "w3"].map {
            HerdrAppTaskEdit.Space(id: $0, machine: nil, folder: "/src/\($0)", name: $0, named: true)
        }
        var tasks = try #require(
            HerdrAppTaskEdit.upsert(
                [], markdown: "# Task\n", space: spaces[0], section: .sidebar, newID: { "t1" }, in: .null)
        ).value
        tasks = try #require(HerdrAppTaskEdit.link("t1", to: spaces[1], in: tasks)).value
        tasks = try #require(HerdrAppTaskEdit.link("t1", to: spaces[2], in: tasks)).value
        box.values[HerdrAppTaskEdit.key] = tasks
        let store = await store(box)
        box.holdsSend = true

        let first = Task { await store.change(HerdrAppTaskEdit.key) { HerdrAppTaskEdit.unlink("t1", link: 0, in: $0) } }
        while box.heldSend == nil { await Task.yield() }
        // The list the second Remove Link is tapped on, where `w3` has index 1.
        #expect(store.shared?.tasks.first?.links.map(\.space) == ["w2", "w3"])
        let second = Task { await store.change(HerdrAppTaskEdit.key) { HerdrAppTaskEdit.unlink("t1", link: 1, in: $0) } }
        for _ in 0..<10 { await Task.yield() }
        box.heldSend?.resume()

        #expect(await first.value == (refused ? .conflict : .failed))
        #expect(await second.value == .conflict)
        #expect(box.sent.count == 1)
        #expect(store.pending.isEmpty)
        #expect(store.conflicts.count == (refused ? 2 : 1))
        #expect(store.shared?.tasks.first?.links.map(\.space) == ["w1", "w2", "w3"])
    }

    @Test func aQueueOfAnotherHomeOrUserIsNeitherShownNorReplayed() async throws {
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
        let saved = try #require(HerdrAppBridge.QueueFile(url: queueFile).load())
        #expect(saved.count == 3)
        #expect(foreign.allSatisfy { saved.contains($0) })
    }

    /// The home switched in Settings while a change is on its way: the reply
    /// still takes that change off the old home's queue, and the replay stops,
    /// so the rest waits there until that Host is home again.
    @Test func aHomeSwitchedDuringASendKeepsItsReplyAndStopsTheReplay() async {
        let box = Box(hosts: [Self.mac, Self.spark])
        let store = await store(box)
        _ = await store.submit(Self.pinB)
        _ = await store.submit(Self.color)
        box.running = true
        box.answers = [.apply, .apply]
        box.duringNextSend = { store.overrideHostID = Self.spark.id }

        await store.refresh()

        #expect(box.sent.map(\.operation) == [Self.pinB])
        store.overrideHostID = nil
        #expect(store.pending.map(\.operation) == [Self.color])
    }
}
