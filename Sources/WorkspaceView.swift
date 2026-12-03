import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
    @State private var session = ChatSession.shared
    @State private var tab = 0
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TabView(selection: $tab) {
            ChatView(session: session).tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }.tag(0)
            NotesView(session: session, openChat: { tab = 0 }).tabItem { Label("Notes", systemImage: "doc.text") }.tag(1)
            RuntimeView(session: session).tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
        }
        .tint(.primary)
        .task { await session.load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !session.loading, !session.connecting { Task { await session.refresh() } }
        }
        .sheet(isPresented: Binding(get: { session.setupNotice?.acknowledged == false && !session.loading }, set: { _ in })) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 24) {
                    Label("Your notes workspace", systemImage: "folder.badge.person.crop").font(.title2.bold())
                    Text(session.setupNotice?.message ?? "")
                    Text("iOS only lets Harnesser access folders you connect. It cannot detect all existing vaults on your device.").foregroundStyle(.secondary)
                    Button("Continue to Notes") { Task { await session.acknowledgeSetup(); tab = 1 } }
                        .buttonStyle(.borderedProminent)
                }.padding().navigationTitle("Welcome")
            }.interactiveDismissDisabled()
        }
        .alert("Could not complete the action", isPresented: Binding(get: { session.error != nil }, set: { if !$0 { session.error = nil } })) {
            Button("OK") { session.error = nil }
        } message: { Text(session.error ?? "") }
    }
}

