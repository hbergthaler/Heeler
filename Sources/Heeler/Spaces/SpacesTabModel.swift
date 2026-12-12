import Foundation

/// The Spaces tab's sections, as the Herdr desktop app's sidebar shows them, with each space's tabs and panes.
struct SpacesTabModel: Equatable, Sendable {
    struct TaskRow: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let tile: HerdrAppTile
    }

    struct Pane: Identifiable, Equatable, Sendable {
        let terminal: ConsoleTerminal
        let agent: ConsoleAgent?

        var id: ConsoleTerminal.ID { terminal.id }
    }

    struct Tab: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let panes: [Pane]
    }

    struct Space: Identifiable, Equatable, Sendable {
        let row: HerdrAppSpaceList.Row
        let tile: HerdrAppTile
        let tabs: [Tab]

        var id: String { row.id }
    }

    struct Group: Equatable, Sendable {
        let machine: String?
        let title: String?
        let spaces: [Space]
    }

    let tasks: [TaskRow]
    let pinned: [Space]
    let groups: [Group]

    init(
        workspaces: [Host.ID: [ConsoleWorkspace]], agents: [ConsoleAgent], terminals: [ConsoleTerminal],
        namedSpaces: [Host.ID: Set<String>], shared: HerdrAppShared, machines: HerdrAppMachines
    ) {
        let list = HerdrAppSpaceList(workspaces: workspaces, agents: agents, shared: shared, machines: machines)
        let agentsByID = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func space(_ row: HerdrAppSpaceList.Row) -> Space {
            let tile = HerdrAppTile.space(
                id: row.id, name: row.name,
                isNamed: namedSpaces[row.hostID]?.contains(row.workspaceID) == true, machine: row.machine,
                in: shared)
            let own = terminals.filter { $0.hostID == row.hostID && $0.workspaceID == row.workspaceID }
                .sorted {
                    ($0.tabPosition ?? Int.max, $0.snapshotOrder, $0.paneID)
                        < ($1.tabPosition ?? Int.max, $1.snapshotOrder, $1.paneID)
                }
            var tabs: [Tab] = []
            for terminal in own {
                let pane = Pane(terminal: terminal, agent: terminal.agentID.flatMap { agentsByID[$0] })
                if let index = tabs.firstIndex(where: { $0.id == terminal.tabID }) {
                    tabs[index] = Tab(id: terminal.tabID, title: tabs[index].title, panes: tabs[index].panes + [pane])
                } else {
                    tabs.append(Tab(id: terminal.tabID, title: terminal.displayTabTitle, panes: [pane]))
                }
            }
            return Space(row: row, tile: tile, tabs: tabs)
        }

        pinned = list.pinned.map(space)
        let hasMachine = (list.pinned + list.groups.flatMap(\.rows)).contains { $0.machine != nil }
        groups = list.groups.map { group in
            Group(
                machine: group.machine,
                title: hasMachine ? group.machine ?? String(localized: "local") : nil,
                spaces: group.rows.map(space))
        }

        let all = pinned + groups.flatMap(\.spaces)
        tasks = shared.tasks.filter { !$0.done && !$0.links.isEmpty && $0.section == .sidebar }.map { task in
            let first = task.links.first?.space.flatMap { id in all.first { $0.id == id } }
            return TaskRow(id: task.id, title: task.title, tile: HerdrAppTile.task(task, firstSpace: first?.tile))
        }
    }

    func space(_ id: String) -> Space? {
        (pinned + groups.flatMap(\.spaces)).first { $0.id == id }
    }
}
