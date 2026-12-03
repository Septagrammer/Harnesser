import Foundation
import Observation

private func receiveAccountEvent(_ raw: UnsafePointer<CChar>?, _ rawID: UnsafePointer<CChar>?) {
    guard let raw, let rawID else { return }
    let text = String(cString: raw)
    let id = String(cString: rawID)
    Task { @MainActor in AccountProbe.shared.receive(text, runID: id) }
}

@MainActor @Observable
final class AccountProbe {
    static let shared = AccountProbe()
    private(set) var running = false
    private(set) var status = "Checking account…"
    private(set) var signedIn: Bool?
    private(set) var code: String?
    private(set) var loginURL: URL?
    private var runID: String?

    func receive(_ text: String, runID: String) {
        guard self.runID == runID, running,
              let data = text.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        switch event["phase"] as? String {
        case "login":
            guard let value = event["url"] as? String, let url = URL(string: value),
                  url.scheme == "https", ["auth.openai.com", "chatgpt.com"].contains(url.host ?? ""),
                  let code = event["code"] as? String, !code.isEmpty else {
                status = "Codex returned an invalid sign-in link. Close the app and retry."
                return
            }
            loginURL = url
            self.code = code
            status = "Open the sign-in page and enter this code."
        case "authenticated":
            signedIn = true
            loginURL = nil
            code = nil
            status = "Signed in. Checking a real model response…"
        case "complete":
            status = "Verified: the model replied HARNESSER_OK using your ChatGPT account."
        default: break
        }
    }

    func didAuthenticate() {
        signedIn = true
        status = "Signed in to ChatGPT."
    }

    func refresh(logout: Bool = false, preserveStatus: Bool = false) async {
        guard !running, !ChatSession.shared.running else { return }
        running = true
        defer { running = false }
        #if HARNESSER_NATIVE
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let home = base.appendingPathComponent("CodexAccount", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            let result = await Task.detached {
                guard let raw = harnesser_account_state(home.path, logout) else { return "Native runtime returned no result." }
                defer { harnesser_native_free(raw) }
                return String(cString: raw)
            }.value
            try applyAccountState(result, logout: logout, preserveStatus: preserveStatus)
        } catch {
            status = "Could not check account: \(error.localizedDescription). Try again."
        }
        #else
        status = "Codex requires the native device build."
        #endif
    }

    func applyAccountState(_ result: String, logout: Bool, preserveStatus: Bool = false) throws {
        struct State: Decodable { let signedIn: Bool }
        guard let data = result.data(using: .utf8), let value = try? JSONDecoder().decode(State.self, from: data) else {
            throw NSError(domain: "Account", code: 1, userInfo: [NSLocalizedDescriptionKey: result])
        }
        signedIn = value.signedIn
        if !preserveStatus {
            status = value.signedIn ? "Signed in to ChatGPT." : "Sign in with your ChatGPT subscription."
        }
    }

    func start() {
        guard !running, !ChatSession.shared.running else { return }
        #if HARNESSER_NATIVE
        let id = UUID().uuidString
        runID = id
        running = true
        code = nil
        loginURL = nil
        status = "Starting local Codex…"
        Task {
            do {
                let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let home = base.appendingPathComponent("CodexAccount", isDirectory: true)
                try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                var protectedHome = home
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try protectedHome.setResourceValues(values)
                let path = home.path
                let result = await Task.detached(priority: .userInitiated) {
                    guard let raw = harnesser_account_probe(path, id, receiveAccountEvent) else { return "Native runtime returned no result." }
                    defer { harnesser_native_free(raw) }
                    return String(cString: raw)
                }.value
                guard runID == id else { return }
                running = false
                code = nil
                loginURL = nil
                status = result
                runID = nil
                await refresh(preserveStatus: true)
            } catch {
                running = false
                status = error.localizedDescription
            }
        }
        #else
        status = "Build the native runtime first."
        #endif
    }
}
