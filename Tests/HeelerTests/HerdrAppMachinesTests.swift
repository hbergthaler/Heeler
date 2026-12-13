import Foundation
import Testing

@testable import Heeler

/// The Herdr desktop app's machine names as Heeler Hosts, and its `machine/` ids.
@Suite struct HerdrAppMachinesTests {
    private static let home = UUID()
    private static let dgx = UUID()
    private static let other = UUID()

    private static func machines(
        _ list: [HerdrAppMachines.Machine] = [.init(name: "spark", coreID: "core-x")],
        hosts: [HerdrAppMachines.Candidate],
        overrides: [Host.ID: String] = [:],
        home: Host.ID? = HerdrAppMachinesTests.home
    ) -> HerdrAppMachines {
        HerdrAppMachines(home: home, machines: list, hosts: hosts, overrides: overrides)
    }

    @Test func localIsTheHome() {
        let machines = Self.machines(hosts: [.init(id: Self.home, name: "Mac", coreID: "core-home")])
        #expect(machines.host(for: nil) == Self.home)
        #expect(machines.host(for: "") == Self.home)
        #expect(machines.host(for: "local") == Self.home)
        #expect(machines.machine(of: Self.home) == nil)
        let located = machines.located("sp2a")
        #expect(located.host == Self.home)
        #expect(located.id == "sp2a")
        #expect(machines.desktopID("sp2a", on: Self.home) == "sp2a")

        let homeless = Self.machines(hosts: [], home: nil)
        #expect(homeless.host(for: nil) == nil)
        #expect(homeless.host(for: "local") == nil)
    }

    @Test func aRemoteHostMatchesByCoreID() {
        let machines = Self.machines(hosts: [.init(id: Self.dgx, name: "DGX", coreID: "core-x")])
        #expect(machines.host(for: "spark") == Self.dgx)
        #expect(machines.machine(of: Self.dgx) == "spark")
        let located = machines.located("spark/sp9c")
        #expect(located.host == Self.dgx)
        #expect(located.id == "sp9c")
        #expect(machines.desktopID("sp9c", on: Self.dgx) == "spark/sp9c")
    }

    @Test func aHostWithoutACoreIDMatchesByName() {
        let byName = Self.machines(hosts: [.init(id: Self.dgx, name: "Spark", coreID: nil)])
        #expect(byName.host(for: "spark") == Self.dgx)

        let otherCore = Self.machines(hosts: [.init(id: Self.dgx, name: "Spark", coreID: "core-y")])
        #expect(otherCore.host(for: "spark") == nil)
        #expect(otherCore.machine(of: Self.dgx) == nil)
    }

    /// Every Host is matched by core id before any Host is matched by name.
    @Test func aCoreIDMatchWinsOverAnEarlierHostsNameMatch() {
        let machines = Self.machines(hosts: [
            .init(id: Self.other, name: "Spark", coreID: nil),
            .init(id: Self.dgx, name: "DGX", coreID: "core-x"),
        ])
        #expect(machines.host(for: "spark") == Self.dgx)
        #expect(machines.machine(of: Self.dgx) == "spark")
        #expect(machines.machine(of: Self.other) == nil)
    }

    @Test func anUnknownMachineHasNoHost() {
        let machines = Self.machines(hosts: [
            .init(id: Self.dgx, name: "DGX", coreID: "core-x"),
            .init(id: Self.other, name: "Box", coreID: "core-z"),
        ])
        #expect(machines.host(for: "ghost") == nil)
        let located = machines.located("ghost/sp1")
        #expect(located.host == nil)
        #expect(located.id == "sp1")
        #expect(machines.machine(of: Self.other) == nil)
        #expect(machines.desktopID("sp1", on: Self.other) == nil)
    }

    @Test func aRenamedMachineFollowsItsCoreID() {
        let renamed: [HerdrAppMachines.Machine] = [.init(name: "sparky", coreID: "core-x")]
        let machines = Self.machines(renamed, hosts: [.init(id: Self.dgx, name: "spark", coreID: "core-x")])
        #expect(machines.machine(of: Self.dgx) == "sparky")
        #expect(machines.host(for: "spark") == nil)
        #expect(machines.desktopID("sp9c", on: Self.dgx) == "sparky/sp9c")

        let renamedHost = Self.machines(renamed, hosts: [.init(id: Self.dgx, name: "Lab", coreID: "core-x")])
        #expect(renamedHost.host(for: "sparky") == Self.dgx)
    }

