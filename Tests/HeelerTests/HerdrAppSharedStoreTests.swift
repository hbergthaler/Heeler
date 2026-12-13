import Foundation
import Testing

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
        var holdsRead = false
        var heldRead: CheckedContinuation<Void, Never>?
        var machines: [HerdrAppMachines.Machine]?
        var coreIDs: [Host.ID: String] = [:]

        init(hosts: [Host]) {
            self.hosts = hosts
            reachable = Set(hosts.map(\.id))
        }
    }

    private struct Failure: Error {}

    private static let mac = Host(name: "Mac", address: "mac.local", username: "dev", serverKind: .herdrCore)
    private static let spark = Host(name: "Spark", address: "spark.local", username: "dev", serverKind: .herdrCore)
    private static let tmux = Host(name: "Box", address: "box.local", username: "dev", serverKind: .tmux)
    private static let sparkMachine = HerdrAppMachines.Machine(name: "spark", coreID: "core-spark")
    private static let pins: [String: JSONValue] = ["launcher.pins": .array([.string("l//app")])]

    private let suiteName = "herdr-app-shared-\(UUID().uuidString)"

    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: suiteName))
    }

    private func store(_ box: Box, defaults: UserDefaults? = nil) -> HerdrAppSharedStore {
        HerdrAppSharedStore(
            defaults: defaults,
            hosts: { box.hosts },
            isReachable: { box.reachable.contains($0) },
            read: { id in
                box.reads.append(id)
                if box.holdsRead { await withCheckedContinuation { box.heldRead = $0 } }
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
        // The app model keeps its home in the standard defaults; what this
        // test changes there is put back.
        let standard = UserDefaults.standard
        let keys = ["herdr-app.home.detected", "herdr-app.shared.v1"]
        let saved = keys.map { standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { standard.set(value, forKey: key) }
        }
        // A launch before this one detected Mac, which is offline now.
        HerdrAppSharedStore(
            defaults: standard, hosts: { [Self.mac] }, isReachable: { _ in false }, read: { _ in nil }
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
        box.holdsRead = false
        box.heldRead?.resume()
        await first.value
        await second.value
        #expect(box.reads == [Self.mac.id, Self.spark.id])
        #expect(store.shared == HerdrAppShared(values: Self.pins))
    }

    @Test func aNewStoreShowsTheLastResultUntilTheHomeChanges() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let box = Box(hosts: [Self.mac, Self.spark])
        box.answer = .success(Self.pins)
        let store = store(box, defaults: defaults)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()

        let reloaded = self.store(box, defaults: defaults)
        #expect(reloaded.shared == HerdrAppShared(values: Self.pins))

        reloaded.overrideHostID = Self.spark.id
        #expect(reloaded.shared == nil)
        reloaded.overrideHostID = nil
        #expect(reloaded.shared == nil)
        #expect(self.store(box, defaults: defaults).shared == nil)
    }

    /// Edit Host keeps the Host's id, so a home edited to sign in as another
    /// user is another account: what was read as the previous user shows no
    /// more, also in a new store.
    @Test func aHomeEditedToAnotherUserNoLongerShowsTheLastResult() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let box = Box(hosts: [Self.mac])
        box.answer = .success(Self.pins)
        box.machines = [Self.sparkMachine]
        let store = store(box, defaults: defaults)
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
        #expect(self.store(box, defaults: defaults).shared == nil)
    }

    /// The copy goes once the home signs in as another user, so a failed read
    /// as the new user leaves nothing, not even for the previous user.
    @Test func aFailedReadAsTheNewUserDropsTheLastResult() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let box = Box(hosts: [Self.mac])
        box.answer = .success(nil)
        let store = store(box, defaults: defaults)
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
        #expect(self.store(box, defaults: defaults).shared == nil)
    }

    /// A copy saved before copies named their user is no account's.
    @Test func aCopySavedWithoutItsUserIsDropped() throws {
        struct FormerRecord: Encodable {
            let hostID: Host.ID
            let values: [String: JSONValue]?
        }
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let box = Box(hosts: [Self.mac])
        self.store(box, defaults: defaults).desktopAppsAnswered(on: [Self.mac.id])
        defaults.set(
            try JSONEncoder().encode(FormerRecord(hostID: Self.mac.id, values: Self.pins)),
            forKey: "herdr-app.shared.v1")

        let store = self.store(box, defaults: defaults)
        #expect(store.homeHostID == Self.mac.id)
        #expect(store.shared == nil)
        #expect(!store.isFileMissing)
        #expect(defaults.data(forKey: "herdr-app.shared.v1") == nil)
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
        let box = Box(hosts: [Self.mac, Self.spark])
        box.machines = [Self.sparkMachine]
        let store = store(box, defaults: defaults)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(store.machineList == [Self.sparkMachine])

        box.machines = nil
        box.answer = .success(Self.pins)
        await store.refresh()
        #expect(store.machineList == [Self.sparkMachine])

        let reloaded = self.store(box, defaults: defaults)
        #expect(reloaded.machineList == [Self.sparkMachine])

        reloaded.overrideHostID = Self.spark.id
        #expect(reloaded.machineList.isEmpty)
    }

    @Test func machinesMatchHostsThroughTheirCores() async {
        let box = Box(hosts: [Self.mac, Self.spark])
        box.machines = [Self.sparkMachine]
        box.coreIDs = [Self.spark.id: "core-spark"]
        let store = store(box)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        #expect(store.machines.host(for: "spark") == Self.spark.id)
        #expect(store.machines.host(for: nil) == Self.mac.id)
    }

    @Test func theMachineOverrideSurvivesANewStore() async throws {
        let defaults = try defaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let lab = Host(name: "Lab", address: "lab.local", username: "dev", serverKind: .herdrCore)
        let box = Box(hosts: [Self.mac, Self.spark, lab])
        box.machines = [Self.sparkMachine]
        box.coreIDs = [Self.spark.id: "core-spark"]
        let store = store(box, defaults: defaults)
        store.desktopAppsAnswered(on: [Self.mac.id])
        await store.refresh()
        store.machineOverrides[lab.id] = "spark"

        let reloaded = self.store(box, defaults: defaults)
        #expect(reloaded.machineOverrides == [lab.id: "spark"])
        #expect(reloaded.machines.host(for: "spark") == lab.id)
        #expect(reloaded.automaticMachines.host(for: "spark") == Self.spark.id)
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