struct ChatView: View {
    @Bindable var session: ChatSession
    @State private var history = false
    @FocusState private var composing: Bool
    @State private var savedResponse = false
    @State private var browserPage: ChatBrowserPage?
    private let browser = BrowserReader.shared
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ChatModelPicker(session: session)
                    if session.provider == .apple {
                        Text(AppleAgent.unavailableReason ?? "On-device inference · Web tools use the internet")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Label(session.vaultName, systemImage: "folder").font(.caption).foregroundStyle(.secondary)
                    Text(session.syncState.label).font(.caption).foregroundStyle(.secondary)
                    ForEach(session.current?.messages ?? []) { message in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(message.role == "user" ? "You" : (message.provider ?? .codex).title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            if let photos = message.photos, !photos.isEmpty { ChatPhotoStrip(photos: photos, session: session) }
                            if let activities = message.activities { ToolActivityView(activities: activities) }
                            Text(.init(message.text)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if message.role == "assistant" {
                                Button {
                                    Task { savedResponse = await session.saveNote(nil, text: message.text, asNew: true) }
                                } label: { Label("Save as new note", systemImage: "doc.badge.plus") }.font(.caption).disabled(session.savingNote)
                            }
                        }
                        .padding(message.role == "user" ? 16 : 0)
                        .background(message.role == "user" ? Color.secondary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 18))
                    }
                    if session.running || !session.activities.isEmpty && session.error != nil { ToolActivityView(activities: session.activities) }
                    if browser.needsAttention {
                        Button("Open research page", systemImage: "globe") {
                            composing = false
                            if browser.presentToUser() { browserPage = .research }
                        }.disabled(session.running)
                        Text("Check the website, close it, then ask the assistant to retry.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !session.streaming.isEmpty { Text(session.streaming).textSelection(.enabled) }
                    if session.running {
                        HStack { ProgressView(); Text(session.status).font(.caption).foregroundStyle(.secondary) }
                        DeviceSignInView(code: session.loginCode, url: session.loginURL)
                    }
                }.padding(20)
            }
            .environment(\.openURL, OpenURLAction { url in
                do {
                    let safeURL = try WebAddress.validate(url.absoluteString)
                    composing = false
                    browserPage = .source(safeURL)
                } catch { session.error = error.localizedDescription }
                return .handled
            })
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    DictationControls(session: session)
                    if let note = session.attached {
                        HStack {
                            Label(note.title, systemImage: "paperclip").font(.caption).lineLimit(1)
                            Spacer()
                            Button { session.attached = nil } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Remove note")
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                    if !session.photos.isEmpty { ChatPhotoStrip(photos: session.photos, session: session, editable: true).padding(8) }
                    if session.importingPhotos { ProgressView("Adding photos…").font(.caption).padding(8) }
                    HStack(alignment: .bottom, spacing: 2) {
                        PhotoAttachmentButton(session: session)
                        TextField("Ask \(session.provider.title)…", text: $session.draft, axis: .vertical)
                            .lineLimit(1...6).padding(.vertical, 12).padding(.horizontal, 4)
                            .accessibilityIdentifier("chat-input").autocorrectionDisabled().focused($composing)
                        DictationButton(session: session)
                        Button { if session.running { session.stop() } else { composing = false; session.send() } } label: {
                            Image(systemName: session.running ? "stop.fill" : "arrow.up").font(.headline).frame(width: 44, height: 44)
                        }.buttonStyle(.plain).background(HarnesserPrimaryButtonStyle.color, in: Circle()).foregroundStyle(.white).accessibilityLabel(session.running ? "Stop" : "Send")
                            .disabled(!session.running && (DictationController.shared.active || session.importingPhotos || session.selectingModel || session.loading || !session.canSave || !session.vaultAvailable || (session.provider == .codex && AccountProbe.shared.running) || (session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && session.photos.isEmpty)))
                    }
                    }.padding(6).background(.quaternary, in: RoundedRectangle(cornerRadius: 26))
                }.padding(.horizontal, 16).padding(.vertical, 10).background(.background)
            }
            .navigationTitle("Harnesser").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { composing = false } }
                ToolbarItem(placement: .topBarLeading) { Button { history = true } label: { Image(systemName: "sidebar.left") }.accessibilityLabel("Chat history").disabled(session.running || session.importingPhotos || DictationController.shared.active) }
            }
            .sheet(isPresented: $history) {
                NavigationStack {
                    List(session.conversations) { thread in
                        Button(thread.title) { session.choose(thread.id); history = false }
                    }.overlay { if session.conversations.isEmpty { ContentUnavailableView("No conversations yet", systemImage: "bubble.left") } }
                    .navigationTitle("Conversations")
                    .toolbar { Button("Close") { history = false } }
                }
            }
            .sheet(item: $browserPage, onDismiss: { browser.endPresentation() }) { page in
                switch page {
                case .source(let url): SourceBrowserView(url: url).ignoresSafeArea()
                case .research:
                    NavigationStack {
                        ResearchBrowserView()
                            .navigationTitle("Research page").navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { browserPage = nil } } }
                    }
                }
            }
            .onChange(of: session.selected) { _, _ in browser.clearAttention() }
            .alert("Note saved", isPresented: $savedResponse) { Button("OK", role: .cancel) {} }
        }
    }
}

