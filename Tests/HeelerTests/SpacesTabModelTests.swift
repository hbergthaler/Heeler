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
        order: Int, agent: String? = nil, terminalID: String? = nil
    ) -> ConsoleTerminal {
        let workspaceID = HerdrCoreOrganization.spaceWorkspaceID(space)
        return ConsoleTerminal(
            hostID: host, hostName: "mac", hostUsername: nil,
            pane: PaneInfo(
                agentStatus: .idle, focused: false, paneID: paneID, revision: 1,
                tabID: "\(workspaceID):t\(tabPosition)", terminalID: terminalID ?? "terminal-\(paneID)",
                workspaceID: workspaceID, agent: agent, cwd: "/work", terminalTitleStripped: "zsh"),
            workspaceLabel: "app", tabLabel: tabLabel ?? String(tabPosition),
            workspaceOrder: 0, tabPosition: tabPosition, snapshotOrder: order, snapshotAgentKind: agent)
    }

    private static func agent(
        host: Host.ID = home, paneID: String, space: String = "sp2a", status: AgentStatus = .working
    ) -> ConsoleAgent {
        let workspaceID = HerdrCoreOrganization.spaceWorkspaceID(space)
        return ConsoleAgent(
            hostID: host, hostName: "mac",
            agent: Agent(
                terminalID: "terminal-\(paneID)", kind: "pi", title: "", status: status,
                workspaceID: workspaceID, tabID: "\(workspaceID):t1", paneID: paneID, cwd: "/work", revision: 1),
            workspaceLabel: "app", repositoryCheckout: nil, backend: .core)
    }

    private static func model(
        _ workspaces: [Host.ID: [ConsoleWorkspace]], agents: [ConsoleAgent] = [], terminals: [ConsoleTerminal] = [],
        namedSpaces: [Host.ID: Set<String>] = [:], spaceFolders: [Host.ID: [String: String]] = [:],
        shared: HerdrAppShared, readyHosts: Set<Host.ID> = [home, dgx]
    ) -> SpacesTabModel {
        SpacesTabModel(
            workspaces: workspaces, agents: agents, terminals: terminals, namedSpaces: namedSpaces,
            spaceFolders: spaceFolders, shared: shared, machines: machines, readyHosts: readyHosts)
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

    @Test func aSpacesNeighbourIsTheOneListedAboveItInItsGroup() throws {
        let model = Self.model(
            [
                Self.home: [
                    Self.space("sp2a", "app", order: 0), Self.space("sp2b", "web", order: 1),
                    Self.space("sp2c", "api", order: 2),
                ]
            ],
            shared: try Self.shared(#"{"space.pins":{"order":["sp2c"]}}"#))
        #expect(model.neighbour(above: "sp2b") == "sp2a")
        #expect(model.neighbour(above: "sp2a") == nil)
        #expect(model.neighbour(above: "sp2c") == nil)
    }

    @Test func aSpacesNeighbourSkipsTheWorktreesNestedAboveIt() throws {
        // The document lists app, web, api, then app's worktrees feat and fix, which the tab nests under app. `after`
        // places a space in the document's order, where web follows app, not fix.
        let workspaces = [
            Self.home: [
                Self.space("sp2a", "app", order: 0), Self.space("sp2b", "web", order: 1),
                Self.space("sp2c", "api", order: 2), Self.space("wt1", "feat", order: 3),
                Self.space("wt2", "fix", order: 4),
            ]
        ]
        var values = try HerdrAppShared.values(in: Data(#"{"space.worktrees":{"wt1":"app","wt2":"app"}}"#.utf8))
        let model = Self.model(workspaces, shared: HerdrAppShared(values: values))
        let shown = ["sp2a", "wt1", "wt2", "sp2b", "sp2c"]
        #expect(model.groups.first?.spaces.map(\.id) == shown)
        #expect(model.neighbour(above: "sp2b") == "sp2a")
        // A worktree still takes the row right above it, so it goes back among its checkout's worktrees in order.
        #expect(model.neighbour(above: "wt2") == "wt1")

        // Pinned and unpinned while the desktop does not answer, web goes back below app, not below api.
        let pinned = try #require(HerdrAppSpaceEdit.pin("sp2b", after: model.neighbour(above: "sp2b"), in: .null))
        let unpinned = try #require(HerdrAppSpaceEdit.unpin("sp2b", in: pinned.value))
        values[HerdrAppSpaceEdit.pinsKey] = unpinned.value
        #expect(Self.model(workspaces, shared: HerdrAppShared(values: values)).groups.first?.spaces.map(\.id) == shown)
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
        // The pane ids sort against the intended order, so ordering by pane id alone fails.
        let terminals = [
            Self.terminal(paneID: "a1", tabPosition: 2, tabLabel: "logs", order: 0),
            Self.terminal(paneID: "c1", tabPosition: 1, order: 1, agent: "pi"),
            Self.terminal(paneID: "z9", tabPosition: 1, order: 0),
            Self.terminal(host: Self.dgx, paneID: "x1", tabPosition: 1, order: 0),
            Self.terminal(paneID: "y1", space: "sp2b", tabPosition: 1, order: 0),
        ]
        let agent = Self.agent(paneID: "c1")
        let model = Self.model(
            [Self.home: [Self.space("sp2a", "app", order: 0), Self.space("sp2b", "web", order: 1)]],
            agents: [agent], terminals: terminals, shared: try Self.shared())
        let tabs = try #require(model.space("sp2a")?.tabs)
        #expect(tabs.map(\.title) == ["Tab 1", "Tab \u{201C}logs\u{201D}"])
        #expect(tabs.map { $0.panes.map(\.terminal.paneID) } == [["z9", "c1"], ["a1"]])
        #expect(tabs.first?.panes.map(\.agent) == [nil, agent])
    }

    private static let fixtureSpaces: [Host.ID: [ConsoleWorkspace]] = [
        home: [space("sp2a", "app", order: 0), space("sp2b", "web", order: 1)],
        dgx: [space("sp9c", "api", order: 0)],
    ]

    private static func task(_ id: String, links: String, extra: String = "") -> String {
        #"{"id":"\#(id)","title":"Task \#(id)"\#(extra),"links":[\#(links)]}"#
    }

    private static func tasks(_ tasks: String...) throws -> HerdrAppShared {
        try shared(#"{"tasks.v1":{"tasks":["# + tasks.joined(separator: ",") + "]}}")
    }

    @Test func tasksFallIntoSidebarBacklogAndDone() throws {
        let model = Self.model(Self.fixtureSpaces, shared: try Self.fixture())
        #expect(model.sidebar.map(\.id) == ["t1", "t3", "t4"])
        #expect(model.backlog.isEmpty)
        #expect(model.done.map(\.id) == ["t2"])
        #expect(model.tasks.map(\.id) == ["t1", "t3"])
        #expect(model.hasTasks)
        #expect(model.task("t2")?.isDone == true)
        #expect(model.task("gone") == nil)

        let ordered = Self.model(
            Self.fixtureSpaces,
            shared: try Self.tasks(
                Self.task("a", links: "", extra: #","done":true,"doneAt":1000"#),
                Self.task("b", links: "", extra: #","done":true,"doneAt":2000,"section":"backlog""#),
                Self.task("c", links: "", extra: #","section":"backlog""#)))
        #expect(ordered.done.map(\.id) == ["b", "a"])
        #expect(ordered.backlog.map(\.id) == ["c"])
        #expect(ordered.sidebar.isEmpty)
    }

    @Test func allTasksShowsWithNoTaskOnceTheSharedStateIsRead() throws {
        // No task and no space: All Tasks still leads to New Task for the Backlog, and No Spaces must not cover it.
        let empty = Self.model([:], shared: try Self.shared())
        #expect(!empty.hasTasks)
        #expect(empty.showsTasks(sharedIsRead: true))
        #expect(!empty.isEmpty(sharedIsRead: true))
        // Before the first read a new task has nothing to be added to, so No Spaces stays.
        #expect(!empty.showsTasks(sharedIsRead: false))
        #expect(empty.isEmpty(sharedIsRead: false))

        let spaces = Self.model(Self.fixtureSpaces, shared: try Self.shared())
        #expect(spaces.showsTasks(sharedIsRead: true))
        #expect(!spaces.showsTasks(sharedIsRead: false))
        #expect(!spaces.isEmpty(sharedIsRead: false))

        let tasks = Self.model([:], shared: try Self.tasks(Self.task("a", links: "", extra: #","section":"backlog""#)))
        #expect(tasks.showsTasks(sharedIsRead: true))
        #expect(!tasks.isEmpty(sharedIsRead: true))
    }

    @Test func progressCountsDoneSubtasks() throws {
        let fixture = Self.model(Self.fixtureSpaces, shared: try Self.fixture())
        #expect(fixture.task("t2")?.progress == "1/2")
        #expect(fixture.task("t1")?.progress == nil)

        let subtasks = [true, false, true, false, false].map { #"{"text":"s","done":\#($0)}"# }
        let model = Self.model(
            Self.fixtureSpaces,
            shared: try Self.tasks(
                Self.task("a", links: "", extra: #","subtasks":["# + subtasks.joined(separator: ",") + "]")))
        #expect(model.task("a")?.progress == "2/5")
    }

    @Test func aLinkIsOpenClosedOrUnavailable() throws {
        let shared = try Self.tasks(
            Self.task(
                "a",
                links: [
                    #"{"link":{"space":"sp2a","folder":"/src/app","name":"app"}}"#,
                    #"{"link":{"space":"sp7z","folder":"/src/zed","name":"zed"}}"#,
                    #"{"link":{"space":"spark/sp8y","machine":"spark","folder":"/src/yak","name":"yak"}}"#,
                    #"{"link":{"space":"nowhere/sp1x","machine":"nowhere","folder":"/src/x","name":"x"}}"#,
                ].joined(separator: ",")))
        let ready = Self.model(Self.fixtureSpaces, shared: shared)
        let links = try #require(ready.task("a")?.links)
        #expect(links.map(\.state) == [.open, .closed, .closed, .unavailable])
        #expect(links.map(\.spaceID) == ["sp2a", nil, nil, nil])
        #expect(links[1].status == nil)
        #expect(links[1].tile == HerdrAppTile(text: "Z", fill: .dim))

        let dgxDown = Self.model(Self.fixtureSpaces, shared: shared, readyHosts: [Self.home])
        #expect(dgxDown.task("a")?.links.map(\.state) == [.open, .closed, .unavailable, .unavailable])
    }

    @Test func aLinkFindsItsSpaceByMachineAndFolder() throws {
        let shared = try Self.tasks(
            Self.task("a", links: #"{"link":{"space":"sp0old","folder":"/src/app","name":"old"}}"#),
            Self.task("b", links: #"{"link":{"space":"sp0old","machine":"spark","folder":"/src/app","name":"old"}}"#),
            Self.task("c", links: #"{"link":{"space":"sp1mod","folder":"/src/app","name":"mod"}}"#),
            Self.task(
                "d", links: #"{"link":{"space":"spark/sp1mod","machine":"spark","folder":"/src/api","name":"mod"}}"#))
        // Each document still has sp1mod, which holds no Terminal, so the tab does not show it.
        let model = Self.model(
            Self.fixtureSpaces,
            spaceFolders: [
                Self.home: [
                    HerdrCoreOrganization.spaceWorkspaceID("sp2b"): "/src/app",
                    HerdrCoreOrganization.spaceWorkspaceID("sp1mod"): "/src/app",
                ],
                Self.dgx: [
                    HerdrCoreOrganization.spaceWorkspaceID("sp9c"): "/src/api",
                    HerdrCoreOrganization.spaceWorkspaceID("sp1mod"): "/src/api",
                ],
            ],
            shared: shared)
        let local = try #require(model.task("a"))
        #expect(local.links.first?.state == .open)
        #expect(local.links.first?.spaceID == "sp2b")
        #expect(local.links.first?.text == "web")
        #expect(local.links.first?.tile == model.space("sp2b")?.tile)
        #expect(local.tile.fill == model.space("sp2b")?.tile.fill)
        #expect(model.task("b")?.links.first?.state == .closed)

        let kept = try #require(model.task("c")?.links.first)
        #expect(kept.state == .closed)
        #expect(kept.spaceID == nil)
        #expect(kept.text == "mod")
        #expect(model.task("d")?.links.first?.state == .closed)
        #expect(model.task("d")?.links.first?.spaceID == nil)
    }

    @Test func onlyTheFirstLinksSpaceColoursTheTask() throws {
        let shared = try Self.tasks(
            Self.task(
                "a",
                links: #"{"link":{"space":"sp7z","folder":"/src/zed"}},{"link":{"space":"sp2a","folder":"/src/app"}}"#))
        let model = Self.model(Self.fixtureSpaces, shared: shared)
        #expect(model.task("a")?.links.map(\.state) == [.closed, .open])
        #expect(model.task("a")?.tile == HerdrAppTile(text: "T", fill: .dim))
    }

    @Test func aLinkWithAPaneCarriesItAndItsStatus() throws {
        let shared = try Self.tasks(
            Self.task(
                "a",
                links: [
                    #"{"link":{"space":"sp2a"},"pane":{"terminal":"t-shell","label":"sh"}}"#,
                    #"{"link":{"space":"sp2a"},"pane":{"terminal":"t-pi","label":"pi"}}"#,
                    #"{"link":{"space":"spark/sp9c","machine":"spark"},"pane":{"terminal":"spark/t-x","label":"x"}}"#,
                    #"{"link":{"space":"sp2a"},"pane":{"terminal":"t-gone","label":"old"}}"#,
                    #"{"link":{"space":"sp2a"}}"#,
                ].joined(separator: ",")))
        let terminals = [
            Self.terminal(paneID: "s1", tabPosition: 1, order: 0, terminalID: "t-shell"),
            Self.terminal(paneID: "p1", tabPosition: 1, order: 1, agent: "pi", terminalID: "t-pi"),
            Self.terminal(paneID: "w1", tabPosition: 1, order: 2, agent: "pi"),
            Self.terminal(host: Self.dgx, paneID: "x1", space: "sp9c", tabPosition: 1, order: 0, terminalID: "t-x"),
            // t-gone moved to sp2b, so its link, which names sp2a, has no pane.
            Self.terminal(paneID: "g1", space: "sp2b", tabPosition: 1, order: 0, terminalID: "t-gone"),
        ]
        let agents = [Self.agent(paneID: "p1", status: .idle), Self.agent(paneID: "w1", status: .working)]
        let model = Self.model(Self.fixtureSpaces, agents: agents, terminals: terminals, shared: shared)
        #expect(model.space("sp2b")?.tabs.flatMap(\.panes).map(\.terminal.terminalID) == ["t-gone"])
        let links = try #require(model.task("a")?.links)
        #expect(links.map { $0.pane?.paneID } == ["s1", "p1", "x1", nil, nil])
        #expect(links.map(\.spaceID) == ["sp2a", "sp2a", "spark/sp9c", "sp2a", "sp2a"])
        #expect(links.map(\.status) == [nil, .idle, nil, .working, .working])
        #expect(links[3].text.hasSuffix("(gone)"))
    }

    @Test func aLinkReadsAsItsNameMachineAndPane() throws {
        let terminals = [Self.terminal(paneID: "a1", tabPosition: 1, order: 0, terminalID: "t1aa")]
        let model = Self.model(Self.fixtureSpaces, terminals: terminals, shared: try Self.fixture())
        #expect(model.task("t1")?.links.map(\.text) == ["app · local · tab 1 · pi", "api · spark"])

        let shared = try Self.tasks(
            Self.task(
                "a",
                links: [
                    #"{"link":{"space":"sp2a"}}"#,
                    #"{"link":{"space":"sp7z","folder":"/src/zed","name":"zebra"}}"#,
                    #"{"link":{"space":"sp7y","folder":"/src/yak/"}}"#,
                ].joined(separator: ",")))
        #expect(
            Self.model(Self.fixtureSpaces, shared: shared).task("a")?.links.map(\.text) == ["app", "zebra", "yak"])
    }

    @Test func rowsCarryWhatTaskChangesNeed() throws {
        let shared = try Self.tasks(
            Self.task("a", links: #"{"link":{"space":"sp2a"},"pane":{"terminal":"t-gone","label":"old"}},{"link":{"space":"sp2a"}}"#),
            Self.task("b", links: "", extra: #","section":"backlog""#))
        let terminals = [
            Self.terminal(host: Self.dgx, paneID: "x1", space: "sp9c", tabPosition: 2, order: 0, terminalID: "t-x")
        ]
        let model = Self.model(
            Self.fixtureSpaces, terminals: terminals,
            namedSpaces: [Self.dgx: [HerdrCoreOrganization.spaceWorkspaceID("sp9c")]],
            spaceFolders: [Self.dgx: [HerdrCoreOrganization.spaceWorkspaceID("sp9c"): "/src/api"]], shared: shared)
        #expect(model.task("a")?.section == .sidebar)
        #expect(model.task("b")?.section == .backlog)
        #expect(model.task("a")?.links.map(\.hasPane) == [true, false])

        let space = try #require(model.space("spark/sp9c"))
        #expect(space.link == .init(id: "spark/sp9c", machine: "spark", folder: "/src/api", name: "api", named: true))
        #expect(model.space("sp2a")?.link.named == false)
        let pane = try #require(space.tabs.first?.panes.first)
        #expect(space.link(to: pane) == .init(pane: nil, terminal: "spark/t-x", label: "tab 2 · zsh"))
    }

    @Test func aNamelessPanesLinkLabelIsAPlainLiteral() throws {
        // The desktop keeps the label for every device, so its fallback is a plain literal, never the phone's
        // translation (ADR 0041). The scheme tests in English; with the host's `-AppleLanguages (ja)` a translated
        // fallback reads ターミナル and fails this.
        let workspaceID = HerdrCoreOrganization.spaceWorkspaceID("sp2a")
        let nameless = ConsoleTerminal(
            hostID: Self.home, hostName: "mac", hostUsername: nil,
            pane: PaneInfo(
                agentStatus: .idle, focused: false, paneID: "n1", revision: 1, tabID: "\(workspaceID):t1",
                terminalID: "t-n", workspaceID: workspaceID),
            workspaceLabel: "app", tabLabel: nil, workspaceOrder: 0, tabPosition: 1, snapshotOrder: 0,
            snapshotAgentKind: nil)
        let model = Self.model(Self.fixtureSpaces, terminals: [nameless], shared: try Self.shared())
        let space = try #require(model.space("sp2a"))
        let pane = try #require(space.tabs.first?.panes.first)
        #expect(space.link(to: pane) == .init(pane: nil, terminal: "t-n", label: "tab 1 · Terminal"))
    }

    @Test func theShownTaskIsThePanesElseTheSpacesFirstSidebarTask() throws {
        let pane = #"{"link":{"space":"sp2a"},"pane":{"terminal":"t-pi","label":"pi"}}"#
        let shared = try Self.tasks(
            Self.task("backlog", links: pane, extra: #","section":"backlog""#),
            Self.task("done", links: pane, extra: #","done":true"#),
            Self.task("space", links: #"{"link":{"space":"sp2a"}}"#),
            Self.task("pane", links: pane),
            Self.task("folder", links: #"{"link":{"space":"sp0old","folder":"/src/app","name":"old"}}"#))
        let terminals = [Self.terminal(paneID: "p1", tabPosition: 1, order: 0, agent: "pi", terminalID: "t-pi")]
        let model = Self.model(
            Self.fixtureSpaces, terminals: terminals,
            spaceFolders: [Self.home: [HerdrCoreOrganization.spaceWorkspaceID("sp2b"): "/src/app"]], shared: shared)

        #expect(model.shownTask(in: "sp2a", pane: .init(hostID: Self.home, paneID: "p1"))?.id == "pane")
        #expect(model.shownTask(in: "sp2a")?.id == "space")
        #expect(model.shownTask(in: "sp2a", pane: .init(hostID: Self.home, paneID: "other"))?.id == "space")
        #expect(model.shownTask(in: "sp2b")?.id == "folder")
        #expect(model.shownTask(in: "spark/sp9c") == nil)
    }
}
