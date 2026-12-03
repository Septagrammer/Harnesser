import SwiftUI
import AVFoundation

struct DictationControls: View {
    let session: ChatSession
    @State private var dictation = DictationController.shared
    @State private var confirmDiscard = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = dictation.error { Text(error).font(.caption).foregroundStyle(.red) }
            if dictation.phase == .recording {
                HStack(spacing: 12) {
                    Image(systemName: "mic.fill").foregroundStyle(.red)
                    Text(String(format: "%d:%02d", dictation.seconds / 60, dictation.seconds % 60)).monospacedDigit()
                    ProgressView(value: Double(dictation.level)).tint(.red).accessibilityLabel("Microphone level")
                    Button("Stop", systemImage: "stop.fill") { dictation.stop() }.buttonStyle(.borderedProminent)
                    Button("Cancel", systemImage: "xmark") { dictation.cancel() }.labelStyle(.iconOnly)
                }
            } else if dictation.phase == .preparing || dictation.phase == .transcribing || dictation.phase == .permission || dictation.phase == .cancelling {
                HStack {
                    ProgressView(dictation.phase == .preparing ? "Preparing dictation…" : dictation.phase == .cancelling ? "Stopping…" : dictation.phase == .transcribing ? "Transcribing…" : "Waiting for microphone…")
                    Spacer()
                    Button("Cancel") { dictation.cancel() }.disabled(dictation.phase == .cancelling)
                }
            } else if dictation.phase == .downloading {
                DictationDownloadView(progress: dictation.downloadProgress) { dictation.cancel() }
            } else if dictation.hasPending {
                if !dictation.text.isEmpty {
                    Text(dictation.text).font(.callout).lineLimit(4).textSelection(.enabled)
                    Button("Insert into message") { dictation.insert(into: session, automatic: false) }.disabled(session.running)
                } else {
                    Button("Retry dictation") { dictation.recognize() }.disabled(!dictation.available || session.running)
                }
                Button("Discard recording", role: .destructive) { confirmDiscard = true }
            }
        }
        .confirmationDialog("Discard this dictation?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dictation.discard() }
        }
        .onChange(of: dictation.phase) { _, phase in
            if phase == .result { dictation.insert(into: session, automatic: true) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                if dictation.phase == .recording { dictation.interrupted() }
                else if dictation.active { dictation.cancel() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in dictation.interrupted() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { dictation.interrupted() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            if !dictation.active { Task { try? await DictationEngine.shared.unload() } }
        }
        .onDisappear { dictation.interrupted() }
    }
}

struct DictationButton: View {
    let session: ChatSession
    @State private var dictation = DictationController.shared
    @State private var setup = false
    var body: some View {
        Button {
            if dictation.available {
                dictation.start(destination: DictationDestination(conversation: session.selected, vault: session.vaultID, draft: session.draft))
            } else { setup = true }
        } label: {
            Image(systemName: "mic").font(.headline).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Dictate message")
        .disabled(session.running || dictation.active || dictation.hasPending)
        .task { await dictation.refresh() }
        .sheet(isPresented: $setup) { NavigationStack { DictationSettingsView().toolbar { Button("Done") { setup = false } } } }
    }
}

struct DictationSettingsView: View {
    @State private var dictation = DictationController.shared
    var body: some View {
        Form {
            Section {
                Text("Whisper Large v3 Turbo").font(.headline)
                Text("Local speech recognition for Russian, English and mixed speech. Audio stays on this device.")
                Text("Download the speech model once (about 626 MB, plus tokenizer files). Keep Harnesser open during setup. First use may take longer while the model loads.").font(.footnote).foregroundStyle(.secondary)
                if dictation.phase == .downloading {
                    DictationDownloadView(progress: dictation.downloadProgress) { dictation.cancel() }
                } else if dictation.available {
                    Label("Ready for offline dictation", systemImage: "checkmark.circle")
                    Button("Repair download") { dictation.download() }.disabled(dictation.active || ChatSession.shared.running)
                } else {
                    Button("Download dictation model") { dictation.download() }.disabled(dictation.active || ChatSession.shared.running)
                }
                if let error = dictation.error { Text(error).foregroundStyle(.red).font(.caption) }
            }
            Section {
                Text("Tap the microphone in chat, speak, then tap Stop. Review the text before sending. Recording stops after five minutes.").font(.footnote)
                Button("Recover last dictation") { dictation.recoverLast() }.disabled(dictation.phase != .idle)
                Text("An interrupted recording is kept for retry. After insertion, its audio is removed and the latest transcript is kept locally for recovery.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Dictation").navigationBarTitleDisplayMode(.inline)
        .task { await dictation.refresh() }
    }
}

/// One Form row keeps the progress bar, status and cancel control together.
struct DictationDownloadView: View {
    let progress: DictationDownloadProgress
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                if progress.preparing {
                    ProgressView("Preparing model…")
                } else {
                    ProgressView(value: progress.fraction)
                    HStack {
                        Text("\(Int(progress.fraction * 100))%")
                        Spacer()
                        Text(progress.speedLabel)
                    }
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Button("Cancel download", systemImage: "xmark.circle.fill", action: cancel)
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .foregroundStyle(.secondary).frame(minWidth: 44, minHeight: 44)
        }
    }
}
