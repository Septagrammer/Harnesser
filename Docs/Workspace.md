# Vault tools, storage and verification

## Current capabilities

Harnesser embeds Codex app-server as an ARM64 iOS library and signs in with the user's ChatGPT account. `list_notes`, `read_note`, and `write_note` are genuine dynamic tools selected by the model, dispatched through app-server `item/tool/call`, and executed by the native file layer. There is no Mac executor, separate API-key agent, shell tool or simulated tool response.

As of 2026-10-16, both chat and sign-in verification use the embedded runtime's account default model. The previous GPT-5.5 pin is no longer accepted by the phone account and has been removed. Models in the current catalog require code_mode_only. Harnesser now provides an in-process QuickJS code-mode host on iOS, replacing the prohibited subprocess. The actual phone/account passed a real model response plus list_notes/read_note/write_note, with preserved original bytes and a committed journal. See [embedded code-mode boundaries and limits](CodeMode.md).

Each turn uses an ephemeral upstream thread and an explicitly supplied local transcript, bounded to 256 KiB. There is no automatic compaction. Tool activity is retained with the assistant response; durable file changes also have their own journal. Read current files before every edit instead of trusting previous-turn revisions.

## Source of truth and selected directories

The initial local vault remains `Application Support/Workspace/Notes`. Existing notes were not migrated or deleted. `conversations.json` stores local chat history. **Notes → folder menu → Connect folder / iCloud** opens Apple's system folder picker. A selected folder becomes the source of truth: files are opened in place, not imported snapshots. The app acquires security-scoped access for each operation and stores a bookmark. Inaccessible/stale permissions produce an error; reconnect the folder or explicitly choose the local vault.

`vault.json` stores the current selection; `vaults.json` retains identities/bookmarks so reconnecting a previously selected folder can preserve its change history. A replacement folder is read successfully and its metadata committed before switching the UI. Root changes are blocked during an agent turn. Editor notes carry their vault identity; late results cannot open notes under a different selection.

