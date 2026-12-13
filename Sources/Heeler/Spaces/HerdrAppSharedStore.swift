import Foundation
import Observation

/// The Herdr App Home, the herdr-core Host whose desktop app's `shared.json`
/// Heeler mirrors, and the last read of it, kept on the device.
@MainActor
@Observable
final class HerdrAppSharedStore {
    private struct Record: Codable, Equatable {
        let hostID: Host.ID
        /// The SSH user the Host signed in as when the read began. Edit Host
        /// keeps the id, so a Host edited to sign in as another user is another
        /// account: the copy shows and stays only while it signs in as this one.
        let username: String
        /// Nil for a missing file.
        let values: [String: JSONValue]?
        var machines: [HerdrAppMachines.Machine]?
    }

    private struct Loaded {
        let record: Record
        let shared: HerdrAppShared

        init(_ record: Record) {
            self.record = record
            shared = HerdrAppShared(values: record.values ?? [:])
        }
    }

    private static let overrideKey = "herdr-app.home.override"
    private static let detectedKey = "herdr-app.home.detected"
    private static let recordKey = "herdr-app.shared.v1"
    private static let machineOverridesKey = "herdr-app.machines.override"

    /// The Settings choice; nil is automatic.
    var overrideHostID: Host.ID? {
        didSet {
            save(overrideHostID, as: Self.overrideKey)
            dropForeignResult()
        }
    }

    /// The Settings choice of desktop machine per Host.
    var machineOverrides: [Host.ID: String] = [:] {
        didSet {
            defaults?.set(
                Dictionary(uniqueKeysWithValues: machineOverrides.map { ($0.key.uuidString, $0.value) }),
                forKey: Self.machineOverridesKey)
        }
    }

    private(set) var detectedHostID: Host.ID?
    private var result: Loaded?

    /// The running read, and the Host and user it reads as.
    @ObservationIgnored private var reading: (hostID: Host.ID, username: String, task: Task<Void, Never>)?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let hosts: @MainActor () -> [Host]
    @ObservationIgnored private let isReachable: @MainActor (Host.ID) -> Bool
    @ObservationIgnored private let read: @MainActor (Host.ID) async throws -> [String: JSONValue]?
    @ObservationIgnored private let readMachines: @MainActor (Host.ID) async -> [HerdrAppMachines.Machine]?
    @ObservationIgnored private let coreID: @MainActor (Host.ID) -> String?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(
        defaults: UserDefaults? = nil,
        hosts: @escaping @MainActor () -> [Host],
        isReachable: @escaping @MainActor (Host.ID) -> Bool,
        read: @escaping @MainActor (Host.ID) async throws -> [String: JSONValue]?,
        machines: @escaping @MainActor (Host.ID) async -> [HerdrAppMachines.Machine]? = { _ in nil },
        coreID: @escaping @MainActor (Host.ID) -> String? = { _ in nil },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.defaults = defaults
        self.hosts = hosts
        self.isReachable = isReachable
        self.read = read
        readMachines = machines
        self.coreID = coreID
        self.sleep = sleep
        let saved = defaults?.data(forKey: Self.recordKey)
        let record = saved.flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        // A record this build cannot decode, as one saved before records named
        // their user, goes.
        if saved != nil, record == nil { defaults?.removeObject(forKey: Self.recordKey) }
        result = record.map(Loaded.init)
        detectedHostID = defaults?.string(forKey: Self.detectedKey).flatMap(UUID.init(uuidString:))
        overrideHostID = defaults?.string(forKey: Self.overrideKey).flatMap(UUID.init(uuidString:))
        let savedOverrides = defaults?.dictionary(forKey: Self.machineOverridesKey) as? [String: String] ?? [:]
        machineOverrides = Dictionary(
            uniqueKeysWithValues: savedOverrides.compactMap { key, name in UUID(uuidString: key).map { ($0, name) } })
    }

