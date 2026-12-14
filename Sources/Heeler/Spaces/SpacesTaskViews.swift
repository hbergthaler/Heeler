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

/// The desktop's task list: Sidebar, Backlog, and Done; Edit reorders Sidebar and Backlog.
struct TaskListView: View {
    let model: SpacesTabModel
    let open: (ConsoleTerminal) -> Void

    @Environment(HerdrAppSharedStore.self) private var store: HerdrAppSharedStore?
    @State private var editMode: EditMode = .inactive
    @State private var isCreating = false
    @State private var notice: String?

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
                    ForEach(model.done) { SpacesTaskRows(task: $0, selection: nil, open: open) }
                } header: {
                    Text(String(localized: "Done tasks", defaultValue: "Done"))
                }
            }
        }
        .navigationTitle("All Tasks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("New Task", systemImage: "plus") { isCreating = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    EditButton()
                }
            }
        }
        .environment(\.editMode, $editMode)
        .sheet(isPresented: $isCreating) {
            SpacesTaskEditorSheet(title: String(localized: "New Task"), text: "# ") { markdown in
                guard let store else { return .failed }
                return await store.change(HerdrAppTaskEdit.key) {
                    HerdrAppTaskEdit.upsert([], markdown: markdown, space: nil, section: .backlog, in: $0)
                }
            }
        }
        .taskChangeNotice($notice)
    }

    @ViewBuilder
    private func rows(_ tasks: [SpacesTabModel.TaskRow]) -> some View {
        if editMode.isEditing {
            let ids = tasks.map(\.id)
            ForEach(tasks) { task in
                HStack(spacing: 10) {
                    Tile(tile: task.tile)
                    Text(verbatim: task.title)
                }
            }
            .onMove { source, destination in
                guard let store, let from = source.first,
                    let onto = HerdrAppTaskEdit.target(ofMoving: from, to: destination, in: ids)
                else { return }
                Task {
                    notice = await store.change(HerdrAppTaskEdit.key) {
                        HerdrAppTaskEdit.reorder(ids[from], onto: onto, in: $0)
                    }.notApplied
                }
            }
        } else {
            ForEach(tasks) { SpacesTaskRows(task: $0, selection: nil, open: open) }
        }
    }
}

/// A task's links, description, and subtasks, its done ones behind a button, with its changes.
struct TaskDetailView: View {
    private enum Sheet: Identifiable {
        case editor
        case link
        case sidebar
        case tile
        case pane(link: Int, space: SpacesTabModel.Space)

        var id: String {
            switch self {
            case .editor: "editor"
            case .link: "link"
            case .sidebar: "sidebar"
            case .tile: "tile"
            case .pane(let link, _): "pane-\(link)"
            }
        }
    }

    let task: SpacesTabModel.TaskRow
    let model: SpacesTabModel
    let open: (ConsoleTerminal) -> Void
    /// Why a change was not applied. `SpacesDestinationView` holds and shows it, because a delete hides the task,
    /// and this view with it, before its reply arrives.
    @Binding var notice: String?

    @Environment(HerdrAppSharedStore.self) private var store: HerdrAppSharedStore?
    @Environment(\.dismiss) private var dismiss
    @State private var showsDone = false
    @State private var sheet: Sheet?
    @State private var confirmsDelete = false
    /// The markdown the Edit sheet opened on, or the task's current text after a conflict on Save.
    @State private var opened = ""

