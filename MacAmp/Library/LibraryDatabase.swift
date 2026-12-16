import Foundation
import SQLite3

/// Local SQLite storage for Media Library and Internet Radio (Application Support/MacAmp/library.sqlite).
/// Uses macOS's built-in libsqlite3 in WAL mode with PRAGMA user_version migrations and automatic pre-migration backups.
/// AppState (session.json) and active player playlists stay in JSON / M3U / PLS.
public final class LibraryDatabase: @unchecked Sendable {
    public static let currentSchemaVersion: Int32 = 2
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    /// How long a write waits for another connection's lock before it fails
    static let busyTimeoutMs = 3000
    static let keptMigrationBackups = 3
    /// Genres offered in Library ▸ Internet Radio's Genre box, most used first
    static let radioGenreCount = 80

    public static let shared = LibraryDatabase(
        url: PersistenceManager.shared.baseDir.appendingPathComponent("library.sqlite"),
        legacyJSONURL: PersistenceManager.shared.baseDir.appendingPathComponent("library.json")
    )

    public let url: URL
    public private(set) var isReadOnly = false
    /// True when an upgrade could not be safely completed; the on-disk database remains unchanged.
    public private(set) var migrationBlocked = false
    public private(set) var schemaVersion: Int32 = 0

    private let lock = NSLock()
    private var db: OpaquePointer?
    /// Set by any failed statement inside `transaction`, which then rolls back instead of committing
    private var statementFailed = false

    public struct LibrarySnapshot {
        public var items: [MediaLibraryItem]
        public var folders: [URL]
        public var folderGrantIDs: [String: UUID]
        public var views: [LibraryView]
        public var playlists: [LibraryPlaylist]
    }

    public struct RadioSourceMeta: Equatable {
        public let providerId: String
        public let updatedAt: Date
        public let stationCount: Int
        public let lastError: String
    }

