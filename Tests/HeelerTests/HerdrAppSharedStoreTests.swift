import Foundation
import Testing
import os

@testable import Heeler

/// The Herdr App Home and its last read, over a fake catalog and read.
@MainActor
@Suite struct HerdrAppSharedStoreTests {
    @MainActor
    private final class Box {
        var hosts: [Host]
        var reachable: Set<Host.ID>
        var answer: Result<[String: JSONValue]?, any Error> = .success([:])
        var reads: [Host.ID] = []
        /// Parks the next read in `heldRead`, and only that one: a later read
        /// returns at once, so a test that reads too often fails its check
        /// instead of hanging.
        var holdsRead = false
        var heldRead: CheckedContinuation<Void, Never>?
        var machines: [HerdrAppMachines.Machine]?
        var coreIDs: [Host.ID: String] = [:]

        init(hosts: [Host]) {
            self.hosts = hosts
            reachable = Set(hosts.map(\.id))
        }
    }

    /// The home's desktop app, which applies a change sent on its key's
    /// current revision and refuses one sent on another, as `heeler-bridge` does.
    @MainActor
    private final class Desktop {
        var values: [String: JSONValue]
        var running = false
        var sent: [HerdrAppBridge.Change] = []

        init(values: [String: JSONValue]) {
            self.values = values
        }

        func receive(_ change: HerdrAppBridge.Change) -> HerdrAppBridge.Reply {
            sent.append(change)
            let key = change.operation.key
            guard change.base == HerdrAppShared(values: values).revisions[key] else { return .conflict }
            values[key] = change.operation.value
            return .applied(revision: HerdrAppShared(values: values).revisions[key] ?? "")
        }
    }

    private struct Failure: Error {}

    private static let mac = Host(name: "Mac", address: "mac.local", username: "dev", serverKind: .herdrCore)
    private static let spark = Host(name: "Spark", address: "spark.local", username: "dev", serverKind: .herdrCore)
    private static let tmux = Host(name: "Box", address: "box.local", username: "dev", serverKind: .tmux)
    private static let sparkMachine = HerdrAppMachines.Machine(name: "spark", coreID: "core-spark")
    private static let pins: [String: JSONValue] = ["launcher.pins": .array([.string("l//app")])]

