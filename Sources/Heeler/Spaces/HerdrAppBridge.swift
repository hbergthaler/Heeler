import Foundation
import OSLog

/// A change to the desktop app's `shared.json`, sent through the `heeler-bridge`
/// mod: a request file in its inbox, answered by a reply file beside it.
enum HerdrAppBridge {
    struct Operation: Codable, Equatable, Sendable {
        let op: String
        /// The `HerdrAppShared.keys` name the operation changes; its revision is the `base`.
        let key: String
        let args: JSONValue
        /// The key's whole value with the change applied, shown while the change is pending.
        let value: JSONValue
    }

    struct Change: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let operation: Operation
        var base: String
    }

    enum Reply: Equatable, Sendable {
        case applied(revision: String)
        case conflict
    }

    struct TimedOut: Error {}

    /// The request may still be in the inbox, or be applied already: the change is not known to have failed.
    struct RequestMayRemain: Error {}

    /// The changes made on one Host as one user: those not yet applied, in
    /// order, and those the desktop refused.
    struct Queue: Codable, Equatable, Sendable {
        let hostID: Host.ID
        let username: String
        var pending: [Change]
        var conflicts: [Change]
    }

    private struct Request: Encodable {
        let id: String
        let op: String
        let base: String
        let args: JSONValue
    }

    static func request(_ change: Change) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(
            Request(id: change.id, op: change.operation.op, base: change.base, args: change.operation.args))
    }

    /// Nil until the file is a whole reply. Every `ok: false` is a conflict:
    /// either way nothing was applied, and the user decides.
    static func reply(in file: Data) -> Reply? {
        guard let fields = try? JSONDecoder().decode([String: JSONValue].self, from: file),
            case .bool(let ok)? = fields["ok"]
        else { return nil }
        guard ok else { return .conflict }
        return fields["revision"]?.stringValue.map { .applied(revision: $0) }
    }

    /// Writes the request and polls its reply every 500 ms for 10 s. Throws
    /// `RequestMayRemain` when the request could not be seen gone, and any other
    /// error only once it is removed or was never written.
    static func send(
        _ change: Change, home: String, over files: any HarnessConfigFileAccess,
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> Reply {
        let inbox = "\(home)/.local/state/heeler-bridge/inbox"
        let requestPath = "\(inbox)/\(change.id).json"
        let replyPath = "\(inbox)/\(change.id).reply.json"
        let request = try request(change)
        func removeRequest() async throws {
            do {
                try await files.replaceHostTextFile(path: requestPath, expected: request, contents: nil)
            } catch HostTextFileError.changedSinceRead {
            } catch TransportError.hostFileUnreadable(status: 2) {
                // SFTP's "no such file": the request is not there, as before the
                // mod makes its inbox folder.
            } catch {
                throw RequestMayRemain()
            }
        }
        do {
            try await files.replaceHostTextFile(path: requestPath, expected: nil, contents: request)
        } catch HostTextFileError.changedSinceRead {
            // An earlier try of this change left its request; its reply is polled.
        } catch {
            // The write may have landed with its answer lost.
            try await removeRequest()
            throw error
        }
        let editor = HarnessConfigEditor(files: files)
        do {
            for poll in 0..<21 {
                if poll > 0 { try await sleep(.milliseconds(500)) }
                guard let file = try await editor.read(replyPath), let reply = reply(in: file) else { continue }
                // The reply goes only after its request, so the mod never takes
                // an answered request for a new one.
                if (try? await files.replaceHostTextFile(path: requestPath, expected: request, contents: nil)) != nil {
                    try? await files.replaceHostTextFile(path: replyPath, expected: file, contents: nil)
                }
                return reply
            }
        } catch {
            // A reply may be there unread; the next try reads it.
            throw RequestMayRemain()
        }
        try await removeRequest()
        throw TimedOut()
    }

    /// The queues as one JSON file, excluded from backup and readable after the
    /// first unlock, as unsent text is. Errors are logged by domain and code only.
    struct QueueFile {
        private static let log = Logger(subsystem: "dev.bybee.heeler", category: "HerdrAppShared")

        let url: URL

        /// Nil while the file is there but cannot be read, as before the first unlock.
        func load() -> [Queue]? {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return []
            } catch {
                let error = error as NSError
                Self.log.error(
                    "Herdr App queue read failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
                return nil
            }
            return (try? JSONDecoder().decode([Queue].self, from: data)) ?? []
        }

        func save(_ queues: [Queue]) {
            let manager = FileManager.default
            do {
                guard !queues.isEmpty else {
                    if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
                    return
                }
                let data = try JSONEncoder().encode(queues)
                var directory = url.deletingLastPathComponent()
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                let error = error as NSError
                Self.log.error(
                    "Herdr App queue write failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
            }
        }
    }
}
