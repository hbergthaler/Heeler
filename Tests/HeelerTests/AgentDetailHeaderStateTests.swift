import Foundation
import Testing

@testable import Heeler

@Suite struct AgentDetailHeaderStateTests {
    private static let hostID = UUID()

    private static func row(
        paneID: String = "w1:p1", kind: String = "pi", status: AgentStatus = .working, name: String? = nil,
        terminalTitle: String? = nil, labels: [String: String]? = [:], parent: String? = nil
    ) -> ConsoleAgent {
        var row = ConsoleAgent(
            hostID: hostID, hostName: "mac",
            agent: Agent(
                terminalID: "t1", kind: kind, title: "", status: status, workspaceID: "w1",
                tabID: "w1:t1", paneID: paneID, cwd: "/work", revision: 1, name: name,
                terminalTitle: terminalTitle),
            workspaceLabel: "Heeler", repositoryCheckout: nil, backend: .core)
        if let labels {
            row.purrnessState = PurrnessState(labels: labels)
            row.operatorState = OperatorState(labels: labels, parent: parent)
        }
        row.parentAgentID = parent.map { ConsoleAgent.ID(hostID: hostID, paneID: $0) }
        return row
    }

    private static func state(
        _ row: ConsoleAgent, parent: ConsoleAgent? = nil
    ) throws -> AgentDetailHeaderState {
        try #require(AgentDetailHeaderState(agent: row, parent: parent))
    }

    @Test func onlyAHerdrCoreAgentHasTheState() throws {
        #expect(AgentDetailHeaderState(agent: Self.row(labels: nil)) == nil)
        let state = try Self.state(Self.row())
        #expect(state.parent == nil)
        #expect(state.workflow == nil)
        #expect(state.workers == nil)
        #expect(state.context == nil)
        #expect(state.mode == nil)
        #expect(state.operatorLevel == nil)
        #expect(!state.isPlanReady)
        #expect(state.waitsFor == nil)
        #expect(!state.hasLine)
    }

    @Test func theLineShowsEachPurrnessLabel() throws {
        let workflow = try Self.state(Self.row(labels: ["purrness.workflow": "Review PR #42 ▶ validating"]))
        #expect(workflow.workflow == "Review PR #42 ▶ validating")
        #expect(workflow.hasLine)
        let workers = try Self.state(Self.row(labels: ["purrness.workers": "3"]))
        #expect(workers.workers == "3 workers")
        #expect(workers.hasLine)
        #expect(try Self.state(Self.row(labels: ["purrness.workers": "1"])).workers == "1 worker")
        let context = try Self.state(Self.row(labels: ["purrness.context": "62%"]))
        #expect(context.context == "ctx 62%")
        #expect(context.hasLine)
        #expect(try Self.state(Self.row(labels: ["purrness.context": "0%"])).context == "ctx 0%")
    }

    @Test func theModePillFollowsTheMode() throws {
        let expected: [String: AgentDetailHeaderState.Pill?] = [
            "scope": .init(text: "scope", tone: .yellow),
            "supervised": .init(text: "supervised", tone: .blue),
            "autocommit": .init(text: "autocommit", tone: .green),
            "standard": nil,
        ]
        for (mode, pill) in expected {
            let state = try Self.state(Self.row(labels: ["purrness.mode": mode]))
            #expect(state.mode == pill, "\(mode)")
            #expect(state.hasLine == (pill != nil), "\(mode)")
        }
        #expect(try Self.state(Self.row()).mode == nil)
    }

    @Test func theOperatorPillFollowsTheLevel() throws {
        let expected: [String: AgentDetailHeaderState.Pill?] = [
            "supervised": .init(text: "op:supervised", tone: .accent),
            "autopilot": .init(text: "op:autopilot", tone: .green),
            "exec": .init(text: "op:supervised", tone: .accent),
            "read": nil,
        ]
        for (level, pill) in expected {
            #expect(try Self.state(Self.row(labels: ["operator.level": level])).operatorLevel == pill, "\(level)")
        }
    }

