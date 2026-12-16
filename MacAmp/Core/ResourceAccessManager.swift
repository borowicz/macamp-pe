import Foundation

public enum ResourceAccessMode: String, Codable {
    case readOnly
    case readWrite
}

public enum ResourceKind: String, Codable {
    case file
    case directory
}

public struct ResourceGrant: Codable, Equatable, Identifiable {
    public let id: UUID
    public let bookmarkData: Data
    public let displayName: String
    /// Locator for matching a grant to an app model; bookmarkData remains the sole authority.
    public let resourceURL: URL?
    public let kind: ResourceKind
    public let accessMode: ResourceAccessMode
    public let createdAt: Date
    public let updatedAt: Date

    init(id: UUID = UUID(), bookmarkData: Data, displayName: String, resourceURL: URL? = nil,
         kind: ResourceKind, accessMode: ResourceAccessMode, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.bookmarkData = bookmarkData
        self.displayName = displayName
        self.resourceURL = resourceURL?.standardizedFileURL
        self.kind = kind
        self.accessMode = accessMode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public protocol ResourceGrantStore {
    func load() throws -> [ResourceGrant]
    func save(_ grants: [ResourceGrant]) throws
}

public final class JSONResourceGrantStore: ResourceGrantStore {
    public let fileURL: URL
    public private(set) var recoveryBackupURL: URL?

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? PersistenceManager.shared.baseDir.appendingPathComponent("resource-grants.json")
    }

    /// If the JSON is corrupt, preserve the exact bytes in a quarantine backup before resetting
    /// the active store. No path is promoted into a grant during recovery.
    public func load() throws -> [ResourceGrant] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        do {
            return try JSONDecoder().decode([ResourceGrant].self, from: data)
        } catch {
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("\(fileURL.lastPathComponent).corrupt.\(UUID().uuidString).bak")
            try manager.copyItem(at: fileURL, to: backup)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            recoveryBackupURL = backup
            // Clear only after preserving the original file. If this fails, initialization fails
            // without discarding the backup or the original corrupt bytes.
            try save([])
            return []
        }
    }

