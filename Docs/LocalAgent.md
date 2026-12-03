# Local Qwen agent

Default: `mlx-community/Qwen3-4B-Instruct-2507-4bit` (Apache-2.0), pinned to
`50d427756c6b1b2fe0c0a10f67fbda1fc8e82c1b`.
The app pins model revision and SHA-256/file sizes in LocalModelManifest.json.
MLX Swift LM 2.31.3 runs inference on the iPhone GPU, independently of Siri and
Apple Intelligence settings. Download a model in Settings → Local models, then select it in the chat
when using the local agent. The default model is approximately 2.3 GB from Hugging Face.
Subsequent loads read local files; prompts and note contents
are not sent to a model service. iCloud note-provider sync remains independent.

## Invariants

- One local generation at a time. Capture the selected vault/provider per turn.
- Only list_notes/read_note/write_note are exposed; all operations reuse the
  VaultTools lease and VaultStore revision/journal boundary. Stale writes fail.
- Stop cancels generation and revokes the write lease. Already committed writes
  remain visible in Changes and retain the existing undo/conflict checks.
- No cloud fallback or automatic translation of notes. Respond in the user's
  language; app-owned controls/errors remain English.
- The source of truth for notes is the selected vault. The model is not trusted
  to resolve concurrent edits; it must supply the revision from a fresh read.
- Bound prompt bytes (10 KB), tool calls (8), total tool output (12 KB), per-pass
  generation (1024 tokens), and displayed output (12 KB). Refuse overflow rather
  than silently truncate notes or drop conversation history. Partial completed
  writes are shown in Changes even if the later model response fails.
- Verify downloaded assets before installation. A failed/cancelled download
  leaves completed verified files available for retry. Corrupt files are kept
  until a verified replacement is ready. No credentials or model weights in Git.
- Loading, hash checks and inference run off the UI actor. No inference, disk or
  network work in scroll/typing callbacks. The UI shows preparation progress.

## Verification

`LocalAgentTests` exercises the production ChatSession route in Russian and
English. Opt in using HARNESSER_LIVE_LOCAL=1 in the xctestrun target's
EnvironmentVariables. The model must find/read/edit two isolated notes, preserve
random tokens and original text, and produce committed journal entries. The
fixture is retained for independent on-device file readback. Pure adapter tests
cover both language filenames, stale revisions, unknown tools and cancellation.

End-to-end local note editing is verified on Mac with the production runtime.
The selected 4B model still requires the planned physical-iPhone verification.

## Device investigation, 2026-10-16

- Xcode 26.6 / iOS SDK 26.5, iPhone 16 Pro running iOS 26.6.1.
- Installed Apple's Metal Toolchain component; MLX device build succeeds.
- Qwen3-1.7B-4bit ran locally and generated Russian, but failed the natural
  language note-editing test. It is not the selected candidate.
- Qwen3.5-2B-4bit downloads and loads locally, searches and reads the fixture.
  Its chat template requires complete message history on tool continuations;
  the app now uses full typed history through ModelContainer instead of the
  incremental ChatSession helper. The actual tokenized prompt is capped at 8000.
- GPU allocation cache is bounded to 20 MB as recommended in MLX iOS guidance.
- The latest live test still failed: repeated read_note calls reached the
  eight-tool limit without a write. Notes remained intact. No claim of working
  local note editing until both Russian and English live cases pass.
- Model-free tool protection and UI render checks passed on the phone.
- The trace attempt `/private/tmp/HarnesserQwenTrace.xcresult` failed before
  launching because the phone was locked. Temporary note-content tracing has
  been removed. Earlier evidence: `/private/tmp/HarnesserQwen35FullHistory.xcresult`.

## Simulator and energy verification

MLX inference is unsupported in iOS Simulator: its Metal implementation lacks
required GPU capabilities. LocalModelStore rejects simulator requests before
model downloads or file operations. Simulator checks can cover UI, parsing and
safe note operations, but cannot establish model quality or iPhone energy use.
The isolated simulator project uses the existing non-native Codex probe target;
it does not verify the physical-device native Codex runtime.

