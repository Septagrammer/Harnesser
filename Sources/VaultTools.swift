import Foundation

struct ToolReply: Codable, Sendable {
    let success: Bool
    let text: String
    var json: String { String(data: (try? JSONEncoder().encode(self)) ?? Data(), encoding: .utf8) ?? "{}" }
}
struct ToolActivity: Identifiable, Codable, Sendable {
    enum State: String, Codable { case running, succeeded, failed }
    let id: String
    let name: String
    let path: String?
    var state: State
    var detail: String?
    var sources: [URL]?
    mutating func complete(_ result: ToolReply) {
        state = result.success ? .succeeded : .failed
        detail = result.success ? nil : result.text
        if result.success, name == "web_search" || name == "web_open",
           let object = try? JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any] {
            let links = (object["links"] as? [[String: String]] ?? []).compactMap { $0["url"] }
            let raw = name == "web_open" ? [object["url"] as? String].compactMap { $0 } : links
            var seen = Set<URL>()
            sources = raw.compactMap { URL(string: $0) }.filter { $0.scheme == "https" && $0.user == nil && $0.password == nil && seen.insert($0).inserted }.prefix(6).map { $0 }
        }
    }
}
actor VaultTools {
    let vault: VaultStore
    nonisolated let lease = ToolLease()
    nonisolated func cancel() { lease.cancel() }
    private var results: [String: (String, ToolReply)] = [:]
    init(vault: VaultStore) { self.vault = vault }
    func execute(id: String, name: String, arguments: Data, deadline: Date = Date().addingTimeInterval(110)) async -> ToolReply {
        let fingerprint = name + ":" + VaultStore.revision(String(decoding: arguments, as: UTF8.self))
        if let cached = results[id] {
            return cached.0 == fingerprint ? cached.1 : ToolReply(success: false, text: "Tool call ID was reused with different arguments")
        }
        let reply: ToolReply
        do {
            try lease.check()
            let permit = VaultPermit(lease: lease, deadline: deadline)
            try permit.check()
            guard arguments.count <= 400 * 1024 else { throw VaultError.tooLarge }
            struct Args: Decodable { var path: String?; var query: String?; var offset: Int?; var content: String?; var expected_revision: String? }
            let args = try JSONDecoder().decode(Args.self, from: arguments)
            switch name {
            case "list_notes":
                let page = try await vault.list(query: args.query ?? "", offset: args.offset ?? 0)
                reply = ToolReply(success: true, text: String(decoding: try JSONEncoder().encode(page), as: UTF8.self))
            case "read_note":
                guard let path = args.path else { throw VaultError.path }
                let note = try await vault.read(path)
                struct Read: Encodable { let path: String; let content: String; let revision: String }
                reply = ToolReply(success: true, text: String(decoding: try JSONEncoder().encode(Read(path: path, content: note.text, revision: note.revision)), as: UTF8.self))
            case "write_note":
                guard let path = args.path, let content = args.content else { throw VaultError.path }
                let note = try await vault.write(path: path, text: content, expectedRevision: args.expected_revision, permit: permit)
                struct Written: Encodable { let path: String; let revision: String; let saved: Bool }
                reply = ToolReply(success: true, text: String(decoding: try JSONEncoder().encode(Written(path: path, revision: note.revision, saved: true)), as: UTF8.self))
            default: throw VaultError.path
            }
        } catch { reply = ToolReply(success: false, text: error.localizedDescription) }
        results[id] = (fingerprint, reply)
        return reply
    }
}
