import Foundation

/// The Herdr desktop app's machines as Heeler Hosts: `local` is the Herdr App Home, and
/// every other herdr-core Host gets a listed machine by its override, else its core id, else its name.
struct HerdrAppMachines: Equatable, Sendable {
    /// One row of the home core's `machine.list`.
    struct Machine: Codable, Equatable, Sendable {
        let name: String
        let coreID: String
        /// An agent's short-lived sandbox, added with `--temp`, which the desktop leaves out.
        var isTemporary = false
    }

    struct Candidate: Equatable, Sendable {
        let id: Host.ID
        let name: String
        let coreID: String?
    }

    static func list(in result: JSONValue) -> [Machine] {
        guard case .array(let entries) = result["machines"] else { return [] }
        return entries.compactMap { entry in
            guard let name = entry["name"]?.stringValue, let id = entry["id"]?.stringValue else { return nil }
            return Machine(name: name, coreID: id, isTemporary: entry["temporary"] == .bool(true))
        }
    }

    /// Whether the home's core lists a machine that is not temporary, matched to a Host
    /// or not: as on the desktop, a pinned home space then says `local`.
    let listsOtherMachines: Bool

    private let home: Host.ID?
    private let hostsByMachine: [String: Host.ID]
    private let machinesByHost: [Host.ID: String]

    /// `overrides` holds the core id of each Host's chosen machine: a name is only
    /// what one home's core calls a machine, and another home's core can give that
    /// name to a different machine.
    init(home: Host.ID?, machines: [Machine], hosts: [Candidate], overrides: [Host.ID: String]) {
        var hostsByMachine: [String: Host.ID] = [:]
        var machinesByHost: [Host.ID: String] = [:]
        func assign(_ match: (Candidate) -> Machine?) {
            for host in hosts where host.id != home && machinesByHost[host.id] == nil {
                guard let machine = match(host), hostsByMachine[machine.name] == nil else { continue }
                hostsByMachine[machine.name] = host.id
                machinesByHost[host.id] = machine.name
            }
        }
        assign { host in overrides[host.id].flatMap { coreID in machines.first { $0.coreID == coreID } } }
        assign { host in machines.first { $0.coreID == host.coreID } }
        assign { host in
            guard host.coreID == nil else { return nil }
            return machines.first { $0.name.caseInsensitiveCompare(host.name) == .orderedSame }
        }
        listsOtherMachines = machines.contains { !$0.isTemporary }
        self.home = home
        self.hostsByMachine = hostsByMachine
        self.machinesByHost = machinesByHost
    }

    func host(for machine: String?) -> Host.ID? {
        guard let machine, !machine.isEmpty, machine != "local" else { return home }
        return hostsByMachine[machine]
    }

    func machine(of host: Host.ID) -> String? {
        machinesByHost[host]
    }

    /// The Host of a desktop id and the id its machine's labels and document use.
    func located(_ id: String) -> (host: Host.ID?, id: String) {
        guard let slash = id.firstIndex(of: "/") else { return (home, id) }
        return (host(for: String(id[..<slash])), String(id[id.index(after: slash)...]))
    }

    func desktopID(_ id: String, on host: Host.ID) -> String? {
        if host == home { return id }
        return machine(of: host).map { "\($0)/\(id)" }
    }
}
