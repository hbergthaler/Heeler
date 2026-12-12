import Foundation
import Testing

@testable import Heeler

/// The Spaces tab's sections, tiles, and each space's tabs and panes.
@Suite struct SpacesTabModelTests {
    private static let home = UUID()
    private static let dgx = UUID()

    private static let machines = HerdrAppMachines(
        home: home, machines: [.init(name: "spark", coreID: "core-x")],
        hosts: [.init(id: dgx, name: "DGX", coreID: "core-x")], overrides: [:])

    private static func space(_ id: String, _ label: String, order: Int) -> ConsoleWorkspace {
        ConsoleWorkspace(id: HerdrCoreOrganization.spaceWorkspaceID(id), label: label, order: order)
    }

    private static func shared(_ json: String = "{}") throws -> HerdrAppShared {
        HerdrAppShared(values: try HerdrAppShared.values(in: Data(json.utf8)))
    }

    private static func fixture() throws -> HerdrAppShared {
        HerdrAppShared(values: try HerdrAppShared.values(in: ChatFixture.data("herdr-app-shared-v1.json")))
    }

    private static func terminal(
        host: Host.ID = home, paneID: String, space: String = "sp2a", tabPosition: Int, tabLabel: String? = nil,
        order: Int, agent: String? = nil
    ) -> ConsoleTerminal {
        let workspaceID = HerdrCoreOrganization.spaceWorkspaceID(space)
        return ConsoleTerminal(
            hostID: host, hostName: "mac", hostUsername: nil,
            pane: PaneInfo(
                agentStatus: .idle, focused: false, paneID: paneID, revision: 1,
                tabID: "\(workspaceID):t\(tabPosition)", terminalID: "terminal-\(paneID)",
                workspaceID: workspaceID, agent: agent, cwd: "/work", terminalTitleStripped: "zsh"),
            workspaceLabel: "app", tabLabel: tabLabel ?? String(tabPosition),
            workspaceOrder: 0, tabPosition: tabPosition, snapshotOrder: order, snapshotAgentKind: agent)
    }

    private static func agent(paneID: String, space: String = "sp2a") -> ConsoleAgent {
        let workspaceID = HerdrCoreOrganization.spaceWorkspaceID(space)
        return ConsoleAgent(
            hostID: home, hostName: "mac",
            agent: Agent(
                terminalID: "terminal-\(paneID)", kind: "pi", title: "", status: .working,
                workspaceID: workspaceID, tabID: "\(workspaceID):t1", paneID: paneID, cwd: "/work", revision: 1),
            workspaceLabel: "app", repositoryCheckout: nil, backend: .core)
    }

    private static func model(
        _ workspaces: [Host.ID: [ConsoleWorkspace]], agents: [ConsoleAgent] = [], terminals: [ConsoleTerminal] = [],
        namedSpaces: [Host.ID: Set<String>] = [:], shared: HerdrAppShared
    ) -> SpacesTabModel {
        SpacesTabModel(
            workspaces: workspaces, agents: agents, terminals: terminals, namedSpaces: namedSpaces,
            shared: shared, machines: machines)
    }

    @Test func theFixtureGivesTasksPinsAndGroups() throws {
        let model = Self.model(
            [
                Self.home: [Self.space("sp2a", "app", order: 0), Self.space("sp2b", "web", order: 1)],
                Self.dgx: [Self.space("sp9c", "api", order: 0)],
            ],
            namedSpaces: [Self.home: [HerdrCoreOrganization.spaceWorkspaceID("sp2a")]], shared: try Self.fixture())

        #expect(model.tasks.map(\.id) == ["t1", "t3"])
        #expect(model.tasks.map(\.tile) == [
            HerdrAppTile(text: "S", fill: .color("#1e66f5")), HerdrAppTile(text: "L", fill: .color("#8b7cf6")),
        ])
        #expect(model.pinned.map(\.id) == ["sp2a", "spark/sp9c"])
        #expect(model.pinned.map(\.tile) == [
            HerdrAppTile(text: "A", fill: .color("#1e66f5")), HerdrAppTile(text: "🚀", fill: .color("#ff8800")),
        ])
        #expect(model.pinned.map(\.row.origin) == ["local", "spark"])
        #expect(model.groups.map(\.title) == ["local"])
        #expect(model.groups.first?.spaces.map(\.id) == ["sp2b"])
        #expect(model.space("spark/sp9c") == model.pinned.last)
        #expect(model.space("gone") == nil)
    }

    @Test func aHomeAloneHasOneUntitledGroup() throws {
        let model = Self.model([Self.home: [Self.space("sp2a", "app", order: 0)]], shared: try Self.shared())
        #expect(model.groups.map(\.title) == [nil])
        #expect(model.groups.first?.spaces.map(\.id) == ["sp2a"])
    }

    @Test func aTaskWhoseSpaceIsNotOpenIsDim() throws {
        let shared = try Self.shared(
            #"{"tasks.v1":{"tasks":[{"id":"t1","title":"Gone","done":false,"links":[{"link":{"space":"sp7z"}}]}]}}"#)
        let model = Self.model([Self.home: [Self.space("sp2a", "app", order: 0)]], shared: shared)
        #expect(model.tasks.map(\.tile) == [HerdrAppTile(text: "G", fill: .dim)])
    }

    @Test func aNamedSpaceTakesItsLauncherEntrysColour() throws {
        let workspaces = [Self.home: [Self.space("sp5n", "notes", order: 0)]]
        let named = Self.model(
            workspaces, namedSpaces: [Self.home: [HerdrCoreOrganization.spaceWorkspaceID("sp5n")]],
            shared: try Self.fixture())
        let unnamed = Self.model(workspaces, shared: try Self.fixture())
        #expect(named.space("sp5n")?.tile.fill == .color("#40a02b"))
        #expect(unnamed.space("sp5n")?.tile.fill == .color("#22a99a"))
    }

    @Test func aSpaceListsItsTabsAndPanesInOrder() throws {
        let terminals = [
            Self.terminal(paneID: "b1", tabPosition: 2, tabLabel: "logs", order: 0),
            Self.terminal(paneID: "a2", tabPosition: 1, order: 1, agent: "pi"),
            Self.terminal(paneID: "a1", tabPosition: 1, order: 0),
            Self.terminal(host: Self.dgx, paneID: "x1", tabPosition: 1, order: 0),
            Self.terminal(paneID: "y1", space: "sp2b", tabPosition: 1, order: 0),
        ]
        let agent = Self.agent(paneID: "a2")
        let model = Self.model(
            [Self.home: [Self.space("sp2a", "app", order: 0), Self.space("sp2b", "web", order: 1)]],
            agents: [agent], terminals: terminals, shared: try Self.shared())
        let tabs = try #require(model.space("sp2a")?.tabs)
        #expect(tabs.map(\.title) == ["Tab 1", "Tab \u{201C}logs\u{201D}"])
        #expect(tabs.map { $0.panes.map(\.terminal.paneID) } == [["a1", "a2"], ["b1"]])
        #expect(tabs.first?.panes.map(\.agent) == [nil, agent])
    }
}