Battery and thermal measurements are still **not collected**. Do not infer them
from simulator CPU time, Mac GPU activity, a successful build, or idle RAM use.
After successful bilingual editing, profile a Release build on the actual
unplugged iPhone using Instruments Power Profiler. Keep brightness, network and
ambient conditions stable; download the model beforehand. Compare idle chat,
short requests and repeated edits over equal intervals, including a cool-down.
Record elapsed time, energy estimate, thermal-state changes and completion/error
counts. Thermal state is categorical, not a case-temperature reading in degrees.
Keep charging and Xcode pairing effects in the report; connected debugging can
keep the device awake. No claim of acceptable battery use or heat until measured.

References:
- https://github.com/ml-explore/mlx-swift/blob/main/Source/MLX/Documentation.docc/Articles/running-on-ios.md
- https://developer.apple.com/documentation/xcode/measuring-your-app-s-power-use-with-power-profiler

Simulator run (iPhone 16, iOS 18.6): LocalAgentTests completed with 4 passed,
0 failed and 1 skipped (the opt-in real-model test). Covered strict tool parsing,
stale/cancelled writes, UI rendering and early simulator rejection. Inspected
normal and accessibility3 screenshots; at accessibility3 the empty-state heading
extends below the visible chat area, so this is not a complete accessibility
layout sign-off. Result bundle:
`~/Library/Developer/XcodeBuildMCP/workspaces/Sidekick-b9a4de09ab3f/result-bundles/test_sim_2026-10-16T14-29-37-698Z_pid35430_e3598d09.xcresult`.

## Loop investigation and fixes, 2026-10-17

Confirmed two integration defects using real inference and file readback on Mac:

1. Tool results were JSON encoded inside `ToolReply.text`, then JSON encoded
   again. Models copied the whole escaped result instead of its `revision`,
   causing rejected writes and repeated reads. The local adapter now returns
   successful structured payloads directly; failure envelopes remain explicit.
2. `VaultStore.list` removed `root.path.count` characters from enumerated URLs.
   Foundation can enumerate `/var/...` as `/private/var/...`, making the relative
   path wrong. Both root and enumerated file now use the same normalization before
   deriving relative paths. Original security-scoped access and child-symlink
   rejection remain in place. The exact Mac temporary-folder reproduction and
   a second spelling using parent path components cover the resolver fix.

The local runtime now consumes one complete JSON action per generation:
`list_notes`, `read_note`, `write_note`, or `finish`. Ordinary prose and embedded
JSON snippets are not executed or treated as successful completion. `finish`
requires a nonempty message and cannot hide an unresolved tool failure. All
writes still pass through the shared VaultTools/VaultStore revision and journal
checks. There is no automatic model-proposed-text-to-file fallback.

Repeated identical observations stop on the third recurrence. The key includes
both arguments and the actual result, so a concurrent edit producing a new
revision remains a valid read. A successful write resets the observation budget.
The eight-tool and per-generation/context size limits remain in force.

The Mac harness in `Scripts/test-local-agent-macos.sh` builds the same production
LocalAgent, Note, VaultTools and VaultStore sources. It uses isolated fixtures,
random preservation tokens, unrelated-note checks and committed journal counts.
It checks app-style conversation envelopes plus direct targeted edits and
read-only requests. Model files are cached outside Git and verified against the
manifest. Run on an Apple silicon Mac with Xcode, its Metal toolchain and xcodegen:

```sh
Scripts/test-local-agent-macos.sh
```

An optional first argument selects another pinned manifest for comparison.
`HARNESSER_LOCAL_TEST_ROOT` selects the build/model-cache directory. These are
functional Debug-build checks, not battery, throughput or iPhone support claims.

Model-free regression suite: 17 passed, 0 failed; real-device inference test
skipped on Simulator. Result:
`~/Library/Developer/XcodeBuildMCP/workspaces/Sidekick-b9a4de09ab3f/result-bundles/test_sim_2026-10-17T18-40-57-008Z_pid35430_7f06c894.xcresult`.
iPhone build-for-testing succeeded; no deployment or phone run in this phase.

