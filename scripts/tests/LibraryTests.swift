import Cocoa
import Foundation
import SQLite3
import AVFoundation
import CoreMedia
import Network
import UniformTypeIdentifiers
import SwiftUI
import CGoom
@testable import MacAmp

private final class FakeLibraryGrantStore: ResourceGrantStore {
    var grants: [ResourceGrant] = []
    func load() throws -> [ResourceGrant] { grants }
    func save(_ grants: [ResourceGrant]) throws { self.grants = grants }
}

private final class FakeLibraryBookmarking: ResourceBookmarking {
    private var urls: [Data: URL] = [:]
    private var sequence = 0
    func makeBookmark(for url: URL, accessMode: ResourceAccessMode) throws -> Data {
        sequence += 1
        let data = Data("library-bookmark-\(sequence)".utf8)
        urls[data] = url
        return data
    }
    func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        guard let url = urls[data] else { throw CocoaError(.fileNoSuchFile) }
        return (url, false)
    }
    func startAccessing(_ url: URL) -> Bool { true }
    func stopAccessing(_ url: URL) {}
}

func libraryTests() {
    testGroup("Media Library: Skinned Lists (gen_ml)") {
        typealias Item = SkinnedListController.Item
        let items = [("All (3)", "3"), ("Zemfira", "10"), ("air", "9"), ("Кино", "4:58"), ("Air", "10:01")].enumerated().map {
            Item(id: AnyHashable($0.offset), values: [$0.element.0, $0.element.1], url: nil)
        }
        func order(_ column: Int?, _ ascending: Bool, pinned: Bool = false) -> [String] {
            SkinnedListController.sorted(items, column: column, ascending: ascending, pinsFirstRow: pinned).map { $0.values[0] }
        }
        assertEqual(order(nil, true), ["All (3)", "Zemfira", "air", "Кино", "Air"], "No sort column: order given")
        assertEqual(order(0, true, pinned: true), ["All (3)", "air", "Air", "Zemfira", "Кино"], "\"All\" row stays on top; ties keep their order")
        assertEqual(order(0, false, pinned: true).first, "All (3)", "Pinned row on top when descending too")
        assertEqual(SkinnedListController.sorted(Array(items.dropFirst()), column: 1, ascending: true, pinsFirstRow: false).map { $0.values[1] },
                    ["4:58", "9", "10", "10:01"], "Numbers and times compare as numbers")

        // Header clicks: same column reverses, another column keeps the direction (ml_local)
        let c = SkinnedListController(columns: [.init(title: "A", width: 50, alignment: .left), .init(title: "B", width: 50, alignment: .left)],
                                      autosave: "Test.\(UUID().uuidString)", defaultSort: "A")
        assertEqual(c.sortColumn, 0, "Default sort column")
        c.clickedHeader(0)
        assertTrue(c.sortColumn == 0 && !c.ascending, "Same column: reversed")
        c.clickedHeader(1)
        assertTrue(c.sortColumn == 1 && !c.ascending, "Other column: keeps the direction")

        // Prefs ▸ Library ▸ Column resizing, when the list gets 100 px wider
        assertEqual(SkinnedListController.resized([100, 50, 50], from: 200, to: 300, mode: 0, sorted: 1), [100, 50, 50], "Normal: columns keep their widths")
        assertEqual(SkinnedListController.resized([100, 50, 50], from: 200, to: 300, mode: 1, sorted: 1), [100, 150, 50], "Selected column only: sorted column takes it")
        assertEqual(SkinnedListController.resized([100, 50, 50], from: 200, to: 100, mode: 1, sorted: nil), [100, 50, 16], "No sort: last column, never under 16 px")
        assertEqual(SkinnedListController.resized([100, 50, 50], from: 200, to: 300, mode: 2, sorted: 1), [150, 75, 75], "Proportional: all scale")

        // Base skin leaves the list selection colours unset: they follow the playlist selection, as in wa_dlg.h
        SkinManager.shared.resetToBaseSkin()
        let theme = GenexTheme.current
        assertEqual(theme.ns(.selectionBackground), theme.ns(.playlistSelection), "Selection bar falls back to the playlist selection")
        assertEqual(theme.ns(.selectionText), theme.ns(.windowText), "Selection text falls back to window text")
    }

    testGroup("Library preferences (2.95 General / Internet Radio)") {
        let state = AppState()
        assertTrue(!state.libraryRememberSearch && state.libraryPlayWholePlaylist && !state.libraryPlayWholeQuery, "2.95 defaults (General)")
        assertTrue(state.libraryOnLightningBolt && state.libraryTVButtonOpensVideo, "Bolt and TV button open the Library")
        assertEqual(state.radioRefreshHours, 1, "Radio list refreshes hourly")
        assertEqual(RadioProviders.enabledProviders(state: state), [.radiobrowser, .somafm], "Radio directory defaults to Radio Browser and SomaFM")
        state.radioEnableRadioBrowser = false
        state.radioEnableSomaFM = false
        state.radioEnableIcecast = false
        assertTrue(RadioProviders.enabledProviders(state: state).isEmpty, "Unchecking every provider disables automatic directory requests")
        state.radioCustomURL = "https://example.com/stations.m3u"
        assertEqual(RadioProviders.enabledProviders(state: state), [.custom], "A custom directory works without built-in providers")
        assertEqual(MainWindowView.lightningBolt, NSRect(x: 253, y: 91, width: 13, height: 15), "Lightning bolt hit area")
    }

    testGroup("Media Library: Window, Radio, Prefs") {
        var item = MediaLibraryItem(url: URL(fileURLWithPath: "/Music/a.mp3"), title: "A")
        item.length = 3725
        assertEqual(LibraryActions.summary([item]), "1 item [1:02:05]", "Status line: one item, h:mm:ss")
        item.length = 65
        assertEqual(LibraryActions.summary([item, item]), "2 items [2:10]", "Status line: m:ss")
        assertEqual(LibraryActions.summary([]), "0 items [0:00]", "Status line: empty")
        var endless = MediaLibraryItem(url: URL(string: "upnp://h/1")!, title: "x")
        endless.length = .infinity
        assertEqual(endless.length, 0, "A length no clock can show counts as unknown")
        endless.length = 1e300
        let longer = try LibraryQuery.parse("length > 5")
        assertTrue(endless.length == 0 && LibraryActions.summary([endless]) == "1 item [0:00]" && !longer.matches(endless),
                   "Summary and queries survive it")
        // Radio Browser JSON (fields MacAmp reads)
        let json = #"[{"stationuuid":"u1","name":"Radio Paradise","url_resolved":"https://stream.radioparadise.com/mp3-192","tags":"eclectic, rock","bitrate":192,"clickcount":1500,"codec":"MP3","extra":1}]"#
        let stations = try JSONDecoder().decode([RadioStation].self, from: Data(json.utf8))
        assertEqual(stations.first?.genre, "eclectic", "Station genre: first tag")
        assertEqual(stations.first?.streamURL?.host, "stream.radioparadise.com", "Station stream URL")
        assertTrue(RadioDirectory.Bandwidth.broadband.minBitrate == 128 && RadioDirectory.Bandwidth.low.maxBitrate == 63, "Bandwidth bounds")
        assertTrue(RadioDirectory.Bandwidth.any.minBitrate == nil && RadioDirectory.Bandwidth.any.maxBitrate == nil, "Bandwidth Any: no filter")
        // Preferences ▸ Options ▸ Media Library, Window menu, ⌥L, size behaviour
        assertEqual(PrefTreeItem.library.parent, .options, "Media Library page under Options")
        assertTrue(WindowID.library.keepsOwnSize, "Library keeps its size at 2x")
        let state = AppState()
        assertEqual(state.libraryMaxStreams, 500, "Radio: 500 stations by default")
        assertTrue(!state.libraryDoubleClickEnqueues && !state.isLibraryVisible, "Double-click plays; library hidden by default")
    }

    testGroup("Media Library: Queries, Scanning, Search") {
        func item(_ artist: String, _ title: String, length: Double = 200, video: Bool = false, path: String = "/Music/x.mp3") -> MediaLibraryItem {
            var i = MediaLibraryItem(url: URL(fileURLWithPath: path), title: title)
            i.artist = artist; i.length = length; i.isVideo = video
            return i
        }
        let air = item("Air", "La Femme d'Argent", length: 430, path: "/Music/Air/01.mp3")
        let airShort = item("Air", "Sexy Boy", length: 298, path: "/Music/Air/02.mp3")
        let clip = item("Massive Attack", "Teardrop", length: 330, video: true, path: "/Volumes/Video/teardrop.mp4")
        let all = [air, airShort, clip]
        func run(_ q: String) throws -> [String] { let query = try LibraryQuery.parse(q); return all.filter(query.matches).map(\.title) }
        // Winamp's own examples (Add view dialog)
        assertEqual(try run("type = 0"), ["La Femme d'Argent", "Sexy Boy"], "type = 0: audio")
        assertEqual(try run("type = 1"), ["Teardrop"], "type = 1: video")
        assertEqual(try run("type = 0 & artist = \"air\" & length > 360"), ["La Femme d'Argent"], "Audio by Air longer than 360 s")
        assertEqual(try run("filename BEGINS /Volumes"), ["Teardrop"], "filename BEGINS")
        assertEqual(try run("title HAS boy | artist LIKE \"mass*\""), ["Sexy Boy", "Teardrop"], "HAS, LIKE with *, OR")
        assertEqual(try run("!(artist = air)"), ["Teardrop"], "NOT and parentheses")
        assertEqual(try run(""), ["La Femme d'Argent", "Sexy Boy", "Teardrop"], "Empty query: everything")
        assertTrue((try? LibraryQuery.parse("colour = red")) == nil, "Unknown field rejected")
        assertTrue((try? LibraryQuery.parse("artist = \"air")) == nil, "Unterminated quote rejected")
        assertEqual(MediaLibrary.filter(all, search: "air sexy").map(\.title), ["Sexy Boy"], "Search: every word must match")

        // Scanning a folder, compact, persistence
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/library", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let src = try makeTestWAV(named: "lib-src.wav", seconds: 1.0)
        for name in ["a.wav", "sub/b.wav", "notes.txt"] { try FileManager.default.copyItem(at: src, to: dir.appendingPathComponent(name)) }
        let outside = dir.deletingLastPathComponent().appendingPathComponent("library-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let outsideAudio = outside.appendingPathComponent("outside.wav")
        try FileManager.default.copyItem(at: src, to: outsideAudio)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("escaped.wav"), withDestinationURL: outsideAudio)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("escaped-folder"), withDestinationURL: outside)
        let storeDir = dir.deletingLastPathComponent().appendingPathComponent("library-db-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }
        let store = storeDir.appendingPathComponent("library.sqlite")
        let manager = try ResourceAccessManager(store: FakeLibraryGrantStore(), bookmarking: FakeLibraryBookmarking())
        let library = MediaLibrary(database: LibraryDatabase(url: store))
        let panelLease = try manager.adoptOpenPanelURL(dir)
        let added = awaitValue { () -> Bool in
            do { try await library.addDirectory(dir, using: manager); return true }
            catch { return false }
        }
        panelLease.close()
        assertTrue(added, "Selected folder is bookmarked and scanned")
        let folderGrantID = manager.grantID(for: dir, kind: .directory)
        assertEqual(library.folderGrantIDs[dir.standardizedFileURL.path], folderGrantID,
                    "Library folder stores the exact persistent grant ID")
        assertEqual(library.foldersRequiringAccess.count, 0, "New folder has an active grant")
        assertEqual(library.items.map { $0.url.lastPathComponent }.sorted(), ["a.wav", "b.wav"], "Scan finds audio files in subfolders, skips others")
        assertEqual(MediaLibrary.audioFiles(in: dir).map(\.lastPathComponent).sorted(), ["a.wav", "b.wav"],
                    "Library scans skip file and directory symlinks that point outside the selected folder")
        let linkedRoot = dir.deletingLastPathComponent().appendingPathComponent("library-root-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: linkedRoot) }
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: dir)
        assertTrue(!MediaLibrary.isSafeDirectoryRoot(linkedRoot),
                   "A symbolic link is never accepted as a library root")
        assertTrue(MediaLibrary.audioFiles(in: linkedRoot).isEmpty,
                   "A selected root symlink is not recursively scanned")
        let linkedRootLease = try manager.adoptOpenPanelURL(linkedRoot)
        let linkedRootAdded = awaitValue { () -> Bool in
            do { try await library.addDirectory(linkedRoot, using: manager); return true }
            catch { return false }
        }
        linkedRootLease.close()
        assertTrue(!linkedRootAdded, "A symlink cannot be persisted as a Media Library root")
        assertTrue(library.items.allSatisfy { abs($0.length - 1) < 0.1 }, "Lengths read")
        assertEqual(library.views.map(\.name), ["Audio", "Video"], "Default views: Local Media ▸ Audio / Video")
        library.createPlaylist(named: "Mix", tracks: [library.items[0].track])
        try FileManager.default.removeItem(at: dir.appendingPathComponent("a.wav"))
        assertEqual(library.compact(using: manager), 1, "Compact checks files only beneath granted folders")
        let reloaded = MediaLibrary(database: LibraryDatabase(url: store))
        assertEqual(reloaded.items.map { $0.url.lastPathComponent }, ["b.wav"], "Library saved and reloaded")
        assertEqual(reloaded.playlists.map(\.name), ["Mix"], "Playlists saved")
        assertEqual(reloaded.folders.map(\.lastPathComponent), ["library"], "Folders remembered for rescans")
        assertEqual(reloaded.folderGrantIDs[dir.standardizedFileURL.path], folderGrantID,
                    "Folder grant ID survives SQLite reload")
        awaitValue { await reloaded.rescan(using: manager) }
        assertEqual(reloaded.items.map { $0.url.lastPathComponent }, ["b.wav"], "Rescan reacquires its bookmark after reload")

        // A legacy database can still have a folder path but no grant ID. Re-selecting that exact
        // folder uses addDirectory's existing upsert path to persist a grant and rescan without losing items.
        let legacyStoreDir = dir.deletingLastPathComponent().appendingPathComponent("legacy-library-db-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: legacyStoreDir) }
        let legacyDatabase = LibraryDatabase(url: legacyStoreDir.appendingPathComponent("library.sqlite"))
        assertTrue(legacyDatabase.saveLibrary(items: reloaded.items, folders: [dir], folderGrantIDs: [:],
                                              views: reloaded.views, playlists: reloaded.playlists),
                   "Legacy path-only folder row is written without a grant relationship")
        let legacyLibrary = MediaLibrary(database: legacyDatabase)
        assertEqual(legacyLibrary.foldersRequiringAccess.map(\.standardizedFileURL.path), [dir.standardizedFileURL.path],
                    "A path-only legacy folder is shown as requiring access")
        let repairPanelLease = try manager.adoptOpenPanelURL(dir)
        let repaired = awaitValue { () -> Bool in
            do { try await legacyLibrary.addDirectory(dir, using: manager); return true }
            catch { return false }
        }
        repairPanelLease.close()
        assertTrue(repaired, "Selecting the original folder restores its persistent grant and rescans it")
        assertTrue(legacyLibrary.folderGrantIDs[dir.standardizedFileURL.path] != nil,
                   "The restored folder has a saved grant ID")
        assertTrue(legacyLibrary.foldersRequiringAccess.isEmpty,
                   "The repaired legacy folder no longer requires access")
        assertEqual(legacyLibrary.items.map(\.url.lastPathComponent), ["b.wav"],
                    "Repair preserves the existing library rows and rescans the original folder")
    }

    testGroup("Bounded network responses") {
        let exactBody = Data(repeating: 0x41, count: 128)
        let exactServer = try TestHTTPServer { _ in ("text/plain", exactBody) }
        defer { exactServer.stop() }
        var exactRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(exactServer.port)/exact")!)
        exactRequest.timeoutInterval = 5
        let exact = awaitValue { try? await MacAmpNetwork.data(for: exactRequest, maximumBytes: exactBody.count).0 }
        assertEqual(exact, exactBody, "Response at the byte ceiling is accepted")

        let largeServer = try TestHTTPServer { _ in ("text/plain", Data(repeating: 0x42, count: 1024)) }
        defer { largeServer.stop() }
        var largeRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(largeServer.port)/large")!)
        largeRequest.timeoutInterval = 5
        let rejected = awaitValue { () -> Bool in
            do {
                _ = try await MacAmpNetwork.data(for: largeRequest, maximumBytes: exactBody.count)
                return false
            } catch let error as URLError {
                return error.code == .dataLengthExceedsMaximum
            } catch {
                return false
            }
        }
        assertTrue(rejected, "Response exceeding the byte ceiling is cancelled and rejected")
    }

    testGroup("LocalSecret: hardware key fail-closed") {
        assertTrue(LocalSecret.key(forHardwareUUID: nil) == nil, "Missing hardware UUID never falls back to a fixed encryption key")
        assertTrue(LocalSecret.key(forHardwareUUID: "") == nil, "Empty hardware UUID never derives a key")
        assertTrue(LocalSecret.key(forHardwareUUID: "   ") == nil, "Whitespace-only hardware UUID never derives a key")
        assertTrue(LocalSecret.key(forHardwareUUID: "platform-uuid") != nil, "A valid platform UUID derives a device-local key")
    }

    testGroup("Subsonic: token, responses, subsonic:// tracks") {
        assertEqual(Subsonic.maxAPIResponseBytes, 32 << 20, "Subsonic JSON response memory ceiling")
        assertEqual(Subsonic.maxCoverArtBytes, 12 << 20, "Subsonic cover art memory ceiling")
        // Token example from the Subsonic API docs
        assertEqual(Subsonic.token(password: "sesame", salt: "c19b2d"), "26719a1196d2a940705a59634eb18eab", "md5(password + salt)")
        let url = Subsonic.requestURL("ping", server: "http://music.local:4533", user: "admin", password: "sesame", salt: "c19b2d")!.absoluteString
        assertTrue(url.hasPrefix("http://music.local:4533/rest/ping.view?") && url.contains("t=26719a1196d2a940705a59634eb18eab") && url.contains("s=c19b2d"),
                   "Request carries user, token and salt (\(url))")
        assertTrue(!url.contains("sesame") && !url.contains("p="), "The password itself is never in the URL")
        assertEqual(Subsonic.normalized(" music.local:4533/ "), "http://music.local:4533", "Server address: scheme added, slash dropped")
        assertEqual(Subsonic.normalized("https://nd.example.org"), "https://nd.example.org", "https kept")
        assertEqual(Subsonic.normalized("http://demo.subsonic.org/login.view?user=guest&password=guest"), "http://demo.subsonic.org", "A web page of the server: its root")
        assertEqual(Subsonic.normalized("https://demo.navidrome.org/app/#/login"), "https://demo.navidrome.org", "Navidrome's web app address: its root")
        assertEqual(Subsonic.normalized("https://host.example/music/rest/"), "https://host.example/music", "A path prefix stays, /rest goes")
        assertTrue(Subsonic.credentials(in: "http://demo.subsonic.org/login.view?user=guest&password=secret")! == ("guest", "secret"), "User and password from a pasted link")
        assertTrue(Subsonic.savePassword("sesame", server: "http://music.local:4533/", user: " admin"), "Password saved")
        assertEqual(Subsonic.savedPassword(server: "http://music.local:4533", user: "admin"), "sesame", "Read back for the same server and user")
        let stored = UserDefaults.standard.data(forKey: Subsonic.passwordDefaultsPrefix + "admin@http://music.local:4533") ?? Data()
        assertTrue(!stored.isEmpty && stored.range(of: Data("sesame".utf8)) == nil, "Stored encrypted, not as plain text")
        Subsonic.savePassword("", server: "http://music.local:4533", user: "admin")
        assertTrue(Subsonic.savedPassword(server: "http://music.local:4533", user: "admin") == nil, "An empty password removes it")
        assertTrue(Subsonic.credentials(in: "http://h/rest/ping.view?u=bob&p=enc:736563726574")! == ("bob", "secret"), "u= / p=enc: hex")
        assertTrue(Subsonic.credentials(in: "http://music.local:4533") == nil, "A plain address has none")

        // Saved server answers (OpenSubsonic examples; Cyrillic; empty results come without the array)
        let artists = Data("""
        {"subsonic-response":{"status":"ok","version":"1.16.1","artists":{"ignoredArticles":"The","index":[
          {"name":"A","artist":[{"id":"5","name":"Antígona","albumCount":1}]},
          {"name":"К","artist":[{"id":"9","name":"Кино","albumCount":3}]}]}}}
        """.utf8)
        assertEqual(try Subsonic.parseArtists(Subsonic.payload(artists, key: "artists")).map(\.name), ["Antígona", "Кино"], "getArtists: every index flattened")
        let empty = Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1","artists":{"ignoredArticles":"The"}}}"#.utf8)
        assertEqual(try Subsonic.parseArtists(Subsonic.payload(empty, key: "artists")).count, 0, "Empty collection")
        let album = Data("""
        {"subsonic-response":{"status":"ok","version":"1.16.1","album":{"id":"6","name":"Группа крови","song":[
          {"id":"79","title":"Закрой за мной дверь","artist":"Кино","album":"Группа крови","track":2,"discNumber":1,"duration":254,"suffix":"flac"},
          {"id":"78","title":"Группа крови","artist":"Кино","album":"Группа крови","track":1,"discNumber":1,"duration":286,"suffix":"mp3","year":1988}]}}}
        """.utf8)
        let songs = try Subsonic.parseAlbum(Subsonic.payload(album, key: "album"))
        assertEqual(songs.map(\.title), ["Группа крови", "Закрой за мной дверь"], "getAlbum: tracks in album order")
        assertEqual(songs[0].trackItem.duration, 286, "Length straight from the server")
        assertEqual(songs[0].trackItem.artist, "Кино", "Artist straight from the server")
        assertEqual(songs[0].libraryItem.year, "1988", "Year for the list")
        let none = Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1","searchResult3":{}}}"#.utf8)
        assertEqual(try Subsonic.parseSearch(Subsonic.payload(none, key: "searchResult3")).count, 0, "search3 with nothing found")
        let failed = Data(#"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":40,"message":"Wrong username or password"}}}"#.utf8)
        do {
            _ = try Subsonic.payload(failed, key: "artists")
            assertTrue(false, "A failed answer throws")
        } catch let error as SubsonicError {
            assertEqual(error, SubsonicError(code: 40, message: "Wrong username or password"), "Failed status (HTTP 200) becomes the server's error")
        }
        assertTrue((try? Subsonic.payload(Data("<html>".utf8), key: nil)) == nil, "Not a Subsonic server")
        let scalar = Data(#"{"subsonic-response":{"status":"ok","artists":"x"}}"#.utf8)
        assertTrue((try? Subsonic.payload(scalar, key: "artists")) == nil, "A string where a list should be: an error, not a crash")

        // Playlist entries: subsonic://song/<id>.<suffix>, nothing secret, saved and read back
        let track = songs[1].trackItem
        assertEqual(track.url.absoluteString, "subsonic://song/79.flac", "Track URL has only the song id and type")
        assertEqual(Subsonic.songID(track.url), "79", "Song id read back")
        let saved = String(data: try JSONEncoder().encode([track]), encoding: .utf8)!
        assertTrue(!saved.contains("t=") && !saved.contains("music.local"), "playlist.json holds no server or token")
        assertEqual(try JSONDecoder().decode([TrackItem].self, from: Data(saved.utf8)).first?.url, track.url, "Entry read back from playlist.json")
        assertEqual(TrackItem.entry(url: track.url).artist, "", "A Subsonic entry isn't an Internet Stream")
        assertEqual(PlaylistIO.resolveEntry("subsonic://song/79.flac", baseURL: URL(fileURLWithPath: "/tmp/")), track.url, "And comes back from an M3U line")

        // Download through a local server: stream with format=raw, an error answer, then the cache
        let wav = try Data(contentsOf: try makeTestWAV(named: "subsonic-src.wav", seconds: 0.5))
        let server = try TestHTTPServer { path in
            if path.contains("/rest/stream.view") && path.contains("id=78") && path.contains("format=raw") { return ("audio/wav", wav) }
            return ("application/json", Data(#"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":70,"message":"Song not found"}}}"#.utf8))
        }
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)"
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/subsonic", isDirectory: true)
        try? FileManager.default.removeItem(at: cache)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let got = awaitValue { try? await Subsonic.download(id: "78", to: cache.appendingPathComponent("78.wav"), server: base, user: "u", password: "p") }
        assertEqual(got.flatMap { try? Data(contentsOf: $0) }, wav, "stream: the original file downloaded")
        let downloadDirectoryMode = (try? FileManager.default.attributesOfItem(atPath: cache.path)[.posixPermissions] as? NSNumber)?.intValue
        let downloadFileMode = (try? FileManager.default.attributesOfItem(atPath: cache.appendingPathComponent("78.wav").path)[.posixPermissions] as? NSNumber)?.intValue
        assertEqual(downloadDirectoryMode, 0o700, "Downloaded media cache directory is owner-only")
        assertEqual(downloadFileMode, 0o600, "Downloaded media cache file is owner-only")
        let subsonicCacheMode = (try? FileManager.default.attributesOfItem(atPath: Subsonic.cacheFolder.path)[.posixPermissions] as? NSNumber)?.intValue
        assertEqual(subsonicCacheMode, 0o700, "Existing Subsonic cache directory is tightened to owner-only")
        let missing = awaitValue { () -> String in
            do { _ = try await Subsonic.download(id: "1", to: cache.appendingPathComponent("1.mp3"), server: base, user: "u", password: "p"); return "" }
            catch { return error.localizedDescription }
        }
        assertEqual(missing, "Song not found", "An error body instead of audio is reported, not saved")
        assertTrue(!FileManager.default.fileExists(atPath: cache.appendingPathComponent("1.mp3").path), "Nothing cached for it")
        let cached = Subsonic.cacheFolder.appendingPathComponent("cached1.wav")
        try FileManager.default.createDirectory(at: Subsonic.cacheFolder, withIntermediateDirectories: true)
        try wav.write(to: cached)
        let local = awaitValue { try? await Subsonic.localFile(for: Subsonic.trackURL(id: "cached1", suffix: "wav")) }
        assertEqual(local?.standardizedFileURL, cached.standardizedFileURL, "A cached track plays without the network")
        let engine = AudioEngine.shared
        assertTrue(abs((try loadSync(engine, Subsonic.trackURL(id: "cached1", suffix: "wav"))).duration - 0.5) < 0.05, "The engine plays a subsonic:// track as a file (seekable, with length)")
        engine.stop()
        try? FileManager.default.removeItem(at: cached)

        // Shared cache (Converted + Subsonic): newest files across both folders stay within limit,
        // the playing file stays even above the limit, .partial. files are untouched, and clear leaves only the playing file
        let pruneConv = cache.appendingPathComponent("prune-converted", isDirectory: true)
        let pruneSub = cache.appendingPathComponent("prune-subsonic", isDirectory: true)
        try FileManager.default.createDirectory(at: pruneConv, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pruneSub, withIntermediateDirectories: true)
        let folders = [pruneConv, pruneSub]
        let c0 = pruneSub.appendingPathComponent("c0.bin") // oldest (playing)
        let c1 = pruneConv.appendingPathComponent("c1.bin") // middle (converted)
        let c2 = pruneSub.appendingPathComponent("c2.bin") // newest (subsonic)
        let partial = pruneConv.appendingPathComponent("work.partial.flac")
        for (f, age) in [(c0, 300.0), (c1, 200.0), (c2, 100.0), (partial, 400.0)] {
            try Data(count: 1000).write(to: f)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: f.path)
        }
        assertEqual(CacheStore.size(in: folders), 3000, "In-progress .partial. files are not counted in cache size")
        CacheStore.trim(limit: 1500, keeping: c0, folders: folders)
        assertTrue(FileManager.default.fileExists(atPath: c0.path) && FileManager.default.fileExists(atPath: c2.path),
                   "Newest file and playing file are kept across both folders")
        assertTrue(!FileManager.default.fileExists(atPath: c1.path), "Older file over the limit is removed")
        assertTrue(FileManager.default.fileExists(atPath: partial.path), "In-progress .partial. file is never touched")
        CacheStore.clear(keeping: c0, folders: folders)
        assertTrue(FileManager.default.fileExists(atPath: c0.path) && !FileManager.default.fileExists(atPath: c2.path)
                   && FileManager.default.fileExists(atPath: partial.path),
                   "Clear removes everything except the playing file and .partial. conversions")
        assertEqual(AppState().cacheLimitBytes, 1 << 30, "Default cache limit is 1 GB")

        // Active playing file (CacheStore.activeFile()) is protected even when oldest and without passing keeping:,
        // and playing from cache updates modification date so eviction follows last playback (LRU)
        let activeOld = Subsonic.cacheFolder.appendingPathComponent("lru-active-old.wav")
        let secondNew = Subsonic.cacheFolder.appendingPathComponent("lru-second-new.wav")
        defer {
            engine.stop()
            try? FileManager.default.removeItem(at: activeOld)
            try? FileManager.default.removeItem(at: secondNew)
        }
        try wav.write(to: activeOld)
        try wav.write(to: secondNew)
        _ = try loadSync(engine, activeOld)
        engine.preparePaused(at: 0)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: activeOld.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: secondNew.path)
        CacheStore.trim(limit: Int64(wav.count / 2), folders: [Subsonic.cacheFolder])
        assertTrue(FileManager.default.fileExists(atPath: activeOld.path), "Oldest active playing file survives trim without keeping:")
        assertTrue(!FileManager.default.fileExists(atPath: secondNew.path), "Newer non-active file over limit is evicted")

        try wav.write(to: secondNew)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: activeOld.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -50)], ofItemAtPath: secondNew.path)
        _ = try loadSync(engine, activeOld)
        engine.stop()
        let activeMtime = (try? FileManager.default.attributesOfItem(atPath: activeOld.path)[.modificationDate] as? Date) ?? .distantPast
        let secondMtime = (try? FileManager.default.attributesOfItem(atPath: secondNew.path)[.modificationDate] as? Date) ?? .distantFuture
        assertTrue(activeMtime > secondMtime, "Playing a cached file refreshes its modification date for LRU eviction")
        CacheStore.trim(limit: Int64(wav.count + wav.count / 2), folders: [Subsonic.cacheFolder])
        assertTrue(FileManager.default.fileExists(atPath: activeOld.path) && !FileManager.default.fileExists(atPath: secondNew.path),
                   "Recently played cached file stays while less recently played file is evicted")
    }

    testGroup("Media servers (UPnP / DLNA): SSDP, description, Browse, upnp:// tracks") {
        assertEqual(UPnP.maxDescriptionBytes, 1 << 20, "UPnP descriptions are bounded")
        assertEqual(UPnP.maxBrowseBytes, 8 << 20, "UPnP Browse XML responses are bounded")
        assertEqual(UPnP.maxAlbumArtBytes, 12 << 20, "UPnP cover art responses are bounded")
        assertEqual(UPnP.location(in: "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nLocation: http://127.0.0.1:8200/rootDesc.xml\r\nST: urn:schemas-upnp-org:device:MediaServer:1\r\n\r\n"),
                    URL(string: "http://127.0.0.1:8200/rootDesc.xml"), "SSDP answer: local LOCATION accepted")
        assertTrue(UPnP.location(in: "HTTP/1.1 200 OK\r\nLocation: https://8.8.8.8/rootDesc.xml\r\n\r\n") == nil,
                   "A public LOCATION cannot redirect discovery to the Internet")
        assertTrue(UPnP.location(in: "HTTP/1.1 200 OK\r\nST: x\r\n\r\n") == nil, "No LOCATION: ignored")
        assertTrue(UPnP.location(in: "HTTP/1.1 200 OK\r\nLOCATION: file:///etc/hosts\r\n\r\n") == nil, "LOCATION of a file on this Mac: ignored")
        assertTrue(!UPnP.multicastInterfaces().isEmpty && !UPnP.multicastInterfaces().contains { $0.s_addr == inet_addr("127.0.0.1") },
                   "M-SEARCH goes out on every network but loopback")
        assertEqual(UPnP.seconds("0:04:14.000"), 254, "DIDL duration H:MM:SS.mmm")
        assertEqual(UPnP.seconds("1:00:01"), 3601, "Hours count")

        // Device description: relative controlURL, the root device's name, ContentDirectory among other services
        let description = Data("""
        <?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>
          <deviceType>urn:schemas-upnp-org:device:MediaServer:1</deviceType><friendlyName>DiskStation</friendlyName>
          <UDN>uuid:4d696e69-444c-164e-9d41-001132abcdef</UDN><serviceList>
          <service><serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType><controlURL>/ctl/ConnectionMgr</controlURL></service>
          <service><serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType><controlURL>/ctl/ContentDir</controlURL></service>
          </serviceList></device></root>
        """.utf8)
        let desc = UPnP.parseDescription(description, location: URL(string: "http://192.168.1.10:8200/rootDesc.xml")!)
        let fileBase = Data(String(decoding: description, as: UTF8.self).replacingOccurrences(of: "<device>", with: "<URLBase>file:///etc/</URLBase><device>", options: [], range: nil).utf8)
        assertTrue(UPnP.parseDescription(fileBase, location: URL(string: "http://192.168.1.10:8200/rootDesc.xml")!) == nil, "Control URL on this Mac: not a server")
        assertEqual(desc?.name, "DiskStation", "Server name")
        assertEqual(desc?.id, "uuid:4d696e69-444c-164e-9d41-001132abcdef", "UDN is the id")
        assertEqual(desc?.control.absoluteString, "http://192.168.1.10:8200/ctl/ContentDir", "ContentDirectory control URL resolved against LOCATION")
        assertEqual(desc?.serviceType, "urn:schemas-upnp-org:service:ContentDirectory:1", "Exact service type for SOAPACTION")
        let renderer = Data("<root><device><friendlyName>TV</friendlyName><serviceList><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/a</controlURL></service></serviceList></device></root>".utf8)
        assertTrue(UPnP.parseDescription(renderer, location: URL(string: "http://h/")!) == nil, "A device without ContentDirectory isn't a server")

        // BrowseResponse: escaped DIDL-Lite; folders, audio tracks, a photo and an rtsp-only item skipped
        let didl = """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">
        <container id="64$1" parentID="64" childCount="12"><dc:title>Кино &amp; Аквариум</dc:title><upnp:class>object.container.storageFolder</upnp:class></container>
        <item id="64$2" parentID="64"><dc:title>Группа крови</dc:title><upnp:artist>Кино</upnp:artist><upnp:album>Группа крови</upnp:album>
          <upnp:originalTrackNumber>1</upnp:originalTrackNumber><dc:date>1988-01-01</dc:date><upnp:class>object.item.audioItem.musicTrack</upnp:class>
          <res protocolInfo="http-get:*:audio/flac:*" duration="0:04:46.000">http://192.168.1.10:8200/MediaItems/22</res></item>
        <item id="64$3" parentID="64"><dc:title>Song</dc:title><dc:creator>Band</dc:creator><upnp:class>object.item.audioItem.musicTrack</upnp:class>
          <res protocolInfo="http-get:*:audio/mpeg:DLNA.ORG_PN=MP3" duration="0:03:00">http://192.168.1.10:8200/MediaItems/23.mp3</res></item>
        <item id="64$4" parentID="64"><dc:title>cover</dc:title><upnp:class>object.item.imageItem.photo</upnp:class>
          <res protocolInfo="http-get:*:image/jpeg:*">http://192.168.1.10:8200/AlbumArt/1.jpg</res></item>
        <item id="64$5" parentID="64"><dc:title>rtsp</dc:title><upnp:class>object.item.audioItem</upnp:class>
          <res protocolInfo="rtsp-rtp-udp:*:audio/mpeg:*">rtsp://192.168.1.10/x</res></item>
        </DIDL-Lite>
        """
        func browseAnswer(_ didl: String, returned: Int, total: Int, cdata: Bool = false) -> Data {
            let result = cdata ? "<![CDATA[\(didl)]]>" : UPnP.escaped(didl)
            return Data("""
            <?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>\
            <u:BrowseResponse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1"><Result>\(result)</Result>\
            <NumberReturned>\(returned)</NumberReturned><TotalMatches>\(total)</TotalMatches><UpdateID>1</UpdateID></u:BrowseResponse></s:Body></s:Envelope>
            """.utf8)
        }
        let page = try UPnP.parseBrowse(browseAnswer(didl, returned: 5, total: 5))
        assertEqual(page.entries.map(\.title), ["Кино & Аквариум", "Группа крови", "Song"], "Folders and audio tracks, photo and rtsp skipped")
        assertTrue(page.entries[0].isFolder && !page.entries[1].isFolder, "A container is a folder")
        let blood = page.entries[1]
        assertEqual(blood.url?.absoluteString, "upnp://192.168.1.10:8200/MediaItems/22#flac", "Track: upnp:// with the type from protocolInfo")
        assertEqual(blood.duration, 286, "Length from res@duration")
        let local = didl.replacingOccurrences(of: "http://192.168.1.10:8200/MediaItems/23.mp3", with: "file:///etc/hosts")
            .replacingOccurrences(of: "<upnp:originalTrackNumber>", with: "<upnp:albumArtURI>file:///etc/a.jpg</upnp:albumArtURI><upnp:originalTrackNumber>")
        let localPage = try UPnP.parseBrowse(browseAnswer(local, returned: 5, total: 5)).entries
        assertTrue(localPage.map(\.title) == ["Кино & Аквариум", "Группа крови"] && localPage[1].albumArt == nil, "Tracks and covers on this Mac skipped")
        assertEqual(blood.artist, "Кино", "upnp:artist")
        assertEqual(blood.year, "1988", "Year from dc:date")
        assertEqual(blood.trackNumber, 1, "Track number")
        assertEqual(page.entries[2].artist, "Band", "dc:creator when there's no upnp:artist")
        assertEqual(page.entries[2].url?.absoluteString, "upnp://192.168.1.10:8200/MediaItems/23.mp3", "No fragment when the path has a type")
        assertEqual(try UPnP.parseBrowse(browseAnswer(didl, returned: 5, total: 5, cdata: true)).entries.count, 3, "DIDL in CDATA")
        let latin1 = didl.replacingOccurrences(of: "Кино &amp; Аквариум", with: "Ñâîáîäà îò èçâåñòíîãî").replacingOccurrences(of: "<dc:creator>Band", with: "<dc:creator>Björk").replacingOccurrences(of: "<upnp:artist>Кино", with: "<upnp:artist>Êèíî")
        let repaired = try UPnP.parseBrowse(browseAnswer(latin1, returned: 5, total: 5)).entries
        assertEqual(repaired[0].title, "Свобода от известного", "CP1251 tag passed on as Latin-1 (Synology) is repaired")
        assertEqual(repaired[2].artist, "Björk", "Real Latin-1 names stay")
        assertEqual(repaired[1].artist, "Кино", "Artist repaired too")
        let fault = Data("""
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault><faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring>
        <detail><UPnPError xmlns="urn:schemas-upnp-org:control-1-0"><errorCode>701</errorCode><errorDescription>No such object</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>
        """.utf8)
        do { _ = try UPnP.parseBrowse(fault); assertTrue(false, "A SOAP fault throws") }
        catch { assertEqual(error.localizedDescription, "No such object", "SOAP fault: the UPnP error's description") }

        // Playlist entries and the cache
        assertEqual(UPnP.httpURL(blood.url!)?.absoluteString, "http://192.168.1.10:8200/MediaItems/22", "upnp:// → http for the download")
        assertEqual(UPnP.cacheFile(for: blood.url!)?.pathExtension, "flac", "Cached file gets the type")
        // A fragment that isn't a type (a playlist's or a server's "../..") never leaves the cache folder
        for odd in ["upnp://h/x#../../../../Library/LaunchAgents/a.plist", "upnp://h/x#..%2F..%2Fa", "upnp://h/x#a/b"] {
            let file = UPnP.cacheFile(for: URL(string: odd)!)!
            assertEqual(file.standardizedFileURL.deletingLastPathComponent().path, UPnP.cacheFolder.standardizedFileURL.path, "Cache file stays in the cache: \(odd)")
            assertEqual(file.pathExtension, "mp3", "An odd fragment is no type")
        }
        // The server's counts drive the paging loop; durations no clock can show are unknown
        let huge = try UPnP.parseBrowse(browseAnswer(didl, returned: Int.max, total: -1))
        assertTrue(huge.returned == UPnP.maxEntries && huge.total == 0, "Page counts kept within a folder's size")
        assertEqual(UPnP.seconds("inf"), 0, "Infinite res@duration")
        assertEqual(UPnP.seconds("1e300:00:00"), 0, "Huge res@duration")
        assertEqual(TrackItem.entry(url: blood.url!).artist, "", "A media server entry isn't an Internet Stream")
        assertEqual(PlaylistIO.resolveEntry(blood.url!.absoluteString, baseURL: URL(fileURLWithPath: "/tmp/")), blood.url!, "Comes back from an M3U line")
        assertTrue(UPnP.trackURL(res: URL(string: "https://h/a.mp3")!, mime: "audio/mpeg") == nil, "Only plain http resources")

        // Through a local server: description, two Browse pages, then the track downloaded and played as a file
        let wav = try Data(contentsOf: try makeTestWAV(named: "upnp-src.wav", seconds: 0.5))
        var browses = 0
        var port: UInt16 = 0
        let server = try TestHTTPServer { path in
            switch path {
            case "/desc.xml": return ("text/xml", description)
            case "/ctl/ContentDir":
                browses += 1
                let item = { (n: Int) in "<item id=\"\(n)\"><dc:title>T\(n)</dc:title><upnp:class>object.item.audioItem.musicTrack</upnp:class><res protocolInfo=\"http-get:*:audio/wav:*\">http://127.0.0.1:\(port)/song\(n).wav</res></item>" }
                let open = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">"
                return ("text/xml", browses == 1 ? browseAnswer(open + item(1) + item(2) + "</DIDL-Lite>", returned: 2, total: 3)
                                                 : browseAnswer(open + item(3) + "</DIDL-Lite>", returned: 1, total: 3))
            default: return ("audio/wav", wav)
            }
        }
        defer { server.stop() }
        port = server.port
        let found = awaitValue { try? await UPnP.server(at: URL(string: "http://127.0.0.1:\(port)/desc.xml")!) }
        assertEqual(found?.control.absoluteString, "http://127.0.0.1:\(port)/ctl/ContentDir", "Server read from its description")
        let tracks = awaitValue { (try? await UPnP.browse(found!, folder: "64$1")) ?? [] }
        assertEqual(tracks.map(\.title), ["T1", "T2", "T3"], "Browse pages until TotalMatches")
        let soap = server.requests.first { $0.hasPrefix("POST") } ?? ""
        assertTrue(soap.contains("<ObjectID>64$1</ObjectID>") && soap.lowercased().contains("soapaction: \"urn:schemas-upnp-org:service:contentdirectory:1#browse\""),
                   "Browse: SOAPACTION and the folder id")
        let track = tracks[0].url!
        if let file = UPnP.cacheFile(for: track) { try? FileManager.default.removeItem(at: file) }
        let engine = AudioEngine.shared
        assertTrue(abs((try loadSync(engine, track)).duration - 0.5) < 0.05, "The engine plays a upnp:// track with its length")
        engine.stop()
        assertTrue(!FileManager.default.fileExists(atPath: UPnP.cacheFile(for: track)!.path), "Read over the network, nothing in the cache")

        // Where a track came from rides in the user part: the server's UDN and the item id; the request stays plain http
        assertEqual(UPnP.origin(track)?.server, found!.id, "The track knows its server")
        assertEqual(UPnP.origin(track)?.object, "1", "…and its item id")
        assertEqual(UPnP.httpURL(track)?.absoluteString, "http://127.0.0.1:\(port)/song1.wav", "No user part in the request")
        assertTrue(UPnP.origin(URL(string: "upnp://192.168.1.10:8200/MediaItems/22")!) == nil, "Older entries: no origin, played as they are")
        // The router gave the NAS a new address: a track saved with the old one plays from where the server is now
        let old = URL(string: track.absoluteString.replacingOccurrences(of: "@127.0.0.1:", with: "@127.0.0.2:"))!
        awaitValue { await UPnP.known.remember([found!]) }
        assertEqual(awaitValue { await UPnP.moved(old, search: false) }?.host, "127.0.0.1", "Found by its UDN at the new address")
        assertTrue(abs((try loadSync(engine, old)).duration - 0.5) < 0.05, "Plays from the new address")
        engine.stop()
        assertTrue(awaitValue { await UPnP.moved(track, search: false) } == nil, "Still where it was: nothing to change")
        assertTrue(UPnP.unreachable(URLError(.cannotConnectToHost)) && UPnP.unreachable(RemoteReadError.timedOut)
                   && !UPnP.unreachable(URLError(.badServerResponse)) && !UPnP.unreachable(RemoteReadError.noRanges),
                   "Only \"nobody answers\" sends it looking for the server")

        // The cover the server offers (upnp:albumArtURI), asked for by the item's id
        let cover = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        var artPort: UInt16 = 0
        let artServer = try TestHTTPServer { path in
            if path == "/art.jpg" { return ("image/jpeg", cover) }
            return ("text/xml", browseAnswer("""
            <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" \
            xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" xmlns:dlna="urn:schemas-dlna-org:metadata-1-0/">\
            <item id="7"><dc:title>T</dc:title><upnp:albumArtURI dlna:profileID="JPEG_TN">http://127.0.0.1:\(artPort)/art.jpg</upnp:albumArtURI>\
            <res protocolInfo="http-get:*:audio/wav:*">http://127.0.0.1:\(artPort)/a.wav</res></item></DIDL-Lite>
            """, returned: 1, total: 1))
        }
        defer { artServer.stop() }
        artPort = artServer.port
        let artHost = UPnPServer(id: "uuid:art", name: "Art", control: URL(string: "http://127.0.0.1:\(artPort)/ctl")!, serviceType: found!.serviceType)
        awaitValue { await UPnP.known.remember([artHost]) }
        let artTrack = UPnP.withOrigin(URL(string: "upnp://127.0.0.1:\(artPort)/a.wav")!, server: "uuid:art", object: "7")
        assertEqual(awaitValue { await AlbumArt.imageData(for: artTrack) ?? Data() }, cover, "Album Art: the server's cover")
        let metadata = artServer.requests.first { $0.hasPrefix("POST") } ?? ""
        assertTrue(metadata.contains("<BrowseFlag>BrowseMetadata</BrowseFlag>") && metadata.contains("<ObjectID>7</ObjectID>"), "Asked for the item itself")
        assertEqual(AppState().upnpEnabled, false, "Off by default: no multicast until turned on")
    }

    testGroup("Network files: Range reads, seeking, nothing on disk") {
        assertEqual(RemoteByteSource.totalSize("bytes 0-262143/7056044"), 7056044, "Content-Range total")
        assertTrue(RemoteByteSource.totalSize("bytes 0-10/*") == nil, "Unknown total")

        // Bytes over a server that answers Range requests, as media servers do
        let pattern = Data((0..<1_100_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests", isDirectory: true)
        let wavURL = try makeTestWAV(named: "remote-src.wav", seconds: 3)
        let wav = try Data(contentsOf: wavURL)
        // The same audio as AAC: a compressed file seeks through its packet table
        let m4aURL = dir.appendingPathComponent("remote-src.m4a")
        try? FileManager.default.removeItem(at: m4aURL)
        do {
            let input = try AVAudioFile(forReading: wavURL)
            let pcm = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length))!
            try input.read(into: pcm)
            let output = try AVAudioFile(forWriting: m4aURL, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                                                                         AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000])
            try output.write(from: pcm)
        }
        let m4a = try Data(contentsOf: m4aURL)
        var flaky = 0
        let server = try TestHTTPServer(ranges: true) { path in
            switch path {
            case "/data.bin": return ("application/octet-stream", pattern)
            case "/flaky.bin":
                flaky += 1
                return flaky == 1 ? ("status:503", Data()) : ("application/octet-stream", pattern)
            case "/song.m4a": return ("audio/mp4", m4a)
            default: return ("audio/wav", wav)
            }
        }
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)"
        let source = RemoteByteSource(request: URLRequest(url: URL(string: base + "/data.bin")!))
        try source.open()
        assertEqual(source.size, Int64(pattern.count), "Size from Content-Range")
        assertTrue(source.bytesFetched <= RemoteByteSource.blockSize, "Opening reads one block, not the file")
        var bytes = [UInt8](repeating: 0, count: 300_000)
        let read = try bytes.withUnsafeMutableBytes { try source.read(at: 200_000, count: 300_000, into: $0.baseAddress!) }
        assertEqual(Data(bytes[0..<read]), pattern.subdata(in: 200_000..<500_000), "A read across blocks")
        let far = try bytes.withUnsafeMutableBytes { try source.read(at: 1_050_000, count: 1000, into: $0.baseAddress!) }
        assertEqual(Data(bytes[0..<far]), pattern.subdata(in: 1_050_000..<1_051_000), "A jump far ahead (seek) reads just there")
        let tail = try bytes.withUnsafeMutableBytes { try source.read(at: Int64(pattern.count - 10), count: 100, into: $0.baseAddress!) }
        assertEqual(tail, 10, "A short read at the end of the file")
        source.close()
        let retried = RemoteByteSource(request: URLRequest(url: URL(string: base + "/flaky.bin")!))
        try retried.open()
        assertEqual(retried.size, Int64(pattern.count), "A failed request is retried")
        retried.close()

        let plain = try TestHTTPServer { _ in ("audio/wav", wav) }
        defer { plain.stop() }
        do {
            try RemoteByteSource(request: URLRequest(url: URL(string: "http://127.0.0.1:\(plain.port)/x.wav")!)).open()
            assertTrue(false, "A server without Range requests can't be read in parts")
        } catch {
            assertEqual(error as? RemoteReadError, .noRanges, "No ranges: said so (the track is downloaded instead)")
        }

        // Through the engine: length from the header, play, seek, the end; nothing on disk
        let engine = AudioEngine.shared
        let previousFinished = engine.onPlaybackFinished
        defer { engine.onPlaybackFinished = previousFinished; engine.stop() }
        var finished = false
        engine.onPlaybackFinished = { finished = true }
        let track = URL(string: "upnp://127.0.0.1:\(server.port)/song.wav")!
        if let cached = UPnP.cacheFile(for: track) { try? FileManager.default.removeItem(at: cached) }
        let meta = try loadSync(engine, track)
        assertTrue(abs(meta.duration - 3) < 0.05, "Length from the file's header, over the network (\(meta.duration))")
        assertTrue(engine.audioFile is RemoteAudioFile, "Read as it plays, not downloaded")
        engine.play()
        assertTrue(spinRunLoop(until: { engine.currentTime > 0.3 }, timeout: 5), "Plays (\(engine.currentTime))")
        engine.seek(to: 2.4)
        assertTrue(spinRunLoop(until: { engine.currentTime >= 2.4 }, timeout: 5), "Seek lands where asked (\(engine.currentTime))")
        assertTrue(spinRunLoop(until: { finished }, timeout: 5), "The track ends and the next one is asked for")
        assertTrue(!FileManager.default.fileExists(atPath: UPnP.cacheFile(for: track)!.path), "Nothing written to disk")

        let aac = URL(string: "upnp://127.0.0.1:\(server.port)/song.m4a")!
        let aacMeta = try loadSync(engine, aac)
        assertTrue(abs(aacMeta.duration - 3) < 0.1, "AAC length over the network (\(aacMeta.duration))")
        engine.play()
        engine.seek(to: 1.5)
        assertTrue(spinRunLoop(until: { engine.currentTime > 1.7 }, timeout: 5), "AAC plays on after a seek (\(engine.currentTime))")
        engine.pause()
        let paused = engine.currentTime
        engine.play()
        assertTrue(spinRunLoop(until: { engine.currentTime > paused + 0.2 }, timeout: 5) && engine.currentTime < paused + 1.5,
                   "Pause / resume go on from the same place")
        engine.stop()

        // Subsonic: the same reading, through stream.view with the original file; the token stays in memory
        let persistence = PersistenceManager.shared
        let savedServer = (persistence.state.subsonicServer, persistence.state.subsonicUser)
        persistence.state.subsonicServer = base
        persistence.state.subsonicUser = "u"
        Subsonic.savePassword("p", server: base, user: "u")
        defer {
            Subsonic.savePassword("", server: base, user: "u")
            (persistence.state.subsonicServer, persistence.state.subsonicUser) = savedServer
        }
        let song = Subsonic.trackURL(id: "42", suffix: "wav")
        if let cached = Subsonic.cacheFile(for: song) { try? FileManager.default.removeItem(at: cached) }
        assertTrue(abs((try loadSync(engine, song)).duration - 3) < 0.05, "A Subsonic track is read over the network too")
        assertTrue(engine.audioFile is RemoteAudioFile && !FileManager.default.fileExists(atPath: Subsonic.cacheFile(for: song)!.path),
                   "Subsonic: nothing on disk")
        assertTrue(server.requests.contains { $0.contains("/rest/stream.view?") && $0.contains("id=42") && $0.contains("format=raw") },
                   "Subsonic: stream.view, the original file")
        engine.stop()

        // A server without Range requests: the track still plays, from a downloaded copy
        let whole = URL(string: "upnp://127.0.0.1:\(plain.port)/whole.wav")!
        let wholeCache = UPnP.cacheFile(for: whole)!
        try? FileManager.default.removeItem(at: wholeCache)
        assertTrue(abs((try loadSync(engine, whole)).duration - 3) < 0.05, "No ranges: plays from the cache")
        assertTrue(engine.audioFile is AVAudioFile && FileManager.default.fileExists(atPath: wholeCache.path), "Downloaded as before")
        engine.stop()
        try? FileManager.default.removeItem(at: wholeCache)
        assertEqual(RemoteTrack.type(of: URL(string: "upnp://h/MediaItems/22#flac")!), "flac", "Type from the fragment")
        assertTrue(RemoteAudioFile.streamableTypes["ogg"] == nil, "Ogg goes to the plug-in (downloaded)")

        // A network slower than playback: the first blocks come at once, the rest late. The node pauses with
        // "Buffering...", the time shown stops with the sound, and it plays on once the data arrives
        let slowWAV = try Data(contentsOf: try makeTestWAV(named: "remote-slow.wav", seconds: 6))
        let lateFrom = Int(3 * RemoteByteSource.blockSize)
        let slow = try TestHTTPServer(ranges: true, delay: { $0 >= lateFrom ? 4 : 0 }) { _ in ("audio/wav", slowWAV) }
        defer { slow.stop() }
        let previousEvent = engine.onStreamEvent
        defer { engine.onStreamEvent = previousEvent }
        var events: [String] = []
        engine.onStreamEvent = { events.append($0) }
        _ = try loadSync(engine, URL(string: "upnp://127.0.0.1:\(slow.port)/slow.wav")!)
        engine.play()
        assertTrue(spinRunLoop(until: { events.contains(AppConstants.Audio.bufferingMessage) }, timeout: 8), "Buffering... when the data is late (\(events))")
        let stalled = engine.currentTime
        _ = spinRunLoop(until: { false }, timeout: 0.5)
        assertTrue(abs(engine.currentTime - stalled) < 0.05, "The time stops while waiting (\(stalled) → \(engine.currentTime))")
        assertTrue(spinRunLoop(until: { engine.currentTime > stalled + 0.3 }, timeout: 10), "Plays on when the data comes (\(engine.currentTime))")
        engine.stop()
    }

    testGroup("Last.fm Scrobbler: signature, Last.fm's rule, queue") {
        assertEqual(LastFM.signature(["api_key": "K", "method": "auth.getSession", "token": "T"], secret: "S"),
                    "a9b7c596842f7f7bf14e3f42ba211de8", "md5 of sorted name+value pairs, then the secret")
        assertTrue(Scrobbler.threshold(for: 30) == nil, "30 s and shorter never count")
        assertEqual(Scrobbler.threshold(for: 100), 50, "Half of the track...")
        assertEqual(Scrobbler.threshold(for: 600), 240, "...or 4 minutes, whichever comes first")

        var reply = #"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#
        let server = try TestHTTPServer { _ in ("application/json", Data(reply.utf8)) }
        defer { server.stop() }
        let saved = (LastFM.apiURL, LastFM.apiKey, LastFM.sharedSecret)
        LastFM.apiURL = URL(string: "http://127.0.0.1:\(server.port)/2.0/")!
        LastFM.apiKey = "K"; LastFM.sharedSecret = "S"
        defer { (LastFM.apiURL, LastFM.apiKey, LastFM.sharedSecret) = saved }
        let state = PersistenceManager.shared
        let scrobbler = Scrobbler.shared
        var clock = Date(timeIntervalSince1970: 1_000)
        scrobbler.now = { clock }
        defer { scrobbler.now = Date.init; scrobbler.disconnect(); scrobbler.setEnabled(false); state.state.lastFMQueue = [] }
        state.state.lastFMQueue = []
        LocalSecret.write("SK", for: LastFM.sessionSecretName)
        scrobbler.setEnabled(true)
        func waitForQueue(_ count: Int) -> Bool { spinRunLoop(until: { state.state.lastFMQueue.count == count }, timeout: 5) }
        func scrobbleRequests() -> [String] { server.requests.filter { $0.contains("method=track.scrobble") } }

        scrobbler.trackStarted(artist: "Artist", title: "Song & Co", duration: 100)
        scrobbler.playbackChanged(playing: true)
        clock += 30; scrobbler.playbackChanged(playing: false)
        clock += 500; scrobbler.playbackChanged(playing: true)  // paused time doesn't count
        clock += 15; scrobbler.checkPlayed()
        assertTrue(state.state.lastFMQueue.isEmpty && scrobbleRequests().isEmpty, "45 of 50 s played: not yet")
        clock += 5; scrobbler.checkPlayed()
        assertTrue(spinRunLoop(until: { !scrobbleRequests().isEmpty }, timeout: 5) && waitForQueue(0), "50 s played: scrobbled and sent")
        let sent = scrobbleRequests()[0]
        assertTrue(sent.hasPrefix("POST ") && sent.contains("artist%5B0%5D=Artist") && sent.contains("track%5B0%5D=Song%20%26%20Co")
                   && sent.contains("timestamp%5B0%5D=1000") && sent.contains("sk=SK") && sent.contains("api_sig="),
                   "POST with the track, its start time and the session, signed")
        assertTrue(spinRunLoop(until: { server.requests.contains { $0.contains("method=track.updateNowPlaying") } }, timeout: 5),
                   "Now Playing went out when the track started")
        clock += 100; scrobbler.checkPlayed()
        assertEqual(scrobbleRequests().count, 1, "A track counts once")

        scrobbler.trackStarted(artist: "Artist", title: "Jingle", duration: 20)
        scrobbler.playbackChanged(playing: true)
        clock += 20; scrobbler.checkPlayed()
        assertTrue(state.state.lastFMQueue.isEmpty, "Tracks of 30 s or less are skipped")
        assertEqual(scrobbler.status, "Not scrobbled: 30 seconds or shorter", "The plug-in page says why")
        scrobbler.trackStarted(artist: "", title: "Song [F5Tb8BGwmgk]", duration: 189)
        assertEqual(scrobbler.status, "Not scrobbled: “Song [F5Tb8BGwmgk]” has no artist or title tag")
        scrobbler.trackStarted(artist: "Station", title: "Show", duration: 0, isStream: true)
        assertEqual(scrobbler.status, "Not scrobbled: radio isn't scrobbled")

        reply = #"{"error":11,"message":"Service Offline"}"#
        scrobbler.trackStarted(artist: "Artist", title: "Later", duration: 300)
        assertEqual(scrobbler.status, "", "A track that counts clears the reason")
        scrobbler.playbackChanged(playing: true)
        clock += 150; scrobbler.checkPlayed()
        assertTrue(spinRunLoop(until: { scrobbleRequests().count == 2 }, timeout: 5), "Tried to send")
        assertTrue(spinRunLoop(until: { scrobbler.status.contains("Service Offline") }, timeout: 5) && state.state.lastFMQueue.count == 1,
                   "Last.fm down: the scrobble waits in the queue")

        reply = #"{"error":9,"message":"Invalid session key"}"#
        _ = awaitValue { await scrobbler.flush(); return true }
        assertTrue(!scrobbler.isConnected && state.state.lastFMQueue.count == 1, "Session revoked: disconnected, scrobble kept for later")
        scrobbler.clearQueuedScrobbles()
        assertTrue(state.state.lastFMQueue.isEmpty, "User can explicitly delete pending track metadata from local storage")
    }

    testGroup("SQLite Media Library, Migrations, and Multi-Source Radio (0.15)") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/sqlite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. One-time import from legacy library.json (without deleting library.json)
        let legacyJSON = dir.appendingPathComponent("library.json")
        let dbURL = dir.appendingPathComponent("library.sqlite")
        struct LegacyStore: Encodable {
            let items: [MediaLibraryItem]
            let folders: [URL]
            let views: [LibraryView]
            let playlists: [LibraryPlaylist]
        }
        var sampleItem = MediaLibraryItem(url: URL(fileURLWithPath: "/Music/Track.flac"), title: "Track")
        sampleItem.artist = "Artist"; sampleItem.album = "Album"; sampleItem.length = 180
        let samplePlaylist = LibraryPlaylist(name: "Favs", tracks: [sampleItem.track])
        let legacyData = try JSONEncoder().encode(LegacyStore(
            items: [sampleItem],
            folders: [URL(fileURLWithPath: "/Music")],
            views: [LibraryView(name: "Audio", query: "type = 0", artistAlbumBrowser: true)],
            playlists: [samplePlaylist]
        ))
        try legacyData.write(to: legacyJSON)

        let db = LibraryDatabase(url: dbURL, legacyJSONURL: legacyJSON)
        assertEqual(db.schemaVersion, LibraryDatabase.currentSchemaVersion, "SQLite initialized to current schema version")
        assertTrue(!db.isReadOnly, "Writable database")
        assertTrue(FileManager.default.fileExists(atPath: legacyJSON.path), "Legacy library.json preserved on disk for safe downgrade")
        let snap = db.loadLibrary()
        assertEqual(snap.items.map(\.title), ["Track"], "Legacy library items imported into SQLite")
        assertEqual(snap.folders.map(\.path), ["/Music"], "Legacy folders imported")
        let legacyLibrary = MediaLibrary(database: db)
        assertEqual(legacyLibrary.foldersRequiringAccess.map(\.path), ["/Music"],
                    "Legacy path-only folders remain visible for explicit reauthorization")
        assertEqual(snap.playlists.map(\.name), ["Favs"], "Legacy playlists imported")
        assertEqual(snap.playlists.first?.tracks.first?.title, "Track", "Legacy playlist tracks imported")

        // 2. Schema upgrade v2 -> v3 creates a pre-migration backup; v2-only builds open newer databases read-only
        let v3Migrations = LibraryDatabase.defaultMigrations + [(3, "ALTER TABLE library_items ADD COLUMN rating INTEGER NOT NULL DEFAULT 0;")]
        let upgraded = LibraryDatabase(url: dbURL, migrations: v3Migrations)
        assertEqual(upgraded.schemaVersion, 3, "Migrated to v3 after the grant-ID schema")
        let backup = dir.appendingPathComponent("library.sqlite.v2.bak")
        assertTrue(FileManager.default.fileExists(atPath: backup.path), "Pre-migration v2 backup created")
        let olderReader = LibraryDatabase(url: dbURL, migrations: LibraryDatabase.defaultMigrations)
        assertTrue(olderReader.isReadOnly && olderReader.schemaVersion == 3, "Older build refuses destructive changes on newer DB")

        // 3. A failed migration keeps the prior schema read-only and preserves its pre-upgrade backup.
        let failedDBURL = dir.appendingPathComponent("failed-migration.sqlite")
        let versionOne = LibraryDatabase(url: failedDBURL, migrations: [LibraryDatabase.defaultMigrations[0]])
        assertEqual(versionOne.schemaVersion, 1, "Test database is at schema v1 before upgrade")
        var rawDatabase: OpaquePointer?
        assertEqual(sqlite3_open(failedDBURL.path, &rawDatabase), SQLITE_OK,
                    "Can open the v1 database to seed a legacy path-only folder row")
        if let rawDatabase {
            defer { sqlite3_close(rawDatabase) }
            assertEqual(sqlite3_exec(rawDatabase,
                                     "INSERT INTO library_folders(path) VALUES('/Legacy/Music');",
                                     nil, nil, nil),
                        SQLITE_OK, "Seed a v1 legacy folder row")
        }
        let blocked = LibraryDatabase(url: failedDBURL, migrations: [(2, "ALTER TABLE missing_table ADD COLUMN grant_id TEXT;")])
        assertEqual(blocked.schemaVersion, 1, "A failed migration leaves PRAGMA user_version unchanged")
        assertTrue(blocked.isReadOnly && blocked.migrationBlocked,
                   "A failed migration blocks writes rather than running against an incompatible schema")
        assertTrue(FileManager.default.fileExists(atPath: failedDBURL.deletingPathExtension()
            .appendingPathExtension("sqlite.v1.bak").path),
                   "The database backup is present before the failed migration")
        assertTrue(!blocked.saveLibrary(items: [], folders: [], views: [], playlists: []),
                   "A database with a blocked migration rejects writes")
        let v1Snapshot = blocked.loadLibrary()
        assertEqual(v1Snapshot.folders.map(\.path), ["/Legacy/Music"],
                    "A v1 database keeps legacy folder paths readable after a blocked upgrade")
        assertTrue(v1Snapshot.folderGrantIDs.isEmpty,
                   "A v1 database loads path-only folders without inventing grant IDs")

        // 3. Multi-source radio parsers: SomaFM, Icecast yp.xml, Custom M3U/PLS
        let somaJSON = #"{"channels":[{"id":"groovesalad","title":"Groove Salad","genre":"ambient|chill","listeners":"1234","playlists":[{"url":"https://somafm.com/groovesalad130.pls","format":"aac","quality":"highest"},{"url":"https://somafm.com/groovesalad.pls","format":"mp3","quality":"highest"}]}]}"#
        let soma = try RadioProviders.parseSomaFMJSON(Data(somaJSON.utf8))
        assertEqual(soma.first?.name, "SomaFM: Groove Salad", "SomaFM channel parsed")
        assertEqual(soma.first?.url_resolved, "https://somafm.com/groovesalad.pls", "SomaFM prefers highest MP3")
        assertEqual(soma.first?.providerId, RadioProviderID.somafm.rawValue, "SomaFM providerId set")

        let icecastXML = """
        <directory>
          <entry><server_name>Ice Rock</server_name><listen_url>http://ice.example.com/rock</listen_url><genre>rock indie</genre><bitrate>192</bitrate><server_type>audio/mpeg</server_type></entry>
        </directory>
        """
        let ice = RadioProviders.parseIcecastXML(Data(icecastXML.utf8), limit: 10)
        assertEqual(ice.first?.name, "Ice Rock", "Icecast XML parsed")
        assertEqual(ice.first?.codec, "MP3", "Icecast MIME mapped to MP3")

        let customM3U = "#EXTM3U\n#EXTINF:-1,My Stream\nhttps://stream.example.com/live.mp3\n"
        let custom = RadioProviders.parseCustomPlaylist(Data(customM3U.utf8), sourceURL: URL(string: "https://example.com/list.m3u")!)
        assertEqual(custom.first?.name, "My Stream", "Custom M3U parsed")
        assertEqual(custom.first?.stationuuid, "https://stream.example.com/live.mp3", "Custom station id stable across refreshes")
        // Lists and directories from the web name web addresses only
        let localM3U = "file:///etc/hosts\n/Users/Shared/a.mp3\nupnp://h/x#../../a\nsubsonic://song/1.mp3\nhttp://s.example.com/live\n"
        let local = RadioProviders.parseCustomPlaylist(Data(localM3U.utf8), sourceURL: URL(string: "https://example.com/list.m3u")!)
        assertEqual(local.compactMap(\.streamURL).map(\.absoluteString), ["http://s.example.com/live"], "A radio list from the web keeps web addresses only")

        // 4. SQLite radio queries: multi-language, country, genre, bandwidth, search, facets, favorites
        let rbStations = [
            RadioStation(providerId: "radiobrowser", stationuuid: "r1", name: "Nashe Radio", url_resolved: "http://r1", tags: "rock, russian", bitrate: 128, clickcount: 500, codec: "MP3", country: "Russia", countrycode: "RU", language: "russian"),
            RadioStation(providerId: "radiobrowser", stationuuid: "r2", name: "BBC 6 Music", url_resolved: "http://r2", tags: "indie, rock", bitrate: 192, clickcount: 900, codec: "AAC", country: "United Kingdom", countrycode: "GB", language: "english"),
            RadioStation(providerId: "radiobrowser", stationuuid: "r3", name: "FIP Jazz", url_resolved: "http://r3", tags: "jazz", bitrate: 64, clickcount: 300, codec: "MP3", country: "France", countrycode: "FR", language: "french"),
        ]
        db.replaceStations(rbStations, forProvider: "radiobrowser")
        db.replaceStations(soma, forProvider: "somafm")
        assertEqual(db.queryStations(languages: ["russian", "english"]).count, 3, "Multi-language query matches russian + english across providers")
        // Icecast reports no language: it is guessed from the station's name and genre, for any language macOS knows
        let guessedXML = """
        <directory>
          <entry><server_name>Радио Шансон Иркутск</server_name><listen_url>http://ice.example.com/ru</listen_url><genre>шансон</genre></entry>
          <entry><server_name>서울 클래식 음악 방송</server_name><listen_url>http://ice.example.com/ko</listen_url><genre>클래식</genre></entry>
          <entry><server_name>Genre1</server_name><listen_url>http://ice.example.com/x</listen_url><genre>various</genre></entry>
          <entry><server_name>KissFM RUSSIAN BEATS</server_name><listen_url>http://ice.example.com/kiss</listen_url><genre>dance</genre></entry>
          <entry><server_name>Malayalam English Christian Radio</server_name><listen_url>http://ice.example.com/ml</listen_url><genre>christian</genre></entry>
          <entry><server_name>Latin Hits</server_name><listen_url>http://ice.example.com/latin</listen_url><genre>latin</genre></entry>
        </directory>
        """
        let guessed = RadioProviders.parseIcecastXML(Data(guessedXML.utf8), limit: 10)
        assertEqual(guessed.prefix(5).map(\.language), ["russian", "korean", "", "russian", "malayalam,english"],
                    "Icecast languages: named in the name first, else guessed from it; unsure: none")
        assertTrue(!guessed[5].language.contains("latin"), "Latin music isn't the Latin language")
        assertTrue(!db.hasLanguages(forProvider: RadioProviderID.icecast.rawValue), "No Icecast list yet: nothing guessed (a 0.15 list is fetched again)")
        db.replaceStations(Array(guessed.prefix(5)), forProvider: RadioProviderID.icecast.rawValue)
        assertTrue(db.hasLanguages(forProvider: RadioProviderID.icecast.rawValue), "...and with guessed languages it isn't")
        db.replaceStations(custom, forProvider: RadioProviderID.custom.rawValue)
        assertEqual(db.queryStations(providers: ["radiobrowser", "icecast", "custom"], languages: ["korean", "french"]).map(\.name).sorted(),
                    ["FIP Jazz", "My Stream", "서울 클래식 음악 방송"], "Preferred languages filter Icecast by its guess; a custom list always shows")
        db.replaceStations([], forProvider: RadioProviderID.custom.rawValue)
        db.replaceStations(ice, forProvider: RadioProviderID.icecast.rawValue)
        assertEqual(db.queryStations(search: "russia").map(\.name), ["Nashe Radio"], "Search matches the country")
        assertEqual(db.queryStations(genre: "jazz").map(\.name), ["FIP Jazz"], "Genre filter works")
        assertEqual(db.queryStations(providers: ["radiobrowser"], bandwidth: .broadband).count, 2, "Bandwidth ≥ 128 kbps filter works")
        assertEqual(db.queryStations(search: "bbc").map(\.name), ["BBC 6 Music"], "Search filter works")
        assertEqual(db.radioGenres(providers: ["radiobrowser"]).sorted(), ["indie", "jazz", "rock"], "Genre box from the local copy")
        assertEqual(db.queryStations(bandwidth: .low).count, 0, "Bandwidth < 64 kbps")
        db.setFavorite(providerId: "radiobrowser", stationId: "r1", isFavorite: true)
        assertEqual(db.queryStations(favoritesOnly: true).map(\.name), ["Nashe Radio"], "Favorites filter works")
        assertEqual(RadioProviders.parsePreferredLanguages(" Russian , English , "), ["russian", "english"], "Preferred languages parsed")
        // A failed statement rolls the whole save back: the library on disk stays as it was
        var raw: OpaquePointer?
        sqlite3_open(dbURL.path, &raw); sqlite3_exec(raw, "DROP TABLE library_views;", nil, nil, nil); sqlite3_close(raw)
        assertTrue(!db.saveLibrary(items: [], folders: [], views: [], playlists: []), "Save fails without its table")
        assertEqual(db.loadLibrary().items.map(\.title), ["Track"], "Failed save rolled back: items kept")
    }

}

