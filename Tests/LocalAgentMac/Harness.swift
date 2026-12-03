import Foundation

struct ModelFixtureTools: AgentToolExecuting {
    let notes: VaultTools
    init(vault: VaultStore) { notes = VaultTools(vault: vault) }
    var lease: ToolLease { notes.lease }
    var toolNames: Set<String> { ["list_notes", "read_note", "write_note", "web_search", "web_open"] }
    func cancel() { notes.cancel() }
    func execute(id: String, name: String, arguments: Data, deadline: Date) async -> ToolReply {
        // Note tests use the production web-enabled prompt but must not send note
        // fixtures to any website. An unexpected web call fails the regression.
        if name.hasPrefix("web_") { return ToolReply(success: false, text: "Web is not needed for this note task.") }
        return await notes.execute(id: id, name: name, arguments: arguments, deadline: deadline)
    }
}

actor ToolRecord {
    private var completed: [ToolActivity] = []
    func record(_ event: ToolActivity) { if event.state != .running { completed.append(event) } }
    func snapshot() -> [ToolActivity] { completed }
}

struct RegressionFailure: Error, CustomStringConvertible { let description: String }

@main struct LocalAgentRegression {
    static func report(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }

    static func main() async throws {
        guard CommandLine.arguments.count == 3 else {
            throw RegressionFailure(description: "Usage: LocalAgentRegression MANIFEST STORAGE_DIRECTORY")
        }
        let model = LocalModelStore(storageDirectory: URL(fileURLWithPath: CommandLine.arguments[2]),
                                    manifestURL: URL(fileURLWithPath: CommandLine.arguments[1]))
        var failures: [String] = []
        for language in ["ru", "en"] {
            for round in 1...2 {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("Harnesser-local-regression-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: root) }
                let vault = VaultStore(root: root, identity: "fixture", name: "Fixture", history: root.appendingPathComponent(".history"))
                let path = language == "ru" ? "Поездка-\(round).md" : "Garden-\(round).md"
                let source = language == "ru"
                    ? "# Поездка\nКупить билеты в Прагу.\nКод: \(UUID().uuidString)\n"
                    : "# Garden\nWater the flowers.\nToken: \(UUID().uuidString)\n"
                let marker = "CHECK_" + UUID().uuidString
                _ = try await vault.write(path: path, text: source, expectedRevision: nil)
                _ = try await vault.write(path: "Unrelated.md", text: "Do not change this note.\n", expectedRevision: nil)
                let request = language == "ru"
                    ? "Найди заметку о поездке, прочитай её и добавь в конце ровно эту новую строку (без кавычек): «\(marker)». Весь исходный текст сохрани без изменений. Ответь по-русски."
                    : "Find the Garden note, read it, and append exactly this new line (without quotes): \"\(marker)\". Preserve all existing text exactly. Reply in English."
                do {
                    let data = try JSONSerialization.data(withJSONObject: [["role": "user", "text": request]], options: [.sortedKeys])
                    // Match ChatSession's production conversation envelope.
                    let prompt = AssistantContext.prompt(provider: "Local model", vaultName: "Fixture", transcript: String(decoding: data, as: UTF8.self))
                    let record = ToolRecord()
                    let answer = try await model.respond(prompt: prompt, tools: ModelFixtureTools(vault: vault), status: { report($0) }, activity: { await record.record($0) })
                    let events = await record.snapshot()
                    let actual = try await vault.read(path)
                    let unrelated = try await vault.read("Unrelated.md")
                    let changes = try await vault.changes().filter { $0.path == path && $0.committedAt != nil }
                    let completed = Set(events.filter { $0.state == .succeeded }.map(\.name))
                    guard completed.isSuperset(of: ["list_notes", "read_note", "write_note"]),
                          events.allSatisfy({ $0.state == .succeeded }), events.count <= 5,
                          actual.text.hasPrefix(source),
                          actual.text.trimmingCharacters(in: .newlines).hasSuffix(marker),
                          actual.text.components(separatedBy: marker).count == 2,
                          unrelated.text == "Do not change this note.\n", changes.count == 2,
                          !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw RegressionFailure(description: "File assertion failed. Events: \(events.map { $0.name + ":" + $0.state.rawValue }); commits: \(changes.count); actual: \(actual.text.debugDescription); source: \(source.debugDescription); marker: \(marker); answer: \(answer)")
                    }
                    report("PASS \(language)-\(round): \(events.map(\.name).joined(separator: " -> ")); original preserved; one committed edit")
                    // Test a distinct editing operation using the same production runtime.
                    let replacement = language == "ru" ? "Купить билеты в Брно." : "Water the roses."
                    let old = language == "ru" ? "Купить билеты в Прагу." : "Water the flowers."
                    let edit = language == "ru"
                        ? "Прочитай \(path) и замени только строку «\(old)» на «\(replacement)». Сохрани остальные символы без изменений."
                        : "Read \(path) and replace only '\(old)' with '\(replacement)'. Preserve all other characters exactly."
                    _ = try await model.respond(prompt: edit, tools: ModelFixtureTools(vault: vault), status: { _ in }, activity: { _ in })
                    let updated = try await vault.read(path)
                    guard updated.text == actual.text.replacingOccurrences(of: old, with: replacement) else {
                        throw RegressionFailure(description: "Exact replacement failed")
                    }
                    report("PASS \(language)-\(round)-replace: exact targeted edit")
                    if round == 1 {
                        let readOnly = language == "ru" ? "Прочитай \(path) и кратко перескажи содержание. Не меняй файлы." : "Read \(path) and summarize it briefly. Do not change any files."
                        let readRecord = ToolRecord()
                        let before = try await vault.changes().count
                        _ = try await model.respond(prompt: readOnly, tools: ModelFixtureTools(vault: vault), status: { _ in }, activity: { await readRecord.record($0) })
                        let readEvents = await readRecord.snapshot()
                        let after = try await vault.read(path)
                        let afterCount = try await vault.changes().count
                        guard after.text == updated.text, afterCount == before,
                              !readEvents.contains(where: { $0.name == "write_note" }) else {
                            throw RegressionFailure(description: "Read-only request changed a file")
                        }
                        report("PASS \(language)-read-only: no write call or file change")
                    }
                } catch {
                    let failure = "\(language)-\(round): \(error)"
                    failures.append(failure); report("FAIL \(failure)")
                }
            }
        }
        guard failures.isEmpty else { exit(1) }
        report("PASS: eight real-model edits and two read-only checks")
    }
}
