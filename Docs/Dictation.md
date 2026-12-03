# Local dictation

Dictation is an input method, independent of the selected chat agent. Microphone → Stop → local transcription → editable composer text. It never sends a message automatically and never uploads audio. App-owned controls are English; recognized speech is not translated.

## Runtime and model

The implementation follows Dictator's Whisper approach and explicitly enables language detection with the transcription task. WhisperKit 1.1.1 is pinned: Dictator's 0.18.0 depends on swift-transformers 1.1.x, incompatible with Harnesser's MLX 1.2.x dependency. The selected compressed multilingual model is `openai_whisper-large-v3-v20240930_626MB`, from `argmaxinc/whisperkit-coreml`, pinned to `0f63a7800b00dd0226abd051b906c246e1907482`. Model artifacts total 626,718,238 bytes; tokenizer files are additional. Setup is explicit in Settings → Dictation or on first microphone tap. No API key or subscription is required for speech recognition.

Download progress, measured network speed and Cancel share one compact row in Settings and chat. The SDK snapshot percentage is file-weighted, not byte-weighted; throughput comes directly from its network downloader. Model preparation is explicit and hides download speed. Invalid samples and stale callbacks are ignored.

The SDK downloads model artifacts; a revision-specific ready marker is written only after Core ML and tokenizer loading succeed. Offline use takes the local folder directly. Repair download is available. Runtime model loading still validates files; a ready marker is not a guarantee against later disk corruption. Tokenizer resolution uses the SDK's model mapping/cache. Do not claim the tokenizer remote revision is independently pinned.

MLX's idle model/cache is released before loading the speech model. The speech model is retained for repeated dictation and unloaded before local chat inference or on an idle memory warning. The first microphone action prepares it before recording; the microphone is not active during that preparation. Long audio retains WhisperKit 1.1.1 VAD chunking with one worker. Dictator’s 8–12 second windows were evaluated on the iPhone but caused omissions in the middle of the mixed-language fixture, so they are not enabled. Quiet finite recordings with a peak of at least 0.001 are admitted (previously greater than 0.01); this is a signal gate, not a speech classifier. Non-finite samples and silence are rejected before inference. Admitted quiet recordings below 0.01 peak are amplified in memory toward 0.1 peak with gain capped at 100; the source file stays intact. Admission alone allowed the quiet fixture but distorted its English terms, so the live regression also checks recognition after amplification. Two-second completion and perfect code-switch recognition are not guaranteed and require physical-device measurements.

## Ownership and recovery invariants

- One recording/recognition operation owns the pending audio. States are explicit: idle, permission, preparing, recording, transcribing, downloading, cancelling, result, failed.
- Recording starts only after permission and successful recorder activation. A timer reads bounded native meter/time state; it does not read files, save drafts or decode audio. Capture is mono AAC at 16 kHz and stops after five minutes.
- Generation identity rejects late async callbacks. Cancellation waits for the decoder/downloader to drain before retry/discard can act on its files.
- Audio is kept in private Application Support, excluded from backup. Failed recognition retains it for retry. Interrupted recording stops the microphone and uses the captured portion; background execution is not promised.
- Successful text is atomically saved and read back before publishing it. Automatic insertion requires the same conversation, vault and unchanged draft; otherwise the result waits for explicit Insert into message. Existing draft text is appended to, never replaced.
- Before removing source audio, insertion writes and verifies a durable last-transcript recovery copy. Settings → Dictation → Recover last dictation restores it for explicit insertion. Only the latest inserted transcript is retained. Explicit Discard removes pending audio/text, not notes or chat history.
- Restart recovers pending text or audio. It never automatically inserts a recovered result into whichever conversation happens to open.
- Sending is blocked while speech work is active. No speech action invokes Codex or a local chat model.

## Verification

`DictationTests` covers destination mismatch, edited drafts, Unicode/mixed-language preservation, durable recovery before audio removal, explicit recovered insertion, failed recognition and cancellation ownership. `testLiveMixedLanguageTranscription` is opt-in (`HARNESSER_LIVE_DICTATION=1`); it downloads the real model and decodes the bundled synthetic Russian/English fixture. The fixture is generated with macOS Milena/Samantha voices and contains Swift code, pull request and GitHub in Russian sentences. It is not a user recording and does not establish real-speaker accuracy.

Permission denial, microphone hardware, Bluetooth interruption, device memory/thermal behavior and long natural speech require physical-device checks. Build/test logs and measured results are recorded after execution; compilation is not proof of recognition quality.


## Verified on 2026-10-18

On the configured iPhone 16 Pro, all seven dictation tests passed, including a real model download/load and mixed-language decoding. Initial setup plus the live test took 101 seconds; decoding the 8.20-second fixture took 2.56 seconds after setup. Output: “Проверь SwiftCode и создай PullRequest на GitHub. Потом запиши результат в заметку. Не отправляй сообщение автоматически.” Both languages survived, but the model merged two English phrases; this is not perfect natural-speech accuracy. Log: `/private/tmp/harnesser-dictation-device-tests.log`.

A vocabulary-prompt experiment dropped English terms from the long fixture. It was removed from production; the strengthened live regression requires Swift, pull and GitHub as well as the final Russian phrase. Screen auto-lock is temporarily inhibited while dictation is active and its previous setting is restored afterward.

A cold-process run measured 65.18 seconds including Core ML loading. Preparation therefore occurs before recording and the model stays resident afterward. This avoids promising a two-second cold start. The earlier 2.56-second result was after model preparation.


Final mixed-language check: cold preparation 75.27 s (before recording), 8.20 s audio → 1.77 s decoding, 38.77 s audio → 3.81 s decoding. All required English terms and the final Russian phrase survived. The model still spells Swift code/Pull request as SwiftCode/PullRequest; text remains editable. This is synthetic speech, not a promise of perfect natural dictation. Log: `/private/tmp/harnesser-dictation-accuracy-device.log`. The full simulator suite passed 66 tests with 8 environment skips; the focused cancellation test also passes when the fake decoder ignores cancellation. Native microphone permission/capture and real-speaker quality remain manual checks.

## Dictator adaptation verification

`DictationTests` covers quiet positive/negative input, invalid/silent input, bounded gain and preservation of ordinary audio. Device-only checks use generated Milena dense speech and the existing mixed-language fixture attenuated to a peak near 0.003, plus silence. The long mixed-language regression now checks its middle as well as its ending, after short windows were found to omit phrases there. No personal recordings are bundled. Results are recorded after device execution.

Final iPhone 16 Pro verification (2026-10-18): both live tests passed with the retained VAD path. Dense Russian (39.14 s) decoded in 4.97 s with middle and final checkpoints intact; quiet mixed speech (8.20 s, peak about 0.003) decoded in 1.38 s with Swift Code, Pull Request and GitHub preserved. The ordinary 38.77 s mixed fixture decoded in 3.93 s and retained the previously omitted middle sentences. Silence was rejected. These timings exclude cold model loading; synthetic tests do not establish natural-speaker or noisy-environment accuracy. Simulator: 11 tests passed, 2 opt-in live tests skipped. Device log: `/private/tmp/harnesser-adapt-device-vad.log`; simulator log: `/private/tmp/harnesser-adapt-tests.log`.
