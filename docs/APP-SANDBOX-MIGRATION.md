# App Sandbox migration plan

Status: implementation in progress — Stage 0 proof of concept  
Owner: MacAmp maintainers  
Baseline: `dev` at `041e1d073f8351e19e97eafed582ddbba9e74b4b`  
Created: 13 December 2026

## Objective

Move MacAmp to macOS App Sandbox without dropping its core workflows: local playback, Media Library, playlists, skins, tag editing, converters, audio CD ripping, HTTP radio, Subsonic, UPnP/DLNA, optional Remote, and third-party plug-ins.

This is an architecture migration, not an entitlement toggle. The production target must remain unsandboxed until the file-access and helper-process boundaries have been proven on macOS.

## Current baseline and constraints

The current production target explicitly sets `com.apple.security.app-sandbox = false`. Its current behaviour relies on:

- `PlayerCoordinator+Files.swift` converting panel URLs to plain paths and scanning directories recursively.
- `MediaLibrary.swift` and `LibraryDatabase.swift` persisting folder and item URLs as paths.
- `Bookmarks.swift` persisting file URLs, not security-scoped bookmark data.
- `PlaylistIO.swift` resolving relative and absolute M3U/PLS/XSPF/CUE entries as ordinary URLs.
- `DiskWriter.swift` and `AudioCD.swift` writing to user-selected or default output folders.
- `DocumentIconManager.swift` modifying signed app-bundle resources and ad-hoc re-signing the app.
- `PluginManager` installing native plug-ins under the current user's Application Support directory and starting them via `Process`.
- The optional Remote plug-in opening an HTTP listener; UPnP uses UDP multicast discovery.

The current API 2 plug-in capability declarations reduce the data MacAmp sends to cooperative plug-ins. They are not an operating-system security boundary. A plug-in process started by `Process` is not isolated from the permissions of its host.

## Security model

### 1. Main application

The main application owns UI, playback coordination, the Media Library, user consent, persistence and the normal application network stack.

Target entitlements after migration:

- `com.apple.security.app-sandbox = true`
- `com.apple.security.files.user-selected.read-only = true` only if all write operations are brokered elsewhere; otherwise use `read-write` for selected output/tag-edit workflows.
- `com.apple.security.files.bookmarks.app-scope = true` for persistent folder/file grants.
- `com.apple.security.network.client = true` for MacAmp's own radio, Subsonic, metadata, lyrics broker and update traffic.

Do not add Full Disk Access, broad Music/Documents/Downloads access, or incoming network access to the main target by default.

### 2. Resource Access Layer

Introduce a single file-access authority in the main app:

- `ResourceAccessManager`: creates, stores, resolves, refreshes and revokes bookmark grants.
- `ResourceGrant`: stable identifier, bookmark data, access mode, resource kind, creation/update timestamps.
- `ScopedAccessLease`: owns one resolved URL and the matching `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()` lifetime.
- `ResourceAccessBroker`: converts a user-approved grant into a narrowly scoped operation for a helper (for example, read metadata, copy source to staging, or import helper output).

Rules:

1. A path is an identifier, not an authorization.
2. Persisted folder access uses app-scoped security bookmarks and refreshes stale bookmark data.
3. A temporary grant from OpenPanel, SavePanel or drag-and-drop is held only for the operation's lifetime unless the user explicitly chooses to remember it.
4. Every operation declares read-only or read-write access. Playback and scanning should remain read-only.
5. The system reports missing, stale and revoked grants explicitly. It must not silently retry with an ordinary path.
6. Leases are short-lived and released with structured cleanup, including cancellation and error paths.

### 3. XPC trust boundaries

Use separate XPC services for distinct privilege domains:

| Service | Responsibilities | Entitlement posture |
|---|---|---|
| `PluginHost.xpc` | General plug-in lifecycle, JSON Lines protocol, plug-in caches and staged input/output | App Sandbox; no network client/server; no broad file grants |
| `ConverterHost.xpc` | FFmpeg, tracker and chiptune conversion, ReplayGain and encoder execution | App Sandbox; no network; only staged files in its own container |
| `UPnPService.xpc` | SSDP multicast, device descriptions, SOAP browsing and art retrieval | App Sandbox; narrowly scoped UDP/network entitlements, validated by the spike |
| `RemoteService.xpc` | Optional LAN HTTP Remote listener | App Sandbox; inbound listener entitlement only; no media-library file access |

