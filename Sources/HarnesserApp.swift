import SwiftUI
import UniformTypeIdentifiers

@main
struct HarnesserApp: App {
    var body: some Scene { WindowGroup { WorkspaceView() } }
}

struct RuntimeView: View {
    let session: ChatSession
    @State private var account = AccountProbe.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        RuntimeScreen(accountStatus: account.status, code: account.code, loginURL: account.loginURL,
                      accountRunning: account.running, chatRunning: ChatSession.shared.running,
                      signedIn: account.signedIn,
                      onSignIn: { account.start() },
                      onSignOut: { Task { await account.refresh(logout: true) } },
                      onRefresh: { Task { await account.refresh() } }, session: session)
            .task { await account.refresh() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await account.refresh() } }
            }
    }
}

// Both production and visual regression fixtures render this screen.
struct RuntimeScreen: View {
    let accountStatus: String
    let code: String?
    let loginURL: URL?
    let accountRunning: Bool
    let chatRunning: Bool
    let signedIn: Bool?
    let onSignIn: () -> Void
    let onSignOut: () -> Void
    let onRefresh: () -> Void
    var session: ChatSession? = nil
    private var busy: Bool { accountRunning || chatRunning }

    var body: some View {
        NavigationStack {
            Form {
                if let session {
                    Section("Notes") {
                        NavigationLink("Notes & sync") { VaultSettingsView(session: session) }
                    }
                }
                Section("Codex · ChatGPT account") {
                    Text(accountStatus).textSelection(.enabled)
                    if accountRunning { ProgressView("Checking account access…") }
                    if code != nil, loginURL != nil {
                        DeviceSignInView(code: code, url: loginURL)
                    }
                    if loginURL == nil {
                        Button(action: signedIn == true ? onSignOut : signedIn == false ? onSignIn : onRefresh) {
                            Label(signedIn == true ? "Sign out" : signedIn == false ? "Sign in" : "Retry account check",
                                  systemImage: signedIn == true ? "rectangle.portrait.and.arrow.right" : "person.badge.key")
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("account-action")
                    }
                    if signedIn != true {
                        Text("Sign in verifies Codex with one model request using your subscription. Your notes are not included.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section { NavigationLink("Dictation", destination: DictationSettingsView()) }
                Section("Local models") {
                    NavigationLink("Manage models", destination: ModelLibraryView())
                    Text("Choose a model, download it, or free storage by deleting its files. Local inference works offline; web research needs internet.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        }
    }
}


struct VaultSettingsView: View {
    let session: ChatSession
    @State private var selectingFolder = false
    @State private var enableCloud = false
    private var locked: Bool { session.running || session.connecting || session.savingNote }

    var body: some View {
        Form {
            Section("Current vault") {
                Label(session.vaultName, systemImage: "folder")
                Text(session.syncState.label).font(.caption).foregroundStyle(.secondary)
                if session.connecting { ProgressView("Connecting folder…") }
                Button("Connect Obsidian vault / folder", systemImage: "folder.badge.plus") { selectingFolder = true }.disabled(locked)
                Button("On this device", systemImage: "iphone") { Task { await session.connect(nil) } }.disabled(locked)
            }
            Section("Sync") {
                if session.vaultID == "local" {
                    Button("Enable iCloud for these notes", systemImage: "icloud") { enableCloud = true }.disabled(locked)
                }
                Button("Refresh files and sync status", systemImage: "arrow.clockwise") { Task { await session.refresh() } }.disabled(locked)
                Text("Notes are edited in the connected folder. iCloud Drive sync is managed by Apple; the status reflects available file metadata.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !session.cloudConflicts.isEmpty {
                Section("Conflicting files") {
                    ForEach(session.cloudConflicts, id: \.self) { path in
                        Label(path, systemImage: "exclamationmark.icloud").font(.caption).textSelection(.enabled)
                    }
                    Text("Editing these files is paused to preserve all versions. Preserve and compare both versions before resolving them, then refresh.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Notes & sync").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first { Task { await session.connect(url) } }
            case .failure(let error): session.error = error.localizedDescription
            }
        }
        .confirmationDialog("Enable iCloud for these notes?", isPresented: $enableCloud, titleVisibility: .visible) {
            Button("Copy to iCloud and connect") { Task { await session.enableCloudVault() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Harnesser will copy and verify your local files in its iCloud vault, then connect it. Local originals stay on this device. Existing cloud files are never overwritten on conflict.")
        }
    }
}
