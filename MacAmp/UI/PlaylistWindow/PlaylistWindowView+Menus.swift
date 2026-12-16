import UniformTypeIdentifiers
import Cocoa
import Foundation

extension PlaylistWindowView {
    private func createMenuItem(title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }
    
    // MARK: - Skinned Menus
    /// Options ▸ Single-click playlist buttons (old-school): a click opens the menu and another click picks; off (2.95),
    /// the menu opens on press and a drag to an item with release picks it (a plain click still works)
    func applyMenuButtonMode() {
        let oldSchool = PersistenceManager.shared.state.playlistSingleClickButtons
        for button in [addButton, remButton, selButton, miscButton, listButton].compactMap({ $0 }) {
            button.dragAfterPress = oldSchool ? nil : { [weak self, weak button] event in
                guard let button else { return }
                self?.activePopupMenu?.track(event, from: button)
            }
        }
    }

    private func showSkinnedMenu(bar: SpriteSlice, items: [SkinnedMenuItem], above button: NSView) {
        if let current = activePopupMenu {
            let isSame = abs(current.frame.minX - (button.frame.minX - 3)) < 1
            current.close()
            activePopupMenu = nil
            if isSame {
                return
            }
        }
        
        let menu = SkinnedPopupMenuView(bar: bar, items: items)
        menu.onClose = { [weak self, weak menu] in
            if self?.activePopupMenu === menu {
                self?.activePopupMenu = nil
            }
        }
        
        let totalH = CGFloat(items.count * 18)
        let menuX = button.frame.minX - 3
        let menuY = button.frame.maxY - totalH
        
        menu.frame = NSRect(x: menuX, y: menuY, width: 25, height: totalH)
        addSubview(menu)
        activePopupMenu = menu
        menu.needsDisplay = true
    }
    
