import SwiftUI

/// The Spaces tab's list: sidebar tasks, pinned spaces, then each machine's spaces.
struct SpacesListView: View {
    let model: SpacesTabModel
    let selection: Binding<SpacesDestination?>?
    let refresh: () async -> Void
    let open: (ConsoleTerminal) -> Void
    let showAgents: (HerdrAppSpaceList.Row) -> Void

    @Environment(HerdrAppSharedStore.self) private var store: HerdrAppSharedStore?
    @State private var tileSpace: SpacesTabModel.Space?
    @State private var notice: String?

    var body: some View {
        // A nil selection, the narrow stack's, makes a list without selection.
        List(selection: selection) { sections }
            .refreshable { await refresh() }
            .overlay {
                // The notices of waiting and refused changes are rows too.
                if model.isEmpty(sharedIsRead: sharedIsRead), store?.pending.isEmpty ?? true,
                    store?.conflicts.isEmpty ?? true
                {
                    ContentUnavailableView(
                        "No Spaces", systemImage: ConsoleTab.spacesSymbol,
                        description: Text("The Herdr desktop app's spaces show here while their Hosts are connected."))
                }
            }
            .sheet(item: $tileSpace) { space in
                if let store, let shared = store.shared {
                    SpacesTileEditorSheet(
                        name: space.row.name, icon: shared.spaceIcons[space.id],
                        automatic: HerdrAppTile.space(
                            id: space.id, name: space.row.name, isNamed: space.isNamed, machine: space.row.machine,
                            in: shared, withOwnIcon: false)
                    ) { icon in
                        await store.change(HerdrAppSpaceEdit.iconsKey) {
                            HerdrAppSpaceEdit.setIcon(icon, ofSpace: space.id, machine: space.row.machine, in: $0)
                        }
                    }
                }
            }
            .taskChangeNotice($notice)
    }

    @ViewBuilder
    private var sections: some View {
        if let store, !store.conflicts.isEmpty || !store.pending.isEmpty {
            Section {
                if !store.conflicts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The Herdr desktop app's tasks, pins or tiles changed first, so some changes made here were not applied.")
                        Button("Dismiss") {
                            for conflict in store.conflicts { store.discard(conflict.id) }
                        }
                    }
                    .selectionDisabled()
                }
                if !store.pending.isEmpty {
                    Label("Changes are waiting for the Herdr desktop app.", systemImage: "clock")
                        .foregroundStyle(.secondary)
                        .selectionDisabled()
                }
            }
        }
        if model.showsTasks(sharedIsRead: sharedIsRead) {
            Section("Tasks") {
                ForEach(model.tasks) { SpacesTaskRows(task: $0, selection: selection, open: open) }
                if selection != nil {
                    allTasks.tag(SpacesDestination.tasks)
                } else {
                    NavigationLink(value: SpacesDestination.tasks) { allTasks }
                }
            }
        }
        if !model.pinned.isEmpty {
            Section("Pinned") {
                let ids = model.pinned.map(\.id)
                ForEach(model.pinned) { row(for: $0, isPinned: true) }
                    .onMove(perform: store.map { store in
                        { (source: IndexSet, destination: Int) in
                            guard let from = source.first,
                                let onto = HerdrAppTaskEdit.target(ofMoving: from, to: destination, in: ids)
                            else { return }
                            changePins(store) { HerdrAppSpaceEdit.reorder(ids[from], onto: onto, in: $0) }
                        }
                    })
            }
        }
        ForEach(Array(model.groups.enumerated()), id: \.offset) { _, group in
            Section {
                ForEach(group.spaces) { row(for: $0, isPinned: false) }
            } header: {
                if let title = group.title {
                    Text(verbatim: title)
                }
            }
        }
    }

    private var allTasks: some View {
        Label("All Tasks", systemImage: "checklist")
    }

    /// The Home's shared state was read, so New Task in All Tasks can add the first task.
    private var sharedIsRead: Bool { store?.shared != nil }

    @ViewBuilder
    private func row(for space: SpacesTabModel.Space, isPinned: Bool) -> some View {
        if selection != nil {
            SpaceRow(space: space).tag(SpacesDestination.space(space.id))
                .contextMenu { menu(for: space, isPinned: isPinned) }
        } else {
            NavigationLink(value: SpacesDestination.space(space.id)) { SpaceRow(space: space) }
                .contextMenu { menu(for: space, isPinned: isPinned) }
        }
    }

    @ViewBuilder
    private func menu(for space: SpacesTabModel.Space, isPinned: Bool) -> some View {
        Button("Show Agents", systemImage: "line.3.horizontal.decrease.circle") { showAgents(space.row) }
        // Each item changes the Home's read, which Edit Tile's sheet also shows, so none is offered before it lands.
        if let store, store.shared != nil {
            if isPinned {
                Button("Unpin", systemImage: "pin.slash") {
                    changePins(store) { HerdrAppSpaceEdit.unpin(space.id, in: $0) }
                }
            } else {
                let neighbour = model.neighbour(above: space.id)
                Button("Pin", systemImage: "pin") {
                    changePins(store) { HerdrAppSpaceEdit.pin(space.id, after: neighbour, in: $0) }
                }
            }
            Button("Edit Tile…", systemImage: "paintpalette") { tileSpace = space }
            if let task = model.shownTask(in: space.id), task.subtasks.contains(where: { !$0.done }) {
                Button("Tick Next Subtask", systemImage: "checkmark.square") {
                    Task { await store.tickNext(of: task.id) }
                }
            }
            if !store.ticks.isEmpty {
                Button("Undo Last Tick", systemImage: "arrow.uturn.backward") {
                    Task { await store.untickLast() }
                }
            }
        }
    }

    private func changePins(
        _ store: HerdrAppSharedStore, _ build: @escaping (JSONValue) -> HerdrAppBridge.Operation?
    ) {
        Task { notice = await store.change(HerdrAppSpaceEdit.pinsKey, build).notApplied }
    }
}

