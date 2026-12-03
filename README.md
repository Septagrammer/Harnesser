# Harnesser

A proposed standalone iPhone client for Codex and a local Markdown vault.

## Product direction

- ChatGPT account sign-in and subscription-backed Codex, not a separate API-key agent.
- No always-on Mac, remote host, or hosted relay executing local tools.
- Mobile chat, thread list, streamed actions, reviewable diffs, and a Markdown workspace with wiki links.
- An Obsidian-compatible editor, not an embedded copy of the proprietary Obsidian app.

## Current scope

The embedded Codex engine, actual ChatGPT subscription login and real model replies have passed in iOS 26.5 Simulator. The app includes streamed chat, local history, a Markdown editor, folder selection, and genuine model-driven search/read/write tools with revision checks, a change journal and undo. The current account default model now runs through an embedded QuickJS code-mode provider on iOS, with no child process. On 2026-10-16 the real iPhone/account passed text response, model-driven note search/read/write and durable-journal verification. See [code-mode limits and architecture](Docs/CodeMode.md).

This is an experimental iOS prototype. The iCloud-capable folder picker is implemented, but the Simulator needs Apple Account sign-in before a real cloud round-trip can be verified. The user's live Obsidian vault has not been selected or modified. A native iPhone build was installed on iPhone 16 Pro on 2026-10-15; launch and 11 device tests passed, including the native runtime handshake. Account login, model response and the live note-tool regression now pass on the phone with the embedded code-mode provider; all 22 device tests passed. See [workspace semantics and verification](Docs/Workspace.md).

## Build the native experiment

Requires Xcode, XcodeGen, Rust 1.95.0 and the `aarch64-apple-ios-sim` Rust target. Use a dedicated checkout of openai/codex pinned to `33a0f766a647208b471cfbcad889c67fd324ee04`:

```sh
Scripts/build-native.sh /path/to/dedicated-codex-checkout aarch64-apple-ios-sim
Scripts/prepare-native.sh
open Harnesser.xcodeproj
```

Select Harnesser and an ARM64 iPhone Simulator. **Check Codex runtime** is an isolated, unauthenticated probe. **Sign in and test Codex** starts the real device-code login; finish it on the displayed official website. The test sends one subscription-backed prompt and never opens a real vault. Closing the app stops an unfinished check.

For a physical iPhone, build the separate device archive, regenerate the project and use your Apple Development team:

```sh
Scripts/build-native.sh /path/to/dedicated-codex-checkout aarch64-apple-ios
Scripts/prepare-native.sh
xcodebuild -project Harnesser.xcodeproj -scheme Harnesser -destination 'generic/platform=iOS' DEVELOPMENT_TEAM=YOUR_TEAM -allowProvisioningUpdates build
```

Archives live under ignored `Runtime/<target>/` paths. Xcode selects the archive by SDK; an iOS Simulator archive must never be linked into an iPhone build. Building one target preserves the other. The script publishes its symlink only after Cargo succeeds. Install/launch and native handshake are separate checks from subscription login and an actual model-driven edit on the phone.

The native build script adds a diagnostic FFI entry point to the dedicated upstream checkout and exposes its static library through an ignored local symlink. Rebuild after changing `Runtime/harnesser_entry.rs`. No generated binary is committed. The runtime uses two 16 MiB-stack workers to accommodate the measured stack requirements of the unoptimized upstream dispatcher. Production optimization/memory measurements are still required.

The original failed macOS-binary experiment is reproducible with `Scripts/prepare-probe.sh /opt/homebrew/bin/codex`. It uses a different generated Xcode configuration. Run `prepare-native.sh` to return to native mode.

## Invariants

- Runtime, account authentication, model response and local tool execution are separate gates. None may imply the next one passed.
- The isolated runtime probe never reads account credentials or a real vault. The explicit sign-in check stores its own credentials only in the app sandbox, with file protection and backup exclusion; it never copies Mac credentials.
- Every isolated probe owns a fresh temporary directory. The sign-in check owns a persistent app-private home. Native runs are serialized and callbacks carry a run identity; stale events cannot change a newer run. The native bridge uses a loopback-only listener with a fresh bearer capability token per run; lifecycle hardening is still required. The legacy binary probe owns its child process. A failed launch remains a visible failure. The child has a bounded lifetime and is reaped.
- Entry points are the runtime-check button/test and the explicit sign-in-check button. Both are disabled while either UI operation runs; the Rust boundary also serializes executions.
- Scroll presentation uses a completed in-memory report. The scroll hot path contains no I/O, async launches or per-frame collection traversal. Native SwiftUI scrolling is used.
- VaultStore is the shared editor/tool/undo boundary. It coordinates in-place writes in the selected directory, rejects stale revisions and journals originals before atomic replacement. Imports create copies. iCloud synchronization belongs to the system file provider; a local save does not prove upload completion.

See Docs/Feasibility.md for measured results and the next engineering gate.

## Run the live agent regression

Normal tests do not consume subscription quota. With a signed-in test account, run `LiveAgentTests/testSubscriptionAgentSearchReadAndWrite` with the test-runner environment variable `HARNESSER_LIVE_AGENT=1`. It uses the actual model and native tools against a new isolated folder, verifies disk contents and the journal, and restores the prior vault selection. iCloud validation remains a separate manual provider test.

## Rename compatibility

Harnesser was previously named Sidekick. The original installation used `app.sidekick.ios`. With user authorization on 2026-10-17, the new iCloud-capable installation uses `com.septagrammer.harnesser` and container `iCloud.com.septagrammer.harnesser`. This is a separate app sandbox: keep the original installation until its local notes/history are exported or migrated and verified. The new installation requires reconnecting the vault and signing in again. External Obsidian files are not moved. The rename updates branding, Xcode target/module/scheme, FFI names, repository and checkout folder. Existing test-vault and historical build-log paths refer to their original names.
