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

    var isEmpty: Bool { stack.isEmpty }

    mutating func push(_ tick: Tick) {
        stack = Array((stack + [tick]).suffix(Self.limit))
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
        guard let id else {
            tickNotice = .noTask
            return
        }
        var title: String?
        var found: (tick: HerdrAppTaskTicks.Tick, following: String?)?
        let outcome = await change(HerdrAppTaskEdit.key) { value in
            guard let task = HerdrAppShared(values: [HerdrAppTaskEdit.key: value]).tasks.first(where: { $0.id == id })
            else { return nil }
            title = task.title
            found = HerdrAppTaskTicks.next(in: task)
            return found.flatMap { HerdrAppTaskEdit.tick(id, subtask: $0.tick.index, done: true, in: value) }
        }
        guard let found else {
            tickNotice = title.map { .noOpenSubtask(task: $0) } ?? .noTask
            return
        }
        switch outcome {
        case .applied, .queued:
            ticks.push(found.tick)
            tickNotice = .ticked(found.tick.text, next: found.following)
        case .conflict, .failed:
            tickNotice = .notApplied(outcome)
        }
    }

    func untickLast() async {
        guard let tick = ticks.popUnchanged(in: shared?.tasks ?? []) else {
            tickNotice = .nothingToUndo
            return
        }
        let outcome = await change(HerdrAppTaskEdit.key) {
            HerdrAppTaskEdit.tick(tick.task, subtask: tick.index, done: false, in: $0)
        }
        switch outcome {
        case .applied, .queued:
            tickNotice = .reopened(tick.text)
        case .conflict, .failed:
            ticks.push(tick)
            tickNotice = .notApplied(outcome)
        }
    }
}
