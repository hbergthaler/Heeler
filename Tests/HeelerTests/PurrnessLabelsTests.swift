import Foundation
import Testing

@testable import Heeler

/// Purrness and operator labels from `ChatFixtures/purrness-labels-v1.json`.
@Suite struct PurrnessLabelsTests {
    private struct VectorFile: Decodable {
        let maxLabel: Int
        let cases: [Case]
    }

    private struct Case: Decodable {
        let name: String
        let labels: [String: String]
        let parent: String?
        let expected: Expected
    }

    private struct Expected: Decodable {
        let purrness: ExpectedPurrness
        let `operator`: ExpectedOperator
    }

    private struct ExpectedAway: Decodable {
        let state: String
        let machine: String
    }

    private struct ExpectedPurrness: Decodable {
        let mode: String?
        let workflow: String?
        let blocked: String?
        let workers: Int?
        let context: Int?
        let planReady: Bool?
        let away: ExpectedAway?
        let handoff: String?
        let handoffOrigin: String?
    }

    private struct ExpectedOperator: Decodable {
        let level: String?
        let task: String?
        let parent: String?
    }

    private static func vectors() throws -> VectorFile {
        try JSONDecoder().decode(VectorFile.self, from: ChatFixture.data("purrness-labels-v1.json"))
    }

    private static func purrness(_ expected: ExpectedPurrness) throws -> PurrnessState {
        var state = PurrnessState(labels: [:])
        state.mode = try expected.mode.map { try #require(PurrnessState.Mode(rawValue: $0)) }
        state.workflow = expected.workflow
        state.blocked = expected.blocked
        state.workers = expected.workers
        state.contextPercent = expected.context
        state.planReady = expected.planReady ?? false
        state.away = try expected.away.map {
            PurrnessState.Away(
                state: try #require(PurrnessState.Away.State(rawValue: $0.state)), machine: $0.machine)
        }
        state.handoff = expected.handoff
        state.handoffOrigin = expected.handoffOrigin
        return state
    }

    private static func operatorState(_ expected: ExpectedOperator) throws -> OperatorState {
        var state = OperatorState(labels: [:], parent: nil)
        state.level = try expected.level.map { try #require(OperatorState.Level(rawValue: $0)) }
        state.task = expected.task
        state.parent = expected.parent
        return state
    }

    @Test func everyCaseGivesTheStateItSays() throws {
        for vector in try Self.vectors().cases {
            #expect(
                PurrnessState(labels: vector.labels) == (try Self.purrness(vector.expected.purrness)),
                "\(vector.name)")
            #expect(
                OperatorState(labels: vector.labels, parent: vector.parent)
                    == (try Self.operatorState(vector.expected.operator)),
                "\(vector.name)")
        }
    }

    @Test func theVectorCoversEveryLabel() throws {
        let file = try Self.vectors()
        let names = file.cases.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(file.maxLabel == 80)
        let keys = Set(file.cases.flatMap(\.labels.keys))
        let expected: Set<String> = [
            "purrness.mode", "purrness.workflow", "purrness.blocked", "purrness.workers",
            "purrness.context", "purrness.plan", "purrness.away", "purrness.handoff",
            "purrness.handoff.origin", "operator.level", "operator.task",
        ]
        #expect(expected.isSubset(of: keys))
    }
}