private struct NoteDraft: Identifiable {
    let id = UUID()
    let original: Note?
    let text: String
    let folder: String
    let vaultID: String
}
struct NotesView: View {
    @Bindable var session: ChatSession
    let openChat: () -> Void
    @State private var editor: NoteDraft?
    @State private var importing = false
    @State private var showChanges = false
    @State private var query = ""
    @State private var folder = ""
    @State private var rows: [VaultItem] = []
    @State private var opening = false
    private var locked: Bool { session.running || session.connecting || session.savingNote || opening }
    private var viewKey: String { session.vaultID + "|" + String(session.indexVersion) + "|" + folder + "|" + query }
    var body: some View {
        NavigationStack {
            List {
                if opening { ProgressView("Opening note…") }
                Section {
                    ForEach(rows) { item in browserRow(item) }
                    if rows.isEmpty, !session.loading {
                        Text(query.isEmpty ? "This folder is empty. Create a note or connect a vault in Settings → Notes & sync." : "No matching paths in this folder.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .task(id: viewKey) {
                let index = session.vaultIndex, currentFolder = folder, currentQuery = query
                let prepared = await Task.detached { index.visible(folder: currentFolder, query: currentQuery) }.value
                guard !Task.isCancelled else { return }
                rows = prepared
            }
            .onChange(of: session.vaultID) { _, _ in folder = ""; query = ""; rows = []; editor = nil }
            .refreshable { await session.refresh() }
            .searchable(text: $query, prompt: "Search file and folder names")
            .navigationTitle(folder.isEmpty ? "Notes" : String(folder.split(separator: "/").last ?? "Notes"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !folder.isEmpty {
                        Button("Back to parent folder", systemImage: "chevron.left") {
                            rows = []; folder = folder.split(separator: "/").dropLast().joined(separator: "/"); query = ""
                        }.labelStyle(.iconOnly).disabled(opening || session.connecting)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Import copies", systemImage: "square.and.arrow.down") { importing = true }
                        Button("Changes and undo", systemImage: "clock.arrow.circlepath") { showChanges = true }
                    } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Note actions").disabled(locked)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editor = NoteDraft(original: nil, text: "", folder: folder, vaultID: session.vaultID) }
                    label: { Image(systemName: "plus") }.accessibilityLabel("Create note").disabled(locked || !session.vaultAvailable)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, UTType(filenameExtension: "md") ?? .plainText], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await session.importNotes(urls) }
                case .failure(let error): session.error = error.localizedDescription
                }
            }
            .sheet(isPresented: $showChanges) { ChangesView(session: session) }
            .sheet(item: $editor) { item in
                NoteEditor(session: session, original: item.original, initialText: item.text, openChat: openChat,
                           folder: item.folder, vaultID: item.vaultID)
            }
        }
    }
    @ViewBuilder private func browserRow(_ item: VaultItem) -> some View {
        if item.kind == .attachment {
            Label(item.name, systemImage: "paperclip").foregroundStyle(.secondary)
                .accessibilityHint("Attachment. Preview is not supported yet.")
        } else {
            Button { open(item) } label: {
                HStack {
                    Image(systemName: item.kind == .folder ? "folder" : "doc.text")
                    VStack(alignment: .leading) {
                        Text(item.name).lineLimit(2)
                        if !query.isEmpty { Text(item.path).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if item.kind == .folder { Image(systemName: "chevron.right").font(.caption) }
                }.foregroundStyle(.primary)
            }.disabled(opening || session.connecting)
        }
    }
    private func open(_ item: VaultItem) {
        if item.kind == .folder { rows = []; folder = item.path; query = ""; return }
        opening = true
        let identity = session.vaultID
        Task {
            defer { opening = false }
            if let value = await session.openNote(item.path), identity == session.vaultID {
                editor = NoteDraft(original: value, text: value.text, folder: folder, vaultID: identity)
            }
        }
    }

}
struct NoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    let session: ChatSession
    let openChat: () -> Void
    private let vaultID: String
    @State private var original: Note?
    @State private var text: String
    @State private var savedText: String
    @State private var path: String
    @State private var saving = false
    @State private var preview = false
    @State private var discard = false
    @State private var saved = false
    private var dirty: Bool { text != savedText || original == nil && !text.isEmpty }
    init(session: ChatSession, original: Note?, initialText: String, openChat: @escaping () -> Void,
         folder: String = "", vaultID: String? = nil) {
        self.session = session; self.vaultID = vaultID ?? original?.vaultID ?? session.vaultID
        self.openChat = openChat
        _original = State(initialValue: original); _text = State(initialValue: initialText)
        _savedText = State(initialValue: initialText)
        _path = State(initialValue: original?.id ?? (folder.isEmpty ? "" : folder + "/") + "Untitled.md")
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if original == nil {
                    TextField("Relative path, e.g. Projects/Plan.md", text: $path)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().padding()
                        .accessibilityIdentifier("note-path").disabled(saving)
                } else { Text(path).font(.caption).foregroundStyle(.secondary).padding(8).textSelection(.enabled) }
                if preview { MarkdownPreview(source: text) }
                else { TextEditor(text: $text).font(.system(.body, design: .monospaced)).padding(8).accessibilityIdentifier("note-editor").disabled(saving) }
            }
            .safeAreaInset(edge: .bottom) {
                VStack {
                    if saved && !dirty { Label("Saved", systemImage: "checkmark.circle").font(.caption) }
                    if let error = session.error { Text(error).font(.caption).foregroundStyle(.red) }
                }.padding(8).background(.background)
            }
            .navigationTitle(original?.title ?? "New note").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { if dirty { discard = true } else { dismiss() } }.disabled(saving) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saving ? "Saving…" : "Save") { save(asNew: false) }.disabled(saving || !dirty && original != nil)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button { preview.toggle() } label: { Label(preview ? "Editor" : "Preview", systemImage: preview ? "pencil" : "eye") }
                    Spacer()
                    Button {
                        session.attached = Note(id: original?.id ?? path, text: text, vaultID: vaultID)
                        dismiss(); openChat()
                    } label: { Label(dirty ? "Attach draft" : "Attach to chat", systemImage: "bubble.left") }.disabled(session.running || saving || session.vaultID != vaultID)
                    Menu {
                        Button("Save as new note") { save(asNew: true) }
                    } label: { Image(systemName: "ellipsis.circle") }.disabled(saving)
                }
            }
            .interactiveDismissDisabled(dirty || saving)
            .confirmationDialog("Discard unsaved changes?", isPresented: $discard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
        }
    }
    private func save(asNew: Bool) {
        saving = true
        Task {
            let newPath = asNew ? path.split(separator: "/").dropLast().map(String.init).joined(separator: "/") : path
            let destination = asNew ? (newPath.isEmpty ? "" : newPath + "/") + UUID().uuidString + ".md" : path
            if let result = await session.persistNote(original, text: text, asNew: asNew,
                                                      newPath: destination, expectedVaultID: vaultID) {
                original = result; savedText = result.text; path = result.id; saved = true
            }
            saving = false
        }
    }
}

