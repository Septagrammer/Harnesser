import Foundation

struct VaultItem: Identifiable, Sendable, Equatable {
    enum Kind: Sendable { case folder, note, attachment }
    let path: String
    let name: String
    let kind: Kind
    var id: String { path }
}
struct VaultIndex: Sendable {
    let items: [VaultItem]
    let children: [String: [VaultItem]]
    static let empty = VaultIndex(items: [], children: [:])
    init(items: [VaultItem]) {
        self.items = items.sorted {
            if ($0.kind == .folder) != ($1.kind == .folder) { return $0.kind == .folder }
            return $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
        children = Dictionary(grouping: self.items) { item in
            item.path.split(separator: "/").dropLast().joined(separator: "/")
        }
    }
    private init(items: [VaultItem], children: [String: [VaultItem]]) { self.items = items; self.children = children }
    func visible(folder: String, query: String) -> [VaultItem] {
        if query.isEmpty { return children[folder] ?? [] }
        return items.filter { (folder.isEmpty || $0.path.hasPrefix(folder + "/")) && $0.path.localizedCaseInsensitiveContains(query) }
    }
}