struct SpaceRow: View {
    let space: SpacesTabModel.Space

    @ScaledMetric(relativeTo: .body) private var tileWidth = 24.0

    var body: some View {
        HStack(spacing: 10) {
            Tile(tile: space.tile)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: space.row.name)
                if let origin = space.row.origin {
                    Text(verbatim: origin)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let status = space.row.status {
                AgentStatusBadge(status: status)
            }
        }
        .padding(.leading, space.row.isNested ? tileWidth + 10 : 0)
    }
}

/// A space's tabs and their panes; a pane opens as the Agents or Terminals list opens it.
struct SpaceDetailView: View {
    let space: SpacesTabModel.Space
    let open: (ConsoleTerminal) -> Void
    let showAgents: (HerdrAppSpaceList.Row) -> Void

    @Environment(\.spacesAgentRowLayout) private var rowLayout
    @Environment(HerdrAppSharedStore.self) private var store: HerdrAppSharedStore?
    @State private var isAddingTask = false

    var body: some View {
        List {
            ForEach(space.tabs) { tab in
                Section {
                    ForEach(tab.panes) { pane in
                        Button {
                            open(pane.terminal)
                        } label: {
                            // The whole row opens the pane, not just its text.
                            label(for: pane)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(verbatim: tab.title)
                }
            }
        }
        .navigationTitle(space.row.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Show Agents", systemImage: "line.3.horizontal.decrease.circle") { showAgents(space.row) }
            }
            if store != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Task", systemImage: "plus") { isAddingTask = true }
                }
            }
        }
        .sheet(isPresented: $isAddingTask) {
            SpacesTaskEditorSheet(title: String(localized: "New Task"), text: "# ") { markdown in
                guard let store else { return .failed }
                return await store.change(HerdrAppTaskEdit.key) {
                    HerdrAppTaskEdit.upsert([], markdown: markdown, space: space.link, section: .sidebar, in: $0)
                }
            }
        }
    }

    @ViewBuilder
    private func label(for pane: SpacesTabModel.Pane) -> some View {
        if let agent = pane.agent {
            AgentCardView(
                agent: agent, layout: rowLayout?(agent.hostID) ?? .heelerDefault,
                hiddenTokens: [.host, .workspace], showsHost: false)
        } else {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: pane.terminal.displayTitle)
                    Text(verbatim: pane.terminal.displayCwd)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "terminal")
            }
        }
    }
}

extension EnvironmentValues {
    /// Each Host's Agent Row Layout, which the Console sets on the Spaces tab
    /// so a space's Agent cards follow the Host's Agent List Fields as the
    /// Agents list's do. Nil leaves a card on its default layout.
    @Entry var spacesAgentRowLayout: (@MainActor @Sendable (Host.ID) -> AgentRowLayout)? = nil
}

/// The Spaces tab on an iPhone, or an iPad window too narrow for a sidebar.
struct SpacesTabView: View {
    let model: SpacesTabModel
    /// The pushed pages, whose last the Console keeps as the sidebar's
    /// selection, so resizing the window keeps the open page.
    @Binding var path: [SpacesDestination]
    let refresh: () async -> Void
    let open: (ConsoleTerminal) -> Void
    let showAgents: (HerdrAppSpaceList.Row) -> Void

    var body: some View {
        NavigationStack(path: $path) {
            SpacesListView(model: model, selection: nil, refresh: refresh, open: open, showAgents: showAgents)
                .navigationTitle(ConsoleTab.spaces.title)
                .navigationDestination(for: SpacesDestination.self) { destination in
                    SpacesDestinationView(
                        destination: destination, model: model, open: open, showAgents: showAgents)
                }
        }
    }
}

struct SpacesEmptyDetail: View {
    var body: some View {
        ContentUnavailableView {
            Label(ConsoleTab.spaces.title, systemImage: ConsoleTab.spacesSymbol)
        } description: {
            Text("Choose a space to see its tabs and panes.")
        }
    }
}