Final candidate run: Qwen3 4B Instruct, greedy generation, strict action protocol.
Eight real-model edits and two read-only checks passed. Both languages used two
independent fixtures and random markers: search -> read -> write, followed by an
exact targeted replacement. Read-only requests performed no writes. Evidence:
`/private/tmp/harnesser-local-regression5.log` (script exit 0).

Earlier candidate/format experiments failed and are not support claims:
Qwen3.5 2B produced premature text answers, wrong revisions or repeated reads;
Qwen3 4B with the conventional tool-template path also sometimes returned edited
text without saving. The validated configuration uses the strict JSON protocol.
An earlier literal-insertion test placed sentence punctuation directly after an
unquoted random marker; the final test quotes the exact requested line so the
expected literal is unambiguous. The file-preservation assertions remain strict.

Existing cached model revisions are retained; updating the selected model does
not delete notes or previous model downloads. The new revision downloads once
and may require additional disk space alongside previous candidate weights.
Phone memory, temperature, battery consumption and iCloud-provider operation
remain unverified for this selected model. No Mac relay or model API is involved.

### Adapter integration (2026-10-17)

LocalModelStore accepts AgentToolExecuting rather than a concrete VaultTools.
Production calls pass through AgentRun / AgentToolSession / ResearchTools.
LocalAgentAdapter can receive a configured LocalModelStore for another pinned
manifest. Browser search is independent of Codex and uses WebKit; it is not
on-device/offline search. See AgentArchitecture.md for boundaries and limitations.

A malformed model response gets one explicit JSON-format correction with the
full action history retained. No tool runs from malformed text; a second format
failure stops with an actionable error. The eight-tool cap remains unchanged.
The Mac harness now advertises web tools to match the production prompt while
rejecting any attempted web disclosure of note fixtures.

## Model library (2026-10-17)

Settings → Local models manages a pinned catalog: Qwen3 4B Instruct 2507
(2,278,969,697 bytes), Qwen3 1.7B (984,013,244 bytes), and Qwen2.5 3B Instruct
(1,747,849,050 bytes), all MLX 4-bit. The latter two are experimental choices;
model format availability is not proof of reliable note edits or iPhone memory use.
Source/license links point at immutable revisions on Hugging Face.

`LocalModelStore` owns inference, download, selection and deletion. Its busy guard
rejects concurrent mutations, including during suspended download/inference awaits.
The app persists the selected revision atomically in LocalModels/selection.json.
No selection file retains the existing Qwen3 4B default. Unknown/corrupt selection
requires an explicit selection; the runtime never silently falls back.

Downloads are explicit in Settings. Files remain under LocalModels/<revision>,
so the existing 4B cache is reused without copying. Each file is size/SHA-256
verified before atomic installation; verified files survive cancellation/failure
and are reused on retry. Partial individual files are downloaded anew. The final
receipt is written only after every file is verified. UI status checks bounded
file metadata and the receipt outside scrolling; inference verifies bytes before
loading. An old complete cache without a receipt is marked Needs verification.

Deleting a catalog download removes only that revision directory. Selection stays
explicit, so deleting the selected model requires a new download or selection
before local chats. Other model caches, notes, account credentials and conversations
are untouched. Cache invalidation follows selection/delete; no loaded model from a
previous selection can serve the next request. Unknown pre-catalog revision folders
are intentionally preserved and are not listed in this catalog.

Keep the app foreground during downloads. There is no background download service
or byte-range resume. Failures retain completed files and show a retryable error.
The shared UI controller keeps download/cancel state when navigating away and back.
Large downloads may fail for insufficient disk space; failures are surfaced without
replacing existing verified files.

Validation: simulator storage tests cover verification, selection persistence,
failed replacement, cancellation, concurrent mutation rejection, path rejection and
preservation of an unrelated note. Simulator manual flow exercised a real Hugging
Face download, cancellation, and deletion of the newly created partial download.
Physical-device model switching and memory/energy measurements remain unverified.

