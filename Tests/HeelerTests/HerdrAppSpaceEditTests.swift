import Foundation
import Testing

@testable import Heeler

/// Each pin and icon change as the bridge's `ops.js` makes it, sent through the store.
@MainActor
@Suite struct HerdrAppSpaceEditTests {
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

    /// `ops.test.js`'s `space.pins`.
    private static let pins = json(#"{"order":["w2"],"after":{"w2":"w1"}}"#)

    private static let launchers = json(
        #"{"lists":[{"machine":null,"home":"/home/dev","entries":[{"name":"notes","spec":{"cwd":"~/notes"},"extra":{"key":"f/notes"}}]}]}"#)

    private static func json(_ text: String) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
    }

    private func store(_ values: [String: JSONValue] = [HerdrAppSpaceEdit.pinsKey: pins]) async -> (
        HerdrAppSharedStore, Box
    ) {
        let box = Box(values: values)
        let store = HerdrAppSharedStore(
            hosts: { [Self.host] }, isReachable: { _ in true }, read: { _ in box.values },
            desktopAppIsRunning: { _ in box.running }, send: { _, change in box.send(change) })
        store.desktopAppsAnswered(on: [Self.host.id])
        await store.refresh()
        return (store, box)
    }

    /// Applies the change and answers what was sent.
    private func apply(
        _ store: HerdrAppSharedStore, _ box: Box, _ key: String,
        _ build: @escaping (JSONValue) -> HerdrAppBridge.Operation?
    ) async -> (op: String?, args: JSONValue?) {
        let count = box.sent.count
        #expect(await store.change(key, build) == .applied)
        #expect(box.sent.count == count + 1)
        return (box.sent.last?.operation.op, box.sent.last?.operation.args)
    }

    private func pins(_ store: HerdrAppSharedStore) -> HerdrAppShared.Pins? {
        store.shared?.spacePins
    }

    @Test func aPinGoesLastAfterItsNeighbour() async {
        let (store, box) = await store()

        let sent = await apply(store, box, HerdrAppSpaceEdit.pinsKey) { HerdrAppSpaceEdit.pin("w3", after: nil, in: $0) }

        #expect(sent.op == "space.pin")
        #expect(sent.args == Self.json(#"{"id":"w3"}"#))
        #expect(pins(store) == HerdrAppShared.Pins(order: ["w2", "w3"], after: ["w2": "w1", "w3": String?.none]))

        let (empty, emptyBox) = await self.store([HerdrAppSpaceEdit.pinsKey: Self.json(#"{"order":[],"after":{}}"#)])
        _ = await apply(empty, emptyBox, HerdrAppSpaceEdit.pinsKey) { HerdrAppSpaceEdit.pin("w2", after: "w1", in: $0) }
        #expect(emptyBox.sent.last?.operation.value == Self.pins)

        #expect(await store.change(HerdrAppSpaceEdit.pinsKey) { HerdrAppSpaceEdit.pin("w2", after: nil, in: $0) } == .failed)
        #expect(box.sent.count == 1)
    }

    @Test func pinsWaitInTheOrderMadeWhileTheAppIsAway() async {
        let (store, box) = await store()
        box.running = false

        #expect(await store.change(HerdrAppSpaceEdit.pinsKey) { HerdrAppSpaceEdit.pin("w3", after: nil, in: $0) } == .queued)
        #expect(await store.change(HerdrAppSpaceEdit.pinsKey) { HerdrAppSpaceEdit.pin("w1", after: nil, in: $0) } == .queued)

        #expect(box.sent.isEmpty)
        #expect(pins(store)?.order == ["w2", "w3", "w1"])
    }

    @Test func anUnpinKeepsTheNeighbour() async {
        let (store, box) = await store()

        let sent = await apply(store, box, HerdrAppSpaceEdit.pinsKey) { HerdrAppSpaceEdit.unpin("w2", in: $0) }

        #expect(sent.op == "space.unpin")
        #expect(sent.args == Self.json(#"{"id":"w2"}"#))
        #expect(pins(store) == HerdrAppShared.Pins(order: [], after: ["w2": "w1"]))
        #expect(await store.change(HerdrAppSpaceEdit.pinsKey) { HerdrAppSpaceEdit.unpin("w2", in: $0) } == .failed)
    }

    @Test func aPinnedSpaceTakesThePlaceOfAnother() async {
        let three = Self.json(#"{"order":["w1","w2","w3"],"after":{}}"#)
        let (store, box) = await store([HerdrAppSpaceEdit.pinsKey: three])

        let sent = await apply(store, box, HerdrAppSpaceEdit.pinsKey) {
            HerdrAppSpaceEdit.reorder("w3", onto: "w1", in: $0)
        }
        #expect(sent.op == "space.reorder")
        #expect(sent.args == Self.json(#"{"id":"w3","onto":"w1"}"#))
        #expect(pins(store)?.order == ["w3", "w1", "w2"])

        #expect(HerdrAppSpaceEdit.reorder("w1", onto: "w3", in: three)?.value["order"] == Self.json(#"["w2","w3","w1"]"#))
        #expect(await store.change(HerdrAppSpaceEdit.pinsKey) { HerdrAppSpaceEdit.reorder("w9", onto: "w1", in: $0) } == .failed)

        // A pin listed twice, as a hand-edited shared.json can hold it, goes where ops.js's splice puts it.
        let repeated = Self.json(#"{"order":["w1","w1","w2"],"after":{}}"#)
        #expect(HerdrAppSpaceEdit.reorder("w1", onto: "w2", in: repeated)?.value["order"] == Self.json(#"["w2","w1"]"#))
    }

    @Test func aSpacesIconIsSetWithItsMachineAndRemoved() async {
        let (store, box) = await store()
        let key = HerdrAppSpaceEdit.iconsKey

        let set = await apply(store, box, key) {
            HerdrAppSpaceEdit.setIcon(.init(text: "L", color: "red", machine: nil), ofSpace: "w3", machine: "spark", in: $0)
        }
        #expect(set.op == "space.icon")
        #expect(set.args == Self.json(#"{"id":"w3","icon":{"text":"L","color":"red"}}"#))
        #expect(store.shared?.spaceIcons["w3"] == HerdrAppShared.Icon(text: "L", color: "red", machine: "spark"))

        let emoji = await apply(store, box, key) {
            HerdrAppSpaceEdit.setIcon(.init(text: "🚀", color: nil, machine: nil), ofSpace: "w1", machine: nil, in: $0)
        }
        #expect(emoji.args == Self.json(#"{"id":"w1","icon":{"text":"🚀","color":null}}"#))
        #expect(store.shared?.spaceIcons["w1"] == HerdrAppShared.Icon(text: "🚀", color: nil, machine: nil))
        #expect(box.values[key]?["w1"]?["machine"] == .null)

        let removed = await apply(store, box, key) { HerdrAppSpaceEdit.setIcon(nil, ofSpace: "w3", machine: "spark", in: $0) }
        #expect(removed.args == Self.json(#"{"id":"w3","icon":null}"#))
        #expect(store.shared?.spaceIcons["w3"] == nil)
        #expect(store.shared?.spaceIcons["w1"] != nil)
    }

    @Test func aLauncherFoldersIconIsSetAndRemoved() async {
        let (store, box) = await store(["launcher.list": Self.launchers])
        let key = HerdrAppSpaceEdit.launcherIconsKey

        let set = await apply(store, box, key) {
            HerdrAppSpaceEdit.setIcon(.init(text: "D", color: "blue", machine: nil), ofLauncherEntry: "f/notes", in: $0)
        }
        #expect(set.op == "launcher.icon")
        #expect(set.args == Self.json(#"{"key":"f/notes","icon":{"text":"D","color":"blue"}}"#))
        #expect(store.shared?.launchers.first?.entries.first?.icon == HerdrAppShared.Icon(text: "D", color: "blue", machine: nil))

        let removed = await apply(store, box, key) { HerdrAppSpaceEdit.setIcon(nil, ofLauncherEntry: "f/notes", in: $0) }
        #expect(removed.args == Self.json(#"{"key":"f/notes","icon":null}"#))
        #expect(store.shared?.launchers.first?.entries.first?.icon == nil)
    }
}
