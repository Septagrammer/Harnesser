import Foundation

struct Note: Identifiable, Sendable, Equatable {
    let id: String
    let text: String
    var vaultID: String = "local"
    var revision: String { VaultStore.revision(text) }
    var title: String { text.split(separator: "\n").first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "# ")) } ?? "Untitled" }
}