struct ToolActivityView: View {
    let activities: [ToolActivity]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(activities) { activity in
                Label {
                    VStack(alignment: .leading) {
                        Text(activity.name + (activity.path.map { " · " + $0 } ?? ""))
                        if let detail = activity.detail { Text(detail).foregroundStyle(.red) }
                        ForEach(activity.sources ?? [], id: \.self) { url in
                            Link(url.host ?? url.absoluteString, destination: url).lineLimit(1)
                        }
                    }
                } icon: {
                    Image(systemName: activity.state == .running ? "ellipsis.circle" : activity.state == .succeeded ? "checkmark.circle" : "exclamationmark.circle")
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
struct ChangesView: View {
    @Environment(\.dismiss) private var dismiss
    let session: ChatSession
    @State private var undoing = false
    @State private var selected: VaultChange?
    var body: some View {
        NavigationStack {
            List(session.changes) { change in
                DisclosureGroup {
                    if change.committedAt == nil { Text("The write could not be confirmed. Check the file contents before trying again.").foregroundStyle(.orange).font(.caption) }
                    Text("Before").font(.caption.bold())
                    Text(change.before ?? "File did not exist").font(.caption.monospaced()).textSelection(.enabled)
                    Text("After").font(.caption.bold())
                    Text(change.after ?? "File deleted during undo").font(.caption.monospaced()).textSelection(.enabled)
                    Button("Undo this change") { selected = change }.disabled(undoing || session.running)
                } label: {
                    VStack(alignment: .leading) { Text(change.path); Text(change.date, style: .time).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .overlay { if session.changes.isEmpty { ContentUnavailableView("No changes yet", systemImage: "clock.arrow.circlepath") } }
            .safeAreaInset(edge: .bottom) { if let error = session.error { Text(error).font(.caption).foregroundStyle(.red).padding() } }
            .navigationTitle("Changes")
            .toolbar { Button("Close") { dismiss() } }
            .confirmationDialog("Restore the previous contents? You can only undo if the file has not changed since.", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), titleVisibility: .visible) {
                Button("Undo", role: .destructive) {
                    guard let change = selected else { return }
                    undoing = true
                    Task { await session.undo(change); undoing = false; selected = nil }
                }
            }
        }
    }
}