/// A tiny HTTP/1.0 server for client tests: answers each request by its path and keeps every request whole
/// (headers and body) for checks
final class TestHTTPServer {
    let listener: NWListener
    private let queue = DispatchQueue(label: "test.http")
    private let lock = NSLock()
    private var received: [String] = []
    var requests: [String] { lock.withLock { received } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    /// `ranges`: answers "Range: bytes=a-b" with 206 and that slice, as media servers do; a type "status:NNN" answers with that status
    /// `delay`: seconds before answering a Range request starting at that byte (a slow network)
    init(ranges: Bool = false, delay: @escaping (Int) -> TimeInterval = { _ in 0 }, answer: @escaping (String) -> (String, Data)) throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [queue, lock] conn in
            conn.start(queue: queue)
            var buffer = Data()
            func reply() {
                let text = String(decoding: buffer, as: UTF8.self)
                lock.withLock { self.received.append(text) }
                let line = text.components(separatedBy: "\r\n").first ?? ""
                let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let (type, whole) = answer(path)
                var body = whole
                var status = "200 OK"
                var extra = ""
                var wait: TimeInterval = 0
                if type.hasPrefix("status:") {
                    status = String(type.dropFirst(7)) + " Error"
                    body = Data()
                } else if ranges, let spec = text.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
                    let bounds = spec.dropFirst("range: bytes=".count).split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
                    let start = min(bounds.first.flatMap { $0 } ?? 0, whole.count)
                    let end = min(bounds.count > 1 ? (bounds[1] ?? whole.count - 1) : whole.count - 1, whole.count - 1)
                    body = start <= end ? whole.subdata(in: start..<(end + 1)) : Data()
                    status = "206 Partial Content"
                    extra = "Content-Range: bytes \(start)-\(end)/\(whole.count)\r\nAccept-Ranges: bytes\r\n"
                    wait = delay(start)
                }
                let header = "HTTP/1.0 \(status)\r\nContent-Type: \(type)\r\n\(extra)Content-Length: \(body.count)\r\n\r\n"
                queue.asyncAfter(deadline: .now() + wait) {
                    conn.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
                }
            }
            // A POST body may come after the headers in a packet of its own
            func read() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, _ in
                    buffer += data ?? Data()
                    let text = String(decoding: buffer, as: UTF8.self)
                    if let end = text.range(of: "\r\n\r\n") {
                        let length = text.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                        if text[end.upperBound...].utf8.count >= length || done { return reply() }
                    } else if done { return reply() }
                    read()
                }
            }
            read()
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)
    }

    func stop() { listener.cancel() }
}
