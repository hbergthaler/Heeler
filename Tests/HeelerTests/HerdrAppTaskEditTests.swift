import Foundation
import Testing

@testable import Heeler

/// Each task change as the bridge's `ops.js` makes it, sent through the store.
@MainActor
@Suite struct HerdrAppTaskEditTests {
    @MainActor
    private final class Box {
        var values: [String: JSONValue]
        var running = true
        var sent: [HerdrAppBridge.Change] = []

        init(values: [String: JSONValue]) {
            self.values = values
        }

        func send(_ change: HerdrAppBridge.Change) -> HerdrAppBridge.Reply {
            sent.append(change)
            values[change.operation.key] = change.operation.value
            return .applied(revision: HerdrAppShared(values: values).revisions[change.operation.key] ?? "")
        }
    }

    private static let host = Host(name: "Mac", address: "mac.local", username: "dev", serverKind: .herdrCore)

    private static let w1 = HerdrAppTaskEdit.Space(
        id: "w1", machine: nil, folder: "/src/heeler", name: "heeler", named: true)
    private static let w2 = HerdrAppTaskEdit.Space(
        id: "w2", machine: nil, folder: "/src/dotfiles", name: "dotfiles", named: false)
    private static let w3 = HerdrAppTaskEdit.Space(
        id: "w3", machine: "spark", folder: "/home/lab", name: "lab", named: true)

