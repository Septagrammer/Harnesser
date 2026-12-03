import Foundation

// Unwrap structured provider errors at the presentation boundary without changing retry semantics.
enum CodexErrorMessage {
    static func display(_ raw: String) -> String {
        guard raw.utf8.count <= 1024 * 1024 else { return "Codex returned an oversized error. Please try again." }
        var current = raw
        for _ in 0..<4 {
            guard let data = current.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let next = [object["message"], object["detail"]].compactMap({ $0 as? String }).first,
                  !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { break }
            current = next
        }
        return current
    }
}