    func showAddMenu() {
        let items: [SkinnedMenuItem] = [
            SkinnedMenuItem(
                normal: SpriteCatalog.plAddUrl,
                selected: SpriteCatalog.plAddUrlSelected,
                action: { [weak self] in self?.promptAddURL() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plAddDir,
                selected: SpriteCatalog.plAddDirSelected,
                action: { [weak self] in self?.handleAddDirectory() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plAddFile,
                selected: SpriteCatalog.plAddFileSelected,
                action: { [weak self] in self?.handleAddFile() }
            )
        ]
        showSkinnedMenu(bar: SpriteCatalog.plAddMenuBar, items: items, above: addButton)
    }
    
    func showRemMenu() {
        let items: [SkinnedMenuItem] = [
            SkinnedMenuItem(
                normal: SpriteCatalog.plRemoveMisc,
                selected: SpriteCatalog.plRemoveMiscSelected,
                action: { [weak self] in
                    guard let self = self else { return }
                    self.showRemoveMiscSubmenu(at: self.remButton)
                }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plRemoveAll,
                selected: SpriteCatalog.plRemoveAllSelected,
                action: { [weak self] in self?.handleClearAll() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plCrop,
                selected: SpriteCatalog.plCropSelected,
                action: { [weak self] in self?.handleCrop() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plRemoveSel,
                selected: SpriteCatalog.plRemoveSelSelected,
                action: { [weak self] in self?.handleRemoveSelected() }
            )
        ]
        showSkinnedMenu(bar: SpriteCatalog.plRemoveMenuBar, items: items, above: remButton)
    }
    
    func showSelMenu() {
        let items: [SkinnedMenuItem] = [
            SkinnedMenuItem(
                normal: SpriteCatalog.plInvertSelection,
                selected: SpriteCatalog.plInvertSelectionSelected,
                action: { [weak self] in self?.handleInvertSelection() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plSelectZero,
                selected: SpriteCatalog.plSelectZeroSelected,
                action: { [weak self] in self?.handleSelectNone() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plSelectAll,
                selected: SpriteCatalog.plSelectAllSelected,
                action: { [weak self] in self?.handleSelectAll() }
            )
        ]
        showSkinnedMenu(bar: SpriteCatalog.plSelectMenuBar, items: items, above: selButton)
    }
    
    func showMiscMenu() {
        let items: [SkinnedMenuItem] = [
            SkinnedMenuItem(
                normal: SpriteCatalog.plSortList,
                selected: SpriteCatalog.plSortListSelected,
                action: { [weak self] in
                    guard let self = self else { return }
                    self.showSortSubmenu(at: self.miscButton)
                }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plFileInfo,
                selected: SpriteCatalog.plFileInfoSelected,
                action: { [weak self] in self?.handleFileInfo() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plMiscOptions,
                selected: SpriteCatalog.plMiscOptionsSelected,
                action: { [weak self] in
                    guard let self = self else { return }
                    self.showMiscOptionsSubmenu(at: self.miscButton)
                }
            )
        ]
        showSkinnedMenu(bar: SpriteCatalog.plMiscMenuBar, items: items, above: miscButton)
    }
    
    func showListMenu() {
        let items: [SkinnedMenuItem] = [
            SkinnedMenuItem(
                normal: SpriteCatalog.plNewList,
                selected: SpriteCatalog.plNewListSelected,
                action: { [weak self] in self?.handleClearAll() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plSaveList,
                selected: SpriteCatalog.plSaveListSelected,
                action: { [weak self] in self?.handleSaveList() }
            ),
            SkinnedMenuItem(
                normal: SpriteCatalog.plLoadList,
                selected: SpriteCatalog.plLoadListSelected,
                action: { [weak self] in self?.handleLoadList() }
            )
        ]
        showSkinnedMenu(bar: SpriteCatalog.plListMenuBar, items: items, above: listButton)
    }
    
    private func showRemoveMiscSubmenu(at button: NSView) {
        let menu = NSMenu(title: "Remove Misc")
        menu.autoenablesItems = false
        menu.addItem(createMenuItem(title: "Remove Dead Files", action: #selector(handleRemoveDeadFiles)))
        menu.addItem(createMenuItem(title: "Remove Duplicates", action: #selector(handleRemoveDuplicates)))
        let trash = createMenuItem(title: "Physically remove selected file(s)…", action: #selector(handleTrashSelectedFiles))
        trash.isEnabled = !selectedFilesForTrash.isEmpty
        menu.addItem(trash)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
    }
    
    private func showSortSubmenu(at button: NSView) {
        let menu = NSMenu(title: "Sort")
        menu.autoenablesItems = false
        menu.addItem(createMenuItem(title: "Sort list by title", action: #selector(handleSortTitle)))
        menu.addItem(createMenuItem(title: "Sort list by filename", action: #selector(handleSortFilename)))
        menu.addItem(createMenuItem(title: "Sort list by path and filename", action: #selector(handleSortPath)))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(createMenuItem(title: "Reverse list", action: #selector(handleReverse)))
        menu.addItem(createMenuItem(title: "Randomize list", action: #selector(handleRandomize)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
    }
    
    private func showMiscOptionsSubmenu(at button: NSView) {
        let menu = NSMenu(title: "Misc Options")
        menu.autoenablesItems = false
        menu.addItem(createMenuItem(title: "Generate HTML playlist", action: #selector(handleGenerateHTML)))
        menu.addItem(createMenuItem(title: "Read extended info on selection", action: #selector(handleReadExtendedInfo)))
        menu.addItem(NSMenuItem.separator())
        let jumpItem = createMenuItem(title: "Jump to file...", action: #selector(handleJumpToFile), keyEquivalent: "j")
        jumpItem.keyEquivalentModifierMask = []
        menu.addItem(jumpItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(createMenuItem(title: "Scroll to current track", action: #selector(handleScrollToCurrentTrack)))
        menu.addItem(createMenuItem(title: "Clear selection", action: #selector(handleSelectNone)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
    }
    
    public func promptAddURL() {
        let persistence = PersistenceManager.shared
        if let entered = Win32Dialog.promptLocation(history: persistence.state.recentLocations) {
            var urlString = entered.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !urlString.isEmpty && urlString != "http://" && urlString != "https://" else { return }
            // A bare host gets http://; any other scheme stays, as 2.95 passed it on to input plug-ins (upnp://, subsonic://...)
            if !urlString.contains("://") {
                urlString = "http://" + urlString
            }
            if let url = URL(string: urlString) {
                persistence.state.recentLocations = Array(([urlString] + persistence.state.recentLocations.filter { $0 != urlString })
                    .prefix(AppConstants.Playlist.recentLocationsLimit))
                persistence.scheduleSave()
                let wasEmpty = playlist.tracks.isEmpty
                let ext = url.pathExtension.lowercased()
                Task { @MainActor [weak self] in
                    let isPlaylist = ext == "m3u" || ext == "pls" || ext == "m3u8"
                    let tracks = isPlaylist ? await PlaylistIO.loadPlaylist(from: url) : []
                    guard let self else { return }
                    self.playlist.add(tracks: tracks.isEmpty ? [TrackItem.entry(url: url)] : tracks)
                    self.needsDisplay = true
                    if wasEmpty, let first = self.playlist.tracks.first {
                        PlayerCoordinator.shared.loadAndPlay(track: first)
                    }
                }
            }
        }
    }
    
    private func handleFileInfo() {
        let selectedIndex: Int? = {
            if let sel = playlist.selectedIndices.first, sel < playlist.tracks.count {
                return sel
            }
            return playlist.currentIndex
        }()
        
        guard let idx = selectedIndex, idx < playlist.tracks.count else {
            PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage("No track selected")
            return
        }
        
        PlayerCoordinator.shared.showTrackInfoWindow(trackIndex: idx)
    }
    
    @objc private func contextPlaySelected() {
        if let sel = playlist.selectedIndices.first, sel < playlist.tracks.count {
            playlist.currentIndex = sel
            onPlayTrack?(playlist.tracks[sel])
            needsDisplay = true
        }
    }
    
    @objc private func contextViewFileInfo() {
        handleFileInfo()
    }
    
    @objc private func contextRemoveSelected() {
        playlist.removeSelected()
        needsDisplay = true
    }
    
    @objc private func contextCropSelected() {
        playlist.crop()
        needsDisplay = true
    }
    
    /// Winamp "Playlist entry" (⌃E): edit the file name or URL of the selected item.
    @objc func contextEditPlaylistEntry() {
        guard let index = playlist.selectedIndices.min(), playlist.tracks.indices.contains(index) else { return }
        let old = playlist.tracks[index]
        let location = old.url.isFileURL ? old.url.path : old.url.absoluteString
        guard let entered = Win32Dialog.promptPlaylistEntry(old: location)?.trimmingCharacters(in: .whitespaces),
              !entered.isEmpty, entered != location else { return }
        let url = PlaylistIO.resolveEntry(entered, baseURL: FileManager.default.homeDirectoryForCurrentUser)
        Task { @MainActor in
            let item = await TrackItem.create(from: url)
            // Same id: selection and the current track stay on this entry
            guard let current = playlist.tracks.firstIndex(where: { $0.id == old.id }) else { return }
            playlist.setTrack(at: current, TrackItem(id: old.id, url: item.url, title: item.title, artist: item.artist, duration: item.duration))
            needsDisplay = true
        }
    }
    
    @objc func handleRemoveDeadFiles() {
        let removed = playlist.removeDeadFiles()
        PlayerCoordinator.shared.mainView.marquee.showTemporaryMessage("Removed \(removed) dead file(s)")
        needsDisplay = true
    }
    
    @objc private func handleRemoveDuplicates() {
        let removed = playlist.removeDuplicates()
        PlayerCoordinator.shared.mainView.marquee.showTemporaryMessage("Removed \(removed) duplicate(s)")
        needsDisplay = true
    }

    private var selectedFilesForTrash: Set<URL> {
        Set(playlist.selectedIndices.filter { playlist.tracks.indices.contains($0) }
            .map { playlist.tracks[$0].url }.filter(PlaylistModel.canTrashFile)
            .map { URL(fileURLWithPath: $0.path) })
    }

    @objc private func handleTrashSelectedFiles() {
        let files = selectedFilesForTrash
        guard let first = files.first else { return }
        let title = "Move to Trash"
        let subject = files.count == 1 ? "“\(first.lastPathComponent)”" : "\(files.count) selected files"
        guard Win32Dialog.confirm(title: title, message: "Move \(subject) to the Trash?",
                                  confirmTitle: title) else { return }

        var trashed = Set<URL>()
        var errors: [String] = []
        for url in files {
            let file = URL(fileURLWithPath: url.path)
            do {
                guard PlaylistModel.canTrashFile(file) else { throw CocoaError(.fileReadUnknown) }
                try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                trashed.insert(url)
            } catch {
                let message = "\(url.lastPathComponent): \(error.localizedDescription)"
                print("PlaylistWindowView: Move to Trash failed: \(message)")
                errors.append(message)
            }
        }

        let coordinator = PlayerCoordinator.shared
        if coordinator.audioEngine.status != .stopped,
           let url = coordinator.audioEngine.currentMetadata?.url, url.isFileURL, trashed.contains(URL(fileURLWithPath: url.path)) {
            coordinator.handleStop()
        }
        let selectedIDs = Set(playlist.selectedIndices.filter { playlist.tracks.indices.contains($0) }
            .map { playlist.tracks[$0].id })
        let removed = playlist.tracks.indices.filter { index in
            let url = playlist.tracks[index].url
            return url.isFileURL && trashed.contains(URL(fileURLWithPath: url.path))
        }
        for index in removed.reversed() { playlist.remove(at: index) }
        playlist.selectedIndices = Set(playlist.tracks.indices.filter { selectedIDs.contains(playlist.tracks[$0].id) })
        clampScrollOffset()
        needsDisplay = true
        if let error = errors.first {
            Win32Dialog.inform(title: title, message: "Could not move \(errors.count) file(s) to the Trash.\n\n\(error)")
        }
    }
    
    @objc private func handleScrollToCurrentTrack() {
        PlayerCoordinator.shared.showCurrentTrackInPlaylist()
    }
    
    // MARK: - Menu Actions
    @objc private func handleJumpToFile() {
        PlayerCoordinator.shared.showJumpToFileWindow()
    }
    
    @objc private func handleAddFile() {
        onAddFiles?()
    }
    
    @objc private func handleAddDirectory() {
        let coordinator = PlayerCoordinator.shared
        if let folders = coordinator.chooseDirectories() {
            Task { @MainActor in
                playlist.add(tracks: await coordinator.collectTracks(fromPaths: folders.map(\.path),
                                                                     recursive: coordinator.persistence.state.recurseSubdirectories))
                needsDisplay = true
            }
        }
    }
    
    @objc private func contextBookmarkSelected() {
        BookmarkStore.shared.add(playlist.selectedIndices.sorted().compactMap { playlist.tracks.indices.contains($0) ? playlist.tracks[$0] : nil })
    }
    
    @objc private func handleRemoveSelected() {
        playlist.removeSelected()
        needsDisplay = true
    }
    
    @objc private func handleCrop() {
        playlist.crop()
        needsDisplay = true
    }
    
    @objc func handleClearAll() {
        playlist.clear()
        needsDisplay = true
    }
    
    @objc private func handleSelectAll() {
        playlist.selectAll()
        needsDisplay = true
    }
    
    @objc private func handleSelectNone() {
        playlist.selectNone()
        needsDisplay = true
    }
    
    @objc func handleInvertSelection() {
        playlist.invertSelection()
        needsDisplay = true
    }
    
    @objc func handleSortTitle() {
        playlist.sortByTitle()
        needsDisplay = true
    }
    
    @objc func handleSortFilename() {
        playlist.sortByFilename()
        needsDisplay = true
    }
    
    @objc func handleSortPath() {
        playlist.sortByPath()
        needsDisplay = true
    }
    
    /// Writes an HTML page with the playlist and opens it in the default browser, like Winamp did.
    @objc private func handleGenerateHTML() {
        let html = PlaylistIO.generateHTML(tracks: playlist.tracks)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacAmp Playlist.html")
        do {
            try html.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
        } catch {
            PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage("Cannot write HTML playlist")
        }
    }
    
    @objc private func handleReadExtendedInfo() {
        let indices = playlist.selectedIndices.isEmpty ? Array(playlist.tracks.indices) : playlist.selectedIndices.sorted()
        PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage("Reading info for \(indices.count) track(s)...")
        playlist.refreshMetadata(at: indices) { [weak self] in
            self?.needsDisplay = true
        }
    }
    
    @objc func handleReverse() {
        playlist.reverse()
        needsDisplay = true
    }
    
    @objc func handleRandomize() {
        playlist.randomize()
        needsDisplay = true
    }
    
    @objc func handleSaveList() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "m3u")!, .init(filenameExtension: "pls")!]
        panel.allowsOtherFileTypes = true
        panel.nameFieldStringValue = "playlist.m3u"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let manager = try PlayerCoordinator.shared.resourceAccessManager()
                let lease = try manager.adoptOpenPanelURL(url, accessMode: .readWrite)
                defer { lease.close() }
                try PlaylistIO.save(tracks: playlist.tracks, to: lease.url,
                                    relativePaths: PersistenceManager.shared.state.savePlaylistRelativePaths)
            } catch {
                PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage(
                    "Cannot save playlist: \(error.localizedDescription)")
            }
        }
    }
    
    @objc func handleLoadList() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AppConstants.Audio.playlistExtensions.compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url {
            Task { @MainActor in
                let loaded = await PlayerCoordinator.shared.collectTracks(fromPaths: [url.path])
                playlist.clear()
                playlist.add(tracks: loaded)
                needsDisplay = true
            }
        }
    }

    // MARK: - Track List Context Menu
    public override func menu(for event: NSEvent) -> NSMenu? {
        let local = convert(event.locationInWindow, from: nil)
        let topH = AppConstants.Playlist.Layout.topBarHeight
        let botH = AppConstants.Playlist.Layout.bottomBarHeight
        let listRect = NSRect(
            x: AppConstants.Playlist.Layout.leftBorderWidth,
            y: topH,
            width: bounds.width - (AppConstants.Playlist.Layout.leftBorderWidth + AppConstants.Playlist.Layout.rightBorderWidth),
            height: bounds.height - topH - botH
        )
        guard listRect.contains(local) else {
            return PlayerCoordinator.shared.buildWinampMenu()
        }
        
        let rowH = AppConstants.Playlist.trackRowHeight
        let clickedRow = Int((local.y - topH) / rowH)
        let trackIndex = scrollOffset + clickedRow
        if trackIndex < playlist.tracks.count {
            if !playlist.selectedIndices.contains(trackIndex) {
                playlist.selectedIndices = [trackIndex]
                needsDisplay = true
            }
            
            // Winamp 2.95 playlist item menu (docs/UI-screens/playlist item menu.png)
            let menu = NSMenu(title: "Track Context Menu")
            func add(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = []) {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
                item.keyEquivalentModifierMask = mods
                item.target = self
                menu.addItem(item)
            }
            add("Play item(s)", #selector(contextPlaySelected), "\r")
            menu.addItem(.separator())
            add("Remove item(s)", #selector(contextRemoveSelected), "\u{8}")
            add("Crop files", #selector(contextCropSelected), "\u{8}", [.control])
            menu.addItem(.separator())
            add("File info", #selector(contextViewFileInfo), "3", [.option])
            add("Playlist entry", #selector(contextEditPlaylistEntry), "e", [.control])
            add("Bookmark item(s)", #selector(contextBookmarkSelected), "i", [.option])
            return menu
        }
        return PlayerCoordinator.shared.buildWinampMenu()
    }
}
