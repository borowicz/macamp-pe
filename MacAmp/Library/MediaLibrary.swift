import Foundation

/// One entry of the Media Library, with Winamp's columns: Artist, Title, Album, Length, Track #, Genre, Year, Filename.
public struct MediaLibraryItem: Codable, Identifiable, Hashable {
    public var url: URL
    public var title: String
    public var artist: String = ""
    public var album: String = ""
    /// From files, the database and servers: a length no clock can show counts as unknown
    public var length: TimeInterval = 0 {
        didSet { if !(length.isFinite && abs(length) < AppConstants.Audio.maxTrackSeconds) { length = 0 } }
    }
    public var trackNumber: Int = 0
    public var genre: String = ""
    public var year: String = ""
    public var comment: String = ""
    public var isVideo: Bool = false
    public var id: String { url.isFileURL ? url.standardizedFileURL.path : url.absoluteString }

    public var track: TrackItem { TrackItem(url: url, title: title, artist: artist, duration: length) }
}

/// A user view (Library ▸ Add new view): a query shown as a simple list or as an artist / album browser.
public struct LibraryView: Codable, Identifiable, Hashable {
    public var id = UUID()
    public var name: String
    public var query: String
    public var artistAlbumBrowser: Bool = false
}

/// A playlist kept in the library (Library ▸ Playlists).
public struct LibraryPlaylist: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var name: String
    public var tracks: [TrackItem]
}

/// Winamp's Media Library database: the files of the folders you added, saved views and playlists.
/// Stored in SQLite (Application Support/MacAmp/library.sqlite) with one-time import from legacy library.json.
@MainActor
public final class MediaLibrary: ObservableObject {
    public static let shared = MediaLibrary(database: .shared)

    @Published public private(set) var items: [MediaLibraryItem] = []
    @Published public private(set) var folders: [URL] = []
    @Published public private(set) var folderGrantIDs: [String: UUID] = [:]
    @Published public private(set) var unavailableFolderPaths: Set<String> = []
    @Published public var views: [LibraryView] = []
    @Published public var playlists: [LibraryPlaylist] = []
    @Published public private(set) var scanningFolder: URL?
    @Published public private(set) var scannedCount = 0
    @Published public private(set) var persistenceWarning: String?

    private let database: LibraryDatabase

    public init(database: LibraryDatabase) {
        self.database = database
        let snap = database.loadLibrary()
        items = snap.items
        folders = snap.folders
        folderGrantIDs = snap.folderGrantIDs
        views = snap.views
        playlists = snap.playlists
        if views.isEmpty { views = MediaLibrary.defaultViews }
        if database.migrationBlocked {
            persistenceWarning = "The Library database upgrade could not be completed safely. Existing data is available read-only; changes will not be saved."
        } else if database.isReadOnly {
            persistenceWarning = "The Library database was created by a newer MacAmp version and is open read-only."
        }
    }

    /// Local Media ▸ Audio / Video, as Winamp ships them.
    static let defaultViews = [
        LibraryView(name: "Audio", query: "type = 0", artistAlbumBrowser: true),
        LibraryView(name: "Video", query: "type = 1"),
    ]

    public func save() {
        guard database.saveLibrary(items: items, folders: folders, folderGrantIDs: folderGrantIDs,
                                   views: views, playlists: playlists) else {
            if persistenceWarning == nil {
                persistenceWarning = "The Library database could not save changes. Existing database contents were preserved."
            }
            return
        }
    }

    // MARK: Folders and scanning

    /// The caller keeps the OpenPanel lease alive while this method creates the persistent bookmark.
    public func addDirectory(_ folder: URL, using accessManager: ResourceAccessManager) async throws {
        guard folder.isFileURL else { throw ResourceAccessError.fileURLRequired }
        let folder = folder.standardizedFileURL
        guard Self.isSafeDirectoryRoot(folder) else {
            throw ResourceAccessError.accessDenied(folder.lastPathComponent)
        }
        let grant = try accessManager.remember(folder, kind: .directory, accessMode: .readOnly)
        if !folders.contains(folder) { folders.append(folder) }
        folderGrantIDs[folder.path] = grant.id
        unavailableFolderPaths.remove(folder.path)
        save()

        do {
            let lease = try accessManager.acquire(grant.id)
            defer { lease.close() }
            await scan(lease.url)
        } catch {
            unavailableFolderPaths.insert(folder.path)
            save()
            throw error
        }
    }

    /// Legacy path-only rows are retained for repair, never used as filesystem authority.
    public var foldersRequiringAccess: [URL] {
        folders.filter {
            let path = $0.standardizedFileURL.path
            return folderGrantIDs[path] == nil || unavailableFolderPaths.contains(path)
        }
    }

    /// Re-reads only folders with persistent grants. Missing/revoked access is left visible for repair.
    public func rescan(using accessManager: ResourceAccessManager) async {
        for folder in folders {
            let path = folder.standardizedFileURL.path
            guard let grantID = folderGrantIDs[path] else { continue }
            do {
                let lease = try accessManager.acquire(grantID)
                defer { lease.close() }
                guard Self.isSafeDirectoryRoot(lease.url) else {
                    throw ResourceAccessError.accessDenied(folder.lastPathComponent)
                }
                unavailableFolderPaths.remove(path)
                await scan(lease.url)
            } catch {
                unavailableFolderPaths.insert(path)
            }
        }
    }

