import Foundation
import Testing

@testable import Heeler

/// The desktop sidebar's space order, nesting, origin lines and status.
@Suite struct HerdrAppSpaceListTests {
    private static let home = UUID()
    private static let dgx = UUID()
    private static let box = UUID()
    private static let stranger = UUID()

    private static let machines = HerdrAppMachines(
        home: home, machines: [.init(name: "spark", coreID: "core-x"), .init(name: "attic", coreID: "core-y")],
        hosts: [.init(id: dgx, name: "DGX", coreID: "core-x"), .init(id: box, name: "Box", coreID: "core-y")],
        overrides: [:])

    private static func space(_ id: String, _ label: String, order: Int) -> ConsoleWorkspace {
        ConsoleWorkspace(id: HerdrCoreOrganization.spaceWorkspaceID(id), label: label, order: order)
    }

    private static func shared(_ json: String = "{}") throws -> HerdrAppShared {
        HerdrAppShared(values: try HerdrAppShared.values(in: Data(json.utf8)))
    }

    private static func agent(
        host: Host.ID = home, space: String = "sp2a", status: AgentStatus, labels: [String: String]? = [:],
        checkout: RepositoryCheckout? = nil
    ) -> ConsoleAgent {
        let workspaceID = HerdrCoreOrganization.spaceWorkspaceID(space)
        var row = ConsoleAgent(
            hostID: host, hostName: "mac",
            agent: Agent(
                terminalID: "t1", kind: "pi", title: "", status: status, workspaceID: workspaceID,
                tabID: "\(workspaceID):t1", paneID: "\(workspaceID):p\(UUID())", cwd: "/work", revision: 1),
            workspaceLabel: "app", repositoryCheckout: checkout, backend: .core)
        row.purrnessState = labels.map(PurrnessState.init(labels:))
        return row
    }

    /// As on a core, a repository is known by its main checkout, in its worktrees too.
    private static func checkout(of main: String, at path: String? = nil) -> RepositoryCheckout {
        RepositoryCheckout(
            repoKey: main, repoName: HerdrCoreWorktrees.repositoryName(mainCheckout: main), repoRoot: main,
            checkoutPath: path ?? main, isLinkedWorktree: path != nil)
    }

    private static func list(
        _ workspaces: [Host.ID: [ConsoleWorkspace]], agents: [ConsoleAgent] = [], shared json: String = "{}",
        machines: HerdrAppMachines = HerdrAppSpaceListTests.machines
    ) throws -> HerdrAppSpaceList {
        HerdrAppSpaceList(workspaces: workspaces, agents: agents, shared: try shared(json), machines: machines)
    }

    private static func ids(_ group: HerdrAppSpaceList.Group?) -> [String] {
        group?.rows.map(\.id) ?? []
    }

    @Test func spacesComeInTheDocumentsOrderPerMachine() throws {
        let list = try Self.list([
            Self.home: [
                Self.space("sp2b", "api", order: 1), Self.space("sp2a", "web", order: 0),
                ConsoleWorkspace(id: HerdrCoreOrganization.workspaceID(directory: "/work"), label: "work", order: 2),
            ],
            Self.dgx: [Self.space("sp9c", "gpu", order: 0)],
            Self.box: [Self.space("sp7d", "nas", order: 0)],
            Self.stranger: [Self.space("sp1z", "lost", order: 0)],
        ])
        #expect(list.pinned.isEmpty)
        #expect(list.groups.map(\.machine) == [nil, "attic", "spark"])
        #expect(Self.ids(list.groups.first) == ["sp2a", "sp2b"])
        #expect(Self.ids(list.groups.last) == ["spark/sp9c"])
        #expect(list.groups.last?.rows.first?.name == "gpu")
        #expect(list.visualOrder == ["sp2a", "sp2b", "attic/sp7d", "spark/sp9c"])
    }