The main app keeps outgoing network permission initially because several existing first-party clients live in the app target. Moving individual clients to services is a later optimization, not a prerequisite for containing third-party plug-ins.

XPC is selected for privilege separation. Do not treat a child process as a separate security principal: a process launched using `Process` inherits the launching sandbox. An XPC service has its own sandbox profile and can be signed with a distinct, smaller set of entitlements.

### 4. Plug-in execution and file staging

A generic plug-in must not receive the main app's entitlements, arbitrary source URLs, or a persistent security-scoped URL to the user's media library.

Proposed flow:

1. The user selects a `.macampplugin` package in a standard panel.
2. The app passes a temporary, non-security-scoped URL bookmark to `PluginHost.xpc` for that interprocess operation.
3. The host validates the package manifest and signature/trust state, then copies the package into its own sandbox container. The host preserves quarantine and never removes it as an install shortcut.
4. The host starts the plug-in from its own container. The plug-in process inherits the host's restricted sandbox.
5. For a track operation, the main app grants access to the XPC host through a file bookmark or a typed broker operation.
6. The host reads only the authorized source, stages a copy inside its own container, and gives the plug-in access only to that staged copy.
7. For outputs, the host validates the output and returns it to the app for an explicitly authorized import/write operation.

Why staging matters: a sandbox extension acquired dynamically from OpenPanel/bookmark resolution is not automatically inherited by a child process. Do not pass the original URL to a plug-in and assume that the host's grant protects it. Stage source data into the helper's container first, or expose a typed streaming API instead.

API 3 should replace direct paths with opaque operation IDs and typed file operations. A plug-in should request only operations it declared and the user approved. API 1/2 can remain protocol compatibility layers temporarily, but legacy plug-ins that expect unrestricted paths or direct network access cannot retain those powers under the new model.

### 5. Network permissions

- Main app: outgoing TCP/UDP only as required by first-party features; no inbound listener by default.
- PluginHost / ConverterHost: no direct network access.
- Lyrics, metadata lookup and similar plug-in functions: typed broker methods, not arbitrary URL fetches.
- Remote: separate listener service; access code mandatory by default, TLS limitation documented, no direct filesystem access.
- UPnP: separate spike required. Apple's entitlement documentation states UDP client/server entitlements affect both initiation and data flow; UDP send and receive may require both. Confirm the minimum set empirically on supported macOS versions.
- Keep `NSLocalNetworkUsageDescription` and audit Local Network privacy prompts with the separate service layout.
- Keep legacy HTTP radio/Subsonic support only where explicitly required; do not broaden cleartext networking as part of sandbox migration.

## File and persistence migration

| Existing area | Target model |
|---|---|
| Media Library folders | Persist bookmark grants and stable folder IDs; paths remain display/cache metadata only |
| Media Library items | Folder ID + relative path where possible; per-file grant for items outside remembered folders |
| Bookmarks | Persist security-scoped bookmark data for local files; ordinary URLs remain valid for streams |
| Active playlist | Resolve grants for active local tracks; persist references to grants, not authorization inferred from paths |
| M3U/PLS/XSPF/CUE | Parse as untrusted metadata; resolve entries only within an existing grant or after separate user selection |
| Skins and presets | Import into the app container or a dedicated selected folder grant |
| Tag editing | Require read-write access for the exact file; never upgrade a read-only grant implicitly |
| Disk Writer / CD ripping | Use SavePanel or a selected output folder grant; store a write bookmark only after explicit user choice |
| Audio CD volumes | Verify access through the mounted-volume selection and test auto-mount playback separately |
| Plug-in packages | Move from global Application Support into PluginHost's private container |
| Plug-in cache/logs | Private per-plugin directories within the host's container; user-visible export is explicit |

### Legacy data migration

The sandboxed app will use a container-based Application Support location. Do not assume it can read the existing `~/Library/Application Support/MacAmp` directory automatically.

Add an explicit one-time **Import Existing Data** flow:

1. The user chooses the existing MacAmp data folder in OpenPanel.
2. The app imports session, playlists, library database and supported user assets into its container.
3. The Media Library schema is migrated to include grant IDs and bookmark metadata.
4. The old directory remains unchanged until the user verifies the new installation.
5. Missing access to an old media folder is shown as a repair action, not silently discarded.

Keep SQLite migration transactional and retain the current database backup/downgrade protections.

## Signing, updater and bundle resources

Before production App Sandbox rollout:

- Establish a stable Developer ID Application identity.
- Enable Hardened Runtime and notarize the app, XPC services and nested executables.
- Sign nested code explicitly and verify signatures after packaging.
- Remove runtime app-bundle mutation from `DocumentIconManager`; document icon variants must be fixed signed resources or the user-selectable icon feature must be retired/reworked.
- Remove ad-hoc self-re-signing from installation and icon workflows.
- Validate `UpdaterCore` against the sandboxed app's container and replacement model. If in-place replacement is not supported, use a signed installer/helper or DMG update flow.
- Preserve quarantine on downloaded plug-ins; verify signatures/notarization and ask for consent before execution.

## Delivery sequence

### Stage 0 — proof of concept (in progress)

Create an independent macOS project under `SandboxSpike/`, defined by `project.yml` and generated with XcodeGen, without changing production entitlements. Prove:

- A sandboxed app can receive a selected folder from `NSOpenPanel`.
- A non-security-scoped bookmark can transfer that temporary grant to a separately sandboxed XPC service.
- The XPC service can resolve and enumerate the selected folder.
- A child process launched by the XPC service cannot rely on the service's dynamic PowerBox grant.
- A staged copy inside the XPC service container is readable by the child process.
- The XPC service has no network entitlement and cannot open a direct outbound connection.
- Build/sign/embed layout is correct on macOS 14+.

Stage 0 exit criteria: written test output on a real macOS sandboxed build, including the observed child-process result and Activity Monitor Sandbox column checks for the app, service and child.

### Stage 1 — Resource Access Layer (implemented; validation pending)

Implemented in the production app:

- `ResourceAccessManager`, `ResourceGrantStore`, `ScopedAccessLease` and bookmark/store test doubles.
- Persistent grants in `resource-grants.json`, with 0600 file permissions; the bookmark is the authorization token. The optional `resourceURL` is lookup metadata only.
- Explicit `readOnly` (default) and `readWrite` access modes, stale-bookmark refresh, revocation and balanced scope cleanup.
- Re-selection refreshes the bookmark under the existing grant ID rather than leaving duplicate records.
- `adoptOpenPanelURL` adopts the temporary scope supplied by a successful open/save panel; `adoptExternalURL` handles Finder and pasteboard URLs.

Fake tests cover JSON compatibility, file permissions, modes, exact grant identity, stale refresh, denial, revocation and cleanup. The tests are wired into the project test runner, but have **not been executed**.

### Stage 2 — file model and migration (in progress)

Implemented so far:

- SQLite schema v2 adds nullable `library_folders.grant_id`. Existing path-only rows are preserved but do not become authorized; they are exposed through `foldersRequiringAccess` for explicit repair.
- SQLite schema upgrades run transactionally and require a successful private pre-migration backup. If backup creation or migration fails, the previous schema remains in place and the database opens read-only; v1 folder rows remain readable without synthesizing grant IDs. Preferences shows the read-only storage warning.
- If `resource-grants.json` is corrupt, its original bytes are copied to a uniquely named private quarantine backup before the active store is reset to an empty grant list. Recovery never reconstructs grants from stored paths.
- The legacy `library.json` import remains one-time and non-destructive: the source file is preserved for downgrade.
- Media Library add, rescan and compact operations acquire bookmark-backed directory scopes. Compaction checks only files under folders for which access was successfully acquired.
- `NSOpenPanel`, Finder / Open With / Services and playlist drag-and-drop retain native file URLs and their temporary scopes through import.
- Explicitly selected local files and folders are persisted as read-only grants. Playback resolves the exact file grant or the nearest parent-directory grant and retains its lease across the active track.
- Skin chooser installation runs while its panel scope is active.
- Saved local Bookmarks now carry an optional `grantID` linked to the most specific existing file/directory grant. Older bookmark records decode without that field and are not granted access from their stored paths.
- Preferences ▸ Bookmarks has a `Restore Access` action. It verifies an existing exact-file/parent-directory grant or asks the user to re-select the file in `NSOpenPanel`; the replacement bookmark URL and read-only grant ID are saved together.
- Opening a legacy bookmark first checks whether an existing persistent grant already covers the URL. If not, it requires explicit file selection before reading the file.

