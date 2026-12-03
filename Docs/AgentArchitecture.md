# Agent adapters and browser research

## Ownership and invariants

ChatSession owns UI state and persistence. AgentAdapters selects an explicit
CodexAgentAdapter, LocalAgentAdapter, or AppleAgentAdapter; no provider fallback
or model-to-model delegation occurs. AgentRequest has a unique run identity.
AgentRun owns one AgentToolSession and closes its lease on completion or stop.
Late events cannot update a finished run. A reused run cannot start again.

AgentToolExecuting is the model-independent tool boundary. ResearchTools routes
note operations to VaultTools/VaultStore and browser operations to WebReading.
The selected vault is captured per run. Existing revision checks, write journal,
backup and undo remain authoritative. No storage format or account migration.
A failed write prevents a successful run completion until a successful write to
the same path resolves it. Partial committed changes remain in Changes on errors.

Adapters keep transport-specific behavior: Codex FFI/subscription and streaming,
MLX strict JSON actions, Foundation Models typed tools. LocalAgentAdapter accepts
an injected LocalModelStore (manifest/storage configuration); a new model still
needs compatibility and behavioral testing. This does not promise arbitrary MLX
models will follow the action protocol. No shared cloud model is used for search.

## Browser tools

`web_search {query}` opens Bing search in WebKit. `web_open {url}` loads a
public HTTPS page and reads bounded rendered text, source links and retrieval
time. These require internet, but no API key or Codex account for local agents.
Bing receives the query; visited sites receive normal browser requests. Do not
send private notes unless the user explicitly requests that disclosure.

The browser uses an ephemeral cookie store separate from Safari. The “Open research page” sheet in chat
shows the same browser for manual consent or human checks. Agents cannot click,
purchase, submit forms, execute arbitrary JavaScript or solve CAPTCHAs. Only
fixed read-only DOM extraction is exposed. Top-level navigation rejects file,
HTTP, credentials, IP literals, local hostnames and custom ports. This validation
is not a DNS/subresource firewall; ordinary website resources use WebKit's network
stack. No TLS validation bypass is used.

One browser request at a time; navigation has a 25-second timeout, bounded settle
wait and cancellation. Page text is explicitly marked truncated. Unsupported
content, blocked navigation, consent, recognizable challenges and no search links
produce actionable errors, never fabricated results. Sites with delayed content,
region restrictions or anti-bot checks may need manual reading. Search engine DOM
changes can break extraction; this is an experimental browser integration.

Search results are leads, not proof of current stock or price. Shopping prompts
require opening product pages, matching variants and the same seller, reporting
unknown shipping/missing items, and citing exact sources. Same marketplace domain
does not establish the same seller or a single shipment. No checkout automation.
Small local context/tool limits still bound multi-item research.

## Verification

Tests cover shared adapter selection, failed-write completion, cancellation,
bilingual note mutations, URL restrictions, search encoding, web routing and
live browser search/page reading (opt-in HARNESSER_LIVE_WEB=1). Simulator checks
exercise WebKit but cannot prove MLX inference or device power use. Native Codex
must be rebuilt after changing dynamic tool schemas in Runtime/harnesser_entry.rs.
Phone account, live Codex/browser round-trip, local model/browser composition,
iCloud sync, RAM and battery remain separate device acceptance checks.

### Verified on 2026-10-17

- Shared adapter regression checks use all provider identities with the same real
  VaultStore boundary: successful/stale bilingual writes and pre-start cancellation.
- Real Qwen 4B on Mac with the web-enabled prompt: eight exact edits plus two
  read-only summaries passed; no network is allowed from these note fixtures.
- Live WebKit in iOS 18.6 Simulator: Bing search returned direct links, opening the
  Alza result followed its mobile redirect and returned 4,500 characters with
  `truncated=true`. Independent HTTPS page reading also passed. No account/key.
- Google presented consent in the fresh WebKit store; DuckDuckGo presented a
  human challenge in the Mac browser. Neither was bypassed. Bing is the default.
- The extraction handles an anchor wrapping a heading (mobile) and a heading
  containing an anchor (desktop). Client-rendered results get bounded settling;
  output is read again after page transitions, without repeating any site action.

This proves search and page extraction, not a completed multi-product purchase
comparison. Product stock/price accuracy, a full local-model browsing conversation,
phone Codex/browser composition and phone thermals still need device acceptance.

