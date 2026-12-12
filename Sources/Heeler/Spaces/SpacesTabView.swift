import SwiftUI

/// The Spaces tab's list: sidebar tasks, pinned spaces, then each machine's spaces.
struct SpacesListView: View {
    let model: SpacesTabModel
    let selection: Binding<String?>?
    let refresh: () async -> Void

    var body: some View {
        Group {
            if let selection {
                List(selection: selection) { sections }
            } else {
                List { sections }
            }
        }
        .refreshable { await refresh() }
        .overlay {
            if model.tasks.isEmpty, model.pinned.isEmpty, model.groups.isEmpty {
                ContentUnavailableView(
                    "No Spaces", systemImage: ConsoleTab.spacesSymbol,
                    description: Text("The Herdr desktop app's spaces show here while their Hosts are connected."))
            }
        }
    }

    @ViewBuilder
    private var sections: some View {
        if !model.tasks.isEmpty {
            Section("Tasks") {
                ForEach(model.tasks) { task in
                    HStack(spacing: 10) {
                        Tile(tile: task.tile)
                        Text(verbatim: task.title)
                    }
                }
            }
        }
        if !model.pinned.isEmpty {
            Section("Pinned") {
                ForEach(model.pinned) { row(for: $0) }
            }
        }
        ForEach(Array(model.groups.enumerated()), id: \.offset) { _, group in
            if let title = group.title {
                Section {
                    ForEach(group.spaces) { row(for: $0) }
                } header: {
                    Text(verbatim: title)
                }
            } else {
                Section {
                    ForEach(group.spaces) { row(for: $0) }
                }
            }
        }
    }

    @ViewBuilder
    private func row(for space: SpacesTabModel.Space) -> some View {
        if selection != nil {
            SpaceRow(space: space).tag(space.id)
        } else {
            NavigationLink(value: space.id) { SpaceRow(space: space) }
        }
    }
}

private struct SpaceRow: View {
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

    var body: some View {
        List {
            ForEach(space.tabs) { tab in
                Section {
                    ForEach(tab.panes) { pane in
                        Button {
                            open(pane.terminal)
                        } label: {
                            label(for: pane)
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
    }

    @ViewBuilder
    private func label(for pane: SpacesTabModel.Pane) -> some View {
        if let agent = pane.agent {
            AgentCardView(agent: agent, hiddenTokens: [.host, .workspace], showsHost: false)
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

/// The Spaces tab on an iPhone, or an iPad window too narrow for a sidebar.
struct SpacesTabView: View {
    let model: SpacesTabModel
    let refresh: () async -> Void
    let open: (ConsoleTerminal) -> Void

    var body: some View {
        NavigationStack {
            SpacesListView(model: model, selection: nil, refresh: refresh)
                .navigationTitle(ConsoleTab.spaces.title)
                .navigationDestination(for: String.self) { id in
                    if let space = model.space(id) {
                        SpaceDetailView(space: space, open: open)
                    } else {
                        SpacesEmptyDetail()
                    }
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