    @Test func pinnedSpacesComeFirstOnceInTheirOrder() throws {
        let list = try Self.list(
            [
                Self.home: [Self.space("sp2a", "web", order: 0), Self.space("sp2b", "api", order: 1)],
                Self.dgx: [Self.space("sp9c", "gpu", order: 0)],
            ],
            shared: #"{"space.pins":{"order":["spark/sp9c","sp2b","gone","sp2b"],"after":{}}}"#)
        #expect(list.pinned.map(\.id) == ["spark/sp9c", "sp2b"])
        #expect(list.groups.map(\.machine) == [nil])
        #expect(Self.ids(list.groups.first) == ["sp2a"])
        #expect(list.visualOrder == ["spark/sp9c", "sp2b", "sp2a"])
    }

    @Test func anUnpinnedSpaceGoesBackBelowItsOldNeighbour() throws {
        let spaces = [
            Self.home: [
                Self.space("spc", "c", order: 0), Self.space("spa", "a", order: 1), Self.space("spb", "b", order: 2),
                Self.space("spp", "p", order: 3),
            ]
        ]
        func ids(_ json: String) throws -> [String] {
            Self.ids(try Self.list(spaces, shared: json).groups.first)
        }
        #expect(try ids(#"{"space.pins":{"order":["spp"],"after":{"spc":"spb"}}}"#) == ["spa", "spb", "spc"])
        #expect(try ids(#"{"space.pins":{"order":["spp"],"after":{"spa":null}}}"#) == ["spa", "spc", "spb"])
        // A neighbour that is pinned or gone puts the space first.
        #expect(try ids(#"{"space.pins":{"order":["spp"],"after":{"spb":"spp"}}}"#) == ["spb", "spc", "spa"])
        #expect(try ids(#"{"space.pins":{"order":["spp"],"after":{"spb":"gone"}}}"#) == ["spb", "spc", "spa"])
        // A pinned space's own entry moves nothing.
        #expect(try ids(#"{"space.pins":{"order":["spp"],"after":{"spp":null}}}"#) == ["spc", "spa", "spb"])
    }

    @Test func spacesUnpinnedTogetherEndWhereTheDesktopPutsThem() throws {
        func ids(_ document: [String], after: String) throws -> [String] {
            let spaces = document.enumerated().map { order, id in Self.space(id, id, order: order) }
            let json = #"{"space.pins":{"order":[],"after":\#(after)}}"#
            return Self.ids(try Self.list([Self.home: spaces], shared: json).groups.first)
        }
        // b goes back below c after a went below b, so a follows it there: the desktop moves its spaces again until
        // they hold still.
        #expect(try ids(["spa", "spb", "spc"], after: #"{"spa":"spb","spb":"spc"}"#) == ["spc", "spb", "spa"])
        // The same chain, read from its other end, ends the same way.
        #expect(try ids(["spc", "spb", "spa"], after: #"{"spc":"spb","spb":"spa"}"#) == ["spa", "spb", "spc"])
    }

    @Test func aWorktreeStillNestsUnderItsCheckoutAfterTheMove() throws {
        let list = try Self.list(
            [
                Self.home: [
                    Self.space("sp2a", "dotfiles", order: 0), Self.space("sp2x", "x", order: 1),
                    Self.space("wt1", "feat", order: 2),
                ]
            ],
            shared: #"{"space.pins":{"order":[],"after":{"sp2a":"sp2x"}},"space.worktrees":{"wt1":"dotfiles"}}"#)
        #expect(Self.ids(list.groups.first) == ["sp2x", "sp2a", "wt1"])
        #expect(list.groups.first?.rows.map(\.isNested) == [false, false, true])
    }

    @Test func worktreesNestUnderTheirCheckout() throws {
        let list = try Self.list(
            [
                Self.home: [
                    Self.space("wt1", "feat", order: 0), Self.space("sp2a", "dotfiles", order: 1),
                    Self.space("wt2", "fix", order: 2), Self.space("sp2b", "dotfiles", order: 4),
                    Self.space("wt3", "orphan", order: 3), Self.space("sp2c", "app", order: 5),
                    Self.space("wt4", "ui", order: 6),
                ],
                Self.dgx: [Self.space("sp9c", "dotfiles", order: 0)],
            ],
            shared: #"{"space.worktrees":{"wt1":"dotfiles","wt2":"dotfiles","wt3":"closed","wt4":"app"}}"#)
        // Checkouts of two names have worktrees, so each worktree must nest under its own checkout only.
        // wt3's checkout is closed, so it nests nowhere and keeps its place before sp2b, not at the end.
        let rows = try #require(list.groups.first?.rows)
        #expect(rows.map(\.id) == ["sp2a", "wt1", "wt2", "wt3", "sp2b", "sp2c", "wt4"])
        #expect(rows.map(\.isNested) == [false, true, true, false, false, false, true])
        #expect(list.groups.last?.rows.map(\.isNested) == [false])
        #expect(rows.allSatisfy { $0.origin == nil })
    }

    @Test func aPinnedCheckoutNestsNothingAndAPinnedWorktreeIsNotNested() throws {
        // wt1 shares its checkout's name but is no checkout; counting it as one would hide both worktrees.
        let workspaces = [
            Self.home: [
                Self.space("sp2a", "dotfiles", order: 0), Self.space("wt1", "dotfiles", order: 1),
                Self.space("wt2", "fix", order: 2),
            ]
        ]
        let trees = #""space.worktrees":{"wt1":"dotfiles","wt2":"dotfiles"}"#
        let checkout = try Self.list(workspaces, shared: #"{"space.pins":{"order":["sp2a"]},\#(trees)}"#)
        #expect(Self.ids(checkout.groups.first) == ["wt1", "wt2"])
        #expect(checkout.groups.first?.rows.map(\.isNested) == [false, false])

        let worktree = try Self.list(workspaces, shared: #"{"space.pins":{"order":["wt1"]},\#(trees)}"#)
        #expect(worktree.pinned.map(\.id) == ["wt1"])
        #expect(worktree.pinned.first?.isNested == false)
        #expect(Self.ids(worktree.groups.first) == ["sp2a", "wt2"])
    }

    @Test func aWorktreeNestsUnderTheCheckoutOfItsRepository() throws {
        let workspaces = [
            Self.home: [
                Self.space("sp2a", "app", order: 0), Self.space("sp2b", "app", order: 1),
                Self.space("wt1", "feat", order: 2),
            ]
        ]
        let mains = [
            Self.agent(space: "sp2a", status: .idle, checkout: Self.checkout(of: "/fork/app")),
            Self.agent(space: "sp2b", status: .idle, checkout: Self.checkout(of: "/team/app")),
        ]
        let worktree = Self.agent(
            space: "wt1", status: .idle, checkout: Self.checkout(of: "/team/app", at: "/team/feat"))
        let trees = #"{"space.worktrees":{"wt1":"app"}}"#

        // The desktop records only the name both checkouts have; the Agents tell that wt1 is the second's.
        let known = try Self.list(workspaces, agents: mains + [worktree], shared: trees)
        #expect(Self.ids(known.groups.first) == ["sp2a", "sp2b", "wt1"])
        #expect(known.groups.first?.rows.map(\.isNested) == [false, false, true])

        // With no Agent to tell its repository, wt1 nests by the recorded name, under the first app.
        let unknown = try Self.list(workspaces, agents: mains, shared: trees)
        #expect(Self.ids(unknown.groups.first) == ["sp2a", "wt1", "sp2b"])
        #expect(unknown.groups.first?.rows.map(\.isNested) == [false, true, false])
    }

    @Test func aWorktreeNestsBeforeTheDesktopRecordsIt() throws {
        // Heeler knows a worktree it makes for a new Agent at once; only a running desktop app records it.
        let workspaces = [
            Self.home: [
                Self.space("wt1", "feat", order: 0), Self.space("sp2a", "docs", order: 1),
                Self.space("sp2b", "app", order: 2), Self.space("wt2", "fix", order: 3),
            ]
        ]
        let agents = [
            Self.agent(space: "wt1", status: .idle, checkout: Self.checkout(of: "/work/app", at: "/work/feat")),
            Self.agent(space: "sp2a", status: .idle, checkout: Self.checkout(of: "/work/docs")),
            Self.agent(space: "sp2b", status: .idle, checkout: Self.checkout(of: "/work/app")),
            Self.agent(space: "wt2", status: .idle, checkout: Self.checkout(of: "/work/app", at: "/work/fix")),
        ]
        let list = try Self.list(workspaces, agents: agents, shared: #"{"space.worktrees":{"wt2":"app"}}"#)
        // wt1 nests under the checkout of its repository, not the first one. It is no checkout itself, so wt2, which
        // the desktop recorded, nests under app too, not under wt1.
        #expect(Self.ids(list.groups.first) == ["sp2a", "sp2b", "wt1", "wt2"])
        #expect(list.groups.first?.rows.map(\.isNested) == [false, false, true, true])
    }

    @Test func aPinnedCheckoutPassesItsWorktreesToAnotherOfItsRepository() throws {
        // API and Docs are spaces of one checkout. The desktop records feature under API, the first, though it is
        // pinned, and nests it under Docs, the first unpinned one.
        let workspaces = [
            Self.home: [
                Self.space("sp2a", "API", order: 0), Self.space("wt1", "feature", order: 1),
                Self.space("sp2b", "Docs", order: 2),
            ]
        ]
        let mains = [
            Self.agent(space: "sp2a", status: .idle, checkout: Self.checkout(of: "/work/app")),
            Self.agent(space: "sp2b", status: .idle, checkout: Self.checkout(of: "/work/app")),
        ]
        let worktree = Self.agent(
            space: "wt1", status: .idle, checkout: Self.checkout(of: "/work/app", at: "/work/feature"))
        let pins = #"{"space.pins":{"order":["sp2a"]},"space.worktrees":{"wt1":"API"}}"#

        let known = try Self.list(workspaces, agents: mains + [worktree], shared: pins)
        #expect(known.pinned.map(\.id) == ["sp2a"])
        #expect(Self.ids(known.groups.first) == ["sp2b", "wt1"])
        #expect(known.groups.first?.rows.map(\.isNested) == [false, true])

        // With no Agent to tell its repository, feature nests only by the recorded name, and API is pinned.
        let unknown = try Self.list(workspaces, agents: mains, shared: pins)
        #expect(Self.ids(unknown.groups.first) == ["wt1", "sp2b"])
        #expect(unknown.groups.first?.rows.map(\.isNested) == [false, false])
    }

    @Test func pinnedRowsSayWhereTheyComeFrom() throws {
        let pins = #"{"space.pins":{"order":["spark/sp9c","sp2a","wt1"]},"space.worktrees":{"spark/sp9c":"dotfiles","wt1":"dotfiles"}}"#
        let both = try Self.list(
            [
                Self.home: [Self.space("sp2a", "app", order: 0), Self.space("wt1", "feat", order: 1)],
                Self.dgx: [Self.space("sp9c", "feat", order: 0)],
            ],
            shared: pins)
        #expect(both.pinned.map(\.origin) == ["dotfiles · spark", "local", "dotfiles · local"])

        let homeSpaces = [Self.home: [Self.space("sp2a", "app", order: 0), Self.space("wt1", "feat", order: 1)]]
        func listing(_ list: [HerdrAppMachines.Machine]) -> HerdrAppMachines {
            HerdrAppMachines(home: Self.home, machines: list, hosts: [], overrides: [:])
        }
        let alone = try Self.list(homeSpaces, shared: pins, machines: listing([]))
        #expect(alone.pinned.map(\.origin) == [nil, "dotfiles"])

        // As on the desktop, a listed machine counts though no Host has it, and a temporary one does not.
        let spark = HerdrAppMachines.Machine(name: "spark", coreID: "core-x")
        let unmatched = try Self.list(homeSpaces, shared: pins, machines: listing([spark]))
        #expect(unmatched.pinned.map(\.origin) == ["local", "dotfiles · local"])
        let sandbox = HerdrAppMachines.Machine(name: "sandbox", coreID: "core-t", isTemporary: true)
        let temporary = try Self.list(homeSpaces, shared: pins, machines: listing([sandbox]))
        #expect(temporary.pinned.map(\.origin) == [nil, "dotfiles"])
    }

    @Test func statusRanksWorkingBlockedDoneIdle() {
        let ranked: [AgentStatus] = [.working, .blocked, .done, .idle]
        for (index, higher) in ranked.enumerated() {
            for lower in ranked.dropFirst(index + 1) {
                // Both orders, so neither the first nor the last Agent wins by its place.
                for (first, second) in [(lower, higher), (higher, lower)] {
                    let agents = [Self.agent(status: first), Self.agent(status: second)]
                    #expect(HerdrAppSpaceList.status(of: agents) == higher, "\(first.rawValue), \(second.rawValue)")
                }
            }
        }
        #expect(HerdrAppSpaceList.status(of: []) == nil)
        #expect(HerdrAppSpaceList.status(of: [Self.agent(status: .unknown)]) == nil)
        // Idle wins no pair, so a space whose only Agent is idle shows that idle Agents count.
        #expect(HerdrAppSpaceList.status(of: [Self.agent(status: .idle)]) == .idle)
    }

    @Test func statusFollowsThePurrnessHandoffMapping() {
        func status(_ status: AgentStatus, _ labels: [String: String]) -> AgentStatus? {
            HerdrAppSpaceList.status(of: [Self.agent(status: status, labels: labels)])
        }
        #expect(status(.blocked, ["purrness.plan": "ready"]) == .blocked)
        #expect(status(.error, [:]) == .blocked)
        #expect(status(.idle, ["purrness.away": "moving:spark"]) == .working)
        #expect(status(.idle, ["purrness.away": "waiting:spark"]) == .blocked)
        #expect(status(.blocked, ["purrness.away": "away:spark"]) == .blocked)
    }

    @Test func aSpaceCountsOnlyItsOwnAgents() throws {
        let list = try Self.list(
            [Self.home: [Self.space("sp2a", "app", order: 0)], Self.dgx: [Self.space("sp2a", "app", order: 0)]],
            agents: [Self.agent(host: Self.dgx, status: .working), Self.agent(space: "sp2b", status: .blocked)])
        #expect(list.groups.first?.rows.first?.status == nil)
        #expect(list.groups.last?.rows.first?.status == .working)
    }

    @Test func theFixtureListsItsPinsAndTheRest() throws {
        let shared = HerdrAppShared(
            values: try HerdrAppShared.values(in: ChatFixture.data("herdr-app-shared-v1.json")))
        let list = HerdrAppSpaceList(
            workspaces: [
                Self.home: [Self.space("sp2a", "app", order: 0), Self.space("sp2b", "web", order: 1)],
                Self.dgx: [Self.space("sp9c", "api", order: 0)],
            ],
            agents: [], shared: shared, machines: Self.machines)
        #expect(list.pinned.map(\.id) == ["sp2a", "spark/sp9c"])
        #expect(list.pinned.map(\.origin) == ["local", "spark"])
        #expect(list.groups.map(\.machine) == [nil])
        #expect(Self.ids(list.groups.first) == ["sp2b"])
    }
}
