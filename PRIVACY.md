# Privacy and network data

Last reviewed: 13 December 2026.

## Telemetry and analytics

The MacAmp application code contains no analytics SDK, advertising SDK, usage-telemetry beacon, or automatic crash-reporting service. The committed Swift package dependency is AppUpdater; its pinned source implements update-feed retrieval and signed update downloads, not analytics or crash reporting. This source review cannot rule out collection performed by macOS itself, by visited websites, or by third-party plug-ins.

MacAmp does not create a MacAmp account or send a stable installation identifier to an analytics service. The hardware UUID is read locally only to derive the encryption key used by `LocalSecret`; it is not included in the application's network requests.

This statement concerns MacAmp itself. Websites opened in the Minibrowser, radio/media servers, and separately installed plug-ins are independent services or programs and have their own data handling.

## Network requests made by MacAmp

| Feature | When it connects | Data involved | Destination |
|---|---|---|---|
| Update check | Automatic checks are enabled by default. Successful checks are throttled to once per 24 hours; a failed check may be retried on the next launch. A manual check is also available. | A request for the update manifest and ordinary connection metadata such as source IP and HTTP headers. The updater does not attach playlists, track history, or a MacAmp account. | The configured HTTPS update feed on GitHub; the legacy release lookup uses the GitHub API. |
| Radio directory | When the Internet Radio library is populated or refreshed, and only while at least one source is selected. No source selected means no directory request. | Directory request parameters and the `MacAmp/<version>` User-Agent. Radio Browser search/filtering is performed against the locally cached catalog; the local search phrase is not sent as an API search. | Radio Browser, SomaFM, Xiph/Icecast, or the custom URL configured by the user. |
| UPnP / DLNA discovery | Only when **Find media servers on the local network** is enabled in Preferences ▸ Media Library. It is off by default. | Generic SSDP `M-SEARCH` multicast discovery on active multicast-capable interfaces; only numeric IPv4 `LOCATION` addresses on directly connected local subnets are accepted, and description/control URLs cannot redirect outside that network. The discovery request does not include the playlist, track history or user account. | Local network multicast (`239.255.255.250:1900`) and the responding NAS/media-server addresses. |
| Audio/video playback | When a user plays a remote stream or media-server item. | The requested resource URL and normal protocol headers; the remote server sees the client's network address. Subsonic requests include the account name and salted token in URL query parameters. | The selected radio station, Subsonic server, NAS, or other media host. |
| Minibrowser | When the user opens a web page. | Normal WebKit requests to the visited website. The Minibrowser uses a non-persistent website data store, so its cookies and browsing data are not retained between runs. | The websites the user visits. |
| Last.fm Scrobbler | Only after the user connects a Last.fm account **and** enables scrobbling. It is off by default. | Artist, track title and duration are sent as Now Playing information; after the play threshold, a scrobble also includes the track start timestamp. Radio streams, untagged tracks and tracks of 30 seconds or less are skipped. | Last.fm. |

The Last.fm scrobble queue is retained in the local `session.json` until it is sent. Disconnecting removes the saved Last.fm session credential but leaves queued records on this Mac; Preferences ▸ Media Library ▸ Last.fm Scrobbler provides **Clear queue** to delete them explicitly. Reconnecting and enabling scrobbling can send an uncleared queue. Disabling scrobbling prevents uploads while disabled.

The update check can be disabled in Preferences ▸ Setup. Radio catalog requests stop when every source is unchecked and the Custom M3U/PLS URL is empty; already cached station rows remain local and may still be played on explicit user action. The refresh frequency can be set to Never (manual Refresh remains available). UPnP discovery remains silent unless explicitly enabled. The global offline setting in Preferences ▸ Setup prevents MacAmp's network features that honor that setting.

## Plug-ins and data shared with them

Executable plug-ins are separate processes, but they run as the current user without a sandbox. Newly installed General Purpose plug-ins are disabled until the user enables them.

A running General Purpose plug-in receives track metadata and playback state, seek, volume, options, balance and equalizer changes over local standard input. MacAmp does not automatically upload these events to a server.

- **API 1 (legacy):** track and playlist events include absolute local paths and full source URLs for compatibility.
- **API 2:** the current-track event is sent only to plugins declaring `track.metadata`; local paths and HTTP(S) URLs additionally require `track.file` and `track.stream-url`. The internal `subsonic://` and `upnp://` identifiers are not sent by API 2.
- `playlist.read` grants playlist metadata, not source locations by itself. A plugin that also needs file paths or HTTP(S) URLs must declare the corresponding capability.
- `cache` grants the per-plugin cache directory path in `hello.cache`; API 2 omits it otherwise.
- `track.gain` sends the local file path in its dedicated `prepare` event so the plug-in can read tags or measure audio.

Bundled plug-ins have been migrated to API 2 and declare only the source-location capabilities they need. Third-party API 1 plug-ins retain their legacy data access until their publishers migrate them.

**Important:** `MacAmpPluginNetwork` is a manifest declaration shown during installation and in About, not an operating-system permission. A plug-in that declares no network use can still open network connections. MacAmp cannot enforce network isolation while plug-ins run unsandboxed. Install only plug-ins from sources you trust.

Examples in this repository:
- The optional Lyrics plug-in sends the current artist, title and duration to LRCLIB when it needs to look up lyrics and the result is not already cached. It does not make that lookup while the app is in offline mode.
- The optional Remote plug-in starts an HTTP server for devices on the local network and shares selected player metadata with connected clients. Access-code protection can be changed or disabled; without a code, any device that can reach the local service may connect. The server uses HTTP rather than TLS, so do not expose it on an untrusted Wi-Fi network. Tailscale access is optional; the access code is included in the initial link when that mode is enabled.
- The optional Radio Recorder plug-in opens a second connection to the currently playing radio station and saves the stream locally.

Plug-ins may have other network behavior. Their code, publisher and permissions must be reviewed independently of MacAmp's core.

## Data stored on this Mac

- `~/Library/Application Support/MacAmp/session.json` stores application state, including the Last.fm username, queued scrobbles and General Purpose plugin settings. The Last.fm queue and plugin settings are not encrypted in this JSON file. The optional Remote plugin's access code and generated device link are stored in those settings in plaintext; the file is owner-only (0600) inside an owner-only Application Support directory (0700).
- `playlist.json` stores the saved playlist, including local file URLs and track metadata; it is owner-only (0600).
- The Last.fm session credential and Subsonic password are stored in `UserDefaults` encrypted with AES-GCM using a key derived from this Mac's hardware UUID. This is not the macOS Keychain and does not protect the values from other software running as the same user.
- Plug-in diagnostics are written locally under `~/Library/Logs/MacAmp/Plug-ins/` with owner-only directory and file permissions. MacAmp does not upload these logs or automatically forward crash reports.

## Scope

This document describes behavior found in the MacAmp source and its pinned dependency at the review date. It does not describe data collection by Apple, GitHub, Last.fm, Radio Browser, LRCLIB, visited websites, radio/media hosts, or third-party plug-ins; those operators apply their own logging and privacy policies.
