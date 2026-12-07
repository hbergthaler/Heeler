import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@Suite struct HerdrCoreLabelStatesTests {
    private struct Vector: Decodable {
        let cases: [Case]
    }

    private struct Case: Decodable {
        let name: String
        let source: String
        let record: HerdrCoreTerminalRecord
        let expected: Expected
    }

    private struct Expected: Decodable {
        let purrness: Purrness
        let `operator`: Operator
    }

    private struct Purrness: Decodable {
        let mode: String?
        let workflow: String?
        let blocked: String?
        let workers: Int?
        let contextPercent: Int?
        let planReady: Bool?
        let away: Away?
        let handoff: String?
        let handoffOrigin: String?
    }

    private struct Away: Decodable {
        let state: String
        let machine: String
    }

    private struct Operator: Decodable {
        let level: String?
        let task: String?
        let parent: String?
    }

    private static func vector() throws -> Vector {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("purrness-labels-v1.json")
        return try JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
    }

    @Test func everyCaseParsesAsExpected() throws {
        for testCase in try Self.vector().cases {
            let comment = Comment(rawValue: testCase.name)
            let purrness = PurrnessState(labels: testCase.record.labels)
            let expected = testCase.expected.purrness
            #expect(purrness.mode?.rawValue == expected.mode, comment)
            #expect(purrness.workflow == expected.workflow, comment)
            #expect(purrness.blocked == expected.blocked, comment)
            #expect(purrness.workers == expected.workers, comment)
            #expect(purrness.contextPercent == expected.contextPercent, comment)
            #expect(purrness.planReady == (expected.planReady ?? false), comment)
            #expect(purrness.away?.state.rawValue == expected.away?.state, comment)
            #expect(purrness.away?.machine == expected.away?.machine, comment)
            #expect(purrness.handoff == expected.handoff, comment)
            #expect(purrness.handoffOrigin == expected.handoffOrigin, comment)

            let operatorState = OperatorState(labels: testCase.record.labels, parent: testCase.record.parent)
            let expectedOperator = testCase.expected.operator
            #expect(operatorState.level?.rawValue == expectedOperator.level, comment)
            #expect(operatorState.task == expectedOperator.task, comment)
            #expect(operatorState.parent == expectedOperator.parent, comment)
        }
    }

    @Test func vectorCoversEveryLabel() throws {
        let cases = try Self.vector().cases
        #expect(Set(cases.map(\.name)).count == cases.count)
        #expect(cases.allSatisfy { !$0.source.isEmpty })
        let used = Set(cases.flatMap(\.record.labels.keys))
        let read: Set = [
            "purrness.mode", "purrness.workflow", "purrness.blocked", "purrness.workers",
            "purrness.context", "purrness.plan", "purrness.away", "purrness.handoff",
            "purrness.handoff.origin", "operator.level", "operator.task",
        ]
        #expect(read.isSubset(of: used))
    }
}