The following Stage 2 integrations are now implemented:

- Disk Writer and CD Ripping output folders persist explicit directory `readWrite` grant IDs. Their write operations acquire a destination lease; Disk Writer also acquires a source read lease per track. CD Ripping holds its destination lease through audio encoding, tag writing, library ingestion and M3U/PLS generation.
- Audio CD volumes are not inspected before authorization. Devices ▸ CD reuses only an exact, persisted `readOnly` directory grant; otherwise the user selects the mounted volume itself in `NSOpenPanel`. A broader parent-folder grant or a single-file grant is insufficient. The page holds a lease while reading the TOC and resolving MusicBrainz names; playback and ripping acquire their own source-volume lease for the full operation.
- M3U, M3U8, PLS, XSPF and CUE imports use a grant-aware loader. Parsing yields unresolved entries without probing local media paths. Existing explicit file/directory grants are reused; missing grants require a separate `NSOpenPanel` selection. Unselected and unsupported local entries are skipped; metadata is read only while the matching scopes remain active. CUE alternative-extension lookup is limited to selected scopes, and symlink targets outside those scopes are rejected.
- Folder scans skip symlinks and restrict CUE `FILE` references to the explicitly selected folder. Path-only drop entry points do not infer access; they require a saved grant. Playback, Disk Writer and saved Bookmark opening verify resolved paths stay within the acquired scope.
- MP3 Tag Editor writes require an active `readWrite` file lease. Existing write grants are reused; otherwise the user selects the exact MP3 file or a containing folder in `NSOpenPanel`. The write lease is validated again against the resolved target before ID3 data is replaced.
- Save Playlist and Export Artwork retain the `readWrite` scope returned by `NSSavePanel` for the duration of the write. Generate HTML writes only to MacAmp's app-owned temporary directory.
- Legacy Media Library folders without a grant ID, and folders whose saved access has failed, appear in Preferences ▸ Library ▸ General ▸ Library folder access. `Restore Access` requires the user to select the same original folder, persists a new `readOnly` grant and rescans it without changing saved paths or deleting existing library items.
- Media Library scans enumerate regular supported media files only. Symlinked folder roots, directory links and linked media files are not traversed or indexed.

Still outstanding before Stage 2 can be considered complete:

- In-place metadata writing remains implemented for MP3 ID3 tags only; non-MP3 Tag Editor writes remain unsupported by `AudioMetadataService`.
- The production sandbox transition still needs the one-time move of session, playlist, library and user assets into container-owned storage, plus an end-to-end user-visible restore/rollback procedure. Keep the production app unsandboxed until upgrade, downgrade and denied/revoked-access scenarios are verified on macOS.

The production app remains unsandboxed throughout Stage 2. Do not enable production entitlements until all file consumers and write paths have been migrated and macOS regression tests pass.

### Stage 3 — XPC and plug-in API 3

Move General Plugins and converters into isolated services. Introduce staging/streaming APIs, typed network broker calls, package validation and per-plugin consent. Add hostile-plugin tests for filesystem, network and process access.

### Stage 4 — network services

Move Remote and UPnP into separate helpers. Validate UDP entitlements, local network permission prompts, TLS/access-code policy and service lifecycle.

### Stage 5 — signing and updater

Stabilize Developer ID signing, Hardened Runtime, notarization, nested-code verification and update installation before sandbox activation.

### Stage 6 — production sandbox rollout

Enable App Sandbox in Release only after all prior exit criteria pass. Verify clean installs, upgrades, denied/revoked grants, migrations and rollback. Keep a testable unsandboxed development configuration until rollout is stable.

## Acceptance criteria