    private func scan(_ folder: URL) async {
        scanningFolder = folder
        scannedCount = 0
        let files = await Task.detached(priority: .utility) {
            MediaLibrary.audioFiles(in: folder)
        }.value
        let read = await MediaLibrary.readItems(files) { [weak self] done in
            Task { @MainActor in self?.scannedCount = done }
        }
        var byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in read { byID[item.id] = item }
        items = byID.values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        scanningFolder = nil
        save()
    }

    nonisolated static func isSafeDirectoryRoot(_ folder: URL) -> Bool {
        guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink == false
    }

    nonisolated static func audioFiles(in folder: URL) -> [URL] {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard isSafeDirectoryRoot(folder) else { return [] }

        var pending = [folder]
        var files: [URL] = []
        while let directory = pending.popLast() {
            guard let children = try? manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: keys),
                      values.isSymbolicLink == false else { continue }
                if values.isDirectory == true {
                    pending.append(child)
                } else if values.isRegularFile == true,
                          AppConstants.Audio.supportedExtensions.contains(child.pathExtension.lowercased()) {
                    files.append(child)
                }
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Tags and length of each file, a few files at a time.
    nonisolated static func readItems(_ files: [URL], progress: @escaping @Sendable (Int) -> Void) async -> [MediaLibraryItem] {
        await withTaskGroup(of: MediaLibraryItem?.self) { group in
            var results: [MediaLibraryItem] = []
            var next = 0
            func add(_ url: URL) { group.addTask { await item(for: url) } }
            while next < min(AppConstants.Audio.metadataReaderLimit, files.count) { add(files[next]); next += 1 }
            while let result = await group.next() {
                if let result { results.append(result) }
                progress(results.count)
                if next < files.count { add(files[next]); next += 1 }
            }
            return results
        }
    }

    nonisolated static func item(for url: URL) async -> MediaLibraryItem? {
        let meta = await AudioMetadataService.shared.readMetadata(from: url)
        let v2 = meta.id3v2, v1 = meta.id3v1
        let fileName = url.deletingPathExtension().lastPathComponent
        func pick(_ a: String, _ b: String) -> String { !a.isEmpty ? a : (ID3v1Tag.isPlaceholder(b) ? "" : b) }
        var item = MediaLibraryItem(url: url, title: pick(v2.title, v1.title))
        if item.title.isEmpty || item.title == fileName { item.title = fileName }
        item.artist = pick(v2.artist, v1.artist)
        item.album = pick(v2.album, v1.album)
        item.genre = v2.genre.isEmpty && v1.genreIndex < ID3Genre.allGenres.count ? ID3Genre.name(for: v1.genreIndex) : v2.genre
        item.year = pick(v2.year, v1.year)
        item.comment = pick(v2.comment, v1.comment)
        item.trackNumber = Int(v2.trackNumber.split(separator: "/").first ?? "") ?? Int(v1.trackNumber)
        item.length = MIDIRenderer.isMIDI(url) ? MIDIRenderer.duration(of: url) : meta.techInfo.duration
        item.isVideo = VideoController.isVideo(url)
        return item
    }

    /// Library ▸ Compact library: forget files that no longer exist. Returns how many were removed.
    @discardableResult
    public func compact(using accessManager: ResourceAccessManager) -> Int {
        var grantedRoots: [(path: String, lease: ScopedAccessLease)] = []
        for folder in folders {
            let path = folder.standardizedFileURL.path
            guard let grantID = folderGrantIDs[path] else { continue }
            do {
                let lease = try accessManager.acquire(grantID)
                grantedRoots.append((lease.url.standardizedFileURL.path, lease))
                unavailableFolderPaths.remove(path)
            } catch {
                unavailableFolderPaths.insert(path)
            }
        }
        defer { grantedRoots.forEach { $0.lease.close() } }

        let before = items.count
        items.removeAll { item in
            guard item.url.isFileURL else { return false }
            let path = item.url.standardizedFileURL.path
            let belongsToGrantedFolder = grantedRoots.contains { root in
                path == root.path || path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/")
            }
            return belongsToGrantedFolder && !FileManager.default.fileExists(atPath: path)
        }
        save()
        return before - items.count
    }

    /// Adds tracks directly (dropped files, extracted CD tracks).
    public func add(_ newItems: [MediaLibraryItem]) {
        var byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in newItems { byID[item.id] = item }
        items = byID.values.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        save()
    }

    // MARK: Search and views

    /// The search box: every word must appear in artist, title, album, genre or file name.
    public static func filter(_ items: [MediaLibraryItem], search: String) -> [MediaLibraryItem] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            let haystack = [item.artist, item.title, item.album, item.genre, item.url.lastPathComponent].joined(separator: " ").lowercased()
            return words.allSatisfy(haystack.contains)
        }
    }

    public func items(for view: LibraryView?) -> [MediaLibraryItem] {
        guard let view, let query = try? LibraryQuery.parse(view.query) else { return items }
        return items.filter(query.matches)
    }

    // MARK: Playlists

    /// Library ▸ Remove from library: forgets the items; the files stay on disk.
    public func remove(_ ids: Set<String>) {
        items.removeAll { ids.contains($0.id) }
        save()
    }

    public func createPlaylist(named name: String, tracks: [TrackItem] = []) {
        playlists.append(LibraryPlaylist(name: name, tracks: tracks))
        save()
    }

    public func removePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        save()
    }
}
