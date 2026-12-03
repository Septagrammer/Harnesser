# Runtime feasibility

Date: 2026-09-28. Repository: Harnesser, branch main.

## Required product gate

A local iPhone runtime, ChatGPT account authentication, a real model response, and a recoverable local Markdown edit must work without a Mac/remote executor. A successful handshake alone is insufficient. Physical-device validation is required before claiming iPhone support.

## Observations

1. Installed Codex 0.156.1 is an ARM64 **macOS** Mach-O (`LC_BUILD_VERSION platform MACOS`, minimum macOS 11.0), not an iOS binary.
2. Harnesser's diagnostic app builds and launches on iPhone 17 Pro / iOS 26.5 Simulator (`46EF8F53-A529-4475-99F5-4A36CA57564D`).
3. Starting that bundled executable with `posix_spawn` from the app returns `EACCES` / `Permission denied (13)`. Executable permission bits are present. This is a failed launch, not a Codex response; it does not prove that all embedding approaches are impossible.
4. Unmodified upstream Codex at `33a0f766a647208b471cfbcad889c67fd324ee04` passes `cargo +1.95.0 check -p codex-app-server --lib --target aarch64-apple-ios-sim --locked` (2m 08s). This checks source compatibility only, not linking, startup, authentication or tools.
5. An experimental FFI entry point in `Runtime/harnesser_entry.rs` exercises upstream app-server inside the app process. Its static-library build, linking into Harnesser, initialization and unauthenticated account query have now passed in Simulator.

## Reproduction

- Standalone binary probe: `Scripts/prepare-probe.sh`, build/run Harnesser, tap Check Codex runtime.
- Source check: `Scripts/check-ios.sh /path/to/codex`.
- In-process experiment: `Scripts/build-native.sh /path/to/dedicated-codex-checkout`, then `Scripts/prepare-native.sh`. The build script modifies only the dedicated experimental checkout and creates a local symlink to the generated static library, excluded from Git.
- Upstream checkout used for this investigation: `/private/tmp/sidekick-codex-upstream` (temporary, not a project dependency to preserve indefinitely).

## Architecture constraints

Upstream command execution uses child processes (`codex-rs/exec-server/src/shell_snapshot.rs`, `utils/pty/src/pty.rs`); the code-mode host has a child-process transport (`code-mode/src/remote_session/connection.rs`). Compiling these paths does not establish their operation in an iOS sandbox.

App-server also exposes experimental `thread/start.dynamicTools`, allowing a host to implement native tools. If embedding and subscription auth work, native coordinated Markdown tools are a possible alternative to shell-based vault operations. This is not yet implemented or verified.

Subscription login is supported by upstream app-server (`account/login/start`, `chatgpt` / `chatgptDeviceCode`). No Mac credentials have been copied. The explicit subscription check obtains its own device-code login; user completion is required.

## Verification to date

- XcodeBuildMCP build/run: passed.
- Three XCTest checks: passed in native mode. The production-boundary test now requires both a genuine initialize response and the expected unauthenticated account/read response. This also covers the debug stack-overflow failure route.
- Manual launch, diagnostic button, visible failure state and retry: checked in Simulator.
- Physical iPhone, background operation, live vault picker and sync: not verified. See the 2026-09-29 update below for account/model/local-edit results.

## References

- https://learn.chatgpt.com/docs/app-server
- https://learn.chatgpt.com/docs/auth
- https://support.apple.com/guide/security/security-of-runtime-process-sec15bfe098e/web

## Native startup investigation

- The static library links into Harnesser for ARM64 iOS Simulator.
- `Arg0DispatchPaths.codex_self_exe` is required even for an embedded startup. The diagnostic supplies the host executable path; this does **not** implement Codex CLI helper modes in the host.
- The native app-server reaches its localhost listener.
- LLDB identified a debug stack overflow while handling the post-initialize request: `MessageProcessor::handle_initialized_client_request`, prologue reserves `0x430000 + 0x240` bytes; the faulting stack probe touches a no-access guard region. The diagnostic runtime now uses two workers with 16 MiB stacks. This is a diagnostic sizing choice, not a measured production memory budget.


## Native protocol result

Verified on iOS 26.5 Simulator: native initialize reports `platformFamily: unix`, `platformOs: ios`, and an iOS user agent; account/read reports `account: null`, `requiresOpenaiAuth: true`. No external executor is involved.

The subscription-check button successfully reached upstream `account/login/start` with `chatgptDeviceCode` and displayed a real one-time login code. User completion and a model response passed on 2026-09-29. Do not store one-time codes in this document.

The signed-in verification uses a read-only ephemeral thread, disables shell/code-mode tools and requests exactly `HARNESSER_OK`. It does not establish local tool or vault compatibility. Authentication is retained in app-private Application Support, excluded from backups and protected until first unlock; the isolated probe still uses temporary storage.

Before any production build: replace diagnostic loopback IPC with authenticated or direct in-process transport, implement deliberate cancellation/shutdown, review upstream subprocess paths and Keychain integration, and validate on a physical iPhone.

## 2026-09-29: subscription gate passed

The actual user completed ChatGPT device-code authorization. The embedded engine returned `SIDEKICK_OK`, completing the subscription gate in Simulator. The first chat/editor prototype subsequently passed a real model response and recoverable local note editing. Six automated tests pass. See Workspace.md for current ownership semantics and limitations. Loopback IPC now uses a per-run bearer capability token. This does not establish physical-device support.

## Native tool gate

On 2026-09-29, actual GPT-5.5 requests invoked `list_notes`, `read_note` and `write_note` through app-server dynamic tools. A file was created, read back, updated with its revision, and restored through the Changes UI. An opt-in production-session integration test also passed with the real subscription account and verified preserved original text and a durable mutation journal. See Workspace.md for the model-mode constraint and precise iCloud test blocker.