- App, XPC services and plug-in child processes run with the intended sandbox state.
- A hostile plug-in cannot enumerate unrelated home directories or access the original media library.
- A plug-in without network permission cannot open direct network connections.
- A plug-in receives only staged data and declared typed operations.
- Bookmark access survives restart when explicitly remembered, and revoked/stale grants fail visibly.
- Playback, scanning, playlists, CUE sheets, tag editing, skins, converters, ReplayGain, CD ripping, HTTP radio, Subsonic, UPnP and Remote pass regression tests.
- Update and plug-in installation do not modify signed app contents or remove quarantine to bypass Gatekeeper.
- No Full Disk Access or broad filesystem entitlement is required.

## Decision log

| ID | Decision | Rationale |
|---|---|---|
| SB-01 | Do not enable production App Sandbox as a one-line change | Existing file, plug-in and bundle mutation paths are incompatible |
| SB-02 | Use XPC services for privilege separation | `Process` is not a separate security boundary |
| SB-03 | Stage media into helper-owned containers before plug-in execution | Dynamic security-scoped grants do not automatically flow to child processes |
| SB-04 | Use a typed network broker for plug-ins | Manifest network declarations do not enforce OS access controls |
| SB-05 | Keep the main app's outgoing networking initially | Existing first-party HTTP/radio/Subsonic clients remain in the main target |
| SB-06 | Preserve legacy plug-in protocol only as a temporary compatibility layer | API 1/2 path and network expectations conflict with least privilege |
| SB-07 | Retire app-bundle document icon mutation before Developer ID release | Modifying a signed bundle invalidates its signature |

## Open questions

- Does the real XPC service need an App Group, or can all package/cache exchange remain within the service container plus bookmark-based staging?
- Which plugin types need staged file copies versus streaming APIs?
- What minimum UDP entitlement pair does UPnP require on each supported macOS version?
- Which update path does the selected updater support when the app is sandboxed and Developer ID signed?
- Should third-party plugins require notarization, Developer ID signature, an allowlist, or an explicit per-install override?

## Apple references

