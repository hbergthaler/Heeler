import Foundation

/// The `heeler-bridge` mod's task operations, each with the `tasks.v1` value its `ops.js` makes of it.
enum HerdrAppTaskEdit {
    static let key = "tasks.v1"

    /// A space as the desktop links it (`linkOf()`).
    struct Space: Equatable, Sendable {
        let id: String
        let machine: String?
        let folder: String
        let name: String
        let named: Bool
    }

    private typealias Entry = [String: JSONValue]

    /// The new tasks' ids go in `newIds`, which the desktop keeps: a change is sent as it
    /// was queued, so a change queued after this one finds them under the ids shown here.
    static func upsert(
        _ ids: [String], markdown: String, space: Space?, section: HerdrAppShared.Section,
        newID: () -> String = { UUID().uuidString.lowercased() }, in value: JSONValue
    ) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        var old: [HerdrAppShared.Task] = []
        for id in ids {
            guard let i = index(of: id, in: list), let task = HerdrAppShared.task(.object(list[i])) else { return nil }
            old.append(task)
        }
        let edit = HerdrAppTaskMarkdown.edit(markdown, of: old)
        guard !ids.isEmpty || !edit.added.isEmpty else { return nil }
        for (id, block) in edit.changed {
            guard let i = index(of: id, in: list) else { continue }
            list[i]["title"] = .string(block.title)
            list[i]["note"] = .string(block.note)
            list[i]["subtasks"] = subtasks(block.subtasks)
        }
        let isSidebar = space != nil && section != .backlog
        let links: [JSONValue] = space.map { [.object(["link": link($0), "pane": .null])] } ?? []
        let newIDs = edit.added.map { _ in newID() }
        let made: [Entry] = zip(newIDs, edit.added).map { id, block in
            [
                "id": .string(id), "title": .string(block.title), "note": .string(block.note),
                "subtasks": subtasks(block.subtasks), "icon": .null, "done": .bool(false), "doneAt": .null,
                "section": .string(isSidebar ? "sidebar" : "backlog"), "links": .array(links),
            ]
        }
        let at = isSidebar ? nil : list.firstIndex(where: isOpenBacklog)
        list.insert(contentsOf: made, at: at ?? list.count)
        return operation(
            "task.upsert",
            [
                "ids": .array(ids.map(JSONValue.string)), "newIds": .array(newIDs.map(JSONValue.string)),
                "markdown": .string(markdown),
                "space": space.map { .string($0.id) } ?? .null,
                "section": .string(section == .backlog ? "backlog" : "sidebar"),
            ], list)
    }

    static func tick(_ id: String, subtask index: Int, done: Bool, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let i = Self.index(of: id, in: list), case .array(var all)? = list[i]["subtasks"],
            all.indices.contains(index), case .object(var subtask) = all[index]
        else { return nil }
        subtask["done"] = .bool(done)
        all[index] = .object(subtask)
        list[i]["subtasks"] = .array(all)
        return operation("task.tick", ["id": .string(id), "index": .number(Double(index)), "done": .bool(done)], list)
    }

    static func setDone(_ id: String, _ done: Bool, now: Date = .now, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let i = index(of: id, in: list) else { return nil }
        list[i]["done"] = .bool(done)
        list[i]["doneAt"] = done ? .number((now.timeIntervalSince1970 * 1000).rounded(.down)) : .null
        return operation("task.done", ["id": .string(id), "done": .bool(done)], list)
    }

    static func move(_ id: String, to section: HerdrAppShared.Section, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let i = index(of: id, in: list), list[i]["done"] != .bool(true) else { return nil }
        var task = list.remove(at: i)
        switch section {
        case .backlog:
            task["section"] = .string("backlog")
            list.insert(task, at: list.firstIndex(where: isOpenBacklog) ?? list.count)
        case .sidebar:
            guard links(of: task).count > 0 else { return nil }
            task["section"] = .string("sidebar")
            list.append(task)
        }
        return operation(
            "task.move", ["id": .string(id), "section": .string(section == .backlog ? "backlog" : "sidebar")], list)
    }

    static func reorder(_ id: String, onto other: String, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let from = index(of: id, in: list), let to = index(of: other, in: list) else { return nil }
        list.insert(list.remove(at: from), at: to)
        return operation("task.reorder", ["id": .string(id), "onto": .string(other)], list)
    }

    static func link(_ id: String, to space: Space, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let i = index(of: id, in: list) else { return nil }
        list[i]["links"] = .array(links(of: list[i]) + [.object(["link": link(space), "pane": .null])])
        return operation("task.link", ["id": .string(id), "space": .string(space.id)], list)
    }

    static func unlink(_ id: String, link index: Int, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let i = Self.index(of: id, in: list) else { return nil }
        var all = links(of: list[i])
        guard all.indices.contains(index) else { return nil }
        let isSidebar = list[i]["section"] != .string("backlog")
        if isSidebar, all.count == 1 { return nil }
        all.remove(at: index)
        list[i]["links"] = .array(all)
        return operation("task.unlink", ["id": .string(id), "index": .number(Double(index))], list)
    }

    static func setPane(
        _ id: String, link index: Int, to pane: HerdrAppShared.Pane?, in value: JSONValue
    ) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let i = Self.index(of: id, in: list) else { return nil }
        var all = links(of: list[i])
        guard all.indices.contains(index), case .object(var entry) = all[index] else { return nil }
        let stored: JSONValue =
            pane.map {
                .object([
                    "pane": $0.pane.map(JSONValue.string) ?? .null,
                    "terminal": $0.terminal.map(JSONValue.string) ?? .null, "label": .string($0.label),
                ])
            } ?? .null
        entry["pane"] = stored
        all[index] = .object(entry)
        list[i]["links"] = .array(all)
        return operation(
            "task.pane", ["id": .string(id), "index": .number(Double(index)), "pane": stored], list)
    }

    static func delete(_ id: String, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let i = index(of: id, in: list) else { return nil }
        list.remove(at: i)
        return operation("task.delete", ["id": .string(id)], list)
    }

    static func setIcon(_ id: String, to icon: HerdrAppShared.Icon?, in value: JSONValue) -> HerdrAppBridge.Operation? {
        var list = tasks(in: value)
        guard let i = index(of: id, in: list) else { return nil }
        let stored = icon?.stored ?? .null
        list[i]["icon"] = stored
        return operation("task.icon", ["id": .string(id), "icon": stored], list)
    }

    /// The task a row moved by `onMove` from `source` to `destination` is put in place of; nil when it stays.
    static func target(ofMoving source: Int, to destination: Int, in ids: [String]) -> String? {
        if destination > source + 1 { return ids[destination - 1] }
        if destination < source { return ids[destination] }
        return nil
    }

    // MARK: Values

    /// `readTasks()`: the tasks with an id, each with its `links` and without the older `link` and `pane`.
    private static func tasks(in value: JSONValue) -> [Entry] {
        guard case .array(let all)? = value["tasks"] else { return [] }
        return all.compactMap { element in
            guard case .object(var task) = element, task["id"]?.stringValue != nil else { return nil }
            let link = task.removeValue(forKey: "link")
            let pane = task.removeValue(forKey: "pane")
            var links: [JSONValue] = []
            if case .array(let entries)? = task["links"] {
                links = entries.compactMap { entry in
                    guard let link = entry["link"], case .object = link else { return nil }
                    return .object(["link": link, "pane": entry["pane"] ?? .null])
                }
            } else if let link, case .object = link {
                links = [.object(["link": link, "pane": pane ?? .null])]
            }
            task["links"] = .array(links)
            return task
        }
    }

    private static func tasksValue(_ list: [Entry]) -> JSONValue {
        .object(["tasks": .array(list.map(JSONValue.object))])
    }

    private static func operation(_ op: String, _ args: Entry, _ list: [Entry]) -> HerdrAppBridge.Operation {
        HerdrAppBridge.Operation(op: op, key: key, args: .object(args), value: tasksValue(list))
    }

    private static func index(of id: String, in list: [Entry]) -> Int? {
        list.firstIndex { $0["id"]?.stringValue == id }
    }

    private static func isOpenBacklog(_ task: Entry) -> Bool {
        task["done"] != .bool(true) && task["section"] == .string("backlog")
    }

    private static func links(of task: Entry) -> [JSONValue] {
        guard case .array(let links)? = task["links"] else { return [] }
        return links
    }

    private static func link(_ space: Space) -> JSONValue {
        .object([
            "space": .string(space.id), "machine": space.machine.map(JSONValue.string) ?? .null,
            "folder": .string(space.folder), "name": .string(space.name), "named": .bool(space.named),
        ])
    }

    private static func subtasks(_ list: [HerdrAppShared.Subtask]) -> JSONValue {
        .array(list.map { .object(["text": .string($0.text), "done": .bool($0.done)]) })
    }
}
