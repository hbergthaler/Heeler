import SwiftUI

enum SpacesDestination: Hashable, Sendable {
    case space(String)
    case task(String)
    case tasks
}

/// A task's row, followed by a row per link when it has several, as the desktop's task list draws them.
struct SpacesTaskRows: View {
    let task: SpacesTabModel.TaskRow
    let selection: Binding<SpacesDestination?>?
    let open: (ConsoleTerminal) -> Void

    @ScaledMetric(relativeTo: .body) private var tileWidth = 24.0

    var body: some View {
        if selection != nil {
            taskRow.tag(SpacesDestination.task(task.id))
        } else {
            NavigationLink(value: SpacesDestination.task(task.id)) { taskRow }
        }
        if task.links.count > 1 {
            ForEach(task.links) { link in
                SpacesLinkRow(link: link, selection: selection, open: open)
                    .padding(.leading, tileWidth + 10)
            }
        }
    }

    private var taskRow: some View {
        let link = task.links.count == 1 ? task.links.first : nil
        return HStack(spacing: 10) {
            Tile(tile: task.tile)
                .opacity(task.isDone ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: task.title)
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                if let link {
                    HStack(spacing: 6) {
                        Text(verbatim: link.text)
                        if !task.isDone {
                            SpacesLinkStateWord(state: link.state)
                        }
                    }
                    .font(.caption)
                } else if task.links.isEmpty {
                    Text("no space", comment: "Under a task's title in the Spaces tab's All Tasks list: the task links to no space.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let status = link?.status {
                AgentStatusBadge(status: status)
            }
            if let progress = task.progress {
                Text(verbatim: progress)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct SpacesLinkStateWord: View {
    let state: SpacesTabModel.LinkState

    var body: some View {
        switch state {
        case .open: EmptyView()
        case .closed:
            Text("closed", comment: "Task link state in the Spaces tab: the space it links to is closed, though its machine is connected.")
                .font(.caption).foregroundStyle(.secondary)
        case .unavailable:
            Text("unavailable", comment: "Task link state in the Spaces tab: the space it links to is on a machine Heeler is not connected to.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A task's link: it opens its pane, else its space; a closed or unavailable one does nothing.
struct SpacesLinkRow: View {
    let link: SpacesTabModel.LinkRow
    let selection: Binding<SpacesDestination?>?
    let open: (ConsoleTerminal) -> Void

    var body: some View {
        if let pane = link.pane {
            Button {
                open(pane)
            } label: {
                content
            }
            .buttonStyle(.plain)
        } else if let spaceID = link.spaceID {
            if let selection {
                Button {
                    selection.wrappedValue = .space(spaceID)
                } label: {
                    content
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: SpacesDestination.space(spaceID)) { content }
            }
        } else {
            content.selectionDisabled()
        }
    }

    private var content: some View {
        HStack(spacing: 10) {
            Tile(tile: link.tile)
            Text(verbatim: link.text)
            SpacesLinkStateWord(state: link.state)
            Spacer(minLength: 0)
            if let status = link.status {
                AgentStatusBadge(status: status)
            }
        }
        .opacity(link.state == .open ? 1 : 0.6)
        .contentShape(Rectangle())
    }
}

/// The desktop's task list: Sidebar, Backlog, and Done.
struct TaskListView: View {
    let model: SpacesTabModel
    let open: (ConsoleTerminal) -> Void

    var body: some View {
        List {
            if !model.sidebar.isEmpty {
                Section("Sidebar") { rows(model.sidebar) }
            }
            if !model.backlog.isEmpty {
                Section("Backlog") { rows(model.backlog) }
            }
            if !model.done.isEmpty {
                Section {
                    rows(model.done)
                } header: {
                    Text(String(localized: "Done tasks", defaultValue: "Done"))
                }
            }
        }
        .navigationTitle("All Tasks")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rows(_ tasks: [SpacesTabModel.TaskRow]) -> some View {
        ForEach(tasks) { SpacesTaskRows(task: $0, selection: nil, open: open) }
    }
}

/// A task's links, description, and subtasks, its done ones behind a button.
struct TaskDetailView: View {
    let task: SpacesTabModel.TaskRow
    let open: (ConsoleTerminal) -> Void

    @State private var showsDone = false

    var body: some View {
        List {
            if !task.links.isEmpty {
                Section {
                    ForEach(task.links) { SpacesLinkRow(link: $0, selection: nil, open: open) }
                }
            }
            if !task.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
                    ChatMarkdownView(blocks: ChatMarkdown.blocks(from: task.note))
                        .textSelection(.enabled)
                        // The list row offers exactly the height it measured
                        // as a limit, which the blocks' stack shares out by
                        // flexibility: a long code block lost its last lines.
                        // The GitHub description and Chat's rows take their
                        // ideal height for the same reason.
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !task.subtasks.isEmpty {
                Section("Subtasks") {
                    let shown = task.subtasks.enumerated().filter { showsDone || !$0.element.done }
                    ForEach(shown, id: \.offset) { _, subtask in
                        Label {
                            Text(verbatim: subtask.text)
                                .strikethrough(subtask.done)
                                .foregroundStyle(subtask.done ? .secondary : .primary)
                        } icon: {
                            Image(systemName: subtask.done ? "checkmark.square" : "square")
                        }
                        // The box and strikethrough are only seen. The words
                        // and comments are the Markdown checklist's, so each
                        // key keeps one comment in the catalog.
                        .accessibilityValue(subtask.done
                            ? Text("Checked", comment: "VoiceOver: a task in a message's or description's checklist that is done.")
                            : Text("Unchecked", comment: "VoiceOver: a task in a message's or description's checklist that is not done."))
                    }
                    let count = task.subtasks.filter(\.done).count
                    if !showsDone, count > 0 {
                        Button("Load \(count) done") { showsDone = true }
                    }
                }
            }
        }
        .navigationTitle(task.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// What a Spaces destination shows: a space, a task, or All Tasks.
struct SpacesDestinationView: View {
    let destination: SpacesDestination
    let model: SpacesTabModel
    let open: (ConsoleTerminal) -> Void
    let showAgents: (HerdrAppSpaceList.Row) -> Void

    var body: some View {
        switch destination {
        case .space(let id):
            if let space = model.space(id) {
                SpaceDetailView(space: space, open: open, showAgents: showAgents)
            } else {
                SpacesEmptyDetail()
            }
        case .task(let id):
            if let task = model.task(id) {
                TaskDetailView(task: task, open: open)
            } else {
                SpacesEmptyDetail()
            }
        case .tasks:
            TaskListView(model: model, open: open)
        }
    }
}
