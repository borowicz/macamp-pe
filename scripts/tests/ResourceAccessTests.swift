import Foundation
@testable import MacAmp

private final class FakeResourceGrantStore: ResourceGrantStore {
    var savedGrants: [ResourceGrant]
    private(set) var saveCount = 0

    init(grants: [ResourceGrant] = []) { savedGrants = grants }
    func load() throws -> [ResourceGrant] { savedGrants }
    func save(_ grants: [ResourceGrant]) throws {
        savedGrants = grants
        saveCount += 1
    }
}

private final class FakeResourceBookmarking: ResourceBookmarking {
    private var urlsByBookmark: [Data: URL] = [:]
    private var nextBookmark = 0
    var stale = false
    var canStartAccessing = true
    var deniedPaths = Set<String>()
    private(set) var createdModes: [ResourceAccessMode] = []
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func makeBookmark(for url: URL, accessMode: ResourceAccessMode) throws -> Data {
        nextBookmark += 1
        createdModes.append(accessMode)
        let data = Data("bookmark-\(nextBookmark)".utf8)
        urlsByBookmark[data] = url
        return data
    }
    func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        guard let url = urlsByBookmark[data] else { throw CocoaError(.fileNoSuchFile) }
        return (url, stale)
    }
    func startAccessing(_ url: URL) -> Bool {
        startCount += 1
        return canStartAccessing && !deniedPaths.contains(url.standardizedFileURL.path)
    }
    func stopAccessing(_ url: URL) { stopCount += 1 }
}

