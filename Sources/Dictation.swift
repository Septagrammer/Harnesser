import Foundation
import AVFoundation
import UIKit
import Observation
@preconcurrency import WhisperKit
import ArgmaxCore

struct DictationDestination: Equatable, Sendable {
    let conversation: UUID?
    let vault: String
    let draft: String
    func accepts(conversation: UUID?, vault: String, draft: String) -> Bool {
        self.conversation == conversation && self.vault == vault && self.draft == draft
    }
    static func inserting(_ text: String, into draft: String) -> String {
        draft + (draft.isEmpty || draft.last?.isWhitespace == true ? "" : "\n") + text
    }
}

struct DictationFiles: Sendable {
    let root: URL
    init(root: URL? = nil) throws {
        self.root = try root ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("Dictation")
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        var url = self.root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
    var audio: URL { root.appendingPathComponent("pending.m4a") }
    var result: URL { root.appendingPathComponent("pending.txt") }
    var recovery: URL { root.appendingPathComponent("last-transcript.txt") }
    func save(_ text: String) throws {
        try Data(text.utf8).write(to: result, options: .atomic)
        guard try String(contentsOf: result, encoding: .utf8) == text else { throw DictationFailure("Could not save the transcript. Your recording is kept.") }
    }
    func finishInsertion() throws {
        // Keep a durable text recovery copy before removing the audio source.
        let data = try Data(contentsOf: result)
        try data.write(to: recovery, options: .atomic)
        guard try Data(contentsOf: recovery) == data else { throw DictationFailure("Could not save a recovery copy.") }
        try discard()
    }
    func discard() throws {
        for file in [audio, result] where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }
}
struct DictationFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct DictationDownloadProgress: Sendable {
    let fraction: Double
    let bytesPerSecond: Double?
    let preparing: Bool
    let timestamp: TimeInterval

    init(fraction: Double = 0, bytesPerSecond: Double? = nil, preparing: Bool = false,
         timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.fraction = fraction.isFinite ? min(1, max(0, fraction)) : 0
        self.bytesPerSecond = !preparing && bytesPerSecond?.isFinite == true && bytesPerSecond! >= 0 ? bytesPerSecond : nil
        self.preparing = preparing
        self.timestamp = timestamp
    }

    init(_ progress: Progress) {
        // Hub snapshot units count files, not bytes. Use its measured network throughput.
        self.init(fraction: progress.fractionCompleted,
                  bytesPerSecond: progress.userInfo[.throughputKey] as? Double)
    }

    var speedLabel: String {
        guard let bytesPerSecond else { return "Connecting…" }
        return ByteCountFormatter.string(fromByteCount: Int64(min(bytesPerSecond, 1e15)), countStyle: .decimal) + "/s"
    }
}

protocol DictationBackend: Sendable {
    func installed() async -> Bool
    func warmUp() async throws
    func prepare(progress: @escaping @Sendable (DictationDownloadProgress) -> Void) async throws
    func transcribe(_ audio: URL) async throws -> String
}

extension DictationBackend { func warmUp() async throws {} }


/// Signal admission and in-memory gain adapted from Dictator quiet-speech handling.
enum DictationAudio {
    static func accepts(_ samples: [Float]) -> Bool {
        samples.count >= 5_333 && samples.count <= 16_000 * 301
            && samples.allSatisfy(\.isFinite)
            && samples.contains { abs($0) >= 0.001 }
    }

