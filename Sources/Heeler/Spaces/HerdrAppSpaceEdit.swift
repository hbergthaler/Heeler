import Foundation

/// The `heeler-bridge` mod's pin and icon operations, each with the value its `ops.js` makes of it.
enum HerdrAppSpaceEdit {
    static let pinsKey = "space.pins"
    static let iconsKey = "space.icons"
    static let launcherIconsKey = "launcher.icons"

    private typealias Entry = [String: JSONValue]

    static func pin(_ id: String, after neighbour: String?, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var (order, after) = readPins(value)
        guard !order.contains(.string(id)) else { return nil }
        after[id] = neighbour.map(JSONValue.string) ?? .null
        order.append(.string(id))
        return pinsOperation("space.pin", ["id": .string(id)], order, after)
    }

    static func unpin(_ id: String, in value: JSONValue) -> HerdrAppBridge.Operation? {
        let (order, after) = readPins(value)
        guard order.contains(.string(id)) else { return nil }
        return pinsOperation("space.unpin", ["id": .string(id)], order.filter { $0 != .string(id) }, after)
    }

    static func reorder(_ id: String, onto other: String, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var (order, after) = readPins(value)
        guard order.contains(.string(id)), let to = order.firstIndex(of: .string(other)) else { return nil }
        order.removeAll { $0 == .string(id) }
        order.insert(.string(id), at: to)
        return pinsOperation("space.reorder", ["id": .string(id), "onto": .string(other)], order, after)
    }

    static func setIcon(
        _ icon: HerdrAppShared.Icon?, ofSpace id: String, machine: String?, in value: JSONValue
    ) -> HerdrAppBridge.Operation? {
        var all = fields(value)
        if let icon {
            all[id] = .object([
                "text": icon.text.map(JSONValue.string) ?? .null, "color": icon.color.map(JSONValue.string) ?? .null,
                "machine": machine.map(JSONValue.string) ?? .null,
            ])
        } else {
            all.removeValue(forKey: id)
        }
        return HerdrAppBridge.Operation(
            op: "space.icon", key: iconsKey, args: .object(["id": .string(id), "icon": icon?.stored ?? .null]),
            value: .object(all))
    }

    static func setIcon(
        _ icon: HerdrAppShared.Icon?, ofLauncherEntry key: String, in value: JSONValue
    ) -> HerdrAppBridge.Operation? {
        var all = fields(value)
        if let icon {
            all[key] = icon.stored
        } else {
            all.removeValue(forKey: key)
        }
        return HerdrAppBridge.Operation(
            op: "launcher.icon", key: launcherIconsKey,
            args: .object(["key": .string(key), "icon": icon?.stored ?? .null]), value: .object(all))
    }

    private static func readPins(_ value: JSONValue) -> (order: [JSONValue], after: Entry) {
        var order: [JSONValue] = []
        if case .array(let all)? = value["order"] { order = all }
        return (order, fields(value["after"]))
    }

    private static func fields(_ value: JSONValue?) -> Entry {
        guard case .object(let fields)? = value else { return [:] }
        return fields
    }

    private static func pinsOperation(
        _ op: String, _ args: Entry, _ order: [JSONValue], _ after: Entry
    ) -> HerdrAppBridge.Operation {
        HerdrAppBridge.Operation(
            op: op, key: pinsKey, args: .object(args), value: .object(["order": .array(order), "after": .object(after)]))
    }
}

extension HerdrAppShared.Icon {
    /// The icon as the bridge's ops store it, without its machine.
    var stored: JSONValue {
        .object(["text": text.map(JSONValue.string) ?? .null, "color": color.map(JSONValue.string) ?? .null])
    }
}
