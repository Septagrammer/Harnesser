import SwiftUI
import Observation

@MainActor @Observable
final class ModelLibraryController {
    static let shared = ModelLibraryController()
    private(set) var snapshot: ModelLibrarySnapshot?
    private(set) var operationID: String?
    private(set) var progress = ""
    private(set) var error: String?
    private var task: Task<Void, Never>?
    private(set) var downloadProgress: ModelDownloadProgress?
    private var operationToken: UUID?

    func reload() async {
        do { snapshot = try await LocalModelStore.shared.librarySnapshot() }
        catch { self.error = error.localizedDescription }
    }

    enum Action { case download, select, delete }
    func perform(_ action: Action, id: String) {
        guard task == nil else { return }
        operationID = id
        let token = UUID()
        operationToken = token
        downloadProgress = nil
        error = nil
        progress = "Preparing…"
        task = Task {
            defer { task = nil; operationID = nil; operationToken = nil; downloadProgress = nil }
            do {
                switch action {
                case .download:
                    try await LocalModelStore.shared.downloadModel(id, progress: { value in
                        Task { @MainActor in
                            guard self.operationToken == token,
                                  value.timestamp >= (self.downloadProgress?.timestamp ?? 0) else { return }
                            self.downloadProgress = value
                        }
                    }) { message in
                        await MainActor.run { self.progress = message }
                    }
                    progress = "Download verified."
                case .select:
                    try await LocalModelStore.shared.selectModel(id)
                    progress = "Model selected."
                case .delete:
                    try await LocalModelStore.shared.deleteModel(id)
                    progress = "Download deleted."
                }
            } catch is CancellationError {
                progress = "Download cancelled. Verified files are kept for retry."
            } catch {
                if Task.isCancelled { progress = "Download cancelled. Verified files are kept for retry." }
                else { self.error = error.localizedDescription }
            }
            await reload()
        }
    }

    func cancel() { task?.cancel() }
}

struct ModelLibraryView: View {
    var scope: ModelLibraryScope = .downloaded
    @State private var library = ModelLibraryController.shared
    @State private var deleteTarget: ModelCatalogEntry?
    private var busy: Bool { library.operationID != nil || library.snapshot?.busy == true }

    var body: some View {
        List {
            if scope == .downloaded, let snapshot = library.snapshot,
               snapshot.items.contains(where: { ModelLibraryScope.available.includes($0.installation) }) {
                Section {
                    NavigationLink {
                        ModelLibraryView(scope: .available)
                    } label: {
                        Label("Download more", systemImage: "plus.circle")
                    }
                }
            }
            if library.error != nil || !library.progress.isEmpty || library.operationID != nil {
                Section {
                    if let error = library.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    if !library.progress.isEmpty { Text(library.progress).font(.footnote) }
                    if library.operationID != nil {
                        if let value = library.downloadProgress {
                            ModelDownloadProgressView(value: value)
                        } else { ProgressView("Preparing…") }
                        Button("Cancel download", action: library.cancel)
                    }
                }
            }
            if let snapshot = library.snapshot {
                if !snapshot.items.contains(where: { scope.includes($0.installation) }) {
                    Text(scope == .downloaded ? "No downloaded models yet. Tap Download more to get started." : "All models are downloaded.")
                        .foregroundStyle(.secondary)
                }
                ForEach(snapshot.items.filter { scope.includes($0.installation) }) { item in
                    Section {
                        Text(item.entry.name).font(.headline)
                        Text(item.entry.description).font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button(item.installation == .installed ? "Verify / repair download" : "\(item.installation == .unverified ? "Verify download" : item.installation == .partial ? "Resume download" : "Download") · \(item.entry.size)") {
                                library.perform(.download, id: item.id)
                            }
                            .buttonStyle(.borderless)
                            .disabled(busy)
                            Spacer(minLength: 0)
                            if item.installation != .missing {
                                Button(role: .destructive) { deleteTarget = item.entry } label: {
                                    Image(systemName: "trash").frame(minWidth: 44, minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete download")
                                .disabled(busy)
                            }
                        }
                        Link("Source and license", destination: item.entry.source)
                    }
                }
            } else { ProgressView("Loading model catalog…") }
        }
        .navigationTitle(scope == .downloaded ? "Local models" : "Download models")
        .refreshable { await library.reload() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh status", systemImage: "arrow.clockwise") { Task { await library.reload() } }
                    .disabled(library.operationID != nil)
            }
        }
        .task { await library.reload() }
        .onChange(of: ChatSession.shared.running) { _, _ in Task { await library.reload() } }
        .confirmationDialog("Delete downloaded model?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            if let entry = deleteTarget {
                Button("Delete \(entry.name)", role: .destructive) { library.perform(.delete, id: entry.id); deleteTarget = nil }
                Button("Cancel", role: .cancel) { deleteTarget = nil }
            }
        } message: {
            Text("Your notes and chats will remain. If this model is selected, local chats will require downloading it again or selecting another model.")
        }
    }
}


struct ChatModelPicker: View {
    let session: ChatSession
    @State private var library = ModelLibraryController.shared
    private var busy: Bool { session.running || session.selectingModel || library.operationID != nil || library.snapshot?.busy == true }
    private var title: String {
        guard session.provider == .local else { return session.provider.title }
        guard let item = library.snapshot?.items.first(where: { $0.selected && $0.installation == .installed }) else { return "Choose model" }
        return "\(item.entry.name) · Local"
    }

    var body: some View {
        Menu {
            ForEach(AgentProvider.allCases.filter { $0 != .local }) { provider in
                Button { session.selectProvider(provider) } label: {
                    if session.provider == provider { Label(provider.title, systemImage: "checkmark") }
                    else { Text(provider.title) }
                }
            }
            if let snapshot = library.snapshot {
                ForEach(snapshot.items.filter { $0.installation == .installed }) { item in
                    Button { Task { await session.selectLocalModel(item.id) } } label: {
                        if session.provider == .local && item.selected {
                            Label("\(item.entry.name) · Local", systemImage: "checkmark")
                        } else { Text("\(item.entry.name) · Local") }
                    }
                }
            }
        } label: {
            HStack {
                Text(title)
                if session.selectingModel { ProgressView() }
                else { Image(systemName: "chevron.down").font(.caption) }
            }
        }
        .accessibilityLabel("Model")
        .accessibilityValue(title)
        .disabled(busy)
        .task { await library.reload() }
        .onChange(of: session.running) { _, _ in Task { await library.reload() } }
    }
}


struct ModelDownloadProgressView: View {
    let value: ModelDownloadProgress
    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: value.fraction)
            HStack {
                Text("\(Int(value.fraction * 100))% · \(size(value.completed)) / \(size(value.total))")
                Spacer()
                if value.phase == .verifying { Text("Verifying…") }
                else if let rate = value.bytesPerSecond { Text("\(size(Int64(rate))) / s") }
                else { Text("Connecting…") }
            }.font(.caption).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