    /// An override is the chosen machine's core id.
    @Test func anOverrideWinsOverACoreIDMatch() {
        let hosts: [HerdrAppMachines.Candidate] = [
            .init(id: Self.dgx, name: "DGX", coreID: "core-x"),
            .init(id: Self.other, name: "Box", coreID: nil),
        ]
        let overridden = Self.machines(hosts: hosts, overrides: [Self.other: "core-x"])
        #expect(overridden.host(for: "spark") == Self.other)
        #expect(overridden.machine(of: Self.dgx) == nil)

        // The chosen machine replaces the Host's own core-id match instead of joining it.
        let sparkAndLab: [HerdrAppMachines.Machine] = [
            .init(name: "spark", coreID: "core-x"), .init(name: "lab", coreID: "core-y"),
        ]
        let moved = Self.machines(sparkAndLab, hosts: hosts, overrides: [Self.dgx: "core-y"])
        #expect(moved.machine(of: Self.dgx) == "lab")
        #expect(moved.host(for: "lab") == Self.dgx)
        #expect(moved.host(for: "spark") == nil)

        let unlisted = Self.machines(hosts: hosts, overrides: [Self.other: "core-ghost"])
        #expect(unlisted.host(for: "spark") == Self.dgx)
        #expect(unlisted.machine(of: Self.other) == nil)

        // A name is only what one home's core calls a machine, so it overrides nothing.
        let byName = Self.machines(hosts: hosts, overrides: [Self.other: "spark"])
        #expect(byName.host(for: "spark") == Self.dgx)
        #expect(byName.machine(of: Self.other) == nil)

        let onHome = Self.machines(
            hosts: [.init(id: Self.home, name: "Mac", coreID: nil)] + hosts, overrides: [Self.home: "core-x"])
        #expect(onHome.host(for: "spark") == Self.dgx)
        #expect(onHome.machine(of: Self.home) == nil)
    }

    @Test func theListKeepsNamedRowsInOrder() {
        let result = JSONValue.object([
            "machines": .array([
                .object(["name": .string("spark"), "id": .string("core-x"), "state": .string("ready")]),
                .object(["name": .string("nameless")]),
                .object(["id": .string("core-q")]),
                .object(["name": .string("lab"), "id": .string("core-y"), "session": .null]),
            ])
        ])
        #expect(
            HerdrAppMachines.list(in: result) == [
                .init(name: "spark", coreID: "core-x"), .init(name: "lab", coreID: "core-y"),
            ])
        #expect(HerdrAppMachines.list(in: .object([:])).isEmpty)
    }

    /// A machine added with `--temp` is listed, but the desktop does not count it.
    @Test func onlyAMachineThatIsNotTemporaryCounts() {
        let result = JSONValue.object([
            "machines": .array([
                .object(["name": .string("sandbox"), "id": .string("core-t"), "temporary": .bool(true)]),
                .object(["name": .string("spark"), "id": .string("core-x"), "temporary": .bool(false)]),
                .object(["name": .string("lab"), "id": .string("core-y")]),
            ])
        ])
        let list = HerdrAppMachines.list(in: result)
        #expect(list.map(\.isTemporary) == [true, false, false])
        #expect(Self.machines(list, hosts: []).listsOtherMachines)
        #expect(!Self.machines(Array(list.prefix(1)), hosts: []).listsOtherMachines)
        #expect(!Self.machines([], hosts: []).listsOtherMachines)
    }

    @Test func theFixturesRemoteLinkLeadsToItsHost() throws {
        let shared = HerdrAppShared(values: try HerdrAppShared.values(in: ChatFixture.data("herdr-app-shared-v1.json")))
        let link = try #require(shared.tasks.first?.links.dropFirst().first)
        let space = try #require(link.space)
        let machines = Self.machines(hosts: [.init(id: Self.dgx, name: "DGX", coreID: "core-x")])
        #expect(machines.host(for: link.machine) == Self.dgx)
        let located = machines.located(space)
        #expect(located.host == Self.dgx)
        #expect(located.id == "sp9c")
    }
}
