import Foundation

/// The desktop spaces in the order and with the status the Herdr desktop app's sidebar shows them.
struct HerdrAppSpaceList: Equatable, Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let id: String
        let hostID: Host.ID
        let workspaceID: String
        let name: String
        let machine: String?
        /// A worktree listed under the row of its checkout.
        var isNested = false
        /// A pinned row's second line.
        var origin: String?
        let status: AgentStatus?
    }

    struct Group: Equatable, Sendable {
        let machine: String?
        let rows: [Row]
    }

    let pinned: [Row]
    let groups: [Group]

    var visualOrder: [String] { (pinned + groups.flatMap(\.rows)).map(\.id) }

    init(
        workspaces: [Host.ID: [ConsoleWorkspace]], agents: [ConsoleAgent],
        shared: HerdrAppShared, machines: HerdrAppMachines
    ) {
        let home = machines.host(for: nil)
        var hosts: [(machine: String?, id: Host.ID)] = workspaces.keys.compactMap { host in
            if host == home { return (nil, host) }
            return machines.machine(of: host).map { ($0, host) }
        }
        hosts.sort { lhs, rhs in
            guard let left = lhs.machine else { return rhs.machine != nil }
            return rhs.machine.map { left < $0 } ?? false
        }

        var rowsByMachine: [(machine: String?, rows: [Row])] = []
        for host in hosts {
            let rows = (workspaces[host.id] ?? []).sorted { $0.order < $1.order }.compactMap { workspace -> Row? in
                guard let space = HerdrCoreOrganization.desktopSpace(ofWorkspace: workspace.id),
                    let id = machines.desktopID(space, on: host.id)
                else { return nil }
                let own = agents.filter { $0.hostID == host.id && $0.agent.workspaceID == workspace.id }
                return Row(
                    id: id, hostID: host.id, workspaceID: workspace.id, name: workspace.label,
                    machine: host.machine, status: Self.status(of: own))
            }
            rowsByMachine.append((host.machine, rows))
        }

        var unpinned = Dictionary(
            rowsByMachine.flatMap(\.rows).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let worktrees = shared.spaceWorktrees
        let hasRemote = machines.listsOtherMachines
        var pinned: [Row] = []
        for id in shared.spacePins.order {
            // A pin takes its row from the groups, so a repeated pin finds none.
            guard var row = unpinned.removeValue(forKey: id) else { continue }
            let parts = [worktrees[id], row.machine ?? (hasRemote ? String(localized: "local") : nil)].compactMap { $0 }
            row.origin = parts.isEmpty ? nil : parts.joined(separator: " · ")
            pinned.append(row)
        }
        self.pinned = pinned

        groups = rowsByMachine.compactMap { machine, rows in
            let rest = rows.filter { unpinned[$0.id] != nil }
            guard !rest.isEmpty else { return nil }
            let checkouts = Set(rest.filter { worktrees[$0.id] == nil }.map(\.name))
            let isNested = { (row: Row) in worktrees[row.id].map(checkouts.contains) == true }
            var trees: [String: [Row]] = [:]
            for var row in rest {
                guard let checkout = worktrees[row.id] else { continue }
                row.isNested = true
                trees[checkout, default: []].append(row)
            }
            var ordered: [Row] = []
            for row in rest where !isNested(row) {
                ordered.append(row)
                // The first checkout of a name takes its worktrees; a later one finds none.
                if worktrees[row.id] == nil { ordered += trees.removeValue(forKey: row.name) ?? [] }
            }
            return Group(machine: machine, rows: ordered)
        }
    }

    /// The most urgent status of a space's Agents, working first; nil without one whose status is known.
    static func status(of agents: some Sequence<ConsoleAgent>) -> AgentStatus? {
        let ranked: [(AgentStatus, Int)] = agents.compactMap { agent in
            switch ConsoleAgentStatusFilter(agent) {
            case .working: (.working, 4)
            case .blocked, .planReady: (.blocked, 3)
            case .done: (.done, 2)
            case .idle: (.idle, 1)
            case nil: nil
            }
        }
        return ranked.max { $0.1 < $1.1 }?.0
    }
}
