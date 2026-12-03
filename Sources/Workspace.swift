import Foundation

struct ChatMessage: Codable, Identifiable, Sendable {
    let id: UUID
    let role: String
    var text: String
    var activities: [ToolActivity]?
    var provider: AgentProvider?
    var photos: [ChatPhoto]?
    init(role: String, text: String) { id = UUID(); self.role = role; self.text = text }
}
struct Conversation: Codable, Identifiable, Sendable {
    var id = UUID()
    var title = "New conversation"
    var messages: [ChatMessage] = []
}
enum WorkspaceError: LocalizedError {
    case invalid, conflict, oversized
    var errorDescription: String? {
        switch self {
        case .invalid: "Could not read the data. The original file has been preserved."
        case .conflict: "This note has changed since you opened it. Save a new copy to preserve those changes."
        case .oversized: "This file is too large. Notes must be no larger than 256 KB."
        }
    }
}

// All workspace writes are serialized here. Notes are app-owned copies, never live external files.
actor Workspace {
    let root: URL
    init(root: URL) { self.root = root }
    static func applicationRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Workspace", isDirectory: true)
    }
    private func prepare() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Notes"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("History"), withIntermediateDirectories: true)
    }
    func conversations() throws -> [Conversation] {
        try prepare()
        let url = root.appendingPathComponent("conversations.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        guard data.count <= 16 * 1024 * 1024 else { throw WorkspaceError.invalid }
        return try JSONDecoder().decode([Conversation].self, from: data)
    }
    func save(_ conversations: [Conversation]) throws {
        try prepare()
        let data = try JSONEncoder().encode(conversations)
        guard data.count <= 16 * 1024 * 1024 else { throw WorkspaceError.invalid }
        try data.write(to: root.appendingPathComponent("conversations.json"), options: .atomic)
    }
    func photoDrafts() throws -> [String: [ChatPhoto]] {
        let file = root.appendingPathComponent("photo-drafts.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: [ChatPhoto]].self, from: Data(contentsOf: file))
    }
    func savePhotoDrafts(_ drafts: [String: [ChatPhoto]]) throws {
        try prepare()
        try JSONEncoder().encode(drafts).write(to: root.appendingPathComponent("photo-drafts.json"), options: .atomic)
    }
    func localVault() -> VaultStore {
        VaultStore(root: root.appendingPathComponent("Notes"), identity: "local", name: "On this device", history: root.appendingPathComponent("History"))
    }
    func setupNotice() throws -> VaultSetupNotice? {
        let url = root.appendingPathComponent("vault-setup.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(VaultSetupNotice.self, from: Data(contentsOf: url))
    }
    func saveSetupNotice(_ notice: VaultSetupNotice) throws {
        try prepare()
        try JSONEncoder().encode(notice).write(to: root.appendingPathComponent("vault-setup.json"), options: .atomic)
    }

    func selection() throws -> VaultSelection? {
        let url = root.appendingPathComponent("vault.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(VaultSelection.self, from: Data(contentsOf: url))
    }
    func knownSelections() throws -> [VaultSelection] {
        let url = root.appendingPathComponent("vaults.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([VaultSelection].self, from: Data(contentsOf: url))
    }
    func select(_ selection: VaultSelection?) throws {
        try prepare()
        let url = root.appendingPathComponent("vault.json")
        if let selection {
            var known = try knownSelections().filter { $0.id != selection.id }
            known.append(selection)
            try JSONEncoder().encode(known).write(to: root.appendingPathComponent("vaults.json"), options: .atomic)
            try JSONEncoder().encode(selection).write(to: url, options: .atomic)
        }
        else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
