import Foundation

/// A herdr-core Agent's two row lines, as the Herdr desktop's `agents-plain` mod writes them.
struct ConsoleAgentRowLines: Equatable, Sendable {
    let title: String
    let machine: String?
    let space: String?
    let state: String?
    let workers: String?

    init?(
        agent row: ConsoleAgent, isHomeHost: Bool = false,
        worktreeOf mainSpace: String? = nil, handoffFrom originSpace: String? = nil
    ) {
        guard let purrness = row.purrnessState else { return nil }
        let agent = row.agent
        let isPi = agent.kind == "pi"
        title = Self.paneName(agent, isPi: isPi)
        let machine = isHomeHost ? String(localized: "local") : Self.text(row.hostName)
        self.machine = machine
        let label = Self.text(row.workspaceLabel)
        if let origin = Self.text(originSpace) {
            space = String(localized: "handoff - (\(origin))")
        } else if let main = Self.text(mainSpace), let label {
            space = "\(main) - (\(label))"
        } else {
            space = label
        }
        guard isPi else {
            state = nil
            workers = nil
            return
        }
        state = Self.text(purrness.blocked) ?? purrness.away.map(Self.handoffText) ?? Self.text(purrness.workflow)
        workers = purrness.workers.map { String(localized: "\($0) workers") }
    }

    private static func handoffText(_ away: PurrnessState.Away) -> String {
        let machine = away.machine
        return switch away.state {
        case .away: "⇄ \(machine)"
        case .moving: String(localized: "⇄ \(machine) · moving")
        case .waiting: String(localized: "⇄ \(machine) · waiting")
        case .error: String(localized: "⇄ \(machine) · error")
        }
    }

    private static func paneName(_ agent: Agent, isPi: Bool) -> String {
        let program = AgentNotificationIdentity.kindLabel(agent.kind)
        if let name = text(agent.name) { return name }
        if isPi {
            if let raw = text(agent.terminalTitle),
                let match = raw.wholeMatch(of: #/[^\p{L}\p{N}]*π - (.+) - [^/]+/#),
                let session = text(String(match.1))
            {
                return session
            }
            return program
        }
        if let title = text(agent.title), says(title, agent: agent, program: program) { return title }
        return program
    }

    private static func says(_ title: String, agent: Agent, program: String) -> Bool {
        let lowered = title.lowercased()
        return title != agent.paneID
            && lowered != program.lowercased() && lowered != agent.kind.lowercased()
            && !title.contains("@")
            && !title.hasPrefix("~") && !title.hasPrefix("/")
            && title.firstMatch(of: #/^[A-Za-z]:\\/#) == nil
    }

    private static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}