    public init(url: URL, legacyJSONURL: URL? = nil, migrations: [(Int32, String)] = LibraryDatabase.defaultMigrations) {
        self.url = url
        let existedBefore = FileManager.default.fileExists(atPath: url.path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        self.db = handle
        exec("PRAGMA journal_mode = WAL;")
        exec("PRAGMA foreign_keys = ON;")
        exec("PRAGMA busy_timeout = \(Self.busyTimeoutMs);")

        let targetVersion = migrations.map(\.0).max() ?? Self.currentSchemaVersion
        let current = readUserVersion()
        if current > targetVersion {
            // Opened a newer database in an older MacAmp build: never alter or overwrite it
            self.isReadOnly = true
            self.schemaVersion = current
            return
        }
        if current < targetVersion {
            if current > 0, !backupBeforeMigration(version: current) {
                // Never attempt an upgrade without a restorable copy of the user's database.
                self.isReadOnly = true
                self.migrationBlocked = true
                self.schemaVersion = current
                return
            }
            migrate(from: current, migrations: migrations)
        }
        self.schemaVersion = readUserVersion()
        if self.schemaVersion < targetVersion {
            // A failed SQL statement is rolled back by migrate(); preserve the previous schema read-only.
            self.isReadOnly = true
            self.migrationBlocked = true
        }

        // First launch on 0.15: one-time import from legacy library.json (file is kept untouched for safe downgrade)
        if !existedBefore, let legacyJSONURL, FileManager.default.fileExists(atPath: legacyJSONURL.path) {
            importLegacyJSON(from: legacyJSONURL)
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Migrations & Backup

    public static let defaultMigrations: [(Int32, String)] = [
        (1, """
        CREATE TABLE IF NOT EXISTS library_items (
            id TEXT PRIMARY KEY,
            url TEXT NOT NULL,
            title TEXT NOT NULL,
            artist TEXT NOT NULL DEFAULT '',
            album TEXT NOT NULL DEFAULT '',
            length REAL NOT NULL DEFAULT 0,
            track_number INTEGER NOT NULL DEFAULT 0,
            genre TEXT NOT NULL DEFAULT '',
            year TEXT NOT NULL DEFAULT '',
            comment TEXT NOT NULL DEFAULT '',
            is_video INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0,
            last_played_at REAL
        );
        CREATE INDEX IF NOT EXISTS idx_library_items_artist_album ON library_items(artist, album);
        CREATE INDEX IF NOT EXISTS idx_library_items_video ON library_items(is_video);

        CREATE TABLE IF NOT EXISTS library_folders (
            path TEXT PRIMARY KEY
        );

        CREATE TABLE IF NOT EXISTS library_views (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            query TEXT NOT NULL,
            artist_album_browser INTEGER NOT NULL DEFAULT 0,
            position INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS library_playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            position INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS library_playlist_tracks (
            playlist_id TEXT NOT NULL REFERENCES library_playlists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            url TEXT NOT NULL,
            title TEXT NOT NULL,
            artist TEXT NOT NULL DEFAULT '',
            duration REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (playlist_id, position)
        );

        CREATE TABLE IF NOT EXISTS radio_stations (
            provider_id TEXT NOT NULL,
            station_id TEXT NOT NULL,
            name TEXT NOT NULL,
            url_resolved TEXT NOT NULL,
            tags TEXT NOT NULL DEFAULT '',
            genre TEXT NOT NULL DEFAULT '',
            country TEXT NOT NULL DEFAULT '',
            country_code TEXT NOT NULL DEFAULT '',
            language TEXT NOT NULL DEFAULT '',
            codec TEXT NOT NULL DEFAULT '',
            bitrate INTEGER NOT NULL DEFAULT 0,
            votes INTEGER NOT NULL DEFAULT 0,
            click_count INTEGER NOT NULL DEFAULT 0,
            homepage TEXT NOT NULL DEFAULT '',
            fetched_at REAL NOT NULL,
            PRIMARY KEY (provider_id, station_id)
        );
        CREATE INDEX IF NOT EXISTS idx_radio_provider_clicks ON radio_stations(provider_id, click_count DESC);
        CREATE INDEX IF NOT EXISTS idx_radio_country ON radio_stations(country_code);
        CREATE INDEX IF NOT EXISTS idx_radio_language ON radio_stations(language);
        CREATE INDEX IF NOT EXISTS idx_radio_genre ON radio_stations(genre);

        CREATE TABLE IF NOT EXISTS radio_sources_meta (
            provider_id TEXT PRIMARY KEY,
            updated_at REAL NOT NULL,
            station_count INTEGER NOT NULL DEFAULT 0,
            last_error TEXT NOT NULL DEFAULT ''
        );

        CREATE TABLE IF NOT EXISTS radio_favorites (
            provider_id TEXT NOT NULL,
            station_id TEXT NOT NULL,
            added_at REAL NOT NULL,
            PRIMARY KEY (provider_id, station_id)
        );
        """),
        (2, "ALTER TABLE library_folders ADD COLUMN grant_id TEXT;")
    ]

    private func readUserVersion() -> Int32 {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return sqlite3_column_int(stmt, 0)
    }

    @discardableResult
    private func backupBeforeMigration(version: Int32) -> Bool {
        // Flush WAL before copying so the backup is self-contained.
        guard sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK else {
            return false
        }
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let backup = url.deletingPathExtension().appendingPathExtension("sqlite.v\(version).bak")
        let staging = dir.appendingPathComponent(".\(backup.lastPathComponent).tmp.\(UUID().uuidString)")

        do {
            try fm.copyItem(at: url, to: staging)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
            if fm.fileExists(atPath: backup.path) {
                // Keep the previous backup if installing the new staged copy fails.
                let previous = dir.appendingPathComponent("\(backup.deletingPathExtension().lastPathComponent).previous.\(UUID().uuidString).bak")
                try fm.moveItem(at: backup, to: previous)
            }
            try fm.moveItem(at: staging, to: backup)
        } catch {
            try? fm.removeItem(at: staging)
            return false
        }

        // Keep only the most recent migration backups after the new copy is safely in place.
        let prefix = url.deletingPathExtension().lastPathComponent + ".sqlite.v"
        let backups = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "bak" }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return d0 > d1
            }
        for old in backups.dropFirst(Self.keptMigrationBackups) { try? fm.removeItem(at: old) }
        return true
    }

    private func migrate(from current: Int32, migrations: [(Int32, String)]) {
        for (version, sql) in migrations.sorted(by: { $0.0 < $1.0 }) where version > current {
            guard exec("BEGIN IMMEDIATE;") else { return }
            if exec(sql) && exec("PRAGMA user_version = \(version);") && exec("COMMIT;") {
                continue
            } else {
                exec("ROLLBACK;")
                return
            }
        }
    }

    private func importLegacyJSON(from jsonURL: URL) {
        struct LegacyStore: Decodable {
            var items: [MediaLibraryItem]
            var folders: [URL]
            var views: [LibraryView]
            var playlists: [LibraryPlaylist]
        }
        guard let data = try? Data(contentsOf: jsonURL),
              let store = try? JSONDecoder().decode(LegacyStore.self, from: data) else { return }
        saveLibrary(items: store.items, folders: store.folders, views: store.views, playlists: store.playlists)
    }

    // MARK: - Media Library CRUD

    public func loadLibrary() -> LibrarySnapshot {
        lock.lock(); defer { lock.unlock() }
        var items: [MediaLibraryItem] = []
        // rowid keeps the order the library was saved in
        withStatement("SELECT url, title, artist, album, length, track_number, genre, year, comment, is_video FROM library_items ORDER BY rowid;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                var item = MediaLibraryItem(url: Self.storedURL(Self.text(stmt, 0)), title: Self.text(stmt, 1))
                item.artist = Self.text(stmt, 2)
                item.album = Self.text(stmt, 3)
                item.length = sqlite3_column_double(stmt, 4)
                item.trackNumber = Int(sqlite3_column_int(stmt, 5))
                item.genre = Self.text(stmt, 6)
                item.year = Self.text(stmt, 7)
                item.comment = Self.text(stmt, 8)
                item.isVideo = sqlite3_column_int(stmt, 9) != 0
                items.append(item)
            }
        }

        var folders: [URL] = []
        var folderGrantIDs: [String: UUID] = [:]
        let folderQuery = schemaVersion >= 2
            ? "SELECT path, grant_id FROM library_folders ORDER BY path;"
            : "SELECT path FROM library_folders ORDER BY path;"
        withStatement(folderQuery) { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                let path = Self.text(stmt, 0)
                folders.append(URL(fileURLWithPath: path))
                if schemaVersion >= 2, let id = UUID(uuidString: Self.text(stmt, 1)) {
                    folderGrantIDs[path] = id
                }
            }
        }

