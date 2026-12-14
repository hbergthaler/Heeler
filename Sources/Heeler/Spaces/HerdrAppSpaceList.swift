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
        /// The repository of its Agents' checkout, the same for a main checkout and its worktrees; nil while no Agent
        /// there tells one.
        let repoKey: String?
        /// Its Agents are in a linked worktree of that repository. For a worktree Heeler made for a new Agent, they
        /// tell so before the desktop records it.
        let isLinkedWorktree: Bool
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
        var groups: [Group] = workspaces.compactMap { host, spaces in
            let machine = host == home ? nil : machines.machine(of: host)
            guard host == home || machine != nil else { return nil }
            let rows = spaces.sorted { $0.order < $1.order }.compactMap { workspace -> Row? in
                guard let space = HerdrCoreOrganization.desktopSpace(ofWorkspace: workspace.id),
                    let id = machines.desktopID(space, on: host)
                else { return nil }
                let own = agents.filter { $0.hostID == host && $0.agent.workspaceID == workspace.id }
                let checkout = own.lazy.compactMap(\.repositoryCheckout).first
                return Row(
                    id: id, hostID: host, workspaceID: workspace.id, name: workspace.label,
                    machine: machine, status: Self.status(of: own), repoKey: checkout?.repoKey,
                    isLinkedWorktree: checkout?.isLinkedWorktree == true)
            }
            return Group(machine: machine, rows: rows)
        }
        groups.sort { lhs, rhs in
            guard let left = lhs.machine else { return rhs.machine != nil }
            return rhs.machine.map { left < $0 } ?? false
        }

        var unpinned = Dictionary(
            groups.flatMap(\.rows).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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

        self.groups = groups.compactMap { group in
            var rest = group.rows.filter { unpinned[$0.id] != nil }
            guard !rest.isEmpty else { return nil }
            // As the desktop's `ordered()`: a space unpinned since goes back below its old neighbour. The desktop
            // moves its spaces until they hold still, so the pass repeats until nothing moves, at most once per note.
            let notes = shared.spacePins.after.sorted(by: { $0.key < $1.key })
            for _ in notes.indices {
                let before = rest
                for (id, neighbour) in notes {
                    guard let at = rest.firstIndex(where: { $0.id == id }) else { continue }
                    let row = rest.remove(at: at)
                    let to =
                        neighbour.flatMap { neighbour in rest.firstIndex { $0.id == neighbour } }.map { $0 + 1 } ?? 0
                    rest.insert(row, at: to)
                }
                if rest == before { break }
            }
            let checkouts = Checkouts(rest, worktrees: worktrees)
            var trees: [String: [Row]] = [:]
            for var row in rest {
                guard let checkout = checkouts.parent(of: row) else { continue }
                row.isNested = true
                trees[checkout, default: []].append(row)
            }
            var ordered: [Row] = []
            for row in rest where checkouts.parent(of: row) == nil {
                ordered.append(row)
                ordered += trees.removeValue(forKey: row.id) ?? []
            }
            return Group(machine: group.machine, rows: ordered)
        }
    }

    /// The checkouts among one machine's unpinned rows: those the desktop records no checkout for, unless their
    /// Agents tell they are in a linked worktree. The first of a name or a repository takes its worktrees; a later one
    /// finds none.
    private struct Checkouts {
        private let worktrees: [String: String]
        private var byName: [String: String] = [:]
        private var byRepository: [String: String] = [:]
        /// Names with a checkout whose repository is known.
        private var namesWithRepository: Set<String> = []

        init(_ rows: [Row], worktrees: [String: String]) {
            self.worktrees = worktrees
            for row in rows where worktrees[row.id] == nil && !row.isLinkedWorktree {
                if byName[row.name] == nil { byName[row.name] = row.id }
                guard let repository = row.repoKey else { continue }
                namesWithRepository.insert(row.name)
                if byRepository[repository] == nil { byRepository[repository] = row.id }
            }
        }

        /// The id of the checkout a worktree nests under; nil for a checkout and for a worktree with no listed checkout
        /// of its repository. The desktop records only the name of the repository's first checkout, pinned or not, and
        /// nests the worktree under the first unpinned one. Once the worktree and a checkout of the name tell their
        /// repositories, the repository decides, so a same-named checkout of another one takes none. While no checkout
        /// of the name is listed, as when that one is pinned, the worktree's repository alone decides. A worktree the
        /// desktop has not recorded yet, as one Heeler just made, nests by the repository its Agents tell.
        func parent(of row: Row) -> String? {
            guard let name = worktrees[row.id] else {
                guard row.isLinkedWorktree, let repository = row.repoKey else { return nil }
                return byRepository[repository]
            }
            if let repository = row.repoKey, namesWithRepository.contains(name) || byName[name] == nil {
                return byRepository[repository]
            }
            return byName[name]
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
