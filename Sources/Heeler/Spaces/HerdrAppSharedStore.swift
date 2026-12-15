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

    /// Where the app keeps changes not yet applied, and conflicts: unsent work,
    /// so in Application Support, which the system does not empty.
    nonisolated static let defaultQueueFile: URL = URL.applicationSupportDirectory
        .appending(path: "HeelerHerdrApp", directoryHint: .isDirectory)
        .appending(path: "queue-v1.json", directoryHint: .notDirectory)

    enum SubmitOutcome: Equatable, Sendable {
        case applied, queued, conflict, failed
    }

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
    /// Kept until the app ends, as on the desktop, or the home Host or its
    /// user changes.
    var ticks = HerdrAppTaskTicks()
    /// What the last tick or undo did, for the Console's toast.
    var tickNotice: HerdrAppTaskTicks.Notice?
    private var result: Loaded? {
        didSet { updateOverlay() }
    }
    /// One per Host and user with changes pending or refused.
    private var queues: [HerdrAppBridge.Queue] = [] {
        didSet {
            if queuesLoaded { queueFile?.save(queues) }
            updateOverlay()
        }
    }
    /// The last read with its Host and user's pending changes applied.
    @ObservationIgnored private var overlay: HerdrAppShared?

    /// The running read, and the Host and user it reads as.
    @ObservationIgnored private var reading: (hostID: Host.ID, username: String, task: Task<Void, Never>)?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let recordFile: RecordFile?
    @ObservationIgnored private let queueFile: HerdrAppBridge.QueueFile?
    /// False while the queue file could not be read; nothing is saved over it until then.
    @ObservationIgnored private var queuesLoaded = false
    /// The last submit, retry or replay, which the next one waits for.
    @ObservationIgnored private var lane: Task<Void, Never>?
    /// Per key, the changes the desktop refused, counted once the home was read back, and those whose send failed:
    /// a change that waited for its lane turn meanwhile was made on what the dropped one showed.
    @ObservationIgnored private var refusals: [String: Int] = [:]
    @ObservationIgnored private let desktopAppIsRunning: @MainActor (Host.ID) async -> Bool
    @ObservationIgnored private let send: @MainActor (Host.ID, HerdrAppBridge.Change) async throws -> HerdrAppBridge.Reply
    @ObservationIgnored private let hosts: @MainActor () -> [Host]
    @ObservationIgnored private let isReachable: @MainActor (Host.ID) -> Bool
    @ObservationIgnored private let read: @MainActor (Host.ID) async throws -> [String: JSONValue]?
    @ObservationIgnored private let readMachines: @MainActor (Host.ID) async -> [HerdrAppMachines.Machine]?
    @ObservationIgnored private let coreID: @MainActor (Host.ID) -> String?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    /// Nil `defaults` keeps the choices in memory only, nil `recordFile`
    /// the last read, and nil `queueFile` the queues.
    init(
        defaults: UserDefaults? = nil,
        recordFile: URL? = nil,
        queueFile: URL? = nil,
        hosts: @escaping @MainActor () -> [Host],
        isReachable: @escaping @MainActor (Host.ID) -> Bool,
        read: @escaping @MainActor (Host.ID) async throws -> [String: JSONValue]?,
        machines: @escaping @MainActor (Host.ID) async -> [HerdrAppMachines.Machine]? = { _ in nil },
        coreID: @escaping @MainActor (Host.ID) -> String? = { _ in nil },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        desktopAppIsRunning: @escaping @MainActor (Host.ID) async -> Bool = { _ in false },
        send: @escaping @MainActor (Host.ID, HerdrAppBridge.Change) async throws -> HerdrAppBridge.Reply = { _, _ in
            throw HerdrAppBridge.TimedOut()
        }
    ) {
        let file = recordFile.map { RecordFile(url: $0) }
        let queueFile = queueFile.map { HerdrAppBridge.QueueFile(url: $0) }
        self.defaults = defaults
        self.recordFile = file
        self.queueFile = queueFile
        self.desktopAppIsRunning = desktopAppIsRunning
        self.send = send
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
        loadQueues()
        detectedHostID = defaults?.string(forKey: Self.detectedKey).flatMap(UUID.init(uuidString:))
        overrideHostID = defaults?.string(forKey: Self.overrideKey).flatMap(UUID.init(uuidString:))
        let savedOverrides = defaults?.dictionary(forKey: Self.machineOverridesKey) as? [String: String] ?? [:]
        machineOverrides = Dictionary(
            uniqueKeysWithValues: savedOverrides.compactMap { key, name in UUID(uuidString: key).map { ($0, name) } })
        updateOverlay()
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

    /// The queue of the home Host and the user it signs in as now.
    private var homeQueue: HerdrAppBridge.Queue? {
        homeHost.flatMap { queue(hostID: $0.id, username: $0.username) }
    }

    /// Nil until the home Host was read as the user it signs in as; shows the
    /// pending changes on top of that read.
    var shared: HerdrAppShared? {
        guard let homeResult else { return nil }
        guard homeQueue?.pending.isEmpty == false else { return homeResult.shared }
        return overlay ?? homeResult.shared
    }

    var pending: [HerdrAppBridge.Change] { homeQueue?.pending ?? [] }

    var conflicts: [HerdrAppBridge.Change] { homeQueue?.conflicts ?? [] }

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

    /// Reads the home first, so a desktop app whose bridge mod does not answer,
    /// which keeps each send waiting out its 10 s, does not hold the read back.
    /// Then replays the pending changes, and after a replay that got a reply
    /// reads again in the replay's lane turn, as after a submit, so a change
    /// made meanwhile is sent on the revision it reads.
    func refresh() async {
        loadQueues()
        await readShared()
        guard !pending.isEmpty else { return }
        await inLane {
            let replay = await self.replay()
            if replay.replied { await self.readShared(fresh: true) }
            for key in replay.refused { self.refusals[key, default: 0] += 1 }
        }
    }

    /// Sends the change after whatever is pending, or keeps it pending on the
    /// device while the home is out of reach or its desktop app does not answer. A change made while the desktop
    /// refuses an earlier change to its key, or it fails to send, is listed as refused with it.
    func submit(_ operation: HerdrAppBridge.Operation) async -> SubmitOutcome {
        let taken = homeHost
        let seen = refusals[operation.key, default: 0]
        return await inLane { await self.submitTurn(operation, as: taken, refusals: seen) }
    }

    /// The key's value as `shared` shows it: the last pending change's, else the last read's.
    func value(of key: String) -> JSONValue? {
        guard let homeResult else { return nil }
        if let change = homeQueue?.pending.last(where: { $0.operation.key == key }) { return change.operation.value }
        return homeResult.record.values?[key] ?? .null
    }

    /// Submits the operation `build` makes of the key's shown value; nil fails. The value is taken and `build` run
    /// in the change's lane turn, after the read that follows the change before it, so a quick second change is
    /// made on top of the first instead of on the read from before it.
    func change(_ key: String, _ build: @escaping (JSONValue) -> HerdrAppBridge.Operation?) async -> SubmitOutcome {
        let taken = homeHost
        let seen = refusals[key, default: 0]
        return await inLane {
            guard self.loadQueues(), let value = self.value(of: key), let operation = build(value) else {
                return .failed
            }
            return await self.submitTurn(operation, as: taken, refusals: seen)
        }
    }

    /// Submits a conflict's operation again on the current revision; the
    /// conflict stays listed when that fails. While it waits, its key shows as
    /// `value(of:)` does now, not as the value it was made with, which predates
    /// the desktop's change: the list keeps the desktop's until it applies and
    /// is read again.
    func retry(_ id: String) async -> SubmitOutcome {
        let taken = homeHost
        return await inLane {
            guard let taken,
                let conflict = self.queue(hostID: taken.id, username: taken.username)?.conflicts.first(where: {
                    $0.id == id
                }),
                let shown = self.value(of: conflict.operation.key)
            else { return .failed }
            let refused = conflict.operation
            let outcome = await self.submitTurn(
                .init(op: refused.op, key: refused.key, args: refused.args, value: shown), as: taken,
                refusals: self.refusals[refused.key, default: 0])
            if outcome != .failed {
                self.updateQueue(hostID: taken.id, username: taken.username) { $0.conflicts.removeAll { $0.id == id } }
            }
            return outcome
        }
    }

    func discard(_ id: String) {
        guard let home = homeHost else { return }
        updateQueue(hostID: home.id, username: home.username) { $0.conflicts.removeAll { $0.id == id } }
    }

    /// With `fresh`, a running read is waited for, never joined: the read after
    /// a send must begin after it.
    private func readShared(fresh: Bool = false) async {
        // A read for a Host that stopped being home, or for a user it no longer
        // signs in as, stores nothing, so the home is read after it.
        while let running = reading {
            await running.task.value
            if !fresh, running.hostID == homeHostID, running.username == homeHost?.username { return }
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

    /// Runs `work` after the submit, retry or replay started before it, so two
    /// quick changes never send on the same `base`.
    private func inLane<Value: Sendable>(_ work: @escaping @MainActor () async -> Value) async -> Value {
        let previous = lane
        let turn = Task { @MainActor in
            await previous?.value
            return await work()
        }
        lane = Task { _ = await turn.value }
        return await turn.value
    }

    private func submitTurn(_ operation: HerdrAppBridge.Operation, as taken: Host?, refusals seen: Int) async
        -> SubmitOutcome
    {
        guard loadQueues() else { return .failed }
        guard let taken, homeHost?.id == taken.id, homeHost?.username == taken.username,
            let base = homeResult?.shared.revisions[operation.key]
        else { return .failed }
        let change = HerdrAppBridge.Change(id: UUID().uuidString.lowercased(), operation: operation, base: base)
        if refusals[operation.key, default: 0] != seen {
            updateQueue(hostID: taken.id, username: taken.username) { $0.conflicts.append(change) }
            return .conflict
        }
        updateQueue(hostID: taken.id, username: taken.username) { $0.pending.append(change) }
        let replay = await replay()
        // Whether the desktop refused it is taken before the read after the send:
        // Dismiss in another window can clear the conflict while that read runs.
        let refused = self.queue(hostID: taken.id, username: taken.username)?.conflicts
            .contains(where: { $0.id == change.id }) == true
        if replay.replied { await readShared(fresh: true) }
        for key in replay.refused { refusals[key, default: 0] += 1 }
        if refused { return .conflict }
        let queue = queue(hostID: taken.id, username: taken.username)
        guard queue?.pending.contains(where: { $0.id == change.id }) == true else { return .applied }
        guard replay.failed == change.id else { return .queued }
        updateQueue(hostID: taken.id, username: taken.username) { $0.pending.removeAll { $0.id == change.id } }
        refusals[operation.key, default: 0] += 1
        return .failed
    }

    /// Sends the home's pending changes in order while it is in reach and its
    /// desktop app answers; `failed` names the change whose send threw with its
    /// request gone, and a send that may have left its request names none; `refused` holds the refused changes' keys.
    private func replay() async -> (replied: Bool, failed: String?, refused: Set<String>) {
        guard let home = homeHost, homeQueue?.pending.isEmpty == false, isReachable(home.id),
            await desktopAppIsRunning(home.id)
        else { return (false, nil, []) }
        var replied = false
        var refused: Set<String> = []
        while homeHost?.id == home.id, homeHost?.username == home.username,
            let change = queue(hostID: home.id, username: home.username)?.pending.first
        {
            let reply: HerdrAppBridge.Reply
            do {
                reply = try await send(home.id, change)
            } catch is HerdrAppBridge.RequestMayRemain {
                return (replied, nil, refused)
            } catch {
                return (replied, change.id, refused)
            }
            replied = true
            updateQueue(hostID: home.id, username: home.username) { queue in
                guard queue.pending.first?.id == change.id else { return }
                let key = change.operation.key
                switch reply {
                case .applied(let revision):
                    queue.pending.removeFirst()
                    // Later changes to the key were made on top of this one.
                    for later in queue.pending.indices where queue.pending[later].operation.key == key {
                        queue.pending[later].base = revision
                    }
                case .conflict:
                    refused.insert(key)
                    // Later changes to the key were made on top of this one, so they go too.
                    queue.conflicts.append(contentsOf: queue.pending.filter { $0.operation.key == key })
                    queue.pending.removeAll { $0.operation.key == key }
                }
            }
        }
        return (replied, nil, refused)
    }

    @discardableResult private func loadQueues() -> Bool {
        if queuesLoaded { return true }
        if let queueFile {
            guard let loaded = queueFile.load() else { return false }
            queues = loaded
        }
        queuesLoaded = true
        return true
    }

    private func queue(hostID: Host.ID, username: String) -> HerdrAppBridge.Queue? {
        queues.first { $0.hostID == hostID && $0.username == username }
    }

    /// A queue left with nothing pending and no conflict goes.
    private func updateQueue(hostID: Host.ID, username: String, _ change: (inout HerdrAppBridge.Queue) -> Void) {
        var all = queues
        let index: Int
        if let found = all.firstIndex(where: { $0.hostID == hostID && $0.username == username }) {
            index = found
        } else {
            all.append(HerdrAppBridge.Queue(hostID: hostID, username: username, pending: [], conflicts: []))
            index = all.count - 1
        }
        change(&all[index])
        if all[index].pending.isEmpty, all[index].conflicts.isEmpty { all.remove(at: index) }
        if all != queues { queues = all }
    }

    private func updateOverlay() {
        guard let result,
            let queue = queue(hostID: result.record.hostID, username: result.record.username),
            !queue.pending.isEmpty
        else {
            overlay = nil
            return
        }
        var values = result.record.values ?? [:]
        for change in queue.pending { values[change.operation.key] = change.operation.value }
        overlay = HerdrAppShared(values: values)
    }

    private func machines(overrides: [Host.ID: String]) -> HerdrAppMachines {
        HerdrAppMachines(
            home: homeHostID, machines: machineList,
            hosts: candidates.map { .init(id: $0.id, name: $0.hostName, coreID: coreID($0.id)) },
            overrides: overrides)
    }

    /// Drops the last read unless it is the home Host's, read as the user
    /// that Host signs in as now, and with it the ticks made on that read
    /// and their toast, so Undo Last Tick never reopens a task elsewhere.
    private func dropForeignResult() {
        guard result != nil, homeResult == nil else { return }
        result = nil
        recordFile?.remove()
        ticks = HerdrAppTaskTicks()
        tickNotice = nil
    }

    private func save(_ id: Host.ID?, as key: String) {
        defaults?.set(id?.uuidString, forKey: key)
    }
}