    var body: some View {
        List {
            if !task.links.isEmpty {
                Section {
                    ForEach(task.links) { link in
                        SpacesLinkRow(link: link, selection: nil, open: open)
                            .contextMenu { linkMenu(link) }
                    }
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
                    ForEach(shown, id: \.offset) { index, subtask in
                        Button {
                            change { HerdrAppTaskEdit.tick(task.id, subtask: index, done: !subtask.done, in: $0) }
                        } label: {
                            Label {
                                Text(verbatim: subtask.text)
                                    .strikethrough(subtask.done)
                                    .foregroundStyle(subtask.done ? .secondary : .primary)
                            } icon: {
                                Image(systemName: subtask.done ? "checkmark.square" : "square")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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
        .toolbar {
            if store != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") {
                        opened = shownMarkdown ?? ""
                        sheet = .editor
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    moreMenu
                }
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .editor:
                editor
            case .tile:
                tileEditor
            case .link:
                SpacesSpacePicker(model: model) { space in
                    change { HerdrAppTaskEdit.link(task.id, to: space.link, in: $0) }
                }
            case .sidebar:
                SpacesSpacePicker(model: model) { space in
                    change({ HerdrAppTaskEdit.link(task.id, to: space.link, in: $0) }) {
                        change { HerdrAppTaskEdit.move(task.id, to: .sidebar, in: $0) }
                    }
                }
            case .pane(let link, let space):
                SpacesPanePicker(space: space) { pane in
                    guard task.hasLink(at: link, to: space.id) else {
                        notice = HerdrAppSharedStore.SubmitOutcome.conflict.notApplied
                        return
                    }
                    change { HerdrAppTaskEdit.setPane(task.id, link: link, to: space.link(to: pane), in: $0) }
                }
            }
        }
        .confirmationDialog(
            Text("Delete \u{201C}\(task.title)\u{201D}?", comment: "Confirmation before deleting a task of the Herdr desktop app. %@ is the task's title."),
            isPresented: $confirmsDelete, titleVisibility: .visible
        ) {
            Button("Delete Task", role: .destructive) {
                change({ HerdrAppTaskEdit.delete(task.id, in: $0) }) { dismiss() }
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            if task.isDone {
                Button("Reopen", systemImage: "arrow.uturn.backward") {
                    change { HerdrAppTaskEdit.setDone(task.id, false, in: $0) }
                }
            } else {
                Button("Mark as Done", systemImage: "checkmark.circle") {
                    change { HerdrAppTaskEdit.setDone(task.id, true, in: $0) }
                }
                switch task.section {
                case .sidebar:
                    Button("Move to Backlog", systemImage: "tray") {
                        change { HerdrAppTaskEdit.move(task.id, to: .backlog, in: $0) }
                    }
                case .backlog:
                    Button("Move to Sidebar", systemImage: "sidebar.left") {
                        if task.links.isEmpty {
                            sheet = .sidebar
                        } else {
                            change { HerdrAppTaskEdit.move(task.id, to: .sidebar, in: $0) }
                        }
                    }
                }
            }
            Button("Edit Tile…", systemImage: "paintpalette") { sheet = .tile }
            Button("Add Link…", systemImage: "link") { sheet = .link }
            Divider()
            Button("Delete Task…", systemImage: "trash", role: .destructive) { confirmsDelete = true }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
    }

    @ViewBuilder
    private func linkMenu(_ link: SpacesTabModel.LinkRow) -> some View {
        if link.state == .open, let space = link.spaceID.flatMap(model.space) {
            Button("Choose Pane…", systemImage: "terminal") { sheet = .pane(link: link.id, space: space) }
        }
        if link.hasPane {
            Button("Clear Pane", systemImage: "xmark.circle") {
                change { HerdrAppTaskEdit.setPane(task.id, link: link.id, to: nil, in: $0) }
            }
        }
        Button("Remove Link", systemImage: "minus.circle", role: .destructive) {
            change { HerdrAppTaskEdit.unlink(task.id, link: link.id, in: $0) }
        }
        .disabled(task.links.count == 1 && task.section == .sidebar)
    }

    /// The task's markdown as the store shows it now.
    private var shownMarkdown: String? {
        store?.shared?.tasks.first(where: { $0.id == task.id }).map { HerdrAppTaskMarkdown.text(of: [$0]) }
    }

    @ViewBuilder
    private var editor: some View {
        if let store, shownMarkdown != nil {
            let space = task.links.first.flatMap { $0.state == .open ? $0.spaceID : nil }.flatMap(model.space)?.link
            SpacesTaskEditorSheet(title: String(localized: "Edit Task"), text: opened) { markdown in
                // A refresh may have read a desktop edit of the task since the sheet opened, and the
                // desktop accepts any change on the revision read last. Save reports that edit as a
                // conflict without sending; after a conflict the current text is the one opened on,
                // so the next Save overwrites on purpose.
                if let shown = shownMarkdown, shown != opened {
                    opened = shown
                    return .conflict
                }
                let outcome = await store.change(HerdrAppTaskEdit.key) {
                    HerdrAppTaskEdit.upsert([task.id], markdown: markdown, space: space, section: task.section, in: $0)
                }
                if outcome == .conflict, let shown = shownMarkdown { opened = shown }
                return outcome
            }
        }
    }

    @ViewBuilder
    private var tileEditor: some View {
        if let store, let shown = store.shared?.tasks.first(where: { $0.id == task.id }) {
            let firstSpace = task.links.first.flatMap { $0.state == .open ? $0.tile : nil }
            SpacesTileEditorSheet(
                name: task.title, icon: shown.icon,
                automatic: HerdrAppTile.task(shown, firstSpace: firstSpace, withOwnIcon: false)
            ) { icon in
                await store.change(HerdrAppTaskEdit.key) { HerdrAppTaskEdit.setIcon(task.id, to: icon, in: $0) }
            }
        }
    }

    /// Submits the change `build` makes; `then` runs once it was applied or queued.
    private func change(
        _ build: @escaping (JSONValue) -> HerdrAppBridge.Operation?,
        then: (() -> Void)? = nil
    ) {
        guard let store else { return }
        Task {
            notice = await store.change(HerdrAppTaskEdit.key, build).notApplied
            if notice == nil { then?() }
        }
    }
}

extension SpacesTabModel.TaskRow {
    /// Whether its link at `index` points at the open space `space`. A sheet knows its link by its place, which a
    /// refresh that read the desktop removing a link before it gives to the next space's link.
    func hasLink(at index: Int, to space: String) -> Bool {
        links.indices.contains(index) && links[index].spaceID == space
    }
}

/// What a Spaces destination shows: a space, a task, or All Tasks.
struct SpacesDestinationView: View {
    let destination: SpacesDestination
    let model: SpacesTabModel
    let open: (ConsoleTerminal) -> Void
    let showAgents: (HerdrAppSpaceList.Row) -> Void

    /// Why a task page's change was not applied. This view stays while a delete hides the task, so the notice of a
    /// delete the desktop app did not apply still shows when the task comes back.
    @State private var notice: String?

    var body: some View {
        switch destination {
        case .space(let id):
            if let space = model.space(id) {
                SpaceDetailView(space: space, open: open, showAgents: showAgents)
            } else {
                SpacesEmptyDetail()
            }
        case .task(let id):
            Group {
                if let task = model.task(id) {
                    TaskDetailView(task: task, model: model, open: open, notice: $notice)
                } else {
                    SpacesEmptyDetail()
                }
            }
            .taskChangeNotice($notice)
        case .tasks:
            TaskListView(model: model, open: open)
        }
    }
}
