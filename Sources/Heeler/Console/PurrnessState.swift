import Foundation

private let maxLabelScalars = 80

/// A label's value, `nil` when missing, empty (purrness clears a label that way), or over the limit.
private func labelValue(_ labels: [String: String], _ key: String) -> String? {
    guard let value = labels[key], !value.isEmpty, value.unicodeScalars.count <= maxLabelScalars
    else { return nil }
    return value
}

private func digitsInt(_ text: some StringProtocol) -> Int? {
    guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return Int(text)
}

/// What purrness writes on a herdr-core Terminal's labels (purrness `pi/lib/herdr-state.ts`).
struct PurrnessState: Equatable, Sendable {
    enum Mode: String, Sendable { case scope, supervised, standard, autocommit }

    struct Away: Equatable, Sendable {
        enum State: String, Sendable { case moving, away, waiting, error }
        let state: State
        let machine: String
    }

    var mode: Mode?
    var workflow: String?
    var blocked: String?
    var workers: Int?
    var contextPercent: Int?
    var planReady: Bool
    var away: Away?
    var handoff: String?
    var handoffOrigin: String?

    init(labels: [String: String]) {
        mode = labelValue(labels, "purrness.mode").flatMap(Mode.init(rawValue:))
        workflow = labelValue(labels, "purrness.workflow")
        blocked = labelValue(labels, "purrness.blocked")
        workers = labelValue(labels, "purrness.workers").flatMap(digitsInt).flatMap { $0 == 0 ? nil : $0 }
        contextPercent = labelValue(labels, "purrness.context").flatMap { value in
            value.hasSuffix("%") ? digitsInt(value.dropLast()) : nil
        }
        planReady = labelValue(labels, "purrness.plan") == "ready"
        away = labelValue(labels, "purrness.away").flatMap { value in
            guard let colon = value.firstIndex(of: ":"),
                let state = Away.State(rawValue: String(value[..<colon]))
            else { return nil }
            let machine = String(value[value.index(after: colon)...])
            return machine.isEmpty ? nil : Away(state: state, machine: machine)
        }
        handoff = labelValue(labels, "purrness.handoff")
        handoffOrigin = labelValue(labels, "purrness.handoff.origin")
    }
}

/// What the operator package writes on a herdr-core Terminal (operator `lib/labels.ts`).
struct OperatorState: Equatable, Sendable {
    enum Level: String, Sendable { case supervised, autopilot }

    var level: Level?
    var task: String?
    var parent: String?

    init(labels: [String: String], parent: String?) {
        // `exec` and `auto-exec`: the former names, on sessions started before the operator's rename.
        level = switch labelValue(labels, "operator.level") {
        case "supervised", "exec": .supervised
        case "autopilot", "auto-exec": .autopilot
        default: nil
        }
        task = labelValue(labels, "operator.task")
        self.parent = parent?.isEmpty == false ? parent : nil
    }
}
