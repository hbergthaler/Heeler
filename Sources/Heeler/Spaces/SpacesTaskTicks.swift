import SwiftUI

extension HerdrAppTaskTicks.Notice {
    var title: String {
        switch self {
        case .ticked(let text, _), .reopened(let text):
            text
        case .noTask:
            String(localized: "No task here", comment: "Toast after Tick Next Subtask where no task is linked to the space or pane.")
        case .noOpenSubtask(let task):
            task
        case .nothingToUndo:
            String(localized: "Nothing to undo", comment: "Toast after Undo Last Tick when no ticked subtask is left to reopen.")
        case .notApplied(let outcome):
            outcome.notApplied ?? ""
        }
    }

    var detail: String? {
        switch self {
        case .ticked(_, let next?):
            String(localized: "Next: \(next)", comment: "Toast after a subtask was ticked. %@ is the next open subtask.")
        case .ticked(_, nil):
            String(localized: "All subtasks done", comment: "Toast after the last open subtask of a task was ticked.")
        case .reopened:
            String(localized: "Open again", comment: "Toast after Undo Last Tick reopened the subtask it names.")
        case .noOpenSubtask:
            String(localized: "No open subtask", comment: "Toast after Tick Next Subtask on a task whose subtasks are all done.")
        case .noTask, .nothingToUndo, .notApplied:
            nil
        }
    }

    /// Only a tick offers Undo, as on the desktop: Undo after a reopen would reopen an older tick, which Undo Last
    /// Tick in the menus still does.
    var offersUndo: Bool {
        switch self {
        case .ticked: true
        default: false
        }
    }
}

/// What the last tick or undo did, over the Console, with Undo after a tick.
struct HerdrAppTickToast: View {
    @Environment(HerdrAppSharedStore.self) private var store: HerdrAppSharedStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        Group {
            if let store, let notice = store.tickNotice {
                // The notice's id, not its value, so a notice equal to the one shown is read out and timed again.
                let id = store.ticks.noticeID
                card(notice, store: store)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task(id: id) {
                        dragOffset = 0
                        let spoken = [notice.title, notice.detail].compactMap { $0 }.joinedAsPhrases()
                        AccessibilityNotification.Announcement(spoken).post()
                        do {
                            try await Task.sleep(for: .seconds(5))
                        } catch {
                            return
                        }
                        if store.ticks.noticeID == id { store.tickNotice = nil }
                    }
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: store?.tickNotice)
    }

    private func card(_ notice: HerdrAppTaskTicks.Notice, store: HerdrAppSharedStore) -> some View {
        HStack(spacing: 10) {
            switch notice {
            case .ticked: Image(systemName: "checkmark.square").foregroundStyle(.secondary)
            case .reopened: Image(systemName: "square").foregroundStyle(.secondary)
            default: EmptyView()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: notice.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(notice.detail == nil ? 3 : 1)
                if let detail = notice.detail {
                    Text(verbatim: detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if notice.offersUndo {
                Button("Undo") { Task { await store.untickLast() } }
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .frame(maxWidth: 520)
        .padding(.horizontal)
        .offset(y: min(0, dragOffset))
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { dragOffset = min(0, $0.translation.height) }
                .onEnded { value in
                    if value.translation.height < -24 || value.predictedEndTranslation.height < -48 {
                        store.tickNotice = nil
                    } else {
                        withAnimation(reduceMotion ? nil : .snappy) { dragOffset = 0 }
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Dismiss") { store.tickNotice = nil }
    }
}

extension AgentDetailHeaderAction {
    /// Tick Next Subtask, and Undo Last Tick while a tick is kept, for an Agent in a space the desktop lists. None
    /// for a screen whose core the Host has left, where the Agent's address may name another core's pane (ADR 0031).
    @MainActor
    static func taskTicks(
        for agent: ConsoleAgent, console: ConsoleStore, store: HerdrAppSharedStore?,
        keepingTo corePin: TerminalCorePin
    ) -> [AgentDetailHeaderAction] {
        guard let store, !console.hasLeftCore(corePin, on: agent.hostID),
            store.shared?.tasks.contains(where: { !$0.done }) == true,
            let space = HerdrCoreOrganization.desktopSpace(ofWorkspace: agent.agent.workspaceID),
            store.machines.desktopID(space, on: agent.hostID) != nil
        else { return [] }
        var actions = [
            AgentDetailHeaderAction(id: "tick-next", title: "Tick Next Subtask", systemImage: "checkmark.square") {
                Task {
                    // The desktop may have linked a task or added subtasks since the last read, which a pending change
                    // it refuses would hide: the refresh replays that first, though a silent bridge mod doubles the wait.
                    await store.refresh()
                    // The core may have gone while the menu was open or the read ran.
                    guard !console.hasLeftCore(corePin, on: agent.hostID) else { return }
                    let model = SpacesTabModel(console: console, shared: store)
                    let task = store.machines.desktopID(space, on: agent.hostID).flatMap {
                        model.shownTask(
                            in: $0, pane: ConsoleTerminal.ID(hostID: agent.hostID, paneID: agent.agent.paneID))
                    }
                    await store.tickNext(of: task?.id)
                }
            }
        ]
        if !store.ticks.isEmpty {
            actions.append(
                AgentDetailHeaderAction(id: "untick-last", title: "Undo Last Tick", systemImage: "arrow.uturn.backward") {
                    Task { await store.untickLast() }
                })
        }
        return actions
    }
}
