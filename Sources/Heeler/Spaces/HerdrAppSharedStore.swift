import Foundation
import OSLog
import Observation

/// The Herdr App Home, the herdr-core Host whose desktop app's `shared.json`
/// Heeler mirrors, and the last read of it, kept on the device: the choices
/// in preferences, the last read in a file of its own (`RecordFile`).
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

    /// The last read as one JSON file. It is a display copy of Host content,
    /// so it is kept like the GitHub lists (ADR 0065): in the Caches folder,
    /// written with complete file protection and excluded from backup. It
    /// cannot be read while the device is locked, so a launch then shows no
    /// copy until the next read. Errors are logged by domain and code only.
    private struct RecordFile {
        private static let log = Logger(subsystem: "dev.bybee.heeler", category: "HerdrAppShared")

        let url: URL

        /// Nil without a file, or while it cannot be read. A record this build
        /// cannot decode, as one saved before records named their user, goes.
        func load() -> Record? {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return nil
            } catch {
                Self.logFailure("read", error)
                return nil
            }
            guard let record = try? JSONDecoder().decode(Record.self, from: data) else {
                remove()
                return nil
            }
            return record
        }

        func save(_ record: Record) {
            do {
                let data = try JSONEncoder().encode(record)
                var directory = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.complete])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                var file = url
                try file.setResourceValues(values)
            } catch {
                Self.logFailure("write", error)
                remove()
            }
        }

        func remove() {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                return
            } catch {
                Self.logFailure("remove", error)
            }
        }

        private static func logFailure(_ operation: String, _ error: any Error) {
            let error = error as NSError
            log.error(
                "Herdr App copy \(operation, privacy: .public) failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)"
            )
        }
    }

    /// Where the app keeps the last read.
    nonisolated static let defaultRecordFile: URL = URL.cachesDirectory
        .appending(path: "HeelerHerdrAppCache", directoryHint: .isDirectory)
        .appending(path: "shared-v1.json", directoryHint: .notDirectory)

    private static let overrideKey = "herdr-app.home.override"
    private static let detectedKey = "herdr-app.home.detected"
    /// Where builds before `RecordFile` kept the last read: the preferences,
    /// which the device backs up.
    private static let formerRecordKey = "herdr-app.shared.v1"
    private static let machineOverridesKey = "herdr-app.machines.override"

    /// The Settings choice; nil is automatic.
    var overrideHostID: Host.ID? {
        didSet {
            save(overrideHostID, as: Self.overrideKey)
            dropForeignResult()
        }
    }

    /// The Settings choice of desktop machine per Host, as the machine's core id,
    /// so a choice made on one home never claims another home's machine of that name.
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
    @ObservationIgnored private let recordFile: RecordFile?
    @ObservationIgnored private let hosts: @MainActor () -> [Host]
    @ObservationIgnored private let isReachable: @MainActor (Host.ID) -> Bool
    @ObservationIgnored private let read: @MainActor (Host.ID) async throws -> [String: JSONValue]?
    @ObservationIgnored private let readMachines: @MainActor (Host.ID) async -> [HerdrAppMachines.Machine]?
    @ObservationIgnored private let coreID: @MainActor (Host.ID) -> String?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    /// Nil `defaults` keeps the choices in memory only, and nil `recordFile`
    /// the last read.
    init(
        defaults: UserDefaults? = nil,
        recordFile: URL? = nil,
        hosts: @escaping @MainActor () -> [Host],
        isReachable: @escaping @MainActor (Host.ID) -> Bool,
        read: @escaping @MainActor (Host.ID) async throws -> [String: JSONValue]?,
        machines: @escaping @MainActor (Host.ID) async -> [HerdrAppMachines.Machine]? = { _ in nil },
        coreID: @escaping @MainActor (Host.ID) -> String? = { _ in nil },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        let file = recordFile.map { RecordFile(url: $0) }
        self.defaults = defaults
        self.recordFile = file
        self.hosts = hosts
        self.isReachable = isReachable
        self.read = read
        readMachines = machines
        self.coreID = coreID
        self.sleep = sleep
        // A copy kept where builds before kept it leaves the preferences, and
        // with them the backup; the next read fills the file.
        if defaults?.object(forKey: Self.formerRecordKey) != nil {
            defaults?.removeObject(forKey: Self.formerRecordKey)
        }
        result = file?.load().map(Loaded.init)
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

    /// The machine `host` gets on Automatic: the matches with every Settings choice
    /// but `host`'s own, so a machine another Host chose is not named as `host`'s.
    func automaticMachine(of host: Host.ID) -> String? {
        machines(overrides: machineOverrides.filter { $0.key != host }).machine(of: host)
    }

    var isFileMissing: Bool {
        guard let homeResult else { return false }
        return homeResult.record.values == nil
    }

    /// Saves the machine of core id `coreID` as `host`'s choice, nil for automatic.
    /// A machine is one Host's, so choosing it clears it from every other Host's
    /// choice: the last choice wins, and only that Host's picker shows the machine.
    func setMachineOverride(_ coreID: String?, for host: Host.ID) {
        var overrides = machineOverrides
        if let coreID { overrides = overrides.filter { $0.value != coreID } }
        overrides[host] = coreID
        machineOverrides = overrides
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
            let loaded = Loaded(record)
            // Strings compare by canonical equivalence, while revisions hash the
            // scalars read: a read that only encodes a letter another way has an
            // equal record and a new revision, so it is stored all the same.
            if let result, result.record == record, result.shared.revisions == loaded.shared.revisions { return }
            result = loaded
            recordFile?.save(record)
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
        recordFile?.remove()
    }

    private func save(_ id: Host.ID?, as key: String) {
        defaults?.set(id?.uuidString, forKey: key)
    }
}