Final validation: 26 automated tests passed, 1 opt-in real-phone model test
skipped (27 total). This includes live Bing/Alza extraction, both heading/link DOM
layouts, existing chat compatibility, adapter cancellation/completion and vault
regressions. Signed iPhone build-for-testing succeeded with the rebuilt native
runtime. No phone deployment, account inference test or battery measurement was
performed for this adapter/browser change.

## Account settings

Settings reads Codex account state through app-server `account/read` in the app's
existing CodexAccount home. Unknown state has a retry action; signed-out state has
Sign in (device login plus a real subscription model verification); signed-in state
has Sign out (`account/logout`, followed by `account/read` confirmation). A model
verification failure does not imply logout. Chat authentication updates the same
account state. Account operations and chat cannot start while the other is running.
Logout does not remove notes, model assets, or conversation history. Errors preserve
the previous known state and expose retry; no credentials are parsed by Swift.
Settings loads its small model manifest once outside scroll callbacks; it does not
hash model weights while rendering. Source URLs pin the manifest revision; availability
depends on Hugging Face and the repository owner. Device login/logout still needs
physical-device interaction verification for this settings revision.

## Personal assistant context and vault browser (2026-10-17)

ChatSession prepares AssistantContext for every provider request, including a new
chat: app identity/personal-assistant purpose, provider, selected vault name,
current timestamp and time zone. Metadata is JSON-escaped and treated as data.
No vault contents are preloaded. The selected vault is captured with the tools for
that run, so a stale conversation cannot redirect mutations into an earlier vault.
This context supplements each adapter's tool protocol rather than replacing it.

Notes uses VaultStore.index(), a bounded metadata-only tree (up to 5,000 entries),
including empty folders and attachments. Hidden configuration and symlinks remain
excluded. Unreadable/oversized note contents no longer prevent browsing the tree.
Opening a note still validates its size, encoding, access and iCloud state. Search
in the UI is by relative path inside the current folder; agent list_notes retains
its content-search behavior and pagination. Files attachments are listed but do
not yet have previews. Folder contents are prepared off the UI actor, outside
scroll callbacks; scroll renders stable path identities and does no file I/O.

A connected folder remains the source of truth. New note paths are relative to the
current folder; existing notes keep their paths. Writes use VaultStore revision
checks, coordination and durable before-images. Save returns the committed Note
and keeps the editor open with its new baseline, so a second save updates that
same file. A refresh failure after commit is explicitly distinguished from a
failed save. Conflicts retain the draft for manual reconciliation or Save as new
note. No auto-merge/last-writer-wins. New editors capture vault identity, and reject
saving if their original vault is no longer selected. Unsaved dismissal asks for
confirmation; attaching a draft to chat is labeled as such and does not save it.

The editor provides plain Markdown editing plus basic headings, paragraphs,
bullets, quotations, inline Markdown and fenced-code preview. It is not the
Obsidian renderer: plugins, graph, embeds, wikilink navigation and attachment
viewers are not implemented. Explicit Save is required; there is no autosave.

Verification: simulator UI navigation opened a two-level fixture folder, opened its
note, appended text twice and saved without closing the editor. Direct file readback
confirmed both edits preserved the original text and retained one file. The Mac
production local-model harness, using the new context envelope, passed eight edits
and two read-only checks in Russian and English. Full Obsidian/iCloud behavior on
the user's phone remains to be tested; these checks used isolated fixtures.

### Browsing from chat

The bottom navigation contains Chat, Notes and Settings. Markdown links in chat open an in-app Safari sheet with independent navigation, so viewing a source cannot navigate the agent's WebKit reader. Invalid/non-public-HTTPS source links surface an error. When a web read fails, Chat offers “Open research page”; this sheet hosts the exact research WKWebView and its ephemeral cookie session for user consent/human checks. While that sheet owns the browser, agent reads fail explicitly rather than navigating underneath the user. Dismiss it and request a retry. Closing source sheets retains the conversation and draft. No browser work is triggered by scrolling callbacks.

Chat-browser verification (2026-10-17): final BrowserToolsTests + AgentAdapterTests run passed 7 tests, skipped 2 opt-in live-network tests (`/private/tmp/harnesser-chat-browser-tests-final.log`). Native signed iPhone build passed (`/private/tmp/harnesser-chat-browser-device.log`). Simulator manual check confirmed exactly three tabs and opening a Markdown source link in the Safari sheet. Automated tests verify that the user-owned research browser rejects agent navigation before any page loads. Native Safari Done interaction could not be exercised by the UI automation bridge; dismissal is explicitly wired through its delegate. Live consent/CAPTCHA handling and on-device interaction remain manual checks. Simulator fixture conversation was removed by restoring the backed-up history.
