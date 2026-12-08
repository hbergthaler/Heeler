import Foundation
import Testing

@testable import Heeler

@Suite struct ConsoleAgentRowLinesTests {
    private static func row(
        kind: String = "pi", name: String? = nil, terminalTitle: String? = nil, title: String = "",
        workspace: String? = "Heeler", labels: [String: String]? = [:]
    ) -> ConsoleAgent {
        var row = ConsoleAgent(
            hostID: UUID(), hostName: "mac",
            agent: Agent(
                terminalID: "t1", kind: kind, title: title, status: .working, workspaceID: "w1",
                tabID: "w1:t1", paneID: "w1:p1", cwd: "/work", revision: 1, name: name,
                terminalTitle: terminalTitle),
            workspaceLabel: workspace, repositoryCheckout: nil, backend: .core)
        row.purrnessState = labels.map(PurrnessState.init(labels:))
        return row
    }

    private static func lines(_ row: ConsoleAgent) throws -> ConsoleAgentRowLines {
        try #require(ConsoleAgentRowLines(agent: row))
    }

    @Test func onlyAHerdrCoreAgentHasTheLines() {
        #expect(ConsoleAgentRowLines(agent: Self.row(labels: nil)) == nil)
    }

    @Test func lineOneIsThePanesName() throws {
        #expect(try Self.lines(Self.row(name: "reviewer", terminalTitle: "π - fix login - Heeler")).title == "reviewer")
        #expect(try Self.lines(Self.row(terminalTitle: "π - fix login - Heeler")).title == "fix login")
        #expect(try Self.lines(Self.row(terminalTitle: "⠋ π - fix login - Heeler")).title == "fix login")
        #expect(try Self.lines(Self.row(terminalTitle: "π - Heeler")).title == "Pi")
        #expect(try Self.lines(Self.row()).title == "Pi")
        #expect(try Self.lines(Self.row(kind: "claude", title: "Fix the build")).title == "Fix the build")
        for title in ["~/Developer/x", "/work/x", #"C:\work"#, "me@mac", "claude", "Claude", "w1:p1", ""] {
            #expect(try Self.lines(Self.row(kind: "claude", title: title)).title == "Claude", "\(title)")
        }
    }

    @Test func lineTwoSaysWhereTheAgentIs() throws {
        let plain = try Self.lines(Self.row())
        #expect(plain.machine == "mac")
        #expect(plain.space == "Heeler")
        #expect(ConsoleAgentRowLines(agent: Self.row(), isHomeHost: true)?.machine == "local")
        #expect(try Self.lines(Self.row(workspace: nil)).space == nil)
        #expect(ConsoleAgentRowLines(agent: Self.row(workspace: "feat-x"), worktreeOf: "Heeler")?.space
            == "Heeler - (feat-x)")
        #expect(ConsoleAgentRowLines(agent: Self.row(), handoffFrom: "purrness")?.space == "handoff - (purrness)")
    }

    @Test func lineTwoSaysWhatAPurrnessSessionDoes() throws {
        let workflow = "Review PR #42 ▶ validating"
        #expect(try Self.lines(Self.row(labels: ["purrness.workflow": workflow])).state == workflow)
        #expect(try Self.lines(Self.row(labels: [
            "purrness.workflow": workflow, "purrness.blocked": "Approve the plan?",
        ])).state == "Approve the plan?")
        #expect(try Self.lines(Self.row(labels: ["purrness.away": "away:spark"])).state == "⇄ spark")
        for state in ["moving", "waiting", "error"] {
            #expect(try Self.lines(Self.row(labels: ["purrness.away": "\(state):spark"])).state
                == "⇄ spark · \(state)")
        }
        #expect(try Self.lines(Self.row(labels: [
            "purrness.away": "waiting:spark", "purrness.blocked": "Pick one",
        ])).state == "Pick one")
        #expect(try Self.lines(Self.row(labels: ["purrness.workflow": workflow, "purrness.workers": "3"])).workers
            == "3 workers")
        let one = try Self.lines(Self.row(labels: ["purrness.workers": "1"]))
        #expect(one.workers == "1 worker")
        #expect(one.state == nil)
        let none = try Self.lines(Self.row())
        #expect(none.state == nil)
        #expect(none.workers == nil)
    }

    @Test func anotherProgramIgnoresPurrnessLabels() throws {
        let lines = try Self.lines(Self.row(
            kind: "codex", labels: ["purrness.workflow": "Review", "purrness.workers": "2"]))
        #expect(lines.state == nil)
        #expect(lines.workers == nil)
    }

    @Test func aCoreRowsCardShowsTheTwoLines() {
        let labels = ["purrness.workflow": "Review PR #42 ▶ validating", "purrness.workers": "3"]
        let pi = Self.row(terminalTitle: "π - fix login - Heeler", labels: labels)
        let card = AgentCardPresentation(agent: pi, layout: .consoleDefault)
        #expect(card.headline == "fix login")
        #expect(card.additionalRows == ["mac · Heeler · Review PR #42 ▶ validating · 3 workers"])
        #expect(!card.trailing.joined().contains(.host))
        #expect(card.trailing[1] == [.changes])

        let inCard = AgentCardPresentation(agent: pi, layout: .consoleDefault, hiding: [.workspace])
        #expect(inCard.additionalRows == ["mac · Review PR #42 ▶ validating · 3 workers"])

        let quiet = AgentCardPresentation(
            agent: Self.row(terminalTitle: "π - fix login - Heeler"), layout: .consoleDefault,
            hiding: [.workspace, .host])
        #expect(quiet.rows.count == 1)
        #expect(quiet.emptiedSlots == [1])

        let layoutRows = AgentCardPresentation(
            agent: Self.row(terminalTitle: "π - fix login - Heeler", labels: nil), layout: .consoleDefault)
        #expect(layoutRows.headline == "π - fix login - Heeler")
        #expect(layoutRows.trailing[0] == [.host])
    }
}
