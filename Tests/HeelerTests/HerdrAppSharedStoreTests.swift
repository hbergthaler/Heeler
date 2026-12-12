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

        init(hosts: [Host]) {
            self.hosts = hosts
            reachable = Set(hosts.map(\.id))
        }
    }

    private struct Failure: Error {}

    private static let mac = Host(name: "Mac", address: "mac.local", username: "dev", serverKind: .herdrCore)
    private static let spark = Host(name: "Spark", address: "spark.local", username: "dev", serverKind: .herdrCore)
    private static let tmux = Host(name: "Box", address: "box.local", username: "dev", serverKind: .tmux)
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
            })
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
}