    private let suiteName = "herdr-app-shared-\(UUID().uuidString)"
    /// The test's own folder for the file the last read is kept in.
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "herdr-app-shared-\(UUID().uuidString)", directoryHint: .isDirectory)

    private var recordFile: URL {
        folder.appending(path: "shared.json", directoryHint: .notDirectory)
    }

    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: suiteName))
    }

    private func store(_ box: Box, defaults: UserDefaults? = nil, recordFile: URL? = nil) -> HerdrAppSharedStore {
        HerdrAppSharedStore(
            defaults: defaults, recordFile: recordFile,
            hosts: { box.hosts },
            isReachable: { box.reachable.contains($0) },
            read: { id in
                box.reads.append(id)
                if box.holdsRead {
                    box.holdsRead = false
                    await withCheckedContinuation { box.heldRead = $0 }
                }
                return try box.answer.get()
            },
            machines: { _ in box.machines },
            coreID: { box.coreIDs[$0] })
    }

    @Test func theFirstAnsweringCoreHostBecomesHome() {
        let box = Box(hosts: [Self.tmux, Self.mac, Self.spark])
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.tmux.id])
        #expect(store.homeHostID == nil)

        store.desktopAppsAnswered(on: [Self.spark.id, Self.tmux.id])
        #expect(store.homeHostID == Self.spark.id)

        store.desktopAppsAnswered(on: [Self.mac.id, Self.spark.id])
        #expect(store.homeHostID == Self.spark.id)
    }

    @Test func aDetectedHostGoneFromTheCatalogIsReplaced() {
        let box = Box(hosts: [Self.mac, Self.spark])
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        box.hosts = [Self.spark]
        #expect(store.homeHostID == nil)

        store.desktopAppsAnswered(on: [Self.spark.id])
        #expect(store.detectedHostID == Self.spark.id)
        #expect(store.homeHostID == Self.spark.id)
    }

    /// Through the app model's own observers: removing the remembered home
    /// leaves the set of Hosts whose desktop app answered as it was, so the
    /// catalog change itself hands the home to a Host that already answered.
    @Test func removingTheRememberedHomeHandsItToAHostThatAlreadyAnswered() async throws {
        let appState = try AppHerdrAppState.setAside()
        defer { appState.restore() }
        // A launch before this one detected Mac, which is offline now.
        HerdrAppSharedStore(
            defaults: .standard, hosts: { [Self.mac] }, isReachable: { _ in false }, read: { _ in nil }
        ).desktopAppsAnswered(on: [Self.mac.id])

        let sparkCore = ScriptedCoreTransport(
            subscribeResults: [.object(["seq": .number(1), "channel": .number(1), "terminals": .array([])])])
        await sparkCore.setDesktopApp(running: true)
        let macID = Self.mac.id
        let console = ConsoleStore(
            connectCore: { _ in throw TransportError.sshUnreachable(detail: "offline") },
            makeCoreSession: { host in
                let isOffline = host.id == macID
                return HerdrCoreHostSession(
                    connect: {
                        if isOffline { throw TransportError.sshUnreachable(detail: "offline") }
                        return sparkCore
                    },
                    reconnectPolicy: ReconnectPolicy(
                        initialDelay: .seconds(60), multiplier: 1, maxDelay: .seconds(60)),
                    keepalive: nil)
            },
            herdrAppRename: true)
        defer { console.setHosts([]) }
        let hostStore = HostStore(volatileHosts: [Self.mac, Self.spark])
        let app = HeelerAppModel(
            pushRegistration: PushRegistrationStore(
                client: ScriptedPushRegistrationClient(), environment: .sandbox),
            sceneDirectory: AgentSceneDirectory(), hostStore: hostStore, console: console)
        #expect(app.herdrAppShared.homeHostID == Self.mac.id)

        app.start()
        try await waitUntil("Spark's desktop app to answer") {
            console.hostDesktopAppNaming[Self.spark.id] != nil
        }
        // The answering set's observer hears Spark while Mac is still listed.
        for _ in 0..<10 { await Task.yield() }
        #expect(app.herdrAppShared.homeHostID == Self.mac.id)

        try hostStore.remove(Self.mac.id)

        try await waitUntil("Spark to become home") { app.herdrAppShared.homeHostID == Self.spark.id }
    }

    /// Through the app model's own observers: a home whose core is stopped is
    /// already in reach, so it is read then, without the core's machine list.
    /// It stays in reach as its core starts, and is read again once the core's
    /// link, which lists the machines, is live.
    @Test func aHomeReadWhileItsCoreIsStoppedIsReadAgainOnceTheCoreStarts() async throws {
        let appState = try AppHerdrAppState.setAside()
        defer { appState.restore() }
        // A launch before this one detected Spark.
        HerdrAppSharedStore(
            defaults: .standard, hosts: { [Self.spark] }, isReachable: { _ in false }, read: { _ in nil }
        ).desktopAppsAnswered(on: [Self.spark.id])

        let sharedFile = "/home/dev/.config/herdr-app/shared.json"
        let pinsFile = try JSONEncoder().encode(Self.pins)
        let files = InMemoryHostFiles(files: [sharedFile: pinsFile])
        let snapshot: JSONValue = .object(["seq": .number(1), "channel": .number(1), "terminals": .array([])])
        let sparkCore = ScriptedCoreTransport(subscribeResults: [snapshot], services: files)
        let coreRuns = OSAllocatedUnfairLock(initialState: false)
        // Spark's session finds no core running until `coreRuns`, while a
        // connection dialed for one operation still reaches its files.
        let console = ConsoleStore(
            connectCore: { _ in ScriptedCoreTransport(subscribeResults: [snapshot], services: files) },
            makeCoreSession: { _ in
                HerdrCoreHostSession(
                    connect: {
                        guard coreRuns.withLock({ $0 }) else {
                            throw TransportError.herdrCoreNotRunning(
                                socketPath: "/run/core.sock", socketFilePresent: false)
                        }
                        return sparkCore
                    },
                    reconnectPolicy: ReconnectPolicy(
                        initialDelay: .milliseconds(5), multiplier: 1, maxDelay: .milliseconds(5)),
                    keepalive: nil)
            })
        defer { console.setHosts([]) }
        let app = HeelerAppModel(
            pushRegistration: PushRegistrationStore(
                client: ScriptedPushRegistrationClient(), environment: .sandbox),
            sceneDirectory: AgentSceneDirectory(), hostStore: HostStore(volatileHosts: [Self.spark]),
            console: console)

        app.start()
        try await waitUntil("Spark to be read while its core is stopped") {
            app.herdrAppShared.shared == HerdrAppShared(values: Self.pins)
        }
        #expect(console.canReachNotificationFiles(Self.spark.id))
        #expect(console.hostStatuses[Self.spark.id] != .connected)

        // The desktop app pins another launcher, then the core starts.
        let morePins: [String: JSONValue] = ["launcher.pins": .array([.string("l//app"), .string("l//notes")])]
        let morePinsFile = try JSONEncoder().encode(morePins)
        await files.set(sharedFile, morePinsFile)
        coreRuns.withLock { $0 = true }
        try await waitUntil("Spark's core link to come up") { console.hostStatuses[Self.spark.id] == .connected }

        try await waitUntil("Spark to be read again") {
            app.herdrAppShared.shared == HerdrAppShared(values: morePins)
        }
    }

    @Test func theOverrideWinsAndBothSurviveANewStore() throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let box = Box(hosts: [Self.mac, Self.spark, Self.tmux])
        let store = store(box, defaults: defaults)
        store.desktopAppsAnswered(on: [Self.mac.id])
        store.overrideHostID = Self.spark.id
        #expect(store.homeHostID == Self.spark.id)

        store.overrideHostID = Self.tmux.id
        #expect(store.homeHostID == Self.mac.id)

        store.overrideHostID = Self.spark.id
        let reloaded = self.store(box, defaults: defaults)
        #expect(reloaded.overrideHostID == Self.spark.id)
        #expect(reloaded.detectedHostID == Self.mac.id)
        #expect(reloaded.homeHostID == Self.spark.id)
    }

    @Test func refreshFillsTheSharedState() async {
        let box = Box(hosts: [Self.mac])
        box.answer = .success(Self.pins)
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        #expect(store.shared == nil)

        await store.refresh()
        #expect(store.shared == HerdrAppShared(values: Self.pins))
        #expect(!store.isFileMissing)
        #expect(box.reads == [Self.mac.id])
    }

    @Test func aMissingFileIsTheEmptyState() async {
        let box = Box(hosts: [Self.mac])
        box.answer = .success(nil)
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(store.shared == HerdrAppShared(values: [:]))
        #expect(store.isFileMissing)
    }

    @Test func aFailedReadKeepsTheLastResult() async {
        let box = Box(hosts: [Self.mac])
        box.answer = .success(Self.pins)
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        box.answer = .failure(Failure())
        await store.refresh()
        #expect(store.shared == HerdrAppShared(values: Self.pins))
        #expect(box.reads.count == 2)
    }

    /// Strings compare by canonical equivalence, while revisions hash the
    /// scalars read: a title whose é (U+00E9) is written as e and a combining
    /// acute accent (U+0065 U+0301) is a new `tasks.v1` revision, also in the
    /// file a new store loads.
    @Test func aLetterEncodedAnotherWayIsANewRevision() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        func tasks(titled title: String) -> [String: JSONValue] {
            ["tasks.v1": .object(["tasks": .array([.object(["id": .string("t1"), "title": .string(title)])])])]
        }
        let composed = tasks(titled: "Caf\u{E9}")
        let decomposed = tasks(titled: "Cafe\u{301}")
        #expect(decomposed == composed)
        let box = Box(hosts: [Self.mac])
        box.answer = .success(composed)
        let store = store(box, defaults: defaults, recordFile: recordFile)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        let composedRevision = try #require(store.shared?.revisions["tasks.v1"])

        box.answer = .success(decomposed)
        await store.refresh()
        let revision = HerdrAppShared(values: decomposed).revisions["tasks.v1"]
        #expect(revision != composedRevision)
        #expect(store.shared?.revisions["tasks.v1"] == revision)
        let reloaded = self.store(box, defaults: defaults, recordFile: recordFile)
        #expect(reloaded.shared?.revisions["tasks.v1"] == revision)
    }

    @Test func noHomeOrAnUnreachableHomeIsNeverRead() async {
        let box = Box(hosts: [Self.mac])
        let store = store(box)
        await store.refresh()
        store.desktopAppsAnswered(on: [Self.mac.id])
        box.reachable = []
        await store.refresh()
        #expect(box.reads.isEmpty)
        #expect(store.shared == nil)
    }

    @Test func concurrentRefreshesReadOnce() async {
        let box = Box(hosts: [Self.mac])
        box.answer = .success(Self.pins)
        box.holdsRead = true
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        let first = Task { await store.refresh() }
        let second = Task { await store.refresh() }
        while box.heldRead == nil { await Task.yield() }
        for _ in 0..<10 { await Task.yield() }
        box.heldRead?.resume()
        await first.value
        await second.value
        #expect(box.reads.count == 1)
        #expect(store.shared == HerdrAppShared(values: Self.pins))
    }

    @Test func theNewHomeIsReadAfterTheOldHomesRead() async {
        let box = Box(hosts: [Self.mac, Self.spark])
        box.answer = .success(Self.pins)
        box.holdsRead = true
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        let first = Task { await store.refresh() }
        while box.heldRead == nil { await Task.yield() }

        store.overrideHostID = Self.spark.id
        let second = Task { await store.refresh() }
        for _ in 0..<10 { await Task.yield() }
        // The new home is not read while the old home's read runs.
        #expect(box.reads == [Self.mac.id])
        box.heldRead?.resume()
        await first.value
        await second.value
        #expect(box.reads == [Self.mac.id, Self.spark.id])
        #expect(store.shared == HerdrAppShared(values: Self.pins))
    }

    /// A change kept on the device goes out as the home is refreshed, and the
    /// home is read again before the next change is sent: a change made while
    /// that read runs waits for it, so it goes out on the revision the queued
    /// change made and the desktop does not refuse it as changed there.
    @Test func aChangeMadeWhileARefreshReadsBackItsReplayIsSentOnThatRead() async {
        let pinB = HerdrAppBridge.Operation(
            op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string("b")]),
            value: .array([.string("a"), .string("b")]))
        let pinC = HerdrAppBridge.Operation(
            op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string("c")]),
            value: .array([.string("a"), .string("b"), .string("c")]))
        let box = Box(hosts: [Self.mac])
        let desktop = Desktop(values: ["launcher.pins": .array([.string("a")])])
        let store = HerdrAppSharedStore(
            hosts: { box.hosts }, isReachable: { box.reachable.contains($0) },
            read: { id in
                box.reads.append(id)
                let values = desktop.values
                // A refresh reads before it replays: only a read after a change went out is held.
                if box.holdsRead, !desktop.sent.isEmpty {
                    box.holdsRead = false
                    await withCheckedContinuation { box.heldRead = $0 }
                }
                return values
            },
            desktopAppIsRunning: { _ in desktop.running },
            send: { _, change in desktop.receive(change) })
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(await store.submit(pinB) == .queued)

        // The desktop app answers again, and the read after B goes out is held.
        desktop.running = true
        box.holdsRead = true
        let refresh = Task { await store.refresh() }
        while box.heldRead == nil { await Task.yield() }
        let submit = Task { await store.submit(pinC) }
        for _ in 0..<10 { await Task.yield() }
        // C is not sent on the read from before B.
        #expect(desktop.sent.map(\.operation) == [pinB])
        box.heldRead?.resume()
        await refresh.value

        #expect(await submit.value == .applied)
        #expect(store.conflicts.isEmpty)
        #expect(desktop.sent.map(\.operation) == [pinB, pinC])
        #expect(store.shared?.launcherPins == ["a", "b", "c"])
    }

    /// A change made while an older one waits on the device goes out after it:
    /// when the older one's send throws, the newer one is not sent and stays
    /// waiting behind it, queued and not failed.
    @Test func aChangeBehindAPendingOneWhoseSendThrowsStaysQueued() async {
        let pinB = HerdrAppBridge.Operation(
            op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string("b")]),
            value: .array([.string("a"), .string("b")]))
        let color = HerdrAppBridge.Operation(
            op: "space.color", key: "space.colors", args: .object(["space": .string("sp1")]),
            value: .object(["sp1": .string("ansi2")]))
        let desktop = Desktop(values: ["launcher.pins": .array([.string("a")])])
        let store = HerdrAppSharedStore(
            hosts: { [Self.mac] }, isReachable: { _ in true },
            read: { _ in desktop.values },
            desktopAppIsRunning: { _ in desktop.running },
            send: { _, change in
                desktop.sent.append(change)
                throw Failure()
            })
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(await store.submit(pinB) == .queued)

        // The desktop app answers again, and sending B to it throws.
        desktop.running = true
        #expect(await store.submit(color) == .queued)

        #expect(desktop.sent.map(\.operation) == [pinB])
        #expect(store.pending.map(\.operation) == [pinB, color])
    }

    /// Dismiss in another window takes a refused change off the list while the
    /// home is read again after its send, so the change is in neither list then:
    /// the submit still reports it refused, and the editor keeps its draft
    /// instead of closing as if it was saved.
    @Test func aConflictDismissedWhileTheHomeIsReadAgainIsStillReported() async {
        let pinB = HerdrAppBridge.Operation(
            op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string("b")]),
            value: .array([.string("a"), .string("b")]))
        let box = Box(hosts: [Self.mac])
        let desktop = Desktop(values: ["launcher.pins": .array([.string("a")])])
        desktop.running = true
        let store = HerdrAppSharedStore(
            hosts: { box.hosts }, isReachable: { box.reachable.contains($0) },
            read: { id in
                box.reads.append(id)
                let values = desktop.values
                // Only the read after a change went out is held.
                if box.holdsRead, !desktop.sent.isEmpty {
                    box.holdsRead = false
                    await withCheckedContinuation { box.heldRead = $0 }
                }
                return values
            },
            desktopAppIsRunning: { _ in desktop.running },
            send: { _, change in desktop.receive(change) })
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()

        // The desktop app pins another launcher first, so it refuses B.
        desktop.values["launcher.pins"] = .array([.string("a"), .string("x")])
        box.holdsRead = true
        let submit = Task { await store.submit(pinB) }
        while box.heldRead == nil { await Task.yield() }
        #expect(store.conflicts.map(\.operation) == [pinB])
        // Dismiss, as the Spaces list does it.
        for conflict in store.conflicts { store.discard(conflict.id) }
        box.heldRead?.resume()

        #expect(await submit.value == .conflict)
        #expect(store.conflicts.isEmpty)
        #expect(store.pending.isEmpty)
        #expect(desktop.sent.map(\.operation) == [pinB])
        #expect(store.shared?.launcherPins == ["a", "x"])
    }

    /// A change made while the home is read back after the change before it is made in its own turn, of the value
    /// that read shows: while it waits on the device, the change before it still shows as made, not undone.
    @Test func aChangeMadeWhileTheHomeIsReadBackIsMadeOnTheChangeBeforeIt() async {
        func pin(_ key: String) -> (JSONValue) -> HerdrAppBridge.Operation? {
            { value in
                guard case .array(let keys) = value else { return nil }
                return HerdrAppBridge.Operation(
                    op: "launcher.pin", key: "launcher.pins", args: .object(["key": .string(key)]),
                    value: .array(keys + [.string(key)]))
            }
        }
        let box = Box(hosts: [Self.mac])
        let desktop = Desktop(values: ["launcher.pins": .array([.string("a")])])
        desktop.running = true
        let store = HerdrAppSharedStore(
            hosts: { box.hosts }, isReachable: { box.reachable.contains($0) },
            read: { id in
                box.reads.append(id)
                let values = desktop.values
                // Only the read after a change went out is held.
                if box.holdsRead, !desktop.sent.isEmpty {
                    box.holdsRead = false
                    await withCheckedContinuation { box.heldRead = $0 }
                }
                return values
            },
            desktopAppIsRunning: { _ in desktop.running },
            send: { _, change in desktop.receive(change) })
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()

        // B is applied and the read after it is held. C is made meanwhile, and the desktop app stops answering.
        box.holdsRead = true
        let first = Task { await store.change("launcher.pins", pin("b")) }
        while box.heldRead == nil { await Task.yield() }
        let second = Task { await store.change("launcher.pins", pin("c")) }
        for _ in 0..<10 { await Task.yield() }
        desktop.running = false
        box.heldRead?.resume()

        #expect(await first.value == .applied)
        #expect(await second.value == .queued)
        #expect(desktop.sent.map(\.operation.args) == [.object(["key": .string("b")])])
        #expect(store.pending.map(\.operation.value) == [.array([.string("a"), .string("b"), .string("c")])])
        #expect(store.shared?.launcherPins == ["a", "b", "c"])
    }

    @Test func aNewStoreShowsTheLastResultUntilTheHomeChanges() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let box = Box(hosts: [Self.mac, Self.spark])
        box.answer = .success(Self.pins)
        let store = store(box, defaults: defaults, recordFile: recordFile)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()

        let reloaded = self.store(box, defaults: defaults, recordFile: recordFile)
        #expect(reloaded.shared == HerdrAppShared(values: Self.pins))

        reloaded.overrideHostID = Self.spark.id
        #expect(reloaded.shared == nil)
        #expect(!FileManager.default.fileExists(atPath: recordFile.path))
        reloaded.overrideHostID = nil
        #expect(reloaded.shared == nil)
        #expect(self.store(box, defaults: defaults, recordFile: recordFile).shared == nil)
    }

    /// The last read is a display copy of Host content, so it is a file with
    /// complete protection, excluded from backup, never the backed-up
    /// preferences, and a new store reads it from there (ADR 0065).
    @Test func theLastReadIsAFileOutsideTheBackup() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let box = Box(hosts: [Self.mac])
        box.answer = .success(Self.pins)
        box.machines = [Self.sparkMachine]
        let store = store(box, defaults: defaults, recordFile: recordFile)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()

        #expect(defaults.object(forKey: "herdr-app.shared.v1") == nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: recordFile.path)
        let protection = attributes[.protectionKey] as? FileProtectionType