The picker supports iCloud Drive through the system provider; actual iCloud account/provider behavior is still a verification gate. Apple documents this route in [Providing access to directories](https://developer.apple.com/documentation/uikit/providing-access-to-directories) and requires file coordination for external documents in [UIDocumentPickerViewController](https://developer.apple.com/documentation/uikit/uidocumentpickerviewcontroller).

## Shared mutation boundary

`VaultStore` owns reads, searches, writes and undo for both the editor and model tools. It validates relative Markdown paths, bounds depth/size, rejects hidden paths and symlinks, and checks canonical containment. Notes must be UTF-8 and at most 256 KiB. Listing/search visits at most 5,000 items and 16 MiB of note content; results use pages of 100. A limit produces an error rather than silently claiming a complete search.

Every update requires the SHA-256 revision returned by a fresh read. `expected_revision: null` means create-only; it cannot replace an existing note. `NSFileCoordinator` encloses the read/compare/write boundary. Concurrent coordinated writers cannot both commit against one revision. Detected iCloud conflicts are rejected; Harnesser does not choose a winner. Cloud placeholders trigger download/retry rather than being treated as empty files. Permission/offline errors are not treated as missing files. URL metadata caches are cleared before validation, including readback after undo/deletion.

Before a mutation, Harnesser durably writes and verifies a journal containing the path, before-image and intended after-image under `Workspace/History/<vaultID>`. It then atomically replaces the file and verifies readback before recording `committedAt`. If interrupted before confirmation, the journal remains visible as unconfirmed and must be compared with the file. There is no automatic blind retry of writes. Tool call replays return the cached result; reuse of an ID with different arguments is rejected.

**Changes and undo** shows before/after text. Undo only commits when current file contents still match the recorded after-image, so later external edits cannot be overwritten. Undo of a newly created file removes it only after preserving a recovery journal. Undo itself is journaled, allowing another reversal. Old `.md` backups from the initial prototype remain untouched. Recovery journals are local to this installation and are not themselves a vault sync protocol.

## Cancellation, sync and failures

The app uses one serialized embedded runtime, authenticated loopback IPC and per-run callback/tool identities. Stop cancels the native turn and revokes its write lease. Every agent write checks its lease and deadline at the mutation boundary, including after waiting for file coordination. An already-committing write can finish; inspect Changes after cancellation. A native tool deadline is shorter than the bridge's response timeout to prevent delayed file-provider work committing after a reported tool timeout.

The file provider owns iCloud upload/download. Successful local coordinated write/readback does not mean a cloud upload has completed. Conflicts are surfaced; reread and reconcile explicitly. Refresh Notes to see external changes. Continuous file-presenter watching and offline/background sync UX are not implemented.

Import copies files into the selected vault using unique names, never moves its source. On partial failure, already committed copies remain, the failing source is reported and source files stay intact. Repeating an import intentionally creates another copy.

Every user message is saved before a model request. Failed requests retain that message and restore compose text for an explicit retry, which creates a new user message. Received answer text remains visible if final chat persistence fails; copy it before exiting. Unsent compose/editor text remains in memory. Corrupt chat storage produces an error rather than being overwritten as empty history.

Typing and scrolling use in-memory state. File/network work begins at load, selection, refresh, save or send boundaries, never per-frame callbacks. Stable IDs identify messages, notes, calls and changes. The composer has a keyboard dismissal action and dismisses on Send.

## Verification on 2026-09-29

- Actual ChatGPT account login and subscription model reply in iOS 26.5 Simulator.
- Live GPT-5.5 dynamic-tool chain: list notes, create `integration/orion.md`, read it, then revision-checked update adding `[[ideas]]`. Confirmed actual file bytes and journal on disk.
- Manual Changes UI restored the previous bytes of that note.
- Opt-in `LiveAgentTests` exercises the production `ChatSession` → Rust runtime → actual model → all three tools → disk path. It selects a fresh sandbox test folder, preserves an unpredictable original token, checks the appended marker and confirmed journal, then restores the previous selection. This is not an iCloud or external permission test. Fixtures are retained for inspection. It only runs with `HARNESSER_LIVE_AGENT=1` and consumes subscription quota.
- Final verification: 12 tests passed, including the opt-in real-account test; no failures, skips or compiler warnings. Automated coverage includes native handshake, invalid protocol responses, stale edits, undo versus external edit, create-only safety, traversal/symlink rejection, tool dispatch/replay, concurrent coordinated writers, cancellation/expiry, persisted registry and corrupt chat storage.
- Native client-future stack overflow was reproduced on Swift's approximately 544 KiB cooperative-executor stack. The FFI boundary now runs the entire Rust operation on an owned 16 MiB stack, in addition to the Tokio worker stacks. The real production-boundary test passes.

## iCloud test gate

Three disposable Markdown fixtures were created on the Mac at `iCloud Drive/Sidekick Test Vault`: Welcome.md, Projects/Orion.md and Ideas.md. macOS reports them as ubiquitous items; upload completion was not reported by the queried metadata and is not assumed.

The Simulator Settings screen showed **Sign in to access your iCloud data**, and its folder picker exposed only the local location. No real iCloud round-trip has passed yet. Finish Apple Account sign-in and enable iCloud Drive in Simulator, then select **iCloud Drive → Sidekick Test Vault** in Harnesser. Test: search for Orion, read its code, add a small task, verify the resulting bytes on the Mac, edit on the Mac and verify a stale Harnesser save is rejected, then undo an unchanged edit. Do not substitute a copied local folder and label that cloud sync.

Actual external iCloud permissions/downloads/conflicts, background operation, large-vault performance, landscape/Dynamic Type, full Markdown/wiki-link rendering and Keychain integration remain unverified or incomplete. This is an experimental prototype, not a production iPhone release.

## Physical-device deployment on 2026-10-15

Restored the pinned upstream checkout and compiled `codex-app-server` for `aarch64-apple-ios` (Rust 1.95.0). Device and Simulator archives now have separate ignored directories and SDK-conditional Xcode search paths. Invalid build targets fail before modifying upstream. Shell syntax checks and the invalid-target check passed.

Xcode built and signed the app and test bundle for iPhone 16 Pro (iOS 26.6.1). The executable reports Mach-O platform IOS. `devicectl device install app` confirmed installation of `app.sidekick.ios`. After unlocking, 11 device tests passed with zero failures; the opt-in live model test was skipped because the phone is not signed in. The production FFI boundary returned initialize/account-read responses from the embedded runtime. File operation tests covered revision conflicts, cancellation, undo, path validation and persistence. The app was then launched successfully with devicectl. Visual/manual interaction checks remain outstanding. Subscription login, model-driven edits and iCloud round-trip still require verification on the phone. The previous 12-test result applies to Simulator only.

Build warnings: upstream unused import and Xcode interface-orientation configuration warning. The Rust runtime is an unoptimized development build; memory/performance on the phone is unverified.

## Rename verification on 2026-10-15

Harnesser replaces the former Sidekick branding. Native iOS archive rebuilt with renamed FFI exports; Xcode built and signed the renamed application/test targets. Bundle metadata verifies display name/executable Harnesser and unchanged `app.sidekick.ios` identity. Workspace/VaultStore implementation and persistent paths are unchanged. The renamed app was installed over the existing bundle on iPhone. After unlock, 11 renamed device tests passed with zero failures, including the native runtime/FFI handshake; the opt-in live-model test was skipped. This does not verify a new live-model or iCloud round-trip.

## Sign-in controls on 2026-10-16

Chat and Runtime share `DeviceSignInView`: a full-width, high-contrast sign-in page button and an explicit Copy code button. Only a tap writes the current code to the pasteboard; the copied confirmation resets when the code changes. Clipboard content is local-only with a ten-minute expiration. No clipboard/network work runs during rendering or scrolling. Existing auth validation and credential storage are unchanged.

Device build and 12 tests passed (one opt-in live-model test skipped), including a real UIPasteboard round-trip with two different codes using the same clipboard operation as the button. The user confirmed that account sign-in already works. A fresh interactive sign-in and visual checks across appearance/accessibility configurations remain unverified; an existing account was not signed out to test presentation.


## Runtime presentation verification on 2026-10-16

The account section precedes engine diagnostics. Raw protocol output is collapsed by default. `ProbeReport.succeeded` requires a zero exit code plus valid initialize and isolated account/read responses; incomplete output never displays success. A green success describes only the local engine, while failed checks display a red failure with retry guidance. Expected `account: null` from the temporary probe home is explained separately from real authentication. Shared primary controls use explicit white-on-purple colors in both appearances.

The physical iPhone suite passed 14 tests, with one opt-in live-model test skipped. Regression cases include two valid agents, nonzero exits, incomplete responses and malformed output. Five on-device render attachments were inspected: dark success, light idle, light failure, dark loading and accessibility3. Sign-in controls are visible near the top at normal text size; large text requires scrolling. These are production-view render fixtures, not end-to-end browser/tap or scroll tests. Clipboard round-trips passed. Landscape, interactive large-text scrolling, and a new browser sign-in remain unverified. The updated app was launched on the phone; account data and storage paths are unchanged.


## Interface language

Harnesser uses English for all app-owned controls, accessibility labels, statuses, errors, and new conversation/note defaults. English is the declared development language. User-authored notes, existing conversation titles, model responses, and external provider/system messages are not translated or rewritten. Language changes do not migrate stored data or change authentication.

English UI verification (2026-10-16): no Cyrillic remains in app/test Swift sources. Device build and 14 tests passed; the opt-in live-model test was skipped. English diagnostics render captures were inspected in light, dark and accessibility3 configurations. The updated app was launched on iPhone. Other translated screens were reviewed in source; their complete interactive flows were not repeated for this text-only change.


## Phone model regression on 2026-10-16

The reported unsupported-model error came from a hardcoded gpt-5.5 chat override while account verification used the runtime default. Both entry points now use the same default. Nested provider errors are unwrapped into readable messages without changing retry behavior or discarding input; malformed/unrecognized errors retain their original text.

A real device integration run proved a plain model response (HELLO_OK), then failed three note-tool assertions: no native tools were dispatched, the fixture was unchanged, and no committed journal existed. The selected folder was restored after the test. The device catalog was inspected without copying credentials: all six models require code_mode_only. Do not describe the tool flow as fixed. WebSocket TLS UnknownIssuer retries were also observed before the working HTTPS fallback; certificate validation was not disabled. This was the pre-adaptation failure. Native code-mode support subsequently passed the verification below; the WebSocket trust issue remains open. Local manual editor/file tools remain available.


## Embedded code-mode verified on iPhone, 2026-10-16

All 22 device tests passed with zero skips/failures. The opt-in live test returned HELLO_OK, then the real subscription model invoked list_notes, read_note and write_note against a disposable note. The test verified the unpredictable original token/prefix was preserved, VERIFIED_BY_CODEX was appended, and the write journal was committed. The resulting Proof.md was independently copied back from the phone for inspection. No user vault content was used.

Six interpreter tests passed on the same device: real JavaScript/await tool composition, store/capability isolation, CPU cancellation and recovery, memory/output/failure limits, exec/wait output delivery, and pending-tool cancellation. Existing revision/conflict/undo tests also passed. The installed app was relaunched. This proves the local phone/account note-tool path, not an iCloud round-trip or unrestricted desktop tool compatibility. Timer/media helpers are explicitly unsupported; note tools are fully native and no external executor is used.