    @Test func everyLabelTogether() throws {
        let parent = Self.row(paneID: "p1", terminalTitle: "π - fix login - Heeler")
        let child = Self.row(
            status: .blocked,
            labels: [
                "purrness.workflow": "Execute tasks ▶ #5", "purrness.workers": "2", "purrness.context": "41%",
                "purrness.mode": "autocommit", "purrness.blocked": "Pick one", "operator.level": "autopilot",
            ],
            parent: "p1")
        let expected = try Self.state(child, parent: parent)
        #expect(expected.parent == .init(id: parent.id, name: "fix login"))
        #expect(expected.workflow == "Execute tasks ▶ #5")
        #expect(expected.workers == "2 workers")
        #expect(expected.context == "ctx 41%")
        #expect(expected.mode == .init(text: "autocommit", tone: .green))
        #expect(expected.operatorLevel == .init(text: "op:autopilot", tone: .green))
        #expect(!expected.isPlanReady)
        #expect(expected.waitsFor == "Pick one")
        #expect(expected.hasLine)
    }

    @Test func theStatusLineReadsPlanReadyOrWhatItWaitsFor() throws {
        for status in [AgentStatus.blocked, .working, .idle, .done, .error] {
            for plan in [false, true] {
                for blocked in [false, true] {
                    var labels: [String: String] = [:]
                    if plan { labels["purrness.plan"] = "ready" }
                    if blocked { labels["purrness.blocked"] = "Plan approval" }
                    let state = try Self.state(Self.row(status: status, labels: labels))
                    let context = "\(status.rawValue) plan:\(plan) blocked:\(blocked)"
                    #expect(state.isPlanReady == (status == .blocked && plan), "\(context)")
                    #expect(
                        state.waitsFor == (status == .blocked && !plan && blocked ? "Plan approval" : nil),
                        "\(context)")
                    #expect(!state.hasLine, "\(context)")
                }
            }
        }
        let away = try Self.state(Self.row(status: .idle, labels: ["purrness.away": "waiting:spark"]))
        #expect(!away.isPlanReady)
        #expect(away.waitsFor == nil)
    }

    @Test func anotherProgramShowsOnlyItsParent() throws {
        let parent = Self.row(paneID: "p1", terminalTitle: "π - fix login - Heeler")
        let codex = Self.row(
            kind: "codex", status: .blocked,
            labels: [
                "purrness.workflow": "Review", "purrness.workers": "2", "purrness.context": "10%",
                "purrness.mode": "scope", "purrness.plan": "ready", "purrness.blocked": "Pick one",
                "operator.level": "supervised",
            ],
            parent: "p1")
        let state = try Self.state(codex, parent: parent)
        #expect(state.parent == .init(id: parent.id, name: "fix login"))
        #expect(state.workflow == nil)
        #expect(state.workers == nil)
        #expect(state.context == nil)
        #expect(state.mode == nil)
        #expect(state.operatorLevel == nil)
        #expect(!state.isPlanReady)
        #expect(state.waitsFor == nil)
        #expect(state.hasLine)
    }

    @Test func theParentIsNamedWhileItIsListed() throws {
        let parent = Self.row(paneID: "p1", terminalTitle: "π - fix login - Heeler")
        let child = Self.row(parent: "p1")
        let named = try Self.state(child, parent: parent)
        #expect(named.parent == .init(id: parent.id, name: "fix login"))
        #expect(named.hasLine)
        let typed = Self.row(paneID: "p1", name: "planner", terminalTitle: "π - fix login - Heeler")
        #expect(try Self.state(child, parent: typed).parent?.name == "planner")
        #expect(try Self.state(child).parent == nil)
        #expect(try Self.state(child, parent: Self.row(paneID: "p2")).parent == nil)
        #expect(try Self.state(Self.row(), parent: parent).parent == nil)
    }
}