    /// Raise quiet admitted audio before mel extraction; never amplify rejected
    /// silence/invalid input or overwrite the recoverable source recording.
    static func normalized(_ samples: [Float]) -> [Float] {
        guard accepts(samples), let peak = samples.map({ abs($0) }).max(), peak < 0.01 else { return samples }
        let gain = min(100, 0.1 / peak)
        return samples.map { $0 * gain }
    }

}

actor DictationEngine: DictationBackend {
    static let shared = DictationEngine()
    static let variant = "openai_whisper-large-v3-v20240930_626MB"
    static let revision = "0f63a7800b00dd0226abd051b906c246e1907482"
    private var pipe: WhisperKit?
    private var busy = false
    private func base() throws -> URL { try DictationFiles().root.appendingPathComponent("Models") }
    private func folder() throws -> URL { try base().appendingPathComponent("models/argmaxinc/whisperkit-coreml/" + Self.variant) }
    func installed() -> Bool {
        guard let root = try? folder() else { return false }
        return (try? String(contentsOf: root.appendingPathComponent(".ready"), encoding: .utf8)) == Self.variant + "@" + Self.revision
    }
    func prepare(progress: @escaping @Sendable (DictationDownloadProgress) -> Void) async throws {
        guard !busy else { throw DictationFailure("Dictation is busy. Try again when it finishes.") }
        busy = true; defer { busy = false }
        let snapshot = try await HubApiWrapper(downloadBase: base()).snapshot(from: .init(id: "argmaxinc/whisperkit-coreml"), revision: Self.revision, matching: [Self.variant + "/*"], progressHandler: { progress(DictationDownloadProgress($0)) })
        progress(DictationDownloadProgress(fraction: 1, preparing: true))
        let root = snapshot.appendingPathComponent(Self.variant)
        try Task.checkCancellation()
        try await LocalModelStore.shared.releaseForDictation()
        pipe = nil
        try await load(root)
        try Task.checkCancellation()
        try Data((Self.variant + "@" + Self.revision).utf8).write(to: root.appendingPathComponent(".ready"), options: .atomic)
    }
    private func load(_ root: URL) async throws {
        if pipe != nil { return }
        let model = try await WhisperKit(WhisperKitConfig(modelFolder: root.path, tokenizerFolder: base(), verbose: false, prewarm: false, load: false, download: false))
        try await model.loadModels()
        try await model.loadTokenizerIfNeeded()
        pipe = model
    }
    func unload() throws {
        guard !busy else { throw DictationFailure("Wait for dictation to finish before loading a chat model.") }
        pipe = nil
    }
    func warmUp() async throws {
        guard !busy else { throw DictationFailure("Dictation is busy. Try again when it finishes.") }
        guard installed() else { throw DictationFailure("Download the dictation model first.") }
        busy = true; defer { busy = false }
        try await LocalModelStore.shared.releaseForDictation()
        try Task.checkCancellation()
        try await load(folder())
        try Task.checkCancellation()
    }
    func transcribe(_ audio: URL) async throws -> String {
        guard !busy else { throw DictationFailure("Dictation is busy. Try again when it finishes.") }
        guard installed() else { throw DictationFailure("Download the dictation model in Settings → Dictation first.") }
        busy = true; defer { busy = false }
        try Task.checkCancellation()
        let captured = try AudioProcessor.loadAudioAsFloatArray(fromPath: audio.path)
        guard DictationAudio.accepts(captured) else {
            throw DictationFailure("No clear speech detected. Retry or discard the recording.")
        }
        let samples = DictationAudio.normalized(captured)
        try await LocalModelStore.shared.releaseForDictation()
        try await load(folder())
        guard let pipe else { throw DictationFailure("Could not load the dictation model.") }
        // Explicit auto-detection matters with usePrefillPrompt, otherwise WhisperKit
        // can default to English. Transcribe preserves language instead of translating.
        let options = DecodingOptions(task: .transcribe, language: nil, temperature: 0,
            temperatureFallbackCount: 2, usePrefillPrompt: true, detectLanguage: true,
            skipSpecialTokens: true, withoutTimestamps: true, windowClipTime: 0.3,
            concurrentWorkerCount: 1, chunkingStrategy: .vad)
        let results = try await pipe.transcribe(audioArray: samples, decodeOptions: options)
        try Task.checkCancellation()
        let text = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw DictationFailure("No speech recognized. Retry or discard the recording.") }
        return text
    }
}

