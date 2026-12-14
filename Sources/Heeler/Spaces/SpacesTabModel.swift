import Foundation

/// The Spaces tab's sections, as the Herdr desktop app's sidebar shows them, with each space's tabs and panes.
struct SpacesTabModel: Equatable, Sendable {
    enum LinkState: Equatable, Sendable { case open, closed, unavailable }

    struct LinkRow: Identifiable, Equatable, Sendable {
        /// Its place in the task's links.
        let id: Int
        let tile: HerdrAppTile
        let text: String
        let state: LinkState
        let status: AgentStatus?
        /// The open space it points at.
        let spaceID: String?
        /// Its pane while that is in the space.
        let pane: ConsoleTerminal?
        /// The link stores a pane, in the space or gone.
        let hasPane: Bool
    }

    struct TaskRow: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let tile: HerdrAppTile
        let isDone: Bool
        let section: HerdrAppShared.Section
        let note: String
        let subtasks: [HerdrAppShared.Subtask]
        let links: [LinkRow]

        var progress: String? {
            guard !subtasks.isEmpty else { return nil }
            return "\(subtasks.filter(\.done).count)/\(subtasks.count)"
        }
    }

    struct Pane: Identifiable, Equatable, Sendable {
        let terminal: ConsoleTerminal
        let agent: ConsoleAgent?

        var id: ConsoleTerminal.ID { terminal.id }
    }

    struct Tab: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        var panes: [Pane]
    }

    struct Space: Identifiable, Equatable, Sendable {
        let row: HerdrAppSpaceList.Row
        let tile: HerdrAppTile
        let tabs: [Tab]
        let folder: String?
        let isNamed: Bool

        var id: String { row.id }

        var link: HerdrAppTaskEdit.Space {
            HerdrAppTaskEdit.Space(
                id: id, machine: row.machine, folder: folder ?? "", name: row.name, named: isNamed)
        }

        /// The desktop finds a linked pane by its terminal, so the link stores no pane id. The desktop keeps the label
        /// for every device, so it falls back to a plain literal, not `displayTitle`'s translation (ADR 0041).
        func link(to pane: Pane) -> HerdrAppShared.Pane {
            let terminal = pane.terminal
            let tab = terminal.customTabLabel ?? terminal.tabPosition.map { "tab \($0)" }
            let title =
                [terminal.paneLabel, terminal.title, terminal.tabLabel].compactMap { $0 }.first { !$0.isEmpty }
                ?? "Terminal"
            return HerdrAppShared.Pane(
                pane: nil, terminal: row.machine.map { "\($0)/\(terminal.terminalID)" } ?? terminal.terminalID,
                label: [tab, title].compactMap { $0 }.joined(separator: " · "))
        }
    }

    struct Group: Equatable, Sendable {
        let title: String?
        let spaces: [Space]
    }

    let sidebar: [TaskRow]
    let backlog: [TaskRow]
    /// Latest done first.
    let done: [TaskRow]
    let pinned: [Space]
    let groups: [Group]

    /// The Spaces tab's Tasks section: the sidebar's tasks with a link.
    var tasks: [TaskRow] { sidebar.filter { !$0.links.isEmpty } }

    var hasTasks: Bool { !sidebar.isEmpty || !backlog.isEmpty || !done.isEmpty }

    /// Whether the list shows its Tasks section, whose All Tasks row leads to the Backlog's New Task: with tasks,
    /// and with none once the Home's shared state was read. Before that read a change has nothing to build on.
    func showsTasks(sharedIsRead: Bool) -> Bool { sharedIsRead || hasTasks }

    /// Whether the list has no row, which No Spaces then stands in for.
    func isEmpty(sharedIsRead: Bool) -> Bool {
        !showsTasks(sharedIsRead: sharedIsRead) && pinned.isEmpty && groups.isEmpty
    }

    init(
        workspaces: [Host.ID: [ConsoleWorkspace]], agents: [ConsoleAgent], terminals: [ConsoleTerminal],
        namedSpaces: [Host.ID: Set<String>], spaceFolders: [Host.ID: [String: String]], shared: HerdrAppShared,
        machines: HerdrAppMachines, readyHosts: Set<Host.ID>
    ) {
        let list = HerdrAppSpaceList(workspaces: workspaces, agents: agents, shared: shared, machines: machines)
        let agentsByID = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func space(_ row: HerdrAppSpaceList.Row) -> Space {
            let isNamed = namedSpaces[row.hostID]?.contains(row.workspaceID) == true
            let tile = HerdrAppTile.space(
                id: row.id, name: row.name, isNamed: isNamed, machine: row.machine, in: shared)
            let own = terminals.filter { $0.hostID == row.hostID && $0.workspaceID == row.workspaceID }
                .sorted {
                    ($0.tabPosition ?? Int.max, $0.snapshotOrder, $0.paneID)
                        < ($1.tabPosition ?? Int.max, $1.snapshotOrder, $1.paneID)
                }
            var tabs: [Tab] = []
            for terminal in own {
                let pane = Pane(terminal: terminal, agent: terminal.agentID.flatMap { agentsByID[$0] })
                if tabs.last?.id == terminal.tabID {
                    tabs[tabs.count - 1].panes.append(pane)
                } else {
                    tabs.append(Tab(id: terminal.tabID, title: terminal.displayTabTitle, panes: [pane]))
                }
            }
            return Space(
                row: row, tile: tile, tabs: tabs, folder: spaceFolders[row.hostID]?[row.workspaceID], isNamed: isNamed)
        }

        pinned = list.pinned.map(space)
        let hasMachine = (list.pinned + list.groups.flatMap(\.rows)).contains { $0.machine != nil }
        groups = list.groups.map { group in
            Group(
                title: hasMachine ? group.machine ?? String(localized: "local") : nil,
                spaces: group.rows.map(space))
        }

        let all = pinned + groups.flatMap(\.spaces)

        /// The shown space in a link's machine and folder. The desktop app hands a link to it only once the link's
        /// own space is gone from its Host's document, where a space with no Terminal stays though it is not shown.
        func successor(of link: HerdrAppShared.Link) -> Space? {
            if let id = link.space {
                let located = machines.located(id)
                let workspaceID = HerdrCoreOrganization.spaceWorkspaceID(located.id)
                if let host = located.host, spaceFolders[host]?[workspaceID] != nil { return nil }
            }
            return all.first { $0.row.machine == link.machine && $0.folder == link.folder }
        }

        func linkRow(_ link: HerdrAppShared.Link, at index: Int, local: String?) -> LinkRow {
            let space = all.first { $0.id == link.space } ?? successor(of: link)
            let pane = link.pane?.terminal.flatMap { terminal -> Pane? in
                let id = machines.located(terminal).id
                return space?.tabs.lazy.flatMap(\.panes).first { $0.terminal.terminalID == id }
            }
            let folderName = link.folder.split(separator: "/").last.map(String.init)
            let name = space?.row.name ?? [link.name, folderName ?? ""].first { !$0.isEmpty } ?? "~"
            let machine: String? =
                if let machine = link.machine, !machine.isEmpty {
                    machine
                } else {
                    local
                }
            var label = link.pane?.label ?? ""
            if space != nil, pane == nil, !label.isEmpty {
                label = String(
                    localized: "\(label) (gone)",
                    comment: "A task link's pane in the Spaces tab that is no longer in the link's space. %@ is the pane's name as the link recorded it.")
            }
            let state: LinkState =
                if space != nil {
                    .open
                } else if let host = machines.host(for: link.machine), readyHosts.contains(host) {
                    .closed
                } else {
                    .unavailable
                }
            let status: AgentStatus? =
                if let pane {
                    pane.agent.flatMap { HerdrAppSpaceList.status(of: [$0]) }
                } else {
                    space?.row.status
                }
            return LinkRow(
                id: index, tile: space?.tile ?? HerdrAppTile(text: HerdrAppTile.avatar(of: name), fill: .dim),
                text: [name, machine ?? "", label].filter { !$0.isEmpty }.joined(separator: " · "),
                state: state, status: status, spaceID: space?.id, pane: pane?.terminal, hasPane: link.pane != nil)
        }

        func taskRow(_ task: HerdrAppShared.Task) -> TaskRow {
            let local: String? =
                task.links.contains { $0.machine?.isEmpty == false } ? String(localized: "local") : nil
            let links = task.links.enumerated().map { linkRow($1, at: $0, local: local) }
            let first = links.first.flatMap { $0.state == .open ? $0.tile : nil }
            return TaskRow(
                id: task.id, title: task.title, tile: HerdrAppTile.task(task, firstSpace: first), isDone: task.done,
                section: task.section, note: task.note, subtasks: task.subtasks, links: links)
        }

        sidebar = shared.tasks.filter { !$0.done && $0.section == .sidebar }.map(taskRow)
        backlog = shared.tasks.filter { !$0.done && $0.section == .backlog }.map(taskRow)
        done = shared.tasks.filter(\.done)
            .sorted { ($0.doneAt ?? .distantPast) > ($1.doneAt ?? .distantPast) }
            .map(taskRow)
    }

    func space(_ id: String) -> Space? {
        (pinned + groups.flatMap(\.spaces)).first { $0.id == id }
    }

    /// The desktop's `shownTask()`: the first Tasks row linked to the pane in the space, else to the space.
    func shownTask(in space: String, pane: ConsoleTerminal.ID? = nil) -> TaskRow? {
        let linked = tasks.filter { $0.links.contains { $0.spaceID == space } }
        let onPane = pane.flatMap { pane in
            linked.first { $0.links.contains { $0.spaceID == space && $0.pane?.id == pane } }
        }
        return onPane ?? linked.first
    }

    /// The space listed right above `id` in its group, standing in for the one the mod pins it after; nil for a
    /// group's first space and a space in no group. A space that is not nested skips the worktrees nested above it for
    /// the nearest row that is not nested either: `after` places it in the stored order, which may list them below it.
    func neighbour(above id: String) -> String? {
        for group in groups {
            guard let at = group.spaces.firstIndex(where: { $0.id == id }) else { continue }
            let isNested = group.spaces[at].row.isNested
            return group.spaces[..<at].last { isNested || !$0.row.isNested }?.id
        }
        return nil
    }

    func task(_ id: String) -> TaskRow? {
        (sidebar + backlog + done).first { $0.id == id }
    }
}