- [Configuring the macOS App Sandbox](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox)
- [Accessing files from the macOS App Sandbox](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)
- [XPC](https://developer.apple.com/documentation/xpc)
- [NSXPCConnection](https://developer.apple.com/documentation/foundation/nsxpcconnection)
- [Discovering and diagnosing App Sandbox violations](https://developer.apple.com/documentation/security/discovering-and-diagnosing-app-sandbox-violations)
- [Outgoing network connections entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client)
- [Hardened Runtime](https://developer.apple.com/documentation/security/hardened-runtime)

## Implementation log

- 13 Dec 2026: plan recorded on `feat/app-sandbox-architecture`, branched from `dev`.
- 14 Dec 2026: made `SandboxSpike/project.yml` the source of truth for the three Stage 0 targets. XcodeGen 2.46.0 or later creates the local `.xcodeproj` on demand; the generated project is ignored by Git to avoid committing generated project files and merge conflicts.
- 14 Dec 2026: pinned the minimum XcodeGen version in the spec and expanded the verification script with plist lint, XPC bundle identity/location checks and an exact two-entitlement allowlist for the child process. Disabled Xcode base entitlement injection on the inheriting child target because `com.apple.security.get-task-allow` is incompatible with `com.apple.security.inherit`.
- 14 Dec 2026: defined the sandboxed SwiftUI app, restricted XPC service and inheriting child executable plus the embedded XPCServices/MacOS copy phases in the XcodeGen spec.
- 13 Dec 2026: added per-target entitlements and local build/run/verification instructions in `SandboxSpike/README.md`. This is a standalone diagnostic harness; production MacAmp entitlements and plug-in execution are unchanged.
- 13 Dec 2026: added a persistent app-scoped read-only bookmark test to the spike. It stores a bookmark in the app container, resolves it after relaunch, starts/stops the security-scoped URL, and refreshes stale bookmark data. The app-scope bookmarks entitlement is enabled only on the spike app.
- 13 Dec 2026: added `SandboxSpike/verify-build.sh` to build the three targets, verify nested code signatures, and assert app/XPC/child entitlement boundaries. Run it as `bash SandboxSpike/verify-build.sh`; the script first generates the `.xcodeproj` from `project.yml`.
- 13 Dec 2026: bounded helper staging to a 64 KiB file sample. The spike verifies read access without duplicating potentially large media files into the helper container.
- 13 Dec 2026: added a negative-scope probe: after resolving the selected-folder bookmark, the XPC service tries to list the parent directory and reports whether access is denied. Child executable resolution now uses the XPC service bundle's executable URL rather than assuming an `argv[0]` format.
- Apple documentation confirms that `options: []` is the documented way to create a temporary interprocess bookmark for XPC transfer; persistent access after relaunch is a separate `withSecurityScope` app-scoped bookmark flow. The source comments and spike output use this distinction.
- 15 Dec 2026: completed the first production Resource Access Layer integration on `feat/app-sandbox-architecture`. Added optional bookmark locator metadata with backward-compatible JSON decoding, SQLite v2 folder-to-grant IDs, and grant-aware Media Library add/rescan/compact operations.
- 15 Dec 2026: kept file URLs and temporary scopes through open-panel, Finder / Open With / Services and playlist drag-and-drop flows. Explicitly selected files/folders now create persistent read-only grants; playback acquires the exact file or nearest parent-directory grant and retains the lease until track replacement or stop.
- 15 Dec 2026: preserved legacy path-only library rows as unauthorized repair candidates. Playlist references and write operations remain intentionally ungranted until separately authorized; no read-only grant is silently upgraded to read/write.
- 15 Dec 2026: added an optional `grantID` to saved Bookmarks with backward-compatible decoding. Adding a local bookmark links it to the most specific existing grant; Preferences ▸ Bookmarks exposes `Restore Access`, which verifies that grant or opens a file picker to create a replacement read-only grant. Opening old/revoked bookmarks never grants access from their stored path alone.
- 16 Dec 2026: added persisted `readWrite` directory grants for Disk Writer and CD Ripping output folders. Their preferences pickers now create app-scoped bookmarks only while the user-selected panel scope is active. Each export/rip validates the stored grant ID, directory kind, access mode and destination containment, then holds the output lease for the full operation. Disk Writer also scopes each source track read while encoding.
- 16 Dec 2026: gated Audio CD TOC enumeration and MusicBrainz lookup on an exact, read-only mounted-volume grant. The CD page offers explicit volume reauthorization; playback metadata lookup and CD ripping retain source-volume leases for their full asynchronous work.
- 16 Dec 2026: integrated M3U/M3U8/PLS/XSPF/CUE loading with explicit media grants. Playlist parsing no longer reads target metadata or probes local path existence by default; local entries require a valid existing file/directory grant or a separate user selection. CUE alternative-extension resolution is performed only inside held scopes; unsupported local references are skipped.
- 16 Dec 2026: hardened read containment for playback, Disk Writer and saved Bookmarks by resolving symlinks against the acquired scope root. The playlist and folder scanners also reject symlinks that escape explicitly selected directories.
- 16 Dec 2026: added Preferences ▸ Library ▸ General ▸ Library folder access repair for legacy path-only and unavailable folders. Restore Access requires selection of the same original directory, stores a persistent read-only grant and rescans without remapping existing library paths. Media Library enumeration now indexes only regular supported media files and skips symlinked roots, directories and files.
- 16 Dec 2026: added file-level `readWrite` leases for MP3 Tag Editor. The writer API now requires an active lease that validates the resolved file target; selecting a file or its parent folder creates an explicit persistent write grant without upgrading existing read-only grants. Track Info reads and post-save metadata refreshes hold read leases.
- 16 Dec 2026: Save Playlist and Export Artwork now hold `NSSavePanel` readWrite scopes for their one-shot writes. The HTML playlist remains in the app-owned temporary directory.
- 16 Dec 2026: made SQLite schema backup a hard precondition for migration. Failed backup or SQL upgrade leaves the previous schema read-only; v1 folder rows remain readable without grant IDs and Preferences surfaces the warning. WAL checkpoint status is checked before copying, and staged backups preserve the previous backup until replacement succeeds.
- 16 Dec 2026: corrupt `resource-grants.json` is quarantined byte-for-byte before the active store is reset empty. A corrupt store can no longer prevent ResourceAccessManager initialization when its backup and reset succeed; no access is recreated from paths.
- Validation limitation: this execution environment is Linux and has no Xcode, AppKit or macOS sandbox runtime. The test cases were added/updated but **not run**; Xcode build, signing and runtime observations remain pending on macOS. The production app remains unsandboxed.
