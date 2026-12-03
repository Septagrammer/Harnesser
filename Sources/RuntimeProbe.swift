import Foundation

struct ProbeReport: Sendable {
    let exitCode: Int32
    let output: String
    let errors: String
    var protocolResponded: Bool {
        output.split(separator: "\n").contains { line in
            guard let data = String(line).data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  value["id"] as? Int == 1,
                  let result = value["result"] as? [String: Any],
                  result["userAgent"] as? String != nil else { return false }
            return true
        }
    }
    var accountReadSucceeded: Bool {
        output.split(separator: "\n").contains { line in
            guard let data = String(line).data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  value["id"] as? Int == 2,
                  let result = value["result"] as? [String: Any] else { return false }
            return result["account"] is NSNull && result["requiresOpenaiAuth"] as? Bool == true
        }
    }
    var succeeded: Bool { exitCode == 0 && protocolResponded && accountReadSucceeded }

    // This probe deliberately never unlocks editing capabilities.
    var deviceReady: Bool { false }
}

enum RuntimeProbe {
    static var isNative: Bool {
        #if HARNESSER_NATIVE
        true
        #else
        false
        #endif
    }
    static func run() async -> ProbeReport {
        await Task.detached(priority: .userInitiated) {
            do {
                let home = FileManager.default.temporaryDirectory.appendingPathComponent("harnesser-probe-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: home) }
                #if HARNESSER_NATIVE
                guard let raw = harnesser_native_probe(home.path) else {
                    return ProbeReport(exitCode: -1, output: "", errors: "Native probe returned no result")
                }
                defer { harnesser_native_free(raw) }
                let response = String(cString: raw)
                let report = ProbeReport(exitCode: response.hasPrefix("NATIVE_ERROR:") ? 1 : 0,
                    output: response.hasPrefix("NATIVE_ERROR:") ? "" : response,
                    errors: response.hasPrefix("NATIVE_ERROR:") ? response : "")
                print("HARNESSER_NATIVE_PROBE: \(response)")
                return report
                #else
                guard let binary = Bundle.main.url(forResource: "codex", withExtension: nil) else {
                    return ProbeReport(exitCode: -1, output: "", errors: "Codex binary missing. Run Scripts/prepare-probe.sh.")
                }
                let input = home.appendingPathComponent("input.jsonl")
                let output = home.appendingPathComponent("output.jsonl")
                let errors = home.appendingPathComponent("errors.txt")
                let request = """
                {"id":1,"method":"initialize","params":{"clientInfo":{"name":"harnesser_probe","version":"0.1.0"}}}
                {"method":"initialized"}
                {"id":2,"method":"account/read","params":{"refreshToken":false}}

                """
                try Data(request.utf8).write(to: input)
                let code = harnesser_probe(binary.path, home.path, input.path, output.path, errors.path)
                let report = ProbeReport(exitCode: code,
                    output: (try? String(contentsOf: output, encoding: .utf8)) ?? "",
                    errors: (try? String(contentsOf: errors, encoding: .utf8)) ?? "")
                print("HARNESSER_PROBE exit=\(code) protocol=\(report.protocolResponded) deviceReady=false")
                print(report.output)
                print(report.errors)
                return report
                #endif
            } catch {
                return ProbeReport(exitCode: -1, output: "", errors: error.localizedDescription)
            }
        }.value
    }
}