    /// `ops.test.js`'s `TASKS`.
    private static let tasks = json(
        #"""
        {"tasks":[
          {"id":"t1","title":"Bridge","note":"The mod","section":"sidebar","done":false,"doneAt":null,"icon":null,
           "subtasks":[{"text":"open one","done":false},{"text":"done one","done":true}],
           "links":[{"link":{"space":"w1","machine":null,"folder":"/src/heeler","name":"heeler","named":true},"pane":null},
                    {"link":{"space":"w3","machine":"spark","folder":"/home/lab","name":"lab","named":true},"pane":null}]},
          {"id":"t2","title":"Later","note":"","section":"backlog","done":false,"doneAt":null,"icon":null,"subtasks":[],"links":[]},
          {"id":"t3","title":"Shipped","note":"","section":"sidebar","done":true,"doneAt":5,"icon":null,"subtasks":[],
           "links":[{"link":{"space":"w2","machine":null,"folder":"/src/dotfiles","name":"dotfiles","named":false},"pane":null}]}
        ]}
        """#)

    private static func json(_ text: String) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
    }

    private static func link(_ space: HerdrAppTaskEdit.Space, pane: HerdrAppShared.Pane? = nil) -> HerdrAppShared.Link {
        HerdrAppShared.Link(
            space: space.id, machine: space.machine, folder: space.folder, name: space.name, named: space.named,
            pane: pane)
    }

    private func store(_ box: Box) async -> HerdrAppSharedStore {
        let store = HerdrAppSharedStore(
            hosts: { [Self.host] }, isReachable: { _ in true }, read: { _ in box.values },
            desktopAppIsRunning: { _ in box.running }, send: { _, change in box.send(change) })
        store.desktopAppsAnswered(on: [Self.host.id])
        await store.refresh()
        return store
    }

    private func store() async -> (HerdrAppSharedStore, Box) {
        let box = Box(values: [HerdrAppTaskEdit.key: Self.tasks])
        return (await store(box), box)
    }

    /// Applies the change and answers what was sent.
    private func apply(
        _ store: HerdrAppSharedStore, _ box: Box, _ build: @escaping (JSONValue) -> HerdrAppBridge.Operation?
    ) async -> (op: String?, args: JSONValue?) {
        let count = box.sent.count
        #expect(await store.change(HerdrAppTaskEdit.key, build) == .applied)
        #expect(box.sent.count == count + 1)
        return (box.sent.last?.operation.op, box.sent.last?.operation.args)
    }

    private func value(_ store: HerdrAppSharedStore) throws -> JSONValue {
        try #require(store.value(of: HerdrAppTaskEdit.key))
    }

    private func task(_ store: HerdrAppSharedStore, _ id: String) -> HerdrAppShared.Task? {
        store.shared?.tasks.first { $0.id == id }
    }

    private func ids(_ store: HerdrAppSharedStore) -> [String]? {
        store.shared?.tasks.map(\.id)
    }

    /// The Spaces tab's model of the store's tasks, with w1 and w2 open on the Mac.
    private func model(_ store: HerdrAppSharedStore) throws -> SpacesTabModel {
        let mac = Self.host.id
        let spaces = [Self.w1, Self.w2].enumerated().map { order, space in
            ConsoleWorkspace(id: HerdrCoreOrganization.spaceWorkspaceID(space.id), label: space.name, order: order)
        }
        return SpacesTabModel(
            workspaces: [mac: spaces], agents: [], terminals: [], namedSpaces: [:], spaceFolders: [:],
            shared: try #require(store.shared),
            machines: HerdrAppMachines(home: mac, machines: [], hosts: [], overrides: [:]), readyHosts: [mac])
    }

    @Test func aNewTaskInASpaceGoesLastInTheSidebarLinkedToIt() async {
        let (store, box) = await store()

        let sent = await apply(store, box) {
            HerdrAppTaskEdit.upsert([], markdown: "# New one\n", space: Self.w2, section: .sidebar, newID: { "n1" }, in: $0)
        }

        #expect(sent.op == "task.upsert")
        #expect(sent.args == Self.json(##"{"ids":[],"newIds":["n1"],"markdown":"# New one\n","space":"w2","section":"sidebar"}"##))
        #expect(ids(store) == ["t1", "t2", "t3", "n1"])
        let made = task(store, "n1")
        #expect(made?.title == "New one")
        #expect(made?.section == .sidebar)
        #expect(made?.done == false)
        #expect(made?.links == [Self.link(Self.w2)])
    }

    @Test func aNewBacklogTaskGoesBeforeTheFirstOpenBacklogTask() async {
        let (store, box) = await store()

        let sent = await apply(store, box) {
            HerdrAppTaskEdit.upsert([], markdown: "# Soon\n", space: nil, section: .backlog, newID: { "n1" }, in: $0)
        }

        #expect(sent.args == Self.json(##"{"ids":[],"newIds":["n1"],"markdown":"# Soon\n","space":null,"section":"backlog"}"##))
        #expect(ids(store) == ["t1", "n1", "t2", "t3"])
        #expect(task(store, "n1")?.section == .backlog)
        #expect(task(store, "n1")?.links == [])
    }

    @Test func anEditChangesTheTaskAndAddsItsExtraBlocks() async throws {
        let (store, box) = await store()
        let markdown = "# Bridge 2\n\nThe mod, edited\n\n- [ ] open one edited\n- [ ] added\n\n# Extra\n"

        let sent = await apply(store, box) {
            HerdrAppTaskEdit.upsert(
                ["t1"], markdown: markdown, space: Self.w1, section: .sidebar, newID: { "n1" }, in: $0)
        }

        #expect(sent.args == Self.json(##"{"ids":["t1"],"newIds":["n1"],"markdown":"# Bridge 2\n\nThe mod, edited\n\n- [ ] open one edited\n- [ ] added\n\n# Extra\n","space":"w1","section":"sidebar"}"##))
        let edited = task(store, "t1")
        #expect(edited?.title == "Bridge 2")
        #expect(edited?.note == "The mod, edited")
        #expect(
            edited?.subtasks == [
                .init(text: "open one edited", done: false), .init(text: "done one", done: true),
                .init(text: "added", done: false),
            ])
        #expect(edited?.links.count == 2)
        #expect(ids(store) == ["t1", "t2", "t3", "n1"])
        #expect(task(store, "n1")?.title == "Extra")

        let value = try value(store)
        #expect(HerdrAppTaskEdit.upsert([], markdown: "- [ ] no title\n", space: nil, section: .backlog, in: value) == nil)
        #expect(HerdrAppTaskEdit.upsert(["nope"], markdown: "# A\n", space: nil, section: .backlog, in: value) == nil)
    }

    @Test func aSubtaskIsTickedAndUnticked() async throws {
        let (store, box) = await store()

        let ticked = await apply(store, box) { HerdrAppTaskEdit.tick("t1", subtask: 0, done: true, in: $0) }
        #expect(ticked.op == "task.tick")
        #expect(ticked.args == Self.json(#"{"id":"t1","index":0,"done":true}"#))
        #expect(task(store, "t1")?.subtasks.map(\.done) == [true, true])

        _ = await apply(store, box) { HerdrAppTaskEdit.tick("t1", subtask: 1, done: false, in: $0) }
        #expect(task(store, "t1")?.subtasks.map(\.done) == [true, false])

        #expect(HerdrAppTaskEdit.tick("t1", subtask: 5, done: true, in: try value(store)) == nil)
    }

    @Test func aTaskIsDoneAtNowAndReopened() async {
        let (store, box) = await store()
        let now = Date(timeIntervalSince1970: 1_000.25)

        let done = await apply(store, box) { HerdrAppTaskEdit.setDone("t1", true, now: now, in: $0) }
        #expect(done.op == "task.done")
        #expect(done.args == Self.json(#"{"id":"t1","done":true}"#))
        #expect(task(store, "t1")?.done == true)
        #expect(task(store, "t1")?.doneAt == now)

        let reopened = await apply(store, box) { HerdrAppTaskEdit.setDone("t1", false, in: $0) }
        #expect(reopened.args == Self.json(#"{"id":"t1","done":false}"#))
        #expect(task(store, "t1")?.done == false)
        #expect(task(store, "t1")?.doneAt == nil)
    }

    @Test func aTaskMovesBetweenSidebarAndBacklog() async throws {
        let (store, box) = await store()

        let moved = await apply(store, box) { HerdrAppTaskEdit.move("t1", to: .backlog, in: $0) }
        #expect(moved.op == "task.move")
        #expect(moved.args == Self.json(#"{"id":"t1","section":"backlog"}"#))
        #expect(ids(store) == ["t1", "t2", "t3"])
        #expect(task(store, "t1")?.section == .backlog)

        #expect(HerdrAppTaskEdit.move("t2", to: .sidebar, in: try value(store)) == nil)
        _ = await apply(store, box) { HerdrAppTaskEdit.link("t2", to: Self.w2, in: $0) }
        _ = await apply(store, box) { HerdrAppTaskEdit.move("t2", to: .sidebar, in: $0) }
        #expect(ids(store) == ["t1", "t3", "t2"])
        #expect(task(store, "t2")?.section == .sidebar)

        #expect(HerdrAppTaskEdit.move("t3", to: .backlog, in: try value(store)) == nil)

        // Back to the Backlog, t2 goes before t1, now the first open Backlog task.
        _ = await apply(store, box) { HerdrAppTaskEdit.move("t2", to: .backlog, in: $0) }
        #expect(ids(store) == ["t2", "t1", "t3"])
    }

    @Test func aTaskIsReorderedOntoAnother() async {
        let (store, box) = await store()

        let sent = await apply(store, box) { HerdrAppTaskEdit.reorder("t1", onto: "t3", in: $0) }

        #expect(sent.op == "task.reorder")
        #expect(sent.args == Self.json(#"{"id":"t1","onto":"t3"}"#))
        #expect(ids(store) == ["t2", "t3", "t1"])

        let rows = ["a", "b", "c"]
        #expect(HerdrAppTaskEdit.target(ofMoving: 0, to: 3, in: rows) == "c")
        #expect(HerdrAppTaskEdit.target(ofMoving: 0, to: 2, in: rows) == "b")
        #expect(HerdrAppTaskEdit.target(ofMoving: 2, to: 0, in: rows) == "a")
        #expect(HerdrAppTaskEdit.target(ofMoving: 1, to: 1, in: rows) == nil)
        #expect(HerdrAppTaskEdit.target(ofMoving: 1, to: 2, in: rows) == nil)
    }

    @Test func spacesAreLinkedAndUnlinked() async throws {
        let (store, box) = await store()

        let linked = await apply(store, box) { HerdrAppTaskEdit.link("t2", to: Self.w2, in: $0) }
        #expect(linked.op == "task.link")
        #expect(linked.args == Self.json(#"{"id":"t2","space":"w2"}"#))
        #expect(task(store, "t2")?.links == [Self.link(Self.w2)])

        let unlinked = await apply(store, box) { HerdrAppTaskEdit.unlink("t1", link: 0, in: $0) }
        #expect(unlinked.op == "task.unlink")
        #expect(unlinked.args == Self.json(#"{"id":"t1","index":0}"#))
        #expect(task(store, "t1")?.links == [Self.link(Self.w3)])

        let value = try value(store)
        #expect(HerdrAppTaskEdit.unlink("t1", link: 0, in: value) == nil)
        #expect(HerdrAppTaskEdit.unlink("t3", link: 0, in: value) == nil)
        #expect(HerdrAppTaskEdit.unlink("t2", link: 9, in: value) == nil)
    }

    @Test func aLinksPaneIsSetAndCleared() async {
        let (store, box) = await store()
        let pane = HerdrAppShared.Pane(pane: nil, terminal: "spark/t9", label: "tab 2 · zsh")

        let set = await apply(store, box) { HerdrAppTaskEdit.setPane("t1", link: 1, to: pane, in: $0) }
        #expect(set.op == "task.pane")
        #expect(set.args == Self.json(#"{"id":"t1","index":1,"pane":{"pane":null,"terminal":"spark/t9","label":"tab 2 · zsh"}}"#))
        #expect(task(store, "t1")?.links == [Self.link(Self.w1), Self.link(Self.w3, pane: pane)])

        let cleared = await apply(store, box) { HerdrAppTaskEdit.setPane("t1", link: 1, to: nil, in: $0) }
        #expect(cleared.args == Self.json(#"{"id":"t1","index":1,"pane":null}"#))
        #expect(task(store, "t1")?.links == [Self.link(Self.w1), Self.link(Self.w3)])
    }

    /// The pane picker knows its link by its place. A refresh that reads the desktop removing a link before it
    /// gives that place to the next space's link, so a pane is chosen only while the link there points at the
    /// space the picker opened on.
    @Test func aPaneIsChosenOnlyForTheLinkThePickerOpenedOn() async throws {
        let (store, box) = await store()
        _ = await apply(store, box) { HerdrAppTaskEdit.link("t2", to: Self.w1, in: $0) }
        _ = await apply(store, box) { HerdrAppTaskEdit.link("t2", to: Self.w2, in: $0) }
        let opened = try #require(try model(store).task("t2"))
        #expect(opened.links.map(\.spaceID) == ["w1", "w2"])
        #expect(opened.hasLink(at: 0, to: "w1"))

        // While the picker is open on w1's link, the desktop removes that link and a refresh reads it.
        box.values[HerdrAppTaskEdit.key] = try #require(HerdrAppTaskEdit.unlink("t2", link: 0, in: try value(store))).value
        await store.refresh()

        let refreshed = try #require(try model(store).task("t2"))
        #expect(refreshed.links.map(\.spaceID) == ["w2"])
        #expect(!refreshed.hasLink(at: 0, to: "w1"))
        #expect(refreshed.hasLink(at: 0, to: "w2"))
        #expect(!refreshed.hasLink(at: 1, to: "w2"))
    }

    @Test func aTaskIsDeleted() async {
        let (store, box) = await store()

        let sent = await apply(store, box) { HerdrAppTaskEdit.delete("t2", in: $0) }

        #expect(sent.op == "task.delete")
        #expect(sent.args == Self.json(#"{"id":"t2"}"#))
        #expect(ids(store) == ["t1", "t3"])
    }

    @Test func aTasksIconIsSetAndCleared() async throws {
        let (store, box) = await store()
        let icon = HerdrAppShared.Icon(text: "B", color: "red", machine: nil)

        let set = await apply(store, box) { HerdrAppTaskEdit.setIcon("t1", to: icon, in: $0) }
        #expect(set.op == "task.icon")
        #expect(set.args == Self.json(#"{"id":"t1","icon":{"text":"B","color":"red"}}"#))
        #expect(task(store, "t1")?.icon == icon)

        let cleared = await apply(store, box) { HerdrAppTaskEdit.setIcon("t1", to: nil, in: $0) }
        #expect(cleared.args == Self.json(#"{"id":"t1","icon":null}"#))
        #expect(task(store, "t1")?.icon == nil)

        #expect(await store.change(HerdrAppTaskEdit.key) { HerdrAppTaskEdit.setIcon("t9", to: icon, in: $0) } == .failed)
    }

    @Test func aTaskStoredWithOneLinkIsSentWithLinks() async {
        let box = Box(values: [
            HerdrAppTaskEdit.key: Self.json(
                #"{"tasks":[{"id":"o1","title":"Old","link":{"space":"w1","folder":"/src/heeler"},"pane":{"terminal":"k1","label":"sh"}}]}"#)
        ])
        let store = await store(box)

        _ = await apply(store, box) { HerdrAppTaskEdit.setDone("o1", true, in: $0) }

        guard case .array(let sentTasks)? = box.sent.last?.operation.value["tasks"], case .object(let sent)? = sentTasks.first
        else {
            Issue.record("no task sent")
            return
        }
        #expect(sent["link"] == nil)
        #expect(sent["pane"] == nil)
        #expect(sent["links"] == Self.json(#"[{"link":{"space":"w1","folder":"/src/heeler"},"pane":{"terminal":"k1","label":"sh"}}]"#))
    }

    @Test func changesWaitWhileTheAppIsNotRunning() async throws {
        let (store, box) = await store()
        box.running = false

        #expect(await store.change(HerdrAppTaskEdit.key) { HerdrAppTaskEdit.tick("t1", subtask: 0, done: true, in: $0) } == .queued)
        #expect(await store.change(HerdrAppTaskEdit.key) { HerdrAppTaskEdit.setDone("t1", true, in: $0) } == .queued)

        #expect(box.sent.isEmpty)
        #expect(store.pending.count == 2)
        #expect(task(store, "t1")?.subtasks.map(\.done) == [true, true])
        #expect(task(store, "t1")?.done == true)
        #expect(try value(store) == store.pending.last?.operation.value)

        #expect(await store.change(HerdrAppTaskEdit.key) { _ in nil } == .failed)
        #expect(store.pending.count == 2)
        #expect(box.sent.isEmpty)
    }

    /// A change is sent as it was queued, so a new task's id goes with it: the
    /// desktop makes the task under that id, and the edit queued after it, made
    /// on the task the device shows, finds the task there.
    @Test func aTaskAddedWhileTheAppIsNotRunningIsEditedUnderTheIDItWasSentWith() async {
        let (store, box) = await store()
        box.running = false

        #expect(
            await store.change(HerdrAppTaskEdit.key) {
                HerdrAppTaskEdit.upsert(
                    [], markdown: "# A\n", space: Self.w2, section: .sidebar, newID: { "n1" }, in: $0)
            } == .queued)
        #expect(
            await store.change(HerdrAppTaskEdit.key) {
                HerdrAppTaskEdit.upsert(["n1"], markdown: "# B\n", space: Self.w2, section: .sidebar, in: $0)
            } == .queued)
        #expect(task(store, "n1")?.title == "B")

        box.running = true
        await store.refresh()

        #expect(store.pending.isEmpty)
        #expect(
            box.sent.map(\.operation.args) == [
                Self.json(##"{"ids":[],"newIds":["n1"],"markdown":"# A\n","space":"w2","section":"sidebar"}"##),
                Self.json(##"{"ids":["n1"],"newIds":[],"markdown":"# B\n","space":"w2","section":"sidebar"}"##),
            ])
        #expect(task(store, "n1")?.title == "B")
    }
}
