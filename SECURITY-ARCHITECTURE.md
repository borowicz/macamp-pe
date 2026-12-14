# Security architecture and sandbox migration

Last reviewed: 13 December 2026.

## Current security posture

MacAmp is **not running inside the macOS App Sandbox**. `MacAmp/MacAmp.entitlements` explicitly sets `com.apple.security.app-sandbox` to `false`. Its child processes are separate processes, but they are not privilege-isolated from the logged-in user.

General Purpose plugins and converter tools are started with `Process`. They run as the current user, without a sandbox, and inherit the app's environment. The `MacAmpPluginNetwork` manifest value is an informational declaration; it does not block or grant network access. The installer asks for confirmation, newly installed General Purpose plugins start disabled, and the installer warns that plugin code runs with MacAmp's access. These are trust and consent controls, not OS-enforced isolation.

The app's ATS configuration allows arbitrary loads to preserve compatibility with HTTP radio stations, Subsonic servers and local media devices. UPnP/DLNA discovery is off by default and sends SSDP multicast only after the user enables it. SSDP LOCATION responses are restricted to active local IPv4 subnets, description/control URLs must stay on the same local network, and HTTP redirects are refused to prevent discovery from becoming an external request. The optional Remote plugin also starts an HTTP listener for local-network clients. This keeps cleartext traffic in scope; users should use trusted networks and should not enable the Remote plugin's no-code mode on a network they do not trust.

The distributed app is not Developer ID signed according to the installation instructions in README. The project uses an ad-hoc/local signing workflow, including local re-signing after document-icon changes. A hardened-runtime and notarization migration therefore needs to begin with a stable signing identity and a release-process change.

## Privacy and data-minimization controls in this branch

- **No analytics SDK or telemetry beacon:** no analytics, advertising, usage-telemetry or automatic crash-reporting SDK/service was found in the app target or pinned Swift package dependency. Functional traffic (updates, radio catalogs, playback, Minibrowser, opt-in Last.fm and explicitly enabled plugins) is described in [PRIVACY.md](PRIVACY.md).
- **API 2 plugin events:** API 1 remains compatible and still sends full source locations. API 2 sends current-track metadata only to plugins declaring `track.metadata`; `track.file` grants local file paths, `track.stream-url` grants HTTP(S) source URLs, and `cache` grants the per-plugin cache path. `playlist.read` grants playlist metadata, not source locations. The `track.gain` `prepare` event deliberately includes the file path required for measurement.
- **Local storage:** the Application Support root is owner-only; `session.json` and `playlist.json` are owner-only files. Plugin log folders and files use owner-only permissions. The Last.fm queue is user-clearable from Preferences.
- **Plugin consent:** General Purpose plugins are disabled after first installation and require explicit installation and enable actions. The trust warning remains necessary because the process is not sandboxed.

API 2 is a **data-minimization boundary between MacAmp and cooperative plugins**, not a security sandbox. An unsandboxed plugin still runs as the current user and can independently read files or open network connections; capability declarations do not constrain the OS.

## Why App Sandbox is not enabled by a one-line entitlement change

The current architecture has several features that need a deliberate file- and process-access design before sandboxing:

1. **User media access:** the player can open files and directories selected by the user, scan media-library folders, edit tags and write recordings or converted files. A sandboxed build needs explicit user-selected access and security-scoped bookmarks for folders and files that remain available across launches.
2. **Application bundle changes:** the document-icon workflow modifies and locally re-signs the installed app bundle. That conflicts with a normal sandboxed application model and needs replacement or removal before enabling the sandbox.
3. **Executable plugins and converters:** the current `Process` model has no per-plugin entitlement boundary. Turning on App Sandbox for the parent would not create separate least-privilege policies for each plugin. Plugins need a brokered interface and separately signed helper/XPC services with narrow entitlements.
4. **Networking:** radio, lyrics, update checks and media playback need outgoing connections (`com.apple.security.network.client`). The optional Remote service needs an inbound listener (`com.apple.security.network.server`). UPnP/DLNA discovery uses UDP multicast; Apple documents that UDP send and receive are controlled separately, so a discovery component may need both network entitlements. Keep these grants in separate helpers rather than granting them to every plug-in. The current `Info.plist` already contains `NSLocalNetworkUsageDescription`, describing UPnP/DLNA discovery and optional plug-in web remote access.
5. **File write access:** the current entitlements include `com.apple.security.files.user-selected.read-only`, which is not sufficient for the existing tag-editing, recording and ripping workflows if App Sandbox is enabled. The sandboxed design needs scoped read/write grants only for user-selected destinations that actually require them; read-only playback and media scanning should remain read-only wherever possible.
6. **Signing and release:** stable Developer ID signing, hardened runtime, notarization and update-signature validation need to be established before changing the distribution model.

Do not enable `com.apple.security.app-sandbox` alone on the existing target: it would break valid file and plugin workflows without creating a meaningful per-plugin security boundary.

## Recommended migration sequence

### Phase 1 — signed distribution foundation

Adopt a stable Developer ID signing identity, enable and test Hardened Runtime, notarize the app and bundled helpers, and verify update artifacts after signing. Re-test document registration, login items, updater replacement and any workflow that currently re-signs the app. Resolve the document-icon bundle mutation before sandboxing.

### Phase 2 — explicit file access

Move media-library folder access to user-selected folder grants and security-scoped bookmarks. Define how read-only playback, tag editing, CD ripping, recording destinations, playlist files and converted media obtain the minimum required read/write access. Revoke stale bookmarks and provide UI to remove remembered folders.

### Phase 3 — plugin broker and isolated helpers

Replace general-purpose direct child-process access with an XPC or launchd-managed helper design. The main app should expose a small, typed IPC contract: player metadata, bounded playback commands, optional file access through explicit grants, and optional network operations. A helper should receive no filesystem or network entitlement by default.

Give separate helpers only the privileges they need. For example, Lyrics may need a narrowly scoped outgoing lookup and read access to the selected track; Radio Recorder needs an outgoing stream connection and write access to one user-selected output folder; Remote needs inbound local-network access but should not receive media-file paths or general file access. Converters should process only the file the user selected for conversion, not gain general access to the user's library. Use `com.apple.security.network.client` for outgoing connections and `com.apple.security.network.server` for inbound listeners; UDP multicast discovery needs both send and receive rights.

### Phase 4 — App Sandbox rollout

Enable App Sandbox on the main app only after file bookmarks, signing, update, plug-in and network boundaries are tested. Keep optional network-server functionality in a separately authorized helper. Test migration and rollback on clean installs and upgrades, including local NAS playback, HTTP radio, file tag editing, library rescans, recordings and plugin removal.

## Threat-model limits

This repository review covers MacAmp's source and its pinned dependency. It does not sandbox or audit arbitrary third-party plugin code, visited websites, radio servers or media servers. An enabled plugin can bypass API 2's data-minimization rules by using its own process privileges. API 1 third-party plugins intentionally retain their historical path and URL access until their publishers migrate them to API 2.

## Apple platform references

- [App Sandbox](https://developer.apple.com/documentation/security/app_sandbox)
- [Configuring the macOS App Sandbox](https://developer.apple.com/documentation/security/configuring-the-macos-app-sandbox)
- [Accessing files from the macOS App Sandbox](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)
- [XPC](https://developer.apple.com/documentation/xpc)
- [Local network privacy (TN3179)](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
- [NSLocalNetworkUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nslocalnetworkusagedescription)
- [Outgoing network entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client)
- [Incoming network entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.server)
