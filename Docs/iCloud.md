# Vault storage and iCloud Drive

The Markdown files in the selected folder are the source of truth. Harnesser does not maintain a CloudKit mirror. Existing Obsidian folders are opened in place using the system folder picker and a persisted security-scoped bookmark. iOS cannot enumerate every other application's vault without user selection. Hidden Obsidian configuration is left untouched.

## First launch and existing installations

If no folder is connected, Harnesser opens its private local vault. For a new, empty vault it attempts to use its own iCloud Documents container; unavailable iCloud falls back to local storage. A persisted, acknowledged notice explains the actual location. Existing nonempty local vaults are never automatically migrated. Existing connected vaults are preserved.

Settings → Notes & sync offers folder selection, sync status, manual refresh, and an explicit local-to-iCloud copy action. Notes contains the file tree, parent-folder navigation, note creation/import/history, and pull-to-refresh; it does not repeat vault settings inside folders. Cloud writes use the same coordinated, revision-checked VaultStore operations as the editor and all agents. Notes are downloaded on demand; unavailable files and unresolved version conflicts produce actionable errors rather than empty replacements.

## Conflict policy and edit safety

The selected iCloud folder is authoritative; there is no independently synchronized Harnesser copy. iCloud Drive nevertheless uses device-local replicas, and concurrent/offline writers can create NSFileVersion conflicts. A `.current` download status means the latest version known to this device, not a distributed lock or proof that all devices have uploaded.

Before reading an edit base and again inside the coordinated mutation, VaultStore checks fresh resource metadata and unresolved file versions. `.downloaded` is stale, just like `.notDownloaded` is unavailable for editing: request download and ask the caller to retry. A cloud file with unknown download status is also blocked. Either the resource conflict flag or a nonempty unresolved-version list blocks access, even when the other signal is absent. The same boundary serves the editor, agents and undo. Existing revision checks reject changes made since a note was read, and the durable before/after journal precedes replacement. Failed editor saves retain the draft.

Settings → Notes & sync lists the affected conflict paths from the latest metadata refresh. Metadata/version inspection runs on the vault actor during refresh, never during scrolling. Differing versions are never silently replaced by a timestamp winner. Recovery requires preserving both source versions, comparing/merging them, verifying committed bytes, and only then marking the preserved versions resolved. Resolution metadata can propagate asynchronously, so refresh before treating an immediate remaining-version count as a failed merge. Do not delete versions to suppress the warning. No automatic merging or duplicate resolution is implemented.

This protection closes known stale-base and conflicting-metadata gaps. It cannot prevent conflicts created by other apps or two disconnected devices. The historical Aurify conflict does not establish which app created it.

## Transfer and recovery

The explicit transfer copies visible files and empty directories, verifies bytes, and only then switches the selected vault. Local originals remain intact. Existing destination files must have identical contents; differing files stop the operation without overwrite. Completed copies are retained after partial failure; retry accepts identical files. Source containment and relative paths use the same standardized URL spelling, including the iOS `/private/var` to `/var` alias; transfer must not introduce an extra source-folder level. Symlinks are excluded. Bounds: 5,000 entries, 16 MiB per file, 256 MiB total. This transfers notes/assets, not hidden Obsidian settings.

Owned cloud selections retain an Apple account identity token and reject file access after an account change. Reconnect the intended vault to recover. External folders rely on the system file provider's permission checks. A revoked/stale bookmark is an error requiring reconnection, never a reason to silently replace the vault.

## Status semantics

NSMetadataQuery observes changes under the selected root; foregrounding and manual refresh also reload metadata. FileManager/URL ubiquitous-item metadata distinguishes pending, transferring, current, failed and conflicted files. Unknown metadata never means uploaded. An empty cloud folder is “Ready”, not proof of cross-device delivery. For external providers that do not expose iCloud metadata, the UI says the provider manages sync. No polling is performed inside a coordinated write, and file/index work is kept out of scrolling callbacks.

## Provisioning and installation identity (2026-10-17)

The user authorized a new application identity after the original `app.sidekick.ios` could not be registered explicitly. The new bundle ID is `com.septagrammer.harnesser`, developer team `<YOUR_TEAM_ID>`, with container `iCloud.com.septagrammer.harnesser`. iCloud Documents entitlements are enabled by default in `project.yml` and `Config/Harnesser.entitlements`; `Config/Info.plist` declares the public Documents folder. Xcode's Signing & Capabilities UI registers/associates the container; merely listing its string in an entitlement file is insufficient.

The new identity has separate local data and credentials. On 2026-10-18 the user explicitly requested removal of the obsolete `app.sidekick.ios` installation; it was removed. The configured phone now uses `com.septagrammer.harnesser` with the selected external Obsidian vault. Updates must target this identity and preserve its sandbox.

The App ID and container were registered with Xcode, and signed native builds confirmed CloudDocuments and the expected container entitlements. Production first launch connected the owned iCloud container on the actual account. The user subsequently connected the external Obsidian vault. Do not publish account-token or bookmark contents.

The Aurify conflict was recovered by preserving both versions, merging unique historical content into the current note, verifying the write, and then marking the preserved version resolved. A fresh phone diagnostic found no remaining conflict; the Mac downloaded byte-identical merged content. Backups remain outside the repository under `iCloud Drive/Harnesser Recovery/Aurify-2026-10-18`. This is evidence for that file and account, not a complete two-device offline/concurrent-write test or proof that conflicts cannot recur.

2026-10-18 safeguard verification: the simulator suite passed 55 tests (6 opt-in/environment skips); 16 storage/cloud tests passed on the configured iPhone. The read-only selected-vault diagnostic inspected 864 visible files, found no conflict/error entries, and reported files up to date. Device tests also caught and now cover the `/private/var` transfer-path mismatch. Logs: `/private/tmp/harnesser-cloud-final-sim-tests.log` and `/private/tmp/harnesser-cloud-final-device-tests.log`. Notes navigation and refresh were checked in the simulator. The conflict banner with live competing versions and a two-device offline race were not manually recreated; the safety-decision tests cover stale, absent and conflicting metadata. No personal note was changed by these regression checks.

Notes/settings navigation follow-up: moved vault selection, iCloud actions and conflict details into Settings → Notes & sync. Simulator checks covered two folder levels, return to parent, absence of vault controls in the file list, and opening the new settings destination. The 55-test suite passed with 6 environment skips; native device build and installation succeeded. Logs: `/private/tmp/harnesser-notes-settings-tests.log`, `/private/tmp/harnesser-notes-settings-device-build.log`. Physical-device interaction geometry was not manually inspected.
