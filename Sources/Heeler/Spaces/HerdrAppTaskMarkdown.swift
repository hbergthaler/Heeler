import Foundation

/// The desktop's nvim task file, as its `purrterm-tasks` mod writes and reads it (copied in heeler-bridge's `ops.js`).
enum HerdrAppTaskMarkdown {
    struct Block: Equatable, Sendable {
        let title: String
        let note: String
        let subtasks: [HerdrAppShared.Subtask]
        let ignored: [String]
    }

    struct Edit: Equatable, Sendable {
        let changed: [String: Block]
        let added: [Block]
        let ignored: [String]
    }

    static func text(of tasks: [HerdrAppShared.Task]) -> String {
        tasks.map { task in
            var lines = ["# \(task.title)", ""]
            if !task.note.isEmpty {
                lines += [task.note.replacing(/(?m)^([ \t]*)#(?=[ \t])/) { "\($0.1)##" }, ""]
            }
            lines += task.subtasks.filter { !$0.done }.map { "- [ ] \($0.text)" }
            var text = lines.joined(separator: "\n")
            while text.last?.isWhitespace == true { text.removeLast() }
            return text + "\n"
        }.joined(separator: "\n")
    }

    static func blocks(in text: String) -> [Block?] {
        // Split on LF bytes, as the bridge does: a CR left before an LF makes one `\r\n` Character.
        let lines = text.replacing("\r\n", with: "\n").utf8
            .split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        let starts = lines.indices.filter { isTitle(lines[$0]) }
        let cuts = [0] + starts.dropFirst() + [lines.count]
        return zip(cuts, cuts.dropFirst()).map { block(Array(lines[$0..<$1])) }
    }

    static func edit(_ text: String, of tasks: [HerdrAppShared.Task]) -> Edit {
        let blocks = Self.blocks(in: text)
        var changed: [String: Block] = [:]
        for (task, parsed) in zip(tasks, blocks) {
            guard let parsed else { continue }
            let got = Block(
                title: parsed.title, note: parsed.note, subtasks: merge(task.subtasks, parsed.subtasks),
                ignored: parsed.ignored)
            if differs(task, got) { changed[task.id] = got }
        }
        return Edit(
            changed: changed, added: blocks.dropFirst(tasks.count).compactMap { $0 },
            ignored: blocks.flatMap { $0?.ignored ?? [] })
    }

    /// What typing `typed` over `range` (UTF-16) of `text` writes instead; nil types it as it is.
    /// The desktop editor's two list keys (`EDITOR_SETUP` in `purrterm-tasks/main.js`).
    static func listKey(typing typed: String, over range: NSRange, in text: String) -> (range: NSRange, text: String)? {
        let string = text as NSString
        var start = 0
        var end = 0
        string.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: range.location, length: 0))
        switch typed {
        case "-":
            let before = string.substring(with: NSRange(location: start, length: range.location - start))
            return before.allSatisfy({ $0 == " " || $0 == "\t" }) ? (range, "- [ ] ") : nil
        case "\n":
            let line = NSRange(location: start, length: end - start)
            guard let item = string.substring(with: line).wholeMatch(of: /\s*[-*+] \[[ xX]\]\s?(.*)/) else { return nil }
            return trimmed(String(item.1)).isEmpty ? (line, "") : (range, "\n- [ ] ")
        default:
            return nil
        }
    }

    private static func isTitle(_ line: String) -> Bool {
        line.wholeMatch(of: /\s*#\s+.*\S\s*/) != nil
    }

    private static func isSection(_ line: String) -> Bool {
        line.wholeMatch(of: /(?i)\s*##\s+(description|subtasks)\s*:?\s*/) != nil
    }

    private static func block(_ lines: [String]) -> Block? {
        let box = { (line: String) in line.wholeMatch(of: /\s*[-*+]\s+\[([ xX])\]\s?(.*)/) }
        guard
            let at = lines.firstIndex(where: isTitle)
                ?? lines.firstIndex(where: { !trimmed($0).isEmpty && !isSection($0) && box($0) == nil })
        else { return nil }
        let title = trimmed(
            String(lines[at].trimmingPrefix(/\s*#+(?:\s+|$)/)).replacing(/\s+/, with: " "))
        guard !title.isEmpty else { return nil }
        var description: [String] = []
        var subtasks: [HerdrAppShared.Subtask] = []
        var ignored: [String] = []
        var inList = false
        for (i, line) in lines.enumerated() where i != at && !isSection(line) {
            let checkbox = box(line)
            if checkbox != nil { inList = true }
            guard inList else {
                description.append(line)
                continue
            }
            if trimmed(line).isEmpty { continue }
            if let checkbox {
                let text = trimmed(String(checkbox.2))
                if !text.isEmpty { subtasks.append(.init(text: text, done: checkbox.1 != " ")) }
            } else if let item = line.wholeMatch(of: /\s*[-*+]\s+(.*)/) {
                let text = trimmed(String(item.1))
                if !text.isEmpty { subtasks.append(.init(text: text, done: false)) }
            } else {
                ignored.append(trimmed(line))
            }
        }
        return Block(
            title: title, note: trimmed(description.joined(separator: "\n")), subtasks: subtasks, ignored: ignored)
    }

    /// Done subtasks keep their place; open ones take the block's items in order.
    private static func merge(
        _ old: [HerdrAppShared.Subtask], _ got: [HerdrAppShared.Subtask]
    ) -> [HerdrAppShared.Subtask] {
        var next = got[...]
        var out: [HerdrAppShared.Subtask] = []
        for subtask in old {
            if subtask.done {
                out.append(subtask)
            } else if let item = next.popFirst() {
                out.append(item)
            }
        }
        return out + next
    }

    private static func differs(_ task: HerdrAppShared.Task, _ got: Block) -> Bool {
        trimmed(task.title) != got.title || trimmed(task.note) != got.note
            || !task.subtasks.elementsEqual(got.subtasks) { $0.done == $1.done && trimmed($0.text) == trimmed($1.text) }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