func resourceAccessTests() {
    testGroup("Resource Access Layer") {
        let sourceURL = URL(fileURLWithPath: "/tmp/MacAmp-Test-Music", isDirectory: true)
        let jsonURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacAmp-ResourceGrants-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: jsonURL) }

        let sample = ResourceGrant(bookmarkData: Data([0, 1, 2]), displayName: "Music",
                                   kind: .directory, accessMode: .readOnly,
                                   createdAt: Date(timeIntervalSince1970: 10),
                                   updatedAt: Date(timeIntervalSince1970: 20))
        let parentAttributesBefore = try! FileManager.default.attributesOfItem(atPath: jsonURL.deletingLastPathComponent().path)
        let parentModeBefore = parentAttributesBefore[.posixPermissions] as? NSNumber
        let jsonStore = JSONResourceGrantStore(fileURL: jsonURL)
        try! jsonStore.save([sample])
        assertEqual(try! jsonStore.load(), [sample], "Grant JSON round-trips")
        var legacyJSON = (try! JSONSerialization.jsonObject(with: JSONEncoder().encode([sample]))) as! [[String: Any]]
        legacyJSON[0].removeValue(forKey: "resourceURL")
        let legacyData = try! JSONSerialization.data(withJSONObject: legacyJSON)
        let legacyGrant = try! JSONDecoder().decode([ResourceGrant].self, from: legacyData).first
        assertTrue(legacyGrant?.resourceURL == nil, "Grant JSON written before the URL locator still decodes")
        let fileAttributes = try! FileManager.default.attributesOfItem(atPath: jsonURL.path)
        assertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "Grant file is private")
        let parentAttributesAfter = try! FileManager.default.attributesOfItem(atPath: jsonURL.deletingLastPathComponent().path)
        assertEqual(parentAttributesAfter[.posixPermissions] as? NSNumber, parentModeBefore, "Store does not change its parent directory permissions")

        let corruptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacAmp-Corrupt-ResourceGrants-\\(UUID().uuidString).json")
        let corruptData = Data("{not valid resource grant JSON".utf8)
        try! corruptData.write(to: corruptURL)
        defer {
            try? FileManager.default.removeItem(at: corruptURL)
            if let backup = JSONResourceGrantStore(fileURL: corruptURL).recoveryBackupURL {
                try? FileManager.default.removeItem(at: backup)
            }
        }
        let corruptStore = JSONResourceGrantStore(fileURL: corruptURL)
        assertTrue((try? corruptStore.load())?.isEmpty == true,
                   "Corrupt grants are recovered as an empty unauthorized store")
        assertTrue(corruptStore.recoveryBackupURL.map { FileManager.default.fileExists(atPath: $0.path) } == true,
                   "Corrupt grant bytes are preserved in a recovery backup")
        assertEqual(try! Data(contentsOf: corruptStore.recoveryBackupURL!), corruptData,
                    "The quarantine backup preserves the original resource-grant bytes")
        assertTrue((try? corruptStore.load())?.isEmpty == true,
                   "A recovered empty store loads normally on subsequent launches")
        let recoveredPermissions = try! FileManager.default.attributesOfItem(atPath: corruptURL.path)
        assertEqual((recoveredPermissions[.posixPermissions] as? NSNumber)?.intValue, 0o600,
                    "Recovered grant store is rewritten with private permissions")
        let store = FakeResourceGrantStore()
        let bookmarking = FakeResourceBookmarking()
        let manager = try! ResourceAccessManager(store: store, bookmarking: bookmarking)
        let readOnly = try! manager.remember(sourceURL, kind: .directory)
        let readWrite = try! manager.remember(URL(fileURLWithPath: "/tmp/MacAmp-Test-Output"),
                                              kind: .file, accessMode: .readWrite)
        assertEqual(readOnly.accessMode, .readOnly, "Read-only is the default")
        assertEqual(readWrite.accessMode, .readWrite, "Write access is explicit")
        assertEqual(bookmarking.createdModes, [.readOnly, .readWrite], "Bookmark options follow access mode")
        assertEqual(store.savedGrants.count, 2, "New grants are stored")
        assertEqual(manager.grantID(for: sourceURL, kind: .directory), readOnly.id,
                    "Exact URL resolves only to its persisted directory grant")
        let nestedTrackURL = sourceURL.appendingPathComponent("Album/track.mp3")
        let nestedLease = try! manager.acquireReadAccess(for: nestedTrackURL)
        assertEqual(nestedLease?.url, sourceURL.standardizedFileURL,
                    "A directory grant authorizes a descendant after bookmark resolution")
        nestedLease?.close()
        assertTrue(try! manager.acquireReadAccess(for: URL(fileURLWithPath: "/tmp/Outside/track.mp3")) == nil,
                   "An unrelated path is not authorized by the directory grant")
        assertTrue(manager.grantID(for: sourceURL, kind: .file) == nil,
                   "Resource kind must also match")
        let sameGrant = try! manager.remember(sourceURL, kind: .directory)
        assertEqual(sameGrant.id, readOnly.id, "Re-selecting the resource preserves grant identity")
        assertTrue(sameGrant.bookmarkData != readOnly.bookmarkData,
                   "Re-selecting a resource refreshes its bookmark")
        assertEqual(store.savedGrants.count, 2, "Re-selection does not duplicate grant records")
        let externalLease = try! manager.adoptExternalURL(sourceURL)
        assertEqual(bookmarking.startCount, 2, "External URL and nested grant scopes are started")
        externalLease.close()
        assertEqual(bookmarking.stopCount, 2, "External URL scope is balanced after nested grant close")

        do {
            let _: String = try manager.withAccess(to: readOnly.id) { _ -> String in throw CancellationError() }
            assertTrue(false, "The operation must propagate cancellation")
        } catch is CancellationError {
            assertEqual(bookmarking.startCount, 3, "The grant starts once")
            assertEqual(bookmarking.stopCount, 3, "The scope closes on error")
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }

        bookmarking.stale = true
        let originalData = manager.grants.first { $0.id == readOnly.id }!.bookmarkData
        let lease = try! manager.acquire(readOnly.id)
        let refreshed = manager.grants.first { $0.id == readOnly.id }!
        assertTrue(refreshed.bookmarkData != originalData, "Stale bookmark data is replaced")
        assertEqual(bookmarking.createdModes.last, Optional(.readOnly), "Refresh preserves read-only mode")
        lease.close()
        assertEqual(bookmarking.stopCount, 4, "The lease releases the scope")

        bookmarking.stale = false
        bookmarking.canStartAccessing = false
        do {
            _ = try manager.acquire(readWrite.id)
            assertTrue(false, "Access denial must be reported")
        } catch ResourceAccessError.accessDenied(let name) {
            assertEqual(name, "MacAmp-Test-Output", "The denied resource is identified")
            assertEqual(bookmarking.stopCount, 4, "A failed start is not stopped")
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }

        try! manager.revoke(readWrite.id)
        do {
            _ = try manager.acquire(readWrite.id)
            assertTrue(false, "A revoked grant cannot be acquired")
        } catch ResourceAccessError.grantNotFound(let id) {
            assertEqual(id, readWrite.id, "The missing grant ID is reported")
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }
        assertEqual(manager.grants.count, 1, "Only the retained grant remains")

        bookmarking.canStartAccessing = true
        let panelLease = try! manager.adoptOpenPanelURL(sourceURL)
        assertEqual(bookmarking.startCount, 5, "Panel scope is not started twice")
        let panelWriteLease = try! manager.adoptOpenPanelURL(outputDirectory, accessMode: .readWrite)
        assertEqual(panelWriteLease.accessMode, .readWrite, "Save-panel scopes can carry one-shot readWrite access")
        panelLease.close()
        panelLease.close()
        assertEqual(bookmarking.stopCount, 5, "Panel scope is stopped once")

        let exactFileURL = nestedTrackURL
        let exactFileGrant = try! manager.remember(exactFileURL, kind: .file)
        assertEqual(manager.grantID(authorizingReadAccessTo: exactFileURL), exactFileGrant.id,
                    "Exact file grant ID takes precedence over its parent directory grant")
        let exactFileLease = try! manager.acquireReadAccess(for: exactFileURL)
        assertEqual(exactFileLease?.url, exactFileURL.standardizedFileURL,
                    "An exact file grant takes precedence over a parent-directory grant")
        assertEqual(manager.grantID(authorizingReadAccessTo: sourceURL.appendingPathComponent("another.mp3")),
                    readOnly.id, "A bookmark can reference the nearest authorized parent-directory grant")
        exactFileLease?.close()
        assertEqual(bookmarking.startCount, 6, "Exact file grant starts once")
        assertEqual(bookmarking.stopCount, 6, "Exact file grant releases once")

        do {
            _ = try manager.acquireWriteAccess(to: nestedTrackURL, grantID: readOnly.id)
            assertTrue(false, "A read-only directory grant cannot authorize a write")
        } catch ResourceAccessError.writeAccessRequired(_) {
            assertTrue(true, "Read-only grants are rejected for output")
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }
        do {
            _ = try manager.acquireWriteAccess(to: nestedTrackURL, grantID: readWrite.id)
            assertTrue(false, "A readWrite file grant cannot authorize a directory destination")
        } catch ResourceAccessError.writeAccessRequired(_) {
            assertTrue(true, "File grants are rejected as output directories")
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }

        let outputDirectory = URL(fileURLWithPath: "/tmp/MacAmp-Test-Output-Directory", isDirectory: true)
        let outputGrant = try! manager.remember(outputDirectory, kind: .directory, accessMode: .readWrite)
        let outputDestination = outputDirectory.appendingPathComponent("Artist/Album/Track.flac")
        let outputLease = try! manager.acquireWriteAccess(to: outputDestination, grantID: outputGrant.id)
        assertEqual(outputLease.accessMode, .readWrite, "Output lease keeps explicit readWrite mode")
        assertEqual(outputLease.url, outputDirectory.standardizedFileURL, "Output lease is scoped to the granted directory")
        outputLease.close()
        assertEqual(bookmarking.startCount, 7, "Write grant scope starts once")
        assertEqual(bookmarking.stopCount, 7, "Write grant scope is balanced")

        do {
            _ = try manager.acquireWriteAccess(to: URL(fileURLWithPath: "/tmp/Outside/track.flac"), grantID: outputGrant.id)
            assertTrue(false, "A write grant cannot authorize an outside path")
        } catch ResourceAccessError.writeAccessRequired(_) {
            assertTrue(true, "Output destinations must stay inside the selected folder")
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }

        let mountedCD = sourceURL.appendingPathComponent("Mounted CD", isDirectory: true)
        assertTrue(try! manager.acquireReadAccess(toDirectory: mountedCD) == nil,
                   "A parent-folder grant does not authorize a mounted CD volume")
        assertTrue(manager.grantID(authorizingReadAccessTo: mountedCD.appendingPathComponent(".TOC.plist")) != nil,
                   "A broad parent grant is still detectable and must not trigger the unsandboxed fallback")
        assertTrue(try! manager.acquireReadAccess(toDirectory: exactFileURL) == nil,
                   "A file grant cannot authorize a directory volume")
        assertTrue(try! manager.acquireReadAccess(toDirectory: outputDirectory) == nil,
                   "A readWrite directory grant is not reused as a read-only CD source grant")
        let cdGrant = try! manager.remember(mountedCD, kind: .directory, accessMode: .readOnly)
        let cdSourceLease = try! manager.acquireReadAccess(toDirectory: mountedCD)
        assertEqual(cdSourceLease?.url, mountedCD.standardizedFileURL,
                    "An exact read-only directory grant authorizes its mounted CD volume")
        assertEqual(cdSourceLease?.accessMode, .readOnly,
                    "The CD source lease preserves read-only access")
        cdSourceLease?.close()
        assertTrue(manager.grants.contains { $0.id == cdGrant.id },
                   "The exact CD volume grant remains persistent after its lease closes")

        let fallbackDirectory = URL(fileURLWithPath: "/tmp/MacAmp-Fallback-Music", isDirectory: true)
        let fallbackFile = fallbackDirectory.appendingPathComponent("track.mp3")
        _ = try! manager.remember(fallbackDirectory, kind: .directory, accessMode: .readOnly)
        _ = try! manager.remember(fallbackFile, kind: .file, accessMode: .readOnly)
        bookmarking.deniedPaths.insert(fallbackFile.standardizedFileURL.path)
        let fallbackLease = try! manager.acquireReadAccess(for: fallbackFile)
        assertEqual(fallbackLease?.url, fallbackDirectory.standardizedFileURL,
                    "A failed exact-file bookmark falls back to a valid explicit parent-directory grant")
        fallbackLease?.close()
        assertTrue(fallbackLease != nil, "The broader valid scope remains active after the exact grant fails")

        let writeRoot = FileManager.default.temporaryDirectory.appendingPathComponent("MacAmp-Tag-Write-\(UUID().uuidString)", isDirectory: true)
        let outsideRoot = FileManager.default.temporaryDirectory.appendingPathComponent("MacAmp-Tag-Outside-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: writeRoot)
            try? FileManager.default.removeItem(at: outsideRoot)
        }
        try! FileManager.default.createDirectory(at: writeRoot, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        let albumFolder = writeRoot.appendingPathComponent("Album", isDirectory: true)
        try! FileManager.default.createDirectory(at: albumFolder, withIntermediateDirectories: true)
        let targetFile = albumFolder.appendingPathComponent("track.mp3")
        FileManager.default.createFile(atPath: targetFile.path, contents: Data([1, 2, 3]))
        let directoryWithAudioExtension = albumFolder.appendingPathComponent("fake.mp3", isDirectory: true)
        try! FileManager.default.createDirectory(at: directoryWithAudioExtension, withIntermediateDirectories: true)
        do {
            _ = try manager.acquireWriteAccess(toFile: directoryWithAudioExtension)
            assertTrue(false, "A directory with an audio extension is not a writable media file")
        } catch ResourceAccessError.accessDenied(_) {
            assertTrue(true, "File write leases require a regular file")
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }
        let readOnlyFile = try! manager.remember(targetFile, kind: .file, accessMode: .readOnly)
        let readOnlyFileLease = try! manager.acquire(readOnlyFile.id)
        assertTrue(!readOnlyFileLease.authorizesWrite(to: targetFile),
                   "A read-only lease cannot authorize a metadata write")
        readOnlyFileLease.close()
        assertTrue(try! manager.acquireWriteAccess(toFile: targetFile) == nil,
                   "A read-only exact file grant cannot authorize tag writing")
        let writeFile = try! manager.remember(targetFile, kind: .file, accessMode: .readWrite)
        assertEqual(writeFile.accessMode, .readWrite, "An explicit write grant is stored with readWrite mode")
        let exactFileWriteLease = try! manager.acquireWriteAccess(toFile: targetFile)
        assertEqual(exactFileWriteLease?.url, targetFile.standardizedFileURL,
                    "An exact readWrite file grant authorizes metadata writing")
        assertTrue(exactFileWriteLease?.authorizesWrite(to: targetFile) == true,
                   "An active exact-file write lease validates its own target")
        assertTrue(exactFileWriteLease?.authorizesWrite(to: outsideRoot.appendingPathComponent("no.mp3")) == false,
                   "An exact-file write lease does not authorize another path")
        exactFileWriteLease?.close()
        assertTrue(exactFileWriteLease?.authorizesWrite(to: targetFile) == false,
                   "A closed write lease no longer authorizes writes")
        assertEqual(readOnlyFile.accessMode, .readOnly, "Creating a write grant never changes the existing read-only grant")

        let outsideFile = outsideRoot.appendingPathComponent("outside.mp3")
        FileManager.default.createFile(atPath: outsideFile.path, contents: Data([4, 5, 6]))
        let escapedLink = albumFolder.appendingPathComponent("escaped.mp3")
        try! FileManager.default.createSymbolicLink(at: escapedLink, withDestinationURL: outsideFile)
        let writeDirectory = try! manager.remember(writeRoot, kind: .directory, accessMode: .readWrite)
        let parentWriteLease = try! manager.acquireWriteAccess(toFile: targetFile)
        assertEqual(parentWriteLease?.url, targetFile.standardizedFileURL,
                    "The exact readWrite file grant is preferred over a parent directory grant")
        parentWriteLease?.close()
        do {
            _ = try manager.acquireWriteAccess(toFile: escapedLink, grantID: writeDirectory.id)
            assertTrue(false, "A symlink escaping a write-granted directory cannot be edited")
        } catch ResourceAccessError.writeAccessRequired(_) {
            assertTrue(true, "Resolved write targets must remain inside the granted directory")
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }
        let parentOnlyFile = albumFolder.appendingPathComponent("parent-only.mp3")
        FileManager.default.createFile(atPath: parentOnlyFile.path, contents: Data([7]))
        let parentOnlyLease = try! manager.acquireWriteAccess(toFile: parentOnlyFile)
        assertEqual(parentOnlyLease?.url, writeRoot.standardizedFileURL,
                    "A readWrite parent directory grant authorizes a nested file")
        assertTrue(parentOnlyLease?.authorizesWrite(to: parentOnlyFile) == true,
                   "A directory write lease validates a nested file target")
        assertTrue(parentOnlyLease?.authorizesWrite(to: outsideFile) == false,
                   "A directory write lease rejects paths outside its scope")
        parentOnlyLease?.close()
        panelWriteLease.close()
    }
}