@MainActor @Observable
final class DictationController: NSObject, AVAudioRecorderDelegate {
    enum Phase: Equatable { case idle, permission, preparing, recording, transcribing, result, failed, downloading, cancelling }
    static let shared = DictationController()
    private(set) var phase: Phase = .idle {
        didSet {
            if active, previousIdleTimerState == nil {
                previousIdleTimerState = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else if !active, let previous = previousIdleTimerState {
                UIApplication.shared.isIdleTimerDisabled = previous
                previousIdleTimerState = nil
            }
        }
    }
    private var previousIdleTimerState: Bool?
    private(set) var available = false
    private(set) var downloadProgress = DictationDownloadProgress()
    private(set) var seconds = 0
    private(set) var level: Float = 0
    private(set) var text = ""
    private(set) var error: String?
    private(set) var destination: DictationDestination?
    private var recorder: AVAudioRecorder?
    private var task: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var generation = UUID()
    private var files: DictationFiles?
    private let engine: any DictationBackend
    var active: Bool { [.permission, .preparing, .recording, .transcribing, .downloading, .cancelling].contains(phase) }
    var hasPending: Bool { phase == .result || phase == .failed }

    override convenience init() { self.init(root: nil, engine: DictationEngine.shared) }
    init(root: URL?, engine: any DictationBackend) {
        self.engine = engine
        super.init()
        do {
            let files = try DictationFiles(root: root); self.files = files
            if FileManager.default.fileExists(atPath: files.result.path) {
                text = try String(contentsOf: files.result, encoding: .utf8); phase = .result
            } else if FileManager.default.fileExists(atPath: files.audio.path) {
                error = "An unfinished recording is available. Retry or discard it."; phase = .failed
            }
        } catch { self.error = error.localizedDescription; phase = .failed }
    }
    func refresh() async { available = await engine.installed() }
    func download() {
        guard !active, !ChatSession.shared.running else { return }
        phase = .downloading; error = nil; downloadProgress = DictationDownloadProgress()
        let token = UUID(); generation = token
        task = Task {
            do {
                try await engine.prepare { value in
                    Task { @MainActor in
                        guard self.generation == token, self.phase == .downloading else { return }
                        guard value.timestamp >= self.downloadProgress.timestamp else { return }
                        self.downloadProgress = value
                    }
                }
                try Task.checkCancellation()
                guard generation == token else { return }
                await refresh(); restorePending()
            } catch {
                guard generation == token else { return }
                self.error = error.localizedDescription; restorePending()
            }
            task = nil
        }
    }
    func start(destination: DictationDestination) {
        guard phase == .idle, !ChatSession.shared.running, available, let files else { return }
        self.destination = destination; error = nil; phase = .permission
        let token = UUID(); generation = token
        task = Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard generation == token, phase == .permission else { return }
            guard allowed else { error = "Allow microphone access in iPhone Settings → Harnesser."; phase = .idle; return }
            do {
                phase = .preparing
                try await engine.warmUp()
                try Task.checkCancellation()
                guard generation == token else { return }
                let audioSession = AVAudioSession.sharedInstance()
                try audioSession.setCategory(.record, mode: .default, options: [.allowBluetooth])
                try audioSession.setActive(true)
                let capture = try AVAudioRecorder(url: files.audio, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
                capture.delegate = self; capture.isMeteringEnabled = true
                guard capture.record(forDuration: 300) else { throw DictationFailure("Could not start the microphone. Try again.") }
                recorder = capture; seconds = 0; level = 0; phase = .recording
                ticker = Task {
                    while !Task.isCancelled, phase == .recording {
                        capture.updateMeters()
                        level = max(0, min(1, (capture.averagePower(forChannel: 0) + 50) / 50))
                        seconds = Int(capture.currentTime)
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
            } catch { releaseMicrophone(); self.error = error.localizedDescription; restorePending() }
            task = nil
        }
    }
    private func releaseMicrophone() {
        ticker?.cancel(); ticker = nil
        recorder?.delegate = nil; recorder?.stop(); recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    func stop() {
        guard phase == .recording else { return }
        releaseMicrophone(); recognize()
    }
    func interrupted() {
        if phase == .recording { stop() }
        else if phase == .permission || phase == .preparing { cancel() }
    }
    func recognize() {
        guard !active || phase == .recording, let files else { return }
        phase = .transcribing; error = nil
        let token = UUID(); generation = token
        task = Task {
            do {
                let value = try await engine.transcribe(files.audio)
                try Task.checkCancellation()
                guard generation == token else { return }
                try files.save(value)
                text = value; phase = .result
            } catch {
                guard generation == token else { return }
                self.error = error.localizedDescription; phase = .failed
            }
            task = nil
        }
    }
    private func restorePending() {
        if !text.isEmpty { phase = .result }
        else if let files, FileManager.default.fileExists(atPath: files.audio.path) { phase = .failed }
        else { phase = .idle }
    }
    func cancel() {
        guard active else { return }
        if phase == .preparing || phase == .transcribing || phase == .downloading || phase == .cancelling {
            phase = .cancelling; task?.cancel()
            return // Wait for the owner to drain before retry/discard can access its files.
        }
        generation = UUID(); task?.cancel(); task = nil; releaseMicrophone()
        error = "Stopped. Any recorded audio is kept for retry."; restorePending()
    }
    func discard() {
        guard !active else { return }
        do { try files?.discard(); text = ""; error = nil; destination = nil; phase = .idle }
        catch { self.error = error.localizedDescription }
    }
    func insert(into session: ChatSession, automatic: Bool) {
        guard phase == .result, !session.running, !text.isEmpty else { return }
        if automatic, destination?.accepts(conversation: session.selected, vault: session.vaultID, draft: session.draft) != true { return }
        do {
            guard let files else { throw DictationFailure("Dictation storage is unavailable.") }
            try files.finishInsertion()
            session.draft = DictationDestination.inserting(text, into: session.draft)
            text = ""; destination = nil; phase = .idle; error = nil
        } catch { self.error = error.localizedDescription }
    }
    func recoverLast() {
        guard phase == .idle, let files else { return }
        do {
            let value = try String(contentsOf: files.recovery, encoding: .utf8)
            try files.save(value); text = value; destination = nil; phase = .result
        } catch { self.error = "No saved dictation is available." }
    }
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            guard self.recorder === recorder, phase == .recording else { return }
            if flag { stop() }
            else { releaseMicrophone(); error = "Recording was interrupted. Retry the saved audio."; phase = .failed }
        }
    }
}
