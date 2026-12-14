import Foundation

/// The ticks the desktop's `tickNext()` makes and its `untickLast()` takes back, newest last.
struct HerdrAppTaskTicks: Equatable, Sendable {
    struct Tick: Equatable, Sendable {
        let task: String
        let index: Int
        let text: String
    }

    enum Notice: Equatable, Sendable {
        case ticked(String, next: String?)
        case reopened(String)
        case noTask
        case noOpenSubtask(task: String)
        case nothingToUndo
        case notApplied(HerdrAppSharedStore.SubmitOutcome)
    }

    static let limit = 20

    private(set) var stack: [Tick] = []
    /// New with every notice the store sets, also one equal to the notice shown, so the toast reads each one out
    /// and closes 5 s after it, not after the first.
    private(set) var noticeID = UUID()

    var isEmpty: Bool { stack.isEmpty }

    mutating func push(_ tick: Tick) {
        stack = Array((stack + [tick]).suffix(Self.limit))
    }

    mutating func renewNoticeID() {
        noticeID = UUID()
    }

    /// The newest tick whose subtask is still there with its text and done; the newer ones go.
    mutating func popUnchanged(in tasks: [HerdrAppShared.Task]) -> Tick? {
        while let tick = stack.popLast() {
            guard let subtasks = tasks.first(where: { $0.id == tick.task })?.subtasks,
                subtasks.indices.contains(tick.index)
            else { continue }
            let subtask = subtasks[tick.index]
            if subtask.text == tick.text, subtask.done { return tick }
        }
        return nil
    }

    /// The first open subtask and the text of the open one after it.
    static func next(in task: HerdrAppShared.Task) -> (tick: Tick, following: String?)? {
        guard let index = task.subtasks.firstIndex(where: { !$0.done }) else { return nil }
        let following = task.subtasks[(index + 1)...].first { !$0.done }?.text
        return (Tick(task: task.id, index: index, text: task.subtasks[index].text), following)
    }
}

extension HerdrAppSharedStore {
    func tickNext(of id: String?) async {
        guard let id, let shown = shared?.tasks.first(where: { $0.id == id }) else {
            show(.noTask)
            return
        }
        guard HerdrAppTaskTicks.next(in: shown) != nil else {
            show(.noOpenSubtask(task: shown.title))
            return
        }
        // The change's turn looks the task up again, once the tick before it was read back, so a quick second tap
        // ticks the open subtask after the first tap's rather than that one again.
        var task: HerdrAppShared.Task?
        let outcome = await change(HerdrAppTaskEdit.key) { value in
            task = self.shared?.tasks.first { $0.id == id }
            return task.flatMap(HerdrAppTaskTicks.next(in:)).flatMap {
                HerdrAppTaskEdit.tick(id, subtask: $0.tick.index, done: true, in: value)
            }
        }
        guard let task else {
            show(.noTask)
            return
        }
        guard let found = HerdrAppTaskTicks.next(in: task) else {
            show(.noOpenSubtask(task: task.title))
            return
        }
        switch outcome {
        case .applied, .queued:
            ticks.push(found.tick)
            show(.ticked(found.tick.text, next: found.following))
        case .conflict, .failed:
            show(.notApplied(outcome))
        }
    }

    func untickLast() async {
        guard let tick = ticks.popUnchanged(in: shared?.tasks ?? []) else {
            show(.nothingToUndo)
            return
        }
        let outcome = await change(HerdrAppTaskEdit.key) {
            HerdrAppTaskEdit.tick(tick.task, subtask: tick.index, done: false, in: $0)
        }
        switch outcome {
        case .applied, .queued:
            show(.reopened(tick.text))
        case .conflict, .failed:
            ticks.push(tick)
            show(.notApplied(outcome))
        }
    }

    /// Shows `notice` as a new one for the toast, also when it equals the notice shown.
    private func show(_ notice: HerdrAppTaskTicks.Notice) {
        ticks.renewNoticeID()
        tickNotice = notice
    }
}