#if targetEnvironment(simulator)
        // The simulator accepts the protection attribute but does not expose it
        // through stat. A physical-device acceptance run verifies enforcement.
        #expect(protection == nil || protection == .complete)
#else
        #expect(protection == .complete)
#endif
        let fileValues = try recordFile.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(fileValues.isExcludedFromBackup == true)
        let folderValues = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(folderValues.isExcludedFromBackup == true)

        let reloaded = self.store(box, defaults: defaults, recordFile: recordFile)
        #expect(reloaded.shared == HerdrAppShared(values: Self.pins))
        #expect(reloaded.machineList == [Self.sparkMachine])

        try FileManager.default.removeItem(at: recordFile)
        #expect(self.store(box, defaults: defaults, recordFile: recordFile).shared == nil)
    }

    /// Builds before kept the last read in the preferences, which the device
    /// backs up: a new store takes it out of them and does not show it.
    @Test func aCopyLeftInThePreferencesIsRemoved() throws {
        struct PreferencesRecord: Encodable {
            let hostID: Host.ID
            let username: String
            let values: [String: JSONValue]?
        }
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let box = Box(hosts: [Self.mac])
        self.store(box, defaults: defaults).desktopAppsAnswered(on: [Self.mac.id])
        defaults.set(
            try JSONEncoder().encode(
                PreferencesRecord(hostID: Self.mac.id, username: Self.mac.username, values: Self.pins)),
            forKey: "herdr-app.shared.v1")

        let store = self.store(box, defaults: defaults, recordFile: recordFile)
        #expect(store.homeHostID == Self.mac.id)
        #expect(defaults.object(forKey: "herdr-app.shared.v1") == nil)
        #expect(store.shared == nil)
    }

    /// Edit Host keeps the Host's id, so a home edited to sign in as another
    /// user is another account: what was read as the previous user shows no
    /// more, also in a new store.
    @Test func aHomeEditedToAnotherUserNoLongerShowsTheLastResult() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let box = Box(hosts: [Self.mac])
        box.answer = .success(Self.pins)
        box.machines = [Self.sparkMachine]
        let store = store(box, defaults: defaults, recordFile: recordFile)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(store.shared == HerdrAppShared(values: Self.pins))
        #expect(store.machineList == [Self.sparkMachine])

        var edited = Self.mac
        edited.username = "ops"
        box.hosts = [edited]
        #expect(store.homeHostID == Self.mac.id)
        #expect(store.shared == nil)
        #expect(store.machineList.isEmpty)
        #expect(self.store(box, defaults: defaults, recordFile: recordFile).shared == nil)
    }

    /// The copy goes once the home signs in as another user, so a failed read
    /// as the new user leaves nothing, not even for the previous user.
    @Test func aFailedReadAsTheNewUserDropsTheLastResult() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let box = Box(hosts: [Self.mac])
        box.answer = .success(nil)
        let store = store(box, defaults: defaults, recordFile: recordFile)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(store.isFileMissing)

        var edited = Self.mac
        edited.username = "ops"
        box.hosts = [edited]
        #expect(!store.isFileMissing)
        box.answer = .failure(Failure())
        await store.refresh()
        #expect(box.reads == [Self.mac.id, Self.mac.id])

        box.hosts = [Self.mac]
        #expect(store.shared == nil)
        #expect(!store.isFileMissing)
        #expect(!FileManager.default.fileExists(atPath: recordFile.path))
        #expect(self.store(box, defaults: defaults, recordFile: recordFile).shared == nil)
    }

    /// A copy saved before copies named their user is no account's.
    @Test func aCopySavedWithoutItsUserIsDropped() throws {
        struct FormerRecord: Encodable {
            let hostID: Host.ID
            let values: [String: JSONValue]?
        }
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let box = Box(hosts: [Self.mac])
        self.store(box, defaults: defaults).desktopAppsAnswered(on: [Self.mac.id])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(FormerRecord(hostID: Self.mac.id, values: Self.pins)).write(to: recordFile)

        let store = self.store(box, defaults: defaults, recordFile: recordFile)
        #expect(store.homeHostID == Self.mac.id)
        #expect(store.shared == nil)
        #expect(!store.isFileMissing)
        #expect(!FileManager.default.fileExists(atPath: recordFile.path))
    }

    @Test func refreshWhileShownReadsEvery30Seconds() async {
        let box = Box(hosts: [Self.mac])
        final class Sleeps: @unchecked Sendable {
            var durations: [Duration] = []
        }
        let sleeps = Sleeps()
        let store = HerdrAppSharedStore(
            hosts: { box.hosts }, isReachable: { _ in true },
            read: { id in
                box.reads.append(id)
                return [:]
            },
            sleep: { duration in
                sleeps.durations.append(duration)
                if sleeps.durations.count == 3 { throw CancellationError() }
            })
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refreshWhileShown()
        #expect(box.reads.count == 3)
        #expect(sleeps.durations == [.seconds(30), .seconds(30), .seconds(30)])
    }

    @Test func refreshKeepsTheHomesMachineList() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let box = Box(hosts: [Self.mac, Self.spark])
        box.machines = [Self.sparkMachine]
        let store = store(box, defaults: defaults, recordFile: recordFile)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(store.machineList == [Self.sparkMachine])

        box.machines = nil
        box.answer = .success(Self.pins)
        await store.refresh()
        #expect(store.machineList == [Self.sparkMachine])

        let reloaded = self.store(box, defaults: defaults, recordFile: recordFile)
        #expect(reloaded.machineList == [Self.sparkMachine])

        reloaded.overrideHostID = Self.spark.id
        #expect(reloaded.machineList.isEmpty)
    }

    /// A Host gets the machine its core is, whatever the Host is called: DGX's
    /// core is the one the home lists as `spark`, and no machine is named DGX,
    /// so only the core id the store hands on can match them.
    @Test func machinesMatchHostsThroughTheirCores() async {
        let dgx = Host(name: "DGX", address: "dgx.local", username: "dev", serverKind: .herdrCore)
        let box = Box(hosts: [Self.mac, dgx])
        box.machines = [Self.sparkMachine]
        box.coreIDs = [dgx.id: Self.sparkMachine.coreID]
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(store.machines.host(for: "spark") == dgx.id)
        #expect(store.machines.host(for: nil) == Self.mac.id)
    }

    @Test func theMachineOverrideSurvivesANewStore() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let lab = Host(name: "Lab", address: "lab.local", username: "dev", serverKind: .herdrCore)
        let box = Box(hosts: [Self.mac, Self.spark, lab])
        box.machines = [Self.sparkMachine]
        box.coreIDs = [Self.spark.id: "core-spark"]
        let store = store(box, defaults: defaults, recordFile: recordFile)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        store.machineOverrides[lab.id] = Self.sparkMachine.coreID

        let reloaded = self.store(box, defaults: defaults, recordFile: recordFile)
        #expect(reloaded.machineOverrides == [lab.id: Self.sparkMachine.coreID])
        #expect(reloaded.machines.host(for: "spark") == lab.id)
        // Lab's Automatic label leaves Lab's own choice out, and without it Spark's core claims spark.
        #expect(reloaded.automaticMachine(of: lab.id) == nil)
    }

    /// A Host's Automatic label names the machine the Host gets on Automatic, so
    /// every other Host's choice applies: while Lab holds spark, Spark's names none.
    @Test func theAutomaticLabelNamesNoMachineAnotherHostChose() async {
        let lab = Host(name: "Lab", address: "lab.local", username: "dev", serverKind: .herdrCore)
        let box = Box(hosts: [Self.mac, Self.spark, lab])
        box.machines = [Self.sparkMachine]
        box.coreIDs = [Self.spark.id: Self.sparkMachine.coreID]
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(store.automaticMachine(of: Self.spark.id) == Self.sparkMachine.name)

        store.setMachineOverride(Self.sparkMachine.coreID, for: lab.id)
        #expect(store.machines.machine(of: Self.spark.id) == nil)
        #expect(store.automaticMachine(of: Self.spark.id) == nil)
    }

    /// A machine override is the chosen machine's core id, since a name is only
    /// what one home's core calls a machine: after the home changes, a machine
    /// the new home calls by the same name stays with the Host of its core id.
    @Test func anOverrideMadeOnOneHomeClaimsNoSameNamedMachineOnAnother() async {
        let lab = Host(name: "Lab", address: "lab.local", username: "dev", serverKind: .herdrCore)
        let box = Box(hosts: [Self.mac, Self.spark, lab])
        box.coreIDs = [Self.mac.id: "core-mac"]
        // Mac's core calls Lab's core `devbox`, and Settings gives that machine to Lab.
        let devboxOnMac = HerdrAppMachines.Machine(name: "devbox", coreID: "core-lab")
        box.machines = [devboxOnMac]
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        store.machineOverrides[lab.id] = devboxOnMac.coreID
        #expect(store.machines.host(for: "devbox") == lab.id)

        // Spark's core calls Mac's core `devbox`.
        let devboxOnSpark = HerdrAppMachines.Machine(name: "devbox", coreID: "core-mac")
        box.machines = [devboxOnSpark]
        store.overrideHostID = Self.spark.id
        await store.refresh()
        #expect(store.machineList == [devboxOnSpark])
        #expect(store.machines.host(for: "devbox") == Self.mac.id)
        #expect(store.machines.machine(of: lab.id) == nil)
        #expect(store.machines.located("devbox/sp1").host == Self.mac.id)
    }

    /// A machine is one Host's: choosing it for a second Host clears it from the
    /// first Host's choice, so the first falls back to its own match and only the
    /// second holds the machine, also in a new store.
    @Test func aMachineChosenForASecondHostIsTakenFromTheFirst() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let lab = Host(name: "Lab", address: "lab.local", username: "dev", serverKind: .herdrCore)
        let devbox = HerdrAppMachines.Machine(name: "devbox", coreID: "core-devbox")
        let box = Box(hosts: [Self.mac, Self.spark, lab])
        box.machines = [Self.sparkMachine, devbox]
        box.coreIDs = [Self.spark.id: Self.sparkMachine.coreID]
        let store = store(box, defaults: defaults)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        store.setMachineOverride(devbox.coreID, for: Self.spark.id)
        #expect(store.machines.machine(of: Self.spark.id) == devbox.name)

        // Spark is listed before Lab: were both choices kept, devbox would stay Spark's.
        store.setMachineOverride(devbox.coreID, for: lab.id)
        #expect(store.machineOverrides == [lab.id: devbox.coreID])
        #expect(store.machines.host(for: devbox.name) == lab.id)
        #expect(store.machines.machine(of: Self.spark.id) == Self.sparkMachine.name)
        #expect(self.store(box, defaults: defaults).machineOverrides == [lab.id: devbox.coreID])
    }

    /// Polls until `condition` holds, sleeping so the app model's tasks run.
    private func waitUntil(
        _ comment: Comment, timeout: Duration = .seconds(5),
        condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition(), comment)
    }
}

