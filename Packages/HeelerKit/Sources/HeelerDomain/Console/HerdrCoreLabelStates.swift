import Foundation

/// What purrness writes on its Terminal: purrness `pi/lib/herdr-state.ts` and `pi/extensions/handoff/index.ts`; cases in `purrness-labels-v1.json`.
package struct PurrnessState: Equatable, Sendable {
    package enum Mode: String, Sendable { case scope, standard, autocommit }

    package struct Away: Equatable, Sendable {
        package enum State: String, Sendable { case moving, away, waiting, error }
        package let state: State
        package let machine: String
    }

    package let mode: Mode?
    package let workflow: String?
    package let blocked: String?
    package let workers: Int?
    package let contextPercent: Int?
    package let planReady: Bool
    package let away: Away?
    package let handoff: String?
    package let handoffOrigin: String?

    package init(labels: [String: String]) {
        mode = label("purrness.mode", in: labels).flatMap(Mode.init(rawValue:))
        workflow = label("purrness.workflow", in: labels)
        blocked = label("purrness.blocked", in: labels)
        workers = label("purrness.workers", in: labels).flatMap(digits).flatMap { $0 > 0 ? $0 : nil }
        contextPercent = label("purrness.context", in: labels).flatMap { value in
            value.hasSuffix("%") ? digits(String(value.dropLast())) : nil
        }
        planReady = label("purrness.plan", in: labels) == "ready"
        away = label("purrness.away", in: labels).flatMap { value in
            guard let colon = value.firstIndex(of: ":"),
                  let state = Away.State(rawValue: String(value[..<colon])) else { return nil }
            let machine = String(value[value.index(after: colon)...])
            return machine.isEmpty ? nil : Away(state: state, machine: machine)
        }
        handoff = label("purrness.handoff", in: labels)
        handoffOrigin = label("purrness.handoff.origin", in: labels)
    }
}

/// What the operator writes on a Terminal: `lib/labels.ts` of dotfiles' `pi/agent/local-packages/operator`; cases in `purrness-labels-v1.json`.
package struct OperatorState: Equatable, Sendable {
    package enum Level: String, Sendable {
        case exec
        case autoExec = "auto-exec"
    }

    package let level: Level?
    package let task: String?
    package let parent: String?

    package init(labels: [String: String], parent: String?) {
        level = label("operator.level", in: labels).flatMap(Level.init(rawValue:))
        task = label("operator.task", in: labels)
        self.parent = parent
    }
}

/// Writers count code points (`[...line].length`) against their 80-character limit.
private func label(_ key: String, in labels: [String: String]) -> String? {
    guard let value = labels[key], !value.isEmpty, value.unicodeScalars.count <= 80 else { return nil }
    return value
}

private func digits(_ text: String) -> Int? {
    guard !text.isEmpty, text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
    return Int(text)
}
