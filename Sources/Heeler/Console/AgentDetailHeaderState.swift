import Foundation

/// A herdr-core Agent's purrness and operator state, as the Herdr desktop's `sheet-pane-plain` mod heads its pane.
struct AgentDetailHeaderState: Equatable, Sendable {
    enum Tone: Sendable { case accent, blue, yellow, green }

    struct Pill: Equatable, Sendable {
        let text: String
        let tone: Tone
    }

    struct Parent: Equatable, Sendable {
        let id: ConsoleAgent.ID
        let name: String
    }

    let parent: Parent?
    let workflow: String?
    let workers: String?
    let context: String?
    let mode: Pill?
    let operatorLevel: Pill?
    let isPlanReady: Bool
    let waitsFor: String?

    init?(agent row: ConsoleAgent, parent parentRow: ConsoleAgent? = nil) {
        guard let purrness = row.purrnessState else { return nil }
        if let parentRow, let id = row.parentAgentID, parentRow.id == id,
            let name = ConsoleAgentRowLines(agent: parentRow)?.title
        {
            parent = Parent(id: id, name: name)
        } else {
            parent = nil
        }
        guard row.agent.kind == "pi" else {
            workflow = nil
            workers = nil
            context = nil
            mode = nil
            operatorLevel = nil
            isPlanReady = false
            waitsFor = nil
            return
        }
        workflow = Self.text(purrness.workflow)
        workers = purrness.workers.map { String(localized: "\($0) workers") }
        context = purrness.contextPercent.map { String(localized: "ctx \($0)%") }
        mode = switch purrness.mode {
        case .scope: Pill(text: "scope", tone: .yellow)
        case .supervised: Pill(text: "supervised", tone: .blue)
        case .autocommit: Pill(text: "autocommit", tone: .green)
        case .standard, nil: nil
        }
        operatorLevel = switch row.operatorState?.level {
        case .supervised: Pill(text: "op:supervised", tone: .accent)
        case .autopilot: Pill(text: "op:autopilot", tone: .green)
        case nil: nil
        }
        let isBlocked = row.agent.status == .blocked
        isPlanReady = isBlocked && purrness.planReady
        waitsFor = isBlocked && !isPlanReady ? Self.text(purrness.blocked) : nil
    }

    var hasLine: Bool {
        parent != nil || workflow != nil || workers != nil || context != nil || mode != nil
            || operatorLevel != nil
    }

    private static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}