    var candidates: [Host] {
        hosts().filter { $0.serverKind == .herdrCore }
    }

    var homeHostID: Host.ID? {
        let ids = candidates.map(\.id)
        if let overrideHostID, ids.contains(overrideHostID) { return overrideHostID }
        if let detectedHostID, ids.contains(detectedHostID) { return detectedHostID }
        return nil
    }

    /// The home Host as the catalog has it now, with the user it signs in as.
    private var homeHost: Host? {
        homeHostID.flatMap { id in candidates.first { $0.id == id } }
    }

    /// The last read while it is the home Host's, read as the user that Host
    /// signs in as now.
    private var homeResult: Loaded? {
        guard let result, let homeHost, result.record.hostID == homeHost.id,
            result.record.username == homeHost.username
        else { return nil }
        return result
    }

    /// Nil until the home Host was read as the user it signs in as.
    var shared: HerdrAppShared? { homeResult?.shared }

    /// The home core's `machine.list` as last read.
    var machineList: [HerdrAppMachines.Machine] { homeResult?.record.machines ?? [] }

    var machines: HerdrAppMachines { machines(overrides: machineOverrides) }

    /// The matches without the Settings choice.
    var automaticMachines: HerdrAppMachines { machines(overrides: [:]) }

    var isFileMissing: Bool {
        guard let homeResult else { return false }
        return homeResult.record.values == nil
    }

    /// The detection is remembered: a Host answering later changes nothing
    /// while the detected one is still a candidate.
    func desktopAppsAnswered(on ids: Set<Host.ID>) {
        let candidates = candidates
        if let detectedHostID, candidates.contains(where: { $0.id == detectedHostID }) { return }
        guard let answered = candidates.first(where: { ids.contains($0.id) }) else { return }
        detectedHostID = answered.id
        save(answered.id, as: Self.detectedKey)
        dropForeignResult()
    }

    func refresh() async {
        // A read for a Host that stopped being home, or for a user it no longer
        // signs in as, stores nothing, so the home is read after it.
        while let running = reading {
            await running.task.value
            if running.hostID == homeHostID, running.username == homeHost?.username { return }
        }
        guard let home = homeHost else { return }
        // A copy of another Host, or read as another user, goes, also when
        // this read fails or the Host is out of reach.
        dropForeignResult()
        guard isReachable(home.id) else { return }
        let hostID = home.id
        let username = home.username
        let reading = Task {
            defer { self.reading = nil }
            let values: [String: JSONValue]?
            do {
                values = try await read(hostID)
            } catch {
                return
            }
            let machines = await readMachines(hostID)
            guard homeHostID == hostID, homeHost?.username == username else { return }
            let lastMachines = homeResult?.record.machines
            let record = Record(
                hostID: hostID, username: username, values: values, machines: machines ?? lastMachines)
            guard result?.record != record else { return }
            result = Loaded(record)
            defaults?.set(try? JSONEncoder().encode(record), forKey: Self.recordKey)
        }
        self.reading = (hostID: hostID, username: username, task: reading)
        await reading.value
    }

    /// Reads every 30 s until the sleep throws, as when the view running it goes.
    func refreshWhileShown() async {
        while true {
            await refresh()
            do {
                try await sleep(.seconds(30))
            } catch {
                return
            }
        }
    }

    private func machines(overrides: [Host.ID: String]) -> HerdrAppMachines {
        HerdrAppMachines(
            home: homeHostID, machines: machineList,
            hosts: candidates.map { .init(id: $0.id, name: $0.hostName, coreID: coreID($0.id)) },
            overrides: overrides)
    }

    /// Drops the last read unless it is the home Host's, read as the user
    /// that Host signs in as now.
    private func dropForeignResult() {
        guard result != nil, homeResult == nil else { return }
        result = nil
        defaults?.removeObject(forKey: Self.recordKey)
    }

    private func save(_ id: Host.ID?, as key: String) {
        defaults?.set(id?.uuidString, forKey: key)
    }
}
