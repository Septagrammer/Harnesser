# Embedded iOS code mode

## Architecture and boundaries

The pinned Codex app-server uses an iOS-specific `CodeModeSessionProvider` for its Local transport. On other targets the original provider remains unchanged. The provider runs QuickJS-NG through pinned rquickjs 0.14.0 on owned worker threads inside the app process. It requires no JIT, child executable, remote host, API key, or separate billing route.

Model-generated JavaScript calls only the tool definitions supplied by the current Codex execution. Calls return through `CodeModeSessionDelegate` and the existing app-server dynamic-tool protocol into Harnesser's VaultTools/VaultStore. Paths, revisions, write leases, replay protection and journal/readback semantics remain at that shared mutation boundary. The interpreter does not open files or sockets. No Node, module loader, Atomics.wait or SharedArrayBuffer capability is exposed.

Each cell has a fresh context. A JSON-only session store survives between cells of the same Codex thread, with no cross-session sharing. Cells have independent identity, cancellation and output. Initial observation, wait and termination share one observer lock. Output is drained once; completed cells are removed, and waits for missing cells report an error. Yielding keeps work alive; cancellation prevents later tool dispatch. Already-dispatched writes retain the existing journal/recovery semantics: inspect Changes rather than assuming cancellation rolls back a committed write.

## Supported subset and limits

Supports JavaScript with top-level await, Promise composition, `tools`, `ALL_TOOLS`, `text`, `store/load`, `notify`, `exit` and `yield_control`. Native calls within a cell run serially; `Promise.all` preserves values but does not make native calls parallel. Timer and image/audio helpers explicitly return unsupported errors. This is a Markdown-tool host, not full desktop code-mode compatibility. The model's developer instructions explain these limits.

Limits: 256 KiB source/tool input, 32 MiB heap per cell (or the smaller requested limit), 512 KiB interpreter stack, 120 seconds per cell, four active cells, sixteen uncollected cells, 1 MiB and 1,024 total output/notification items per cell, 1 MiB/256 keys in the session store. CPU loops are interruptible. Unsupported and failed JavaScript produces an error, never synthetic tool success. Unresolved promises without runnable jobs fail instead of hanging.

No interpreter work occurs in SwiftUI body/scroll/typing callbacks. The native request boundary starts execution off the UI actor; bounded callback data is routed to the initiating run.

## Reproducible build

`Scripts/build-native.sh <pinned-upstream-checkout> aarch64-apple-ios` installs the provider source and its iOS-only dependency, checks/applies the committed Cargo lock patch, then builds with `--locked`. QuickJS needs generated C bindings for iOS; rquickjs's bindgen feature and Xcode's Clang provide them. Licenses are included in `Sources/QuickJS-LICENSE.txt` and bundled with the app. The bootstrap patch targets the existing pinned upstream boundary and fails if that boundary changes. This repository's iOS integration is built with Cargo/Xcode; it is not an upstream Bazel port.

## Regression coverage

`CodeModeTests` invokes the production provider/interpreter on the physical device without account requests: JavaScript awaits and tool composition, store isolation, unavailable capabilities, CPU-loop cancellation/recovery, memory/output limits, JavaScript failures, one-time output delivery across exec/wait, and cancellation while a tool is pending. The cancellation test waits for actual dispatch before terminating, rather than assuming interpreter startup takes less than a fixed delay.

The separate opt-in `LiveAgentTests` uses the real account and production ChatSession -> Codex -> code-mode -> native tools -> file path. It must pass before claiming current-account note-tool support. It retains test fixtures, restores the previous vault, and preserves the selected conversation/draft in memory. A live result does not verify iCloud sync, background execution, or every desktop code-mode helper.

## Verified device result (2026-10-16)

All 22 tests passed on iPhone 16 Pro, iOS 26.6.1, without skips. This includes all six provider tests and the real subscription model search/read/revision-checked write test, confirmed by file bytes and a committed journal. The copied-back test note contains its original random token and VERIFIED_BY_CODEX. WebSocket certificate retries still fall back to working HTTPS; this change does not disable certificate checks.
