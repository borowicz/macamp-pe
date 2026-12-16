import Cocoa

extension PlayerCoordinator {
    // MARK: - Bookmarks (Winamp 2.6+)

    /// Winamp's Bookmarks submenu: add / edit, then the bookmarks themselves.
    public func buildBookmarksMenu() -> NSMenu {
        let menu = NSMenu(title: "Bookmarks")
        fillBookmarksMenu(menu)
        return menu
    }

    func fillBookmarksMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let add = NSMenuItem(title: "Add current as bookmark", action: #selector(handleAddBookmark), keyEquivalent: "i")
        add.keyEquivalentModifierMask = [.option]
        add.target = self
        add.isEnabled = playlist.currentTrack != nil
        menu.addItem(add)
        let edit = NSMenuItem(title: "Edit bookmarks...", action: #selector(handleEditBookmarks), keyEquivalent: "i")
        edit.keyEquivalentModifierMask = [.control, .option]
        edit.target = self
        menu.addItem(edit)
        menu.addItem(NSMenuItem.separator())

        let bookmarks = BookmarkStore.shared.items
        if bookmarks.isEmpty {
            let empty = NSMenuItem(title: "(no bookmarks)", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for bookmark in bookmarks {
            let item = NSMenuItem(title: bookmark.title, action: #selector(handleBookmarkSelected(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = bookmark.id
            item.toolTip = bookmark.url.isFileURL ? bookmark.url.path : bookmark.url.absoluteString
            menu.addItem(item)
        }
    }

    @objc func handleAddBookmark() {
        guard let track = playlist.currentTrack else { return }
        BookmarkStore.shared.add([track], using: try? resourceAccessManager())
        mainView.marquee.showTemporaryMessage("Bookmarked: \(track.displayName)")
    }

    @objc func handleEditBookmarks() {
        PreferencesWindow.show(treeItem: .bookmarks)
    }

    @objc func handleBookmarkSelected(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let bookmark = BookmarkStore.shared.items.first(where: { $0.id == id }) else { return }
        openBookmarks([bookmark], enqueue: false)
    }

    /// Acquires a bookmark's existing grant or asks the user to select the local file again.
    /// The selected file is persisted as a read-only grant; no path-only access is inferred.
    private func acquireBookmarkReadLease(for bookmark: Bookmark,
                                          using manager: ResourceAccessManager) throws
        -> (bookmark: Bookmark, lease: ScopedAccessLease) {
        guard bookmark.url.isFileURL else {
            throw ResourceAccessError.fileURLRequired
        }

        if let grantID = manager.grantID(authorizingReadAccessTo: bookmark.url) {
            do {
                let lease = try manager.acquire(grantID)
                guard Self.isWithinExplicitDirectoryGrant(bookmark.url, authorizedDirectories: [lease.url]) else {
                    lease.close()
                    throw ResourceAccessError.accessDenied(bookmark.url.lastPathComponent)
                }
                if bookmark.grantID != grantID {
                    var updated = bookmark
                    updated.grantID = grantID
                    BookmarkStore.shared.update(updated)
                    return (updated, lease)
                }
                return (bookmark, lease)
            } catch {
                // A missing/revoked bookmark is repaired only after explicit user selection below.
            }
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = bookmark.url.deletingLastPathComponent()
        panel.nameFieldStringValue = bookmark.url.lastPathComponent
        panel.prompt = "Restore Access"
        panel.message = "Select the local file for “\(bookmark.title)” to restore its saved access."
        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            throw CancellationError()
        }

        let panelLease = try manager.adoptOpenPanelURL(selectedURL)
        defer { panelLease.close() }

        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: selectedURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw ResourceAccessError.accessDenied(selectedURL.lastPathComponent)
        }

        let grant = try manager.remember(selectedURL, kind: .file, accessMode: .readOnly)
        let lease = try manager.acquire(grant.id)
        guard Self.isWithinExplicitDirectoryGrant(selectedURL, authorizedDirectories: [lease.url]) else {
            lease.close()
            throw ResourceAccessError.accessDenied(selectedURL.lastPathComponent)
        }
        var updated = bookmark
        updated.url = selectedURL
        updated.grantID = grant.id
        BookmarkStore.shared.update(updated)
        return (updated, lease)
    }

    /// Explicit reauthorization action for selected local bookmarks in Preferences ▸ Bookmarks.
    public func restoreBookmarkAccess(_ bookmarks: [Bookmark]) {
        Task { @MainActor in
            let local = bookmarks.filter(\.url.isFileURL)
            guard !local.isEmpty else {
                mainView.marquee.showTemporaryMessage("Selected bookmarks do not need file access.")
                return
            }
            do {
                let manager = try resourceAccessManager()
                var restored = 0
                for bookmark in local {
                    do {
                        let access = try acquireBookmarkReadLease(for: bookmark, using: manager)
                        access.lease.close()
                        restored += 1
                    } catch is CancellationError {
                        break
                    } catch {
                        mainView.marquee.showTemporaryMessage("Couldn't restore \(bookmark.title): \(error.localizedDescription)")
                    }
                }
                if restored > 0 {
                    mainView.marquee.showTemporaryMessage("File access restored for \(restored) bookmark(s).")
                }
            } catch {
                mainView.marquee.showTemporaryMessage("Library access unavailable: \(error.localizedDescription)")
            }
        }
    }

    /// Bookmarks ▸ Open plays them (like opening files from Finder); Enqueue adds them to the playlist.
    public func openBookmarks(_ bookmarks: [Bookmark], enqueue: Bool) {
        Task { @MainActor in
            let manager: ResourceAccessManager
            do {
                manager = try resourceAccessManager()
            } catch {
                mainView.marquee.showTemporaryMessage("File access unavailable: \(error.localizedDescription)")
                return
            }

            var tracks: [TrackItem] = []
            var sourceURLs: [URL] = []
            for bookmark in bookmarks {
                guard bookmark.url.isFileURL else {
                    tracks.append(TrackItem.entry(url: bookmark.url, title: bookmark.title))
                    sourceURLs.append(bookmark.url)
                    continue
                }

                do {
                    let access = try acquireBookmarkReadLease(for: bookmark, using: manager)
                    var loaded: [TrackItem] = []
                    await collectTracks(fromURLs: [access.bookmark.url]) { loaded += $0 }
                    access.lease.close()
                    tracks += loaded
                    sourceURLs.append(access.bookmark.url)
                } catch is CancellationError {
                    return
                } catch {
                    mainView.marquee.showTemporaryMessage("Couldn't open \(bookmark.title): \(error.localizedDescription)")
                }
            }

            guard !tracks.isEmpty else {
                mainView.marquee.showTemporaryMessage("No bookmark entries could be opened.")
                return
            }
            addOpenedTracks(tracks, fromURLs: sourceURLs, enqueue: enqueue)
        }
    }
}