Final model-library verification: 16 simulator tests passed, one live-device test
skipped. The Mac production-runtime regression passed eight real Qwen3 4B note
edits and two read-only checks in Russian and English after the storage changes.
This does not validate either experimental model's editing quality or phone energy.


Model UI cleanup: the download manager no longer shows the redundant missing-download status or selection controls. Installation state is expressed by Download, Resume download or Verify download actions; errors and download progress remain visible. Chat has one combined menu for Codex, Apple Intelligence and installed local models labelled Local. There is no separate local-provider selector. The menu uses the same verified-installation and busy guards; a local selection switches the provider only after persistence succeeds. Sending is blocked during that transition. Selection remains the existing persisted device preference; this UI move does not add independent per-conversation model persistence. Notes no longer has a Files and folders section heading.


The model manager opens on downloaded (verified installed) models only. Download more appears while any catalog entry is missing, partial or unverified and opens those remaining entries. Download/Resume download/Verify download buttons include the model's total size; this is not an estimate of remaining transfer bytes. A completed verification moves a model to the downloaded list; deleting it makes it available again. Partial downloads remain reachable for retry or deletion in the download catalog. Both pages share progress, cancellation and error state, without altering stored selection or files merely by navigating.

Model-list verification: 56 simulator tests passed (6 environment skips), including the partition of all four installation states; storage tests cover download verification, selection persistence, deletion and cancellation. Manual simulator checks confirmed the empty downloaded list, Download more navigation and combined action/size labels for all three catalog entries. No model weights were downloaded for these UI checks. Logs: `/private/tmp/harnesser-model-pages-tests.log` and `/private/tmp/harnesser-model-pages-device.log`.

Download telemetry comes from the URLSession download delegate's received-byte count, capped by the pinned manifest size. UI updates are throttled to four per second, with monotonic timestamps and an operation token rejecting late callbacks. The bar includes verified files retained from earlier attempts; speed measures only newly transferred bytes for the active file. File verification has a separate phase with no transfer speed, and reaching 100% transferred does not mark installation complete. Cancellation/failure clears active telemetry, retains verified files and surfaces the result. Meter regression coverage checks rate, throttling, retained-byte accounting, stalled samples and bounds.

Progress verification: a controlled 3 MiB transfer demonstrated repeated positive-speed byte callbacks using the production delegate, and the opt-in `ModelLibraryTests.testRealDownloadCallbacksAndCancellation` passed on iOS Simulator against a localhost fixture. That regression guards against async URLSession convenience downloads suppressing progress callbacks. The full suite passed 58 tests with 7 environment/opt-in skips; the network test was then explicitly run and passed separately. Logs: `/private/tmp/harnesser-download-progress-verified-tests.log`, `/private/tmp/harnesser-progress-network-test.log`, `/private/tmp/harnesser-download-progress-verified-device.log`. Simulator UI also verified preparation, byte totals and cancellation/retry after fetching small catalog files; the remote large weight file stayed in connecting state during the check, so full model transfer speed on the physical iPhone is not yet measured.

Download/verify and delete now share one action row. Delete is a separately labelled 44-point trash button with borderless button handling and the existing confirmation dialog. Simulator interaction verified that tapping the trash opens only the correct model’s confirmation and cancelling keeps its partial download.

Unified chat picker verification (2026-10-18): 59 simulator tests, 7 environment skips, zero failures. Regression verifies failed local selection retains both Codex/Apple provider and draft. Simulator menu inspection confirmed a single selector and no generic Local model entry when no verified models are installed; installed-model menu geometry still needs a physical-device check. Native build, installation and launch succeeded. Logs: `/private/tmp/harnesser-unified-picker-tests-final.log`, `/private/tmp/harnesser-unified-picker-device.log`.

Chat toolbar (2026-10-18): removed the top-right New chat button at the user's request. History remains accessible on the left. This is a presentation-only change; stored conversations and drafts are unchanged.