    public func save(_ grants: [ResourceGrant]) throws {
        let manager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(grants).write(to: fileURL, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

public protocol ResourceBookmarking {
    func makeBookmark(for url: URL, accessMode: ResourceAccessMode) throws -> Data
    func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool)
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

public struct SecurityScopedResourceBookmarking: ResourceBookmarking {
    public init() {}

    public func makeBookmark(for url: URL, accessMode: ResourceAccessMode) throws -> Data {
        var options: URL.BookmarkCreationOptions = [.withSecurityScope]
        if accessMode == .readOnly { options.insert(.securityScopeAllowOnlyReadAccess) }
        return try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    public func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                          relativeTo: nil, bookmarkDataIsStale: &isStale)
        return (url, isStale)
    }

    public func startAccessing(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    public func stopAccessing(_ url: URL) { url.stopAccessingSecurityScopedResource() }
}

public final class ScopedAccessLease {
    public let url: URL
    public let accessMode: ResourceAccessMode
    private let lock = NSLock()
    private var isClosed = false
    private let stopAccessing: (URL) -> Void

    fileprivate init(url: URL, accessMode: ResourceAccessMode, stopAccessing: @escaping (URL) -> Void) {
        self.url = url
        self.accessMode = accessMode
        self.stopAccessing = stopAccessing
    }

    public func close() {
        lock.lock()
        let shouldStop = !isClosed
        isClosed = true
        lock.unlock()
        if shouldStop { stopAccessing(url) }
    }

    /// True only when this active readWrite scope covers the target after resolving symlinks.
    /// A file scope authorizes that exact file; a directory scope authorizes descendants.
    public func authorizesWrite(to target: URL) -> Bool {
        guard target.isFileURL, accessMode == .readWrite,
              let targetValues = try? target.resourceValues(forKeys: [.isRegularFileKey]),
              targetValues.isRegularFile == true else { return false }
        lock.lock()
        let active = !isClosed
        lock.unlock()
        guard active else { return false }

        let targetPath = target.standardizedFileURL.resolvingSymlinksInPath().path
        let rootPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        var isDirectory = ObjCBool(false)
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            return targetPath == rootPath || targetPath.hasPrefix(prefix)
        }
        return targetPath == rootPath
    }

    deinit { close() }
}

public enum ResourceAccessError: LocalizedError {
    case fileURLRequired
    case grantNotFound(UUID)
    case accessDenied(String)
    case writeAccessRequired(String)

    public var errorDescription: String? {
        switch self {
        case .fileURLRequired:
            return "A local file URL is required."
        case .grantNotFound(let id):
            return "The saved resource grant \(id.uuidString) no longer exists."
        case .accessDenied(let name):
            return "MacAmp no longer has permission to access \(name). Choose it again to restore access."
        case .writeAccessRequired(let name):
            return "MacAmp has no saved write permission for \(name). Choose the output folder again in Preferences."
        }
    }
}

/// Central owner of app-scoped bookmarks. remember() requires a URL already authorized by the caller.
@MainActor
public final class ResourceAccessManager {
    private let store: ResourceGrantStore
    private let bookmarking: ResourceBookmarking
    private var grantsByID: [UUID: ResourceGrant]

    public var grants: [ResourceGrant] {
        grantsByID.values.sorted { $0.createdAt < $1.createdAt }
    }

    public init(store: ResourceGrantStore = JSONResourceGrantStore(),
                bookmarking: ResourceBookmarking = SecurityScopedResourceBookmarking()) throws {
        self.store = store
        self.bookmarking = bookmarking
        var loaded: [UUID: ResourceGrant] = [:]
        for grant in try store.load() { loaded[grant.id] = grant }
        grantsByID = loaded
    }

    /// The URL must remain authorized while the persistent bookmark is created (e.g. an open-panel lease).
    public func remember(_ url: URL, kind: ResourceKind,
                         accessMode: ResourceAccessMode = .readOnly) throws -> ResourceGrant {
        guard url.isFileURL else { throw ResourceAccessError.fileURLRequired }
        let existing = grantsByID.values.first { grant in
            guard grant.kind == kind, grant.accessMode == accessMode else { return false }
            if let storedURL = grant.resourceURL {
                return storedURL.standardizedFileURL == url.standardizedFileURL
            }
            guard let resolved = try? bookmarking.resolveBookmark(grant.bookmarkData) else { return false }
            return resolved.url.standardizedFileURL == url.standardizedFileURL
        }
        let data = try bookmarking.makeBookmark(for: url, accessMode: accessMode)
        let grant = ResourceGrant(id: existing?.id ?? UUID(), bookmarkData: data,
                                  displayName: url.lastPathComponent, resourceURL: url,
                                  kind: kind, accessMode: accessMode,
                                  createdAt: existing?.createdAt ?? Date(), updatedAt: Date())
        var updated = grants.filter { $0.id != grant.id }
        updated.append(grant)
        try store.save(updated)
        grantsByID[grant.id] = grant
        return grant
    }

    /// Finds an existing bookmark-backed grant for this exact resource. A path alone never creates access.
    public func grantID(for url: URL, kind: ResourceKind) -> UUID? {
        grantsByID.values.first { grant in
            guard grant.kind == kind else { return false }
            if let storedURL = grant.resourceURL {
                return storedURL.standardizedFileURL == url.standardizedFileURL
            }
            guard let resolved = try? bookmarking.resolveBookmark(grant.bookmarkData) else { return false }
            return resolved.url.standardizedFileURL == url.standardizedFileURL
        }?.id
    }

    /// Returns the ID of the most specific resolved bookmark that grants read access to a local file URL.
    /// Exact file grants take precedence over parent directories. The stored URL locator is never authority.
    public func grantID(authorizingReadAccessTo url: URL) -> UUID? {
        guard url.isFileURL else { return nil }
        let targetPath = url.standardizedFileURL.path

        let matchingGrant = grantsByID.values.compactMap { grant -> (id: UUID, specificity: Int)? in
            guard let resolved = try? bookmarking.resolveBookmark(grant.bookmarkData) else { return nil }
            let rootURL = resolved.url
            guard rootURL.isFileURL else { return nil }
            let rootPath = rootURL.standardizedFileURL.path
            switch grant.kind {
            case .file:
                return rootPath == targetPath ? (grant.id, Int.max) : nil
            case .directory:
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                let containsTarget = targetPath == rootPath || targetPath.hasPrefix(prefix)
                return containsTarget ? (grant.id, rootPath.count) : nil
            }
        }.max { $0.specificity < $1.specificity }
        return matchingGrant?.id
    }

    /// Returns an active lease for the most specific grant that authorizes a local file URL.
    /// If that bookmark can no longer start a scope, broader matching grants are tried next.
    /// A parent directory is still explicit user authority for its descendants; this fallback is
    /// intentionally not used by acquireReadAccess(toDirectory:), which requires an exact volume grant.
    public func acquireReadAccess(for url: URL) throws -> ScopedAccessLease? {
        guard url.isFileURL else { return nil }
        let targetPath = url.standardizedFileURL.path
        let candidates = grantsByID.values.compactMap { grant -> (grant: ResourceGrant, specificity: Int)? in
            guard let resolved = try? bookmarking.resolveBookmark(grant.bookmarkData),
                  resolved.url.isFileURL else { return nil }
            let rootPath = resolved.url.standardizedFileURL.path
            switch grant.kind {
            case .file:
                return rootPath == targetPath ? (grant, Int.max) : nil
            case .directory:
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                let containsTarget = targetPath == rootPath || targetPath.hasPrefix(prefix)
                return containsTarget ? (grant, rootPath.count) : nil
            }
        }.sorted { lhs, rhs in
            if lhs.specificity != rhs.specificity { return lhs.specificity > rhs.specificity }
            if lhs.grant.accessMode != rhs.grant.accessMode {
                return lhs.grant.accessMode == .readOnly
            }
            return lhs.grant.updatedAt > rhs.grant.updatedAt
        }

        var lastError: Error?
        for candidate in candidates {
            do {
                return try acquire(candidate.grant.id)
            } catch {
                lastError = error
            }
        }
        if let lastError { throw lastError }
        return nil
    }

    /// Acquires an exact, persisted read-only directory grant.
    /// Unlike acquireReadAccess(for:), this deliberately does not inherit access from a parent folder:
    /// a mounted volume must be selected by the user as that volume, not covered by a broad /Volumes grant.
    public func acquireReadAccess(toDirectory url: URL) throws -> ScopedAccessLease? {
        guard url.isFileURL else { throw ResourceAccessError.fileURLRequired }
        let targetPath = url.standardizedFileURL.path
        let grantID = grantsByID.values.first { grant in
            guard grant.kind == .directory, grant.accessMode == .readOnly,
                  let resolved = try? bookmarking.resolveBookmark(grant.bookmarkData) else { return false }
            return resolved.url.isFileURL && resolved.url.standardizedFileURL.path == targetPath
        }?.id
        guard let grantID else { return nil }
        return try acquire(grantID)
    }

    /// Acquires a directory grant with explicit readWrite mode for a destination inside that directory.
    /// A read-only grant, file grant, missing ID or unrelated path can never authorize a write.
    public func acquireWriteAccess(to destination: URL, grantID: UUID) throws -> ScopedAccessLease {
        guard destination.isFileURL else { throw ResourceAccessError.fileURLRequired }
        guard let grant = grantsByID[grantID] else { throw ResourceAccessError.grantNotFound(grantID) }
        guard grant.kind == .directory, grant.accessMode == .readWrite else {
            throw ResourceAccessError.writeAccessRequired(destination.lastPathComponent)
        }

        let resolved = try bookmarking.resolveBookmark(grant.bookmarkData)
        guard resolved.url.isFileURL, Self.contains(destination, in: resolved.url) else {
            throw ResourceAccessError.writeAccessRequired(destination.lastPathComponent)
        }

        let lease = try acquire(grantID)
        guard lease.accessMode == .readWrite, Self.containsResolved(destination, in: lease.url) else {
            lease.close()
            throw ResourceAccessError.writeAccessRequired(destination.lastPathComponent)
        }
        return lease
    }

    /// Acquires a write-capable file or directory grant for an existing local media file.
    /// Exact file grants take precedence over parent directories; read-only grants never qualify.
    public func acquireWriteAccess(toFile fileURL: URL) throws -> ScopedAccessLease? {
        guard fileURL.isFileURL else { throw ResourceAccessError.fileURLRequired }
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true else {
            throw ResourceAccessError.accessDenied(fileURL.lastPathComponent)
        }
        let targetPath = fileURL.standardizedFileURL.path
        let candidates = grantsByID.values.compactMap { grant -> (grant: ResourceGrant, specificity: Int)? in
            guard grant.accessMode == .readWrite,
                  let resolved = try? bookmarking.resolveBookmark(grant.bookmarkData),
                  resolved.url.isFileURL else { return nil }
            let rootPath = resolved.url.standardizedFileURL.path
            switch grant.kind {
            case .file:
                return rootPath == targetPath ? (grant, Int.max) : nil
            case .directory:
                return Self.contains(fileURL, in: resolved.url) ? (grant, rootPath.count) : nil
            }
        }.sorted { $0.specificity > $1.specificity }

        var lastError: Error?
        for candidate in candidates {
            do {
                return try acquireWriteAccess(toFile: fileURL, grantID: candidate.grant.id)
            } catch {
                lastError = error
            }
        }
        if let lastError { throw lastError }
        return nil
    }

    /// Acquires one exact readWrite file grant or a readWrite directory grant containing the file.
    public func acquireWriteAccess(toFile fileURL: URL, grantID: UUID) throws -> ScopedAccessLease {
        guard fileURL.isFileURL else { throw ResourceAccessError.fileURLRequired }
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true else {
            throw ResourceAccessError.accessDenied(fileURL.lastPathComponent)
        }
        guard let grant = grantsByID[grantID] else { throw ResourceAccessError.grantNotFound(grantID) }
        guard grant.accessMode == .readWrite else {
            throw ResourceAccessError.writeAccessRequired(fileURL.lastPathComponent)
        }

        let resolved = try bookmarking.resolveBookmark(grant.bookmarkData)
        guard resolved.url.isFileURL else { throw ResourceAccessError.fileURLRequired }
        let initiallyContains: Bool
        switch grant.kind {
        case .file:
            initiallyContains = resolved.url.standardizedFileURL.path == fileURL.standardizedFileURL.path
        case .directory:
            initiallyContains = Self.contains(fileURL, in: resolved.url)
        }
        guard initiallyContains else {
            throw ResourceAccessError.writeAccessRequired(fileURL.lastPathComponent)
        }

        let lease = try acquire(grantID)
        let remainsInsideScope: Bool
        switch grant.kind {
        case .file:
            remainsInsideScope = Self.sameResolvedResource(fileURL, lease.url)
        case .directory:
            remainsInsideScope = Self.containsResolved(fileURL, in: lease.url)
        }
        guard lease.accessMode == .readWrite, remainsInsideScope else {
            lease.close()
            throw ResourceAccessError.writeAccessRequired(fileURL.lastPathComponent)
        }
        return lease
    }

    private static func contains(_ destination: URL, in directory: URL) -> Bool {
        containsPath(destination.standardizedFileURL.path, in: directory.standardizedFileURL.path)
    }

    private static func containsResolved(_ destination: URL, in directory: URL) -> Bool {
        containsPath(destination.standardizedFileURL.resolvingSymlinksInPath().path,
                     in: directory.standardizedFileURL.resolvingSymlinksInPath().path)
    }

    private static func sameResolvedResource(_ first: URL, _ second: URL) -> Bool {
        first.standardizedFileURL.resolvingSymlinksInPath().path
            == second.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func containsPath(_ target: String, in root: String) -> Bool {
        target == root || target.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    public func acquire(_ id: UUID) throws -> ScopedAccessLease {
        guard let grant = grantsByID[id] else { throw ResourceAccessError.grantNotFound(id) }
        let resolved = try bookmarking.resolveBookmark(grant.bookmarkData)
        guard resolved.url.isFileURL else { throw ResourceAccessError.fileURLRequired }
        guard bookmarking.startAccessing(resolved.url) else {
            throw ResourceAccessError.accessDenied(grant.displayName)
        }

        let lease = ScopedAccessLease(url: resolved.url, accessMode: grant.accessMode) { [bookmarking] url in
            bookmarking.stopAccessing(url)
        }
        do {
            if resolved.isStale {
                let refreshedData = try bookmarking.makeBookmark(for: resolved.url, accessMode: grant.accessMode)
                let refreshed = ResourceGrant(id: grant.id, bookmarkData: refreshedData,
                                               displayName: grant.displayName, resourceURL: resolved.url, kind: grant.kind,
                                               accessMode: grant.accessMode, createdAt: grant.createdAt,
                                               updatedAt: Date())
                try store.save(grants.map { $0.id == id ? refreshed : $0 })
                grantsByID[id] = refreshed
            }
            return lease
        } catch {
            lease.close()
            throw error
        }
    }

    /// NSOpenPanel/NSSavePanel already starts a temporary scope. This lease only balances it with stopAccessing.
    /// Do not use for arbitrary URLs or drag-and-drop sources without their own scope contract.
    public func adoptOpenPanelURL(_ url: URL,
                                  accessMode: ResourceAccessMode = .readOnly) throws -> ScopedAccessLease {
        guard url.isFileURL else { throw ResourceAccessError.fileURLRequired }
        return ScopedAccessLease(url: url, accessMode: accessMode) { [bookmarking] url in
            bookmarking.stopAccessing(url)
        }
    }

    /// Acquires a scope supplied by Finder or a drag pasteboard. Unsandboxed builds may return false
    /// for ordinary URLs, so only balance stopAccessing when a scope was actually started.
    public func adoptExternalURL(_ url: URL,
                                 accessMode: ResourceAccessMode = .readOnly) throws -> ScopedAccessLease {
        guard url.isFileURL else { throw ResourceAccessError.fileURLRequired }
        let didStart = bookmarking.startAccessing(url)
        guard didStart || FileManager.default.isReadableFile(atPath: url.path) else {
            throw ResourceAccessError.accessDenied(url.lastPathComponent)
        }
        return ScopedAccessLease(url: url, accessMode: accessMode) { [bookmarking] url in
            if didStart { bookmarking.stopAccessing(url) }
        }
    }

    public func revoke(_ id: UUID) throws {
        guard grantsByID[id] != nil else { throw ResourceAccessError.grantNotFound(id) }
        try store.save(grants.filter { $0.id != id })
        grantsByID.removeValue(forKey: id)
    }

    public func withAccess<T>(to id: UUID, perform: (URL) throws -> T) throws -> T {
        let lease = try acquire(id)
        defer { lease.close() }
        return try perform(lease.url)
    }
}