/// The app's own Herdr App home and last read, which an app model built in a
/// test uses as well: the home in the standard defaults, the last read in the
/// Caches folder. Set aside before the test and put back after it.
private struct AppHerdrAppState {
    private static let keys = ["herdr-app.home.detected", "herdr-app.shared.v1"]
    private let saved: [Any?]
    /// Where the app's own last read waits meanwhile, nil when it had none.
    private let record: URL?

    static func setAside() throws -> AppHerdrAppState {
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        let files = FileManager.default
        let appRecordFile = HerdrAppSharedStore.defaultRecordFile
        guard files.fileExists(atPath: appRecordFile.path) else {
            return AppHerdrAppState(saved: saved, record: nil)
        }
        let record = files.temporaryDirectory.appending(
            path: "herdr-app-shared-\(UUID().uuidString).json", directoryHint: .notDirectory)
        try files.moveItem(at: appRecordFile, to: record)
        return AppHerdrAppState(saved: saved, record: record)
    }

    /// Puts back what was there, and removes the last read the test left.
    func restore() {
        for (key, value) in zip(Self.keys, saved) { UserDefaults.standard.set(value, forKey: key) }
        let files = FileManager.default
        let appRecordFile = HerdrAppSharedStore.defaultRecordFile
        try? files.removeItem(at: appRecordFile)
        if let record { try? files.moveItem(at: record, to: appRecordFile) }
    }
}
