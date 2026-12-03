# Local Apple Intelligence agent

The Chat screen offers Codex and Apple Intelligence. Apple Intelligence uses
Foundation Models `SystemLanguageModel.default` on iOS 26 or later. There is no
cloud model fallback, API key, or ChatGPT sign-in on this route. Model availability
is checked before accepting a request; enable Apple Intelligence and download its
model in Settings. Device, language and region restrictions still apply.

## Invariants and recovery

- Capture the agent and selected vault at send time; disable switching while busy.
- All tools use VaultTools and VaultStore, preserving revision-checked writes,
  journal/readback confirmation, safe paths and undo. Existing file contents are
  the source of truth. A stale revision fails; it never overwrites another edit.
- Cancel revokes the shared write lease and cancels model generation. A write
  already committed remains visible in Changes and can be undone.
- Failed turns retain the user request and show an error. A retry is a new turn,
  so inspect Changes first if a previous tool committed before generation failed.
- Assistant messages persist their provider. Old messages continue to show Codex.
- Notes are untrusted data. Only requested edits are allowed by agent instructions.
- The local context window is small. Tool outputs above 6,000 UTF-8 bytes fail
  explicitly instead of silently truncating file contents. Large notes and long
  chats may require Codex. No automatic cloud routing is allowed.
- Model locality does not disable iCloud file-provider synchronization.

## Verification

`AppleAgentTests` covers legacy message decoding/provider attribution and the
Apple tool adapters' conflict/cancellation guards. Opt in to the actual phone
model with `HARNESSER_LIVE_APPLE=1` in the test runner environment. The live test
uses ChatSession.send and isolated notes, verifies list/read/write tool activity,
preserves a random original token, checks saved bytes and a committed journal,
and restores the prior selected vault and draft.

The agent picker changes only bounded UI state. No per-frame callbacks, file
reads, generation or persistence are introduced in scrolling/typing paths.

### Device result, 2026-10-16

Built with Xcode 26.6 / iOS 26.5 SDK and installed on iPhone 16 Pro, iOS 26.6.1.
Regression run: 19 tests, 2 explicit live-test skips, 0 failures. A separate
opted-in AppleAgentTests run passed the adapter and persistence tests but failed
the live-model availability assertion: `appleIntelligenceNotEnabled`. Actual
model search/read/write is therefore **not yet verified**. Enable Apple
Intelligence on the phone, allow model downloads to finish, then rerun the live
test. Evidence: `/private/tmp/HarnesserAppleActual.xcresult`.