        var views: [LibraryView] = []
        withStatement("SELECT id, name, query, artist_album_browser FROM library_views ORDER BY position;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = UUID(uuidString: Self.text(stmt, 0)) ?? UUID()
                views.append(LibraryView(id: id, name: Self.text(stmt, 1), query: Self.text(stmt, 2),
                                         artistAlbumBrowser: sqlite3_column_int(stmt, 3) != 0))
            }
        }

        var tracksByPlaylist: [String: [TrackItem]] = [:]
        withStatement("SELECT playlist_id, url, title, artist, duration FROM library_playlist_tracks ORDER BY playlist_id, position;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                tracksByPlaylist[Self.text(stmt, 0), default: []].append(
                    TrackItem(url: Self.storedURL(Self.text(stmt, 1)), title: Self.text(stmt, 2), artist: Self.text(stmt, 3),
                              duration: sqlite3_column_double(stmt, 4)))
            }
        }

        var playlists: [LibraryPlaylist] = []
        withStatement("SELECT id, name FROM library_playlists ORDER BY position;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                let rawID = Self.text(stmt, 0)
                playlists.append(LibraryPlaylist(id: UUID(uuidString: rawID) ?? UUID(), name: Self.text(stmt, 1), tracks: tracksByPlaylist[rawID] ?? []))
            }
        }
        return LibrarySnapshot(items: items, folders: folders, folderGrantIDs: folderGrantIDs, views: views, playlists: playlists)
    }

    /// Replaces the whole library in one transaction: any failed row rolls everything back, so a save never loses data.
    @discardableResult
    public func saveLibrary(items: [MediaLibraryItem], folders: [URL], folderGrantIDs: [String: UUID] = [:],
                            views: [LibraryView], playlists: [LibraryPlaylist]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return transaction {
            exec("DELETE FROM library_items;")
            withStatement("INSERT OR REPLACE INTO library_items (id, url, title, artist, album, length, track_number, genre, year, comment, is_video) VALUES (?,?,?,?,?,?,?,?,?,?,?);") { stmt in
                for item in items {
                    sqlite3_reset(stmt)
                    Self.bind(stmt, 1, item.id)
                    Self.bind(stmt, 2, Self.storageString(item.url))
                    Self.bind(stmt, 3, item.title)
                    Self.bind(stmt, 4, item.artist)
                    Self.bind(stmt, 5, item.album)
                    sqlite3_bind_double(stmt, 6, item.length)
                    sqlite3_bind_int64(stmt, 7, Int64(item.trackNumber))
                    Self.bind(stmt, 8, item.genre)
                    Self.bind(stmt, 9, item.year)
                    Self.bind(stmt, 10, item.comment)
                    sqlite3_bind_int(stmt, 11, item.isVideo ? 1 : 0)
                    step(stmt)
                }
            }

            exec("DELETE FROM library_folders;")
            withStatement("INSERT OR REPLACE INTO library_folders (path, grant_id) VALUES (?,?);") { stmt in
                for folder in folders {
                    let path = folder.standardizedFileURL.path
                    sqlite3_reset(stmt)
                    Self.bind(stmt, 1, path)
                    if let id = folderGrantIDs[path] { Self.bind(stmt, 2, id.uuidString) }
                    else { sqlite3_bind_null(stmt, 2) }
                    step(stmt)
                }
            }

            exec("DELETE FROM library_views;")
            withStatement("INSERT OR REPLACE INTO library_views (id, name, query, artist_album_browser, position) VALUES (?,?,?,?,?);") { stmt in
                for (pos, view) in views.enumerated() {
                    sqlite3_reset(stmt)
                    Self.bind(stmt, 1, view.id.uuidString)
                    Self.bind(stmt, 2, view.name)
                    Self.bind(stmt, 3, view.query)
                    sqlite3_bind_int(stmt, 4, view.artistAlbumBrowser ? 1 : 0)
                    sqlite3_bind_int64(stmt, 5, Int64(pos))
                    step(stmt)
                }
            }

            exec("DELETE FROM library_playlist_tracks;")
            exec("DELETE FROM library_playlists;")
            withStatement("INSERT OR REPLACE INTO library_playlists (id, name, position) VALUES (?,?,?);") { pStmt in
                withStatement("INSERT OR REPLACE INTO library_playlist_tracks (playlist_id, position, url, title, artist, duration) VALUES (?,?,?,?,?,?);") { tStmt in
                    for (pos, pl) in playlists.enumerated() {
                        sqlite3_reset(pStmt)
                        Self.bind(pStmt, 1, pl.id.uuidString)
                        Self.bind(pStmt, 2, pl.name)
                        sqlite3_bind_int64(pStmt, 3, Int64(pos))
                        step(pStmt)
                        for (tPos, track) in pl.tracks.enumerated() {
                            sqlite3_reset(tStmt)
                            Self.bind(tStmt, 1, pl.id.uuidString)
                            sqlite3_bind_int64(tStmt, 2, Int64(tPos))
                            Self.bind(tStmt, 3, Self.storageString(track.url))
                            Self.bind(tStmt, 4, track.title)
                            Self.bind(tStmt, 5, track.artist)
                            sqlite3_bind_double(tStmt, 6, track.duration)
                            step(tStmt)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Radio Catalog CRUD

    /// Replaces one provider's stations in one transaction (a failed row keeps the old list).
    @discardableResult
    public func replaceStations(_ stations: [RadioStation], forProvider providerId: String, updatedAt: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let ts = updatedAt.timeIntervalSince1970
        return transaction {
            withStatement("DELETE FROM radio_stations WHERE provider_id = ?;") { stmt in
                Self.bind(stmt, 1, providerId)
                step(stmt)
            }
            withStatement("""
                INSERT OR REPLACE INTO radio_stations
                (provider_id, station_id, name, url_resolved, tags, genre, country, country_code, language, codec, bitrate, votes, click_count, homepage, fetched_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?);
                """) { stmt in
                for s in stations {
                    sqlite3_reset(stmt)
                    Self.bind(stmt, 1, providerId)
                    Self.bind(stmt, 2, s.stationuuid)
                    Self.bind(stmt, 3, s.name)
                    Self.bind(stmt, 4, s.url_resolved)
                    Self.bind(stmt, 5, s.tags)
                    Self.bind(stmt, 6, s.genre)
                    Self.bind(stmt, 7, s.country)
                    Self.bind(stmt, 8, s.countrycode.uppercased())
                    Self.bind(stmt, 9, s.language.lowercased())
                    Self.bind(stmt, 10, s.codec)
                    sqlite3_bind_int64(stmt, 11, Int64(s.bitrate))
                    sqlite3_bind_int64(stmt, 12, Int64(s.votes))
                    sqlite3_bind_int64(stmt, 13, Int64(s.clickcount))
                    Self.bind(stmt, 14, s.homepage)
                    sqlite3_bind_double(stmt, 15, ts)
                    step(stmt)
                }
            }
            withStatement("INSERT OR REPLACE INTO radio_sources_meta (provider_id, updated_at, station_count, last_error) VALUES (?,?,?,'');") { stmt in
                Self.bind(stmt, 1, providerId)
                sqlite3_bind_double(stmt, 2, ts)
                sqlite3_bind_int64(stmt, 3, Int64(stations.count))
                step(stmt)
            }
        }
    }

    public func recordSourceError(_ message: String, forProvider providerId: String) {
        lock.lock(); defer { lock.unlock() }
        guard !isReadOnly else { return }
        withStatement("""
            INSERT INTO radio_sources_meta (provider_id, updated_at, station_count, last_error) VALUES (?, 0, 0, ?)
            ON CONFLICT(provider_id) DO UPDATE SET last_error = excluded.last_error;
            """) { stmt in
            Self.bind(stmt, 1, providerId)
            Self.bind(stmt, 2, message)
            step(stmt)
        }
    }

    public func sourceMeta(for providerId: String) -> RadioSourceMeta? {
        lock.lock(); defer { lock.unlock() }
        var meta: RadioSourceMeta?
        withStatement("SELECT updated_at, station_count, last_error FROM radio_sources_meta WHERE provider_id = ?;") { stmt in
            Self.bind(stmt, 1, providerId)
            if sqlite3_step(stmt) == SQLITE_ROW {
                meta = RadioSourceMeta(
                    providerId: providerId,
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
                    stationCount: Int(sqlite3_column_int64(stmt, 1)),
                    lastError: Self.text(stmt, 2)
                )
            }
        }
        return meta
    }

    func hasLanguages(forProvider providerId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var found = false
        withStatement("SELECT 1 FROM radio_stations WHERE provider_id = ? AND language != '' LIMIT 1;") { stmt in
            Self.bind(stmt, 1, providerId)
            found = sqlite3_step(stmt) == SQLITE_ROW
        }
        return found
    }

    /// Stations of the given providers, most listened first (no limit: each list is capped when fetched). `languages` (Preferences ▸ Preferred languages) only
    /// filters providers that report a language (Icecast's are guessed); a custom list is always listed.
    public func queryStations(
        search: String = "",
        providers: [String] = [],
        favoritesOnly: Bool = false,
        genre: String = "",
        languages: [String] = [],
        bandwidth: RadioDirectory.Bandwidth = .any
    ) -> [RadioStation] {
        lock.lock(); defer { lock.unlock() }
        var clauses: [String] = []
        var bindings: [String] = []

        if !providers.isEmpty {
            clauses.append("s.provider_id IN (\(Self.placeholders(providers.count)))")
            bindings += providers
        }
        if favoritesOnly {
            clauses.append("EXISTS (SELECT 1 FROM radio_favorites f WHERE f.provider_id = s.provider_id AND f.station_id = s.station_id)")
        }
        if !genre.isEmpty {
            let g = genre.lowercased()
            clauses.append("(LOWER(s.genre) = ? OR LOWER(s.tags) LIKE ?)")
            bindings += [g, "%\(g)%"]
        }
        let langs = languages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        if !langs.isEmpty {
            let unlabeled = RadioProviderID.allCases.filter { !$0.reportsLanguage }.map(\.rawValue)
            let likes = Array(repeating: "s.language LIKE ?", count: langs.count).joined(separator: " OR ")
            clauses.append("(s.provider_id IN (\(Self.placeholders(unlabeled.count))) OR \(likes))")
            bindings += unlabeled + langs.map { "%\($0)%" }
        }
        if let min = bandwidth.minBitrate { clauses.append("s.bitrate >= \(min)") }
        if let max = bandwidth.maxBitrate { clauses.append("s.bitrate > 0 AND s.bitrate <= \(max)") }
        for word in search.lowercased().split(whereSeparator: \.isWhitespace) {
            clauses.append("(LOWER(s.name) LIKE ? OR LOWER(s.tags) LIKE ? OR LOWER(s.country) LIKE ? OR s.language LIKE ?)")
            bindings += Array(repeating: "%\(word)%", count: 4)
        }

        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT s.provider_id, s.station_id, s.name, s.url_resolved, s.tags, s.country, s.country_code, s.language, s.codec, s.bitrate, s.votes, s.click_count, s.homepage
            FROM radio_stations s
            \(whereSQL)
            ORDER BY s.click_count DESC, s.votes DESC, s.name ASC;
            """
        var results: [RadioStation] = []
        withStatement(sql) { stmt in
            for (idx, value) in bindings.enumerated() { Self.bind(stmt, Int32(idx + 1), value) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(RadioStation(
                    providerId: Self.text(stmt, 0),
                    stationuuid: Self.text(stmt, 1),
                    name: Self.text(stmt, 2),
                    url_resolved: Self.text(stmt, 3),
                    tags: Self.text(stmt, 4),
                    bitrate: Int(sqlite3_column_int64(stmt, 9)),
                    clickcount: Int(sqlite3_column_int64(stmt, 11)),
                    codec: Self.text(stmt, 8),
                    country: Self.text(stmt, 5),
                    countrycode: Self.text(stmt, 6),
                    language: Self.text(stmt, 7),
                    votes: Int(sqlite3_column_int64(stmt, 10)),
                    homepage: Self.text(stmt, 12)
                ))
            }
        }
        return results
    }

    /// The most used genres of the given providers, for the Genre box.
    public func radioGenres(providers: [String] = []) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let filter = providers.isEmpty ? "" : "AND provider_id IN (\(Self.placeholders(providers.count)))"
        var genres: [String] = []
        withStatement("SELECT genre, COUNT(*) c FROM radio_stations WHERE genre != '' \(filter) GROUP BY LOWER(genre) ORDER BY c DESC LIMIT \(Self.radioGenreCount);") { stmt in
            for (i, p) in providers.enumerated() { Self.bind(stmt, Int32(i + 1), p) }
            while sqlite3_step(stmt) == SQLITE_ROW { genres.append(Self.text(stmt, 0)) }
        }
        return genres
    }

    /// Favorite stations as `RadioStation.id` values ("provider:station").
    public func favoriteKeys() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        var keys: Set<String> = []
        withStatement("SELECT provider_id, station_id FROM radio_favorites;") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                keys.insert(RadioStation.key(providerId: Self.text(stmt, 0), stationId: Self.text(stmt, 1)))
            }
        }
        return keys
    }

    public func setFavorite(providerId: String, stationId: String, isFavorite: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !isReadOnly else { return }
        let sql = isFavorite
            ? "INSERT OR REPLACE INTO radio_favorites (provider_id, station_id, added_at) VALUES (?,?,?);"
            : "DELETE FROM radio_favorites WHERE provider_id = ? AND station_id = ?;"
        withStatement(sql) { stmt in
            Self.bind(stmt, 1, providerId)
            Self.bind(stmt, 2, stationId)
            if isFavorite { sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970) }
            step(stmt)
        }
    }

    // MARK: - SQLite Helpers

    /// Runs `body` between BEGIN and COMMIT; rolls back if any statement in it failed. Call with `lock` held.
    private func transaction(_ body: () -> Void) -> Bool {
        guard !isReadOnly, exec("BEGIN IMMEDIATE;") else { return false }
        statementFailed = false
        body()
        if !statementFailed, exec("COMMIT;") { return true }
        exec("ROLLBACK;")
        return false
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            statementFailed = true
            return false
        }
        return true
    }

    private func withStatement(_ sql: String, _ body: (OpaquePointer) -> Void) {
        var stmt: OpaquePointer?
        guard let db, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            statementFailed = true
            return
        }
        defer { sqlite3_finalize(stmt) }
        body(stmt)
    }

    /// Runs a write statement; a failure marks the surrounding transaction for rollback.
    private func step(_ stmt: OpaquePointer) {
        if sqlite3_step(stmt) != SQLITE_DONE { statementFailed = true }
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    /// Local files are stored as paths, everything else as the URL string.
    private static func storageString(_ url: URL) -> String {
        url.isFileURL ? url.path : url.absoluteString
    }

    private static func storedURL(_ raw: String) -> URL {
        raw.contains("://") ? (URL(string: raw) ?? URL(fileURLWithPath: raw)) : URL(fileURLWithPath: raw)
    }

    private static func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private static func text(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }
}
