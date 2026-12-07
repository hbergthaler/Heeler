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

/// purrness and operator labels on herdr-core Agents, through `ConsoleStore`
/// over the scripted core transport.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HerdrCoreLabelStateProjectionTests {
    private let host = Host(address: "box.example", username: "dev", serverKind: .herdrCore)

    private static func record(_ address: String) -> JSONValue {
        .object([
            "address": .string(address), "cwd": .string("/work/app"), "state": .string("live"),
            "argv": .array([.string("/bin/zsh")]), "cols": .number(80), "rows": .number(24),
            "pid": .number(7), "labels": .object([:]),
        ])
    }

    private static func agentRecord(
        _ address: String, labels: [String: String] = [:], parent: String? = nil
    ) -> JSONValue {
        var fields: [String: JSONValue] = [
            "address": .string(address), "cwd": .string("/work/app"), "state": .string("live"),
            "argv": .array([.string("/bin/zsh")]), "cols": .number(80), "rows": .number(24),
            "pid": .number(7), "labels": .object(labels.mapValues(JSONValue.string)),
            "foreground": .object([
                "pid": .number(40), "name": .string("claude"), "argv": .array([.string("claude")]),
                "cwd": .string("/work/app"),
            ]),
            "status": .object(["state": .string("working"), "app": .string("claude-code")]),
        ]
        if let parent { fields["parent"] = .string(parent) }
        return .object(fields)
    }

    private static func subscribeResult(_ terminals: [JSONValue]) -> JSONValue {
        .object(["seq": .number(1), "terminals": .array(terminals), "channel": .number(1)])
    }

    private static func labelsEvent(
        sequence: Int, _ terminal: String, _ labels: [String: String]
    ) -> Data {
        (try? JSONEncoder().encode(JSONValue.object([
            "jsonrpc": .string("2.0"), "method": .string("event"),
            "params": .object([
                "seq": .number(Double(sequence)), "type": .string("labels"),
                "terminal": .string(terminal),
                "data": .object(["labels": .object(labels.mapValues(JSONValue.string))]),
            ]),
        ]))) ?? Data()
    }

    private func started(_ transport: ScriptedCoreTransport) async throws -> ConsoleStore {
        let store = ConsoleStore(
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { throw TransportError.sshUnreachable(detail: "not a Herdr TUI Host") },
                    keepalive: nil)
            },
            makeCoreSession: { _ in
                HerdrCoreHostSession(connect: { transport }, keepalive: nil)
            },
            coreHostMemory: HerdrCoreHostMemory())
        store.setHosts([host])
        await store.resume()
        try await waitUntil("the first snapshot") { !store.hostsAwaitingSnapshot.contains(host.id) }
        return store
    }

    private func waitUntil(
        _ what: String, _ condition: @MainActor () async -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        if await condition() { return }
        Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    private func agent(_ store: ConsoleStore, _ address: String) -> ConsoleAgent? {
        store.agents.first { $0.agent.paneID == address }
    }

    @Test func aLabelAddedChangedAndRemovedReachesTheAgent() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([Self.agentRecord("t1")])
        ])
        let store = try await started(transport)
        defer { store.setHosts([]) }

        try await waitUntil("the agent") { agent(store, "t1") != nil }
        #expect(agent(store, "t1")?.purrness != nil)
        #expect(agent(store, "t1")?.operatorState != nil)
        #expect(agent(store, "t1")?.purrness?.workflow == nil)
        #expect(agent(store, "t1")?.operatorState?.level == nil)

        let labels = [
            "purrness.workflow": "execute-tasks", "purrness.plan": "ready", "operator.level": "exec",
        ]
        await transport.deliver(Self.labelsEvent(sequence: 2, "t1", labels))
        try await waitUntil("the added labels") {
            agent(store, "t1")?.purrness?.workflow == "execute-tasks"
        }
        #expect(agent(store, "t1")?.purrness?.planReady == true)
        #expect(agent(store, "t1")?.operatorState?.level == .exec)

        var changed = labels
        changed["purrness.workflow"] = "review-pr"
        await transport.deliver(Self.labelsEvent(sequence: 3, "t1", changed))
        try await waitUntil("the changed workflow") {
            agent(store, "t1")?.purrness?.workflow == "review-pr"
        }

        await transport.deliver(Self.labelsEvent(sequence: 4, "t1", [:]))
        try await waitUntil("the removed labels") {
            agent(store, "t1")?.purrness != nil && agent(store, "t1")?.purrness?.workflow == nil
        }
        #expect(agent(store, "t1")?.purrness?.planReady == false)
        #expect(agent(store, "t1")?.operatorState?.level == nil)
    }

    @Test func aParentIsResolvedToALiveAgentOnTheHost() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            Self.subscribeResult([
                Self.agentRecord("t1"),
                Self.agentRecord("t2", parent: "t1"),
                Self.record("t3"),
                Self.agentRecord("t4", parent: "t3"),
                Self.agentRecord("t5", parent: "t9"),
            ])
        ])
        let store = try await started(transport)
        defer { store.setHosts([]) }

        try await waitUntil("the agents") { store.agents.count == 4 }
        #expect(agent(store, "t2")?.parentAgentID == ConsoleAgent.ID(hostID: host.id, paneID: "t1"))
        #expect(agent(store, "t2")?.operatorState?.parent == "t1")
        #expect(agent(store, "t4")?.parentAgentID == nil)
        #expect(agent(store, "t4")?.operatorState?.parent == "t3")
        #expect(agent(store, "t5")?.parentAgentID == nil)
        #expect(agent(store, "t5")?.operatorState?.parent == "t9")
        #expect(agent(store, "t1")?.parentAgentID == nil)
        #expect(agent(store, "t1")?.operatorState?.parent == nil)
    }
}
