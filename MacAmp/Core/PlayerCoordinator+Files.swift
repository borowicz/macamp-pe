import Cocoa
import UniformTypeIdentifiers

extension PlayerCoordinator {
    // MARK: - Dialogs & File Opening
    public func openFileDialog() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = AppConstants.Audio.supportedExtensions.compactMap {
            UTType(filenameExtension: $0)
        }
        
        if panel.runModal() == .OK {
            handleDroppedFileURLs(panel.urls)
        }
    }
    
    public func openDirectoryDialog() {
        guard let folders = chooseDirectories() else { return }
        handleDroppedFileURLs(folders, recursive: persistence.state.recurseSubdirectories)
    }

    /// Winamp's "Open Directory": folders, with its "Recurse subdirectories" box (remembered) under the Mac panel
    func chooseDirectories() -> [URL]? {
        let panel = NSOpenPanel()
        panel.title = "Open Directory"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        let recurse = NSButton(checkboxWithTitle: "Recurse subdirectories", target: nil, action: nil)
        recurse.state = persistence.state.recurseSubdirectories ? .on : .off
        recurse.sizeToFit()
        let accessory = NSView(frame: recurse.frame.insetBy(dx: -12, dy: -8))
        recurse.setFrameOrigin(NSPoint(x: 12, y: 8))
        accessory.addSubview(recurse)
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK else { return nil }
        persistence.state.recurseSubdirectories = recurse.state == .on
        persistence.scheduleSave()
        return panel.urls
    }
    
    public func openURLDialog() {
        plView.promptAddURL()
    }
    
    public func openSkinChooser() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AppConstants.Audio.skinExtensions.compactMap {
            UTType(filenameExtension: $0)
        }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let lease = try resourceAccessManager().adoptOpenPanelURL(url)
                defer { lease.close() }
                if let installedURL = skinManager.installSkin(from: lease.url) {
                    persistence.state.activeSkinPath = installedURL.path
                    persistence.saveSession()
                }
            } catch {
                mainView?.marquee.showTemporaryMessage("Couldn't access skin: \(error.localizedDescription)")
            }
        }
    }
    
    /// Opens the MPEG Audio Info Box + ID3 Tag Editor (Alt+3) for the specified or selected track.
    public func showTrackInfoWindow(trackIndex: Int? = nil) {
        guard !playlist.tracks.isEmpty else {
            mainView?.marquee.showTemporaryMessage("No track in playlist")
            return
        }
        
        let targetIndex: Int = {
            if let idx = trackIndex, idx >= 0, idx < playlist.tracks.count {
                return idx
            }
            if let sel = playlist.selectedIndices.first, sel < playlist.tracks.count {
                return sel
            }
            if let cur = playlist.currentIndex, cur < playlist.tracks.count {
                return cur
            }
            return 0
        }()
        
        TrackInfoWindow.show(trackIndex: targetIndex)
    }
    
    /// Opens the Winamp Preferences (Ctrl+P / Cmd+,) dialog.
    public func showPreferencesWindow() {
        PreferencesWindow.show()
    }
    
    /// Opens the Jump to File (J / F3) dialog.
    public func showJumpToFileWindow() {
        JumpToFileWindow.show()
    }
    
    /// Opens the Jump to Time (Ctrl+J) dialog.
    public func showJumpToTimeWindow() {
        JumpToTimeWindow.show()
    }
    
    // MARK: - Drag & Drop Handling
    /// Files dropped on the main or equalizer window: appended to the playlist; if nothing is playing,
    /// the first dropped track starts.
    public func handleDroppedFiles(_ paths: [String], recursive: Bool = true) {
        Task { @MainActor in
            do {
                let manager = try resourceAccessManager()
                var leases: [String: ScopedAccessLease] = [:]
                var authorizedURLs: [URL] = []
                var deniedCount = 0

                for path in paths {
                    let url = URL(fileURLWithPath: path).standardizedFileURL
                    do {
                        guard let lease = try manager.acquireReadAccess(for: url),
                              Self.isWithinExplicitDirectoryGrant(url, authorizedDirectories: [lease.url]) else {
                            deniedCount += 1
                            continue
                        }
                        let key = lease.url.standardizedFileURL.path
                        if leases[key] == nil {
                            leases[key] = lease
                        } else {
                            lease.close()
                        }
                        authorizedURLs.append(url)
                    } catch {
                        deniedCount += 1
                    }
                }
                defer { leases.values.forEach { $0.close() } }

                if deniedCount > 0 {
                    mainView?.marquee.showTemporaryMessage(
                        "Dropped path(s) without saved access were skipped. Use Open File or Open Directory to grant access.",
                        duration: AppConstants.Marquee.noticeDuration)
                }
                guard !authorizedURLs.isEmpty else { return }

                var first = true
                await collectTracks(fromURLs: authorizedURLs, recursive: recursive) { batch in
                    guard !batch.isEmpty else { return }
                    let wasStopped = (audioEngine.status == .stopped)
                    playlist.add(tracks: batch)
                    plView.needsDisplay = true
                    if first && wasStopped {
                        loadAndPlay(track: batch[0])
                    }
                    first = false
                }
            } catch {
                mainView?.marquee.showTemporaryMessage(
                    "Couldn't access dropped paths: \(error.localizedDescription)",
                    duration: AppConstants.Marquee.noticeDuration)
            }
        }
    }

    /// Persists access for an explicitly selected file or directory while its panel scope is active.
    func rememberSelectedResources(_ urls: [URL], using manager: ResourceAccessManager) throws {
        for url in urls where url.isFileURL {
            var isDirectory = ObjCBool(false)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw ResourceAccessError.accessDenied(url.lastPathComponent)
            }
            _ = try manager.remember(url, kind: isDirectory.boolValue ? .directory : .file,
                                     accessMode: .readOnly)
        }
    }

    /// File URLs returned by NSOpenPanel; keep the panel's temporary grants alive through scanning and import.
    public func handleDroppedFileURLs(_ urls: [URL], recursive: Bool = true) {
        Task { @MainActor in
            do {
                let manager = try resourceAccessManager()
                let leases = try urls.map { try manager.adoptOpenPanelURL($0) }
                defer { leases.forEach { $0.close() } }
                try rememberSelectedResources(urls, using: manager)

                var first = true
                await collectTracks(fromURLs: urls, recursive: recursive) { batch in
                    let wasStopped = (audioEngine.status == .stopped)
                    playlist.add(tracks: batch)
                    plView.needsDisplay = true
                    if first && wasStopped { loadAndPlay(track: batch[0]) }
                    first = false
                }
            } catch {
                mainView?.marquee.showTemporaryMessage("Couldn't access selected files: \(error.localizedDescription)")
            }
        }
    }

    func enqueueFromPlugin(_ url: URL) {
        Task { @MainActor in
            let track = await TrackItem.create(from: url)
            playlist.add(tracks: [track])
            plView.needsDisplay = true
        }
    }
    
    /// Files dropped into the playlist editor: inserted where they were dropped (Winamp behavior).
    /// Playback starts only if the playlist was empty and nothing was playing.
    public func handleFilesDroppedInPlaylist(_ urls: [URL], at index: Int) {
        Task { @MainActor in
            do {
                let manager = try resourceAccessManager()
                let leases = try urls.map { try manager.adoptExternalURL($0) }
                defer { leases.forEach { $0.close() } }
                try rememberSelectedResources(urls, using: manager)
                var start: Int?
                var end = index // each batch goes in right after the one before it
                await collectTracks(fromURLs: urls) { batch in
                    let wasEmpty = playlist.tracks.isEmpty
                    end = min(end, playlist.tracks.count)
                    let first = start == nil
                    // Everything dropped stays selected while it arrives, until the user selects something else
                    let selection = playlist.selectedIndices
                    let keepsDropSelected = first || selection == Set(start!..<end)
                    playlist.insert(tracks: batch, at: end)
                    start = start ?? end
                    playlist.selectedIndices = keepsDropSelected ? Set(start!..<(end + batch.count))
                        : Set(selection.map { $0 >= end ? $0 + batch.count : $0 })
                    end += batch.count
                    plView.needsDisplay = true
                    if first && wasEmpty && audioEngine.status == .stopped {
                        loadAndPlay(track: batch[0])
                    }
                }
            } catch {
                mainView?.marquee.showTemporaryMessage("Couldn't access dropped files: \(error.localizedDescription)")
            }
        }
    }

    /// File URLs on a drag pasteboard (files, folders, playlists, skins).
    public static func droppedFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    
    /// Turns dropped / opened paths into playlist entries: audio files, folders (recursively), M3U/PLS.
    /// Skins (.wsz/.zip or an unpacked skin folder) are installed and applied instead.
    /// Files are read off the main thread, so a big folder doesn't freeze the windows.
    func collectTracks(fromPaths allPaths: [String], recursive: Bool = true) async -> [TrackItem] {
        var tracks: [TrackItem] = []
        await collectTracks(fromPaths: allPaths, recursive: recursive) { tracks += $0 }
        return tracks
    }

    /// The same, handing the tracks over as they are found: a folder arrives one directory at a time, as in Winamp,
    /// instead of after its whole tree is read (minutes on a network share).
    func collectTracks(fromPaths allPaths: [String], recursive: Bool = true, each: ([TrackItem]) -> Void) async {
        await collectTracks(fromURLs: allPaths.map { URL(fileURLWithPath: $0) }, recursive: recursive, each: each)
    }

    func collectTracks(fromURLs allURLs: [URL], recursive: Bool = true, each: ([TrackItem]) -> Void) async {
        // Plug-ins (.macampplugin) are installed, after the user says yes
        let plugins = allURLs.filter { $0.pathExtension.lowercased() == "macampplugin" }
        plugins.forEach { confirmAndInstallPlugin($0.path) }
        var urls = allURLs.filter { $0.pathExtension.lowercased() != "macampplugin" }
        // Options ▸ Sort files on load: several files at once go in by name, not in the order Finder hands them over
        if persistence.state.sortFilesOnLoad {
            urls.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }

        // Folder grants are created only for directories explicitly selected by the user. CUE references
        // discovered inside those folders may use that selected scope, but may not escape it.
        let selectedDirectories = urls.compactMap { url -> URL? in
            guard url.isFileURL else { return nil }
            var isDirectory = ObjCBool(false)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return url
        }

        // Formats only a plug-in plays, without that plug-in: say so instead of nothing happening
        let supported = AppConstants.Audio.supportedExtensions
        if let missing = urls.map({ $0.pathExtension.lowercased() })
            .first(where: { PluginManager.missingPlugin(for: $0) != nil && !supported.contains($0) }),
           let plugin = PluginManager.missingPlugin(for: missing) {
            mainView?.marquee.showTemporaryMessage("\(missing.uppercased()) files need the \(plugin) plug-in (Preferences ▸ Plug-ins ▸ Input)", duration: AppConstants.Marquee.noticeDuration)
        }

        var clears = playlist.clearCount
        var pendingScanURLs: [URL] = []

        func scanPendingURLs() async -> Bool {
            guard !pendingScanURLs.isEmpty else { return true }
            let segment = pendingScanURLs
            pendingScanURLs.removeAll()
            let (batches, continuation) = AsyncStream.makeStream(of: [TrackItem].self)
            let scan = Task.detached(priority: .userInitiated) {
                let skins = await PlayerCoordinator.scanURLs(segment, recursive: recursive,
                                                              authorizedDirectories: selectedDirectories) {
                    continuation.yield($0)
                }
                continuation.finish()
                return skins
            }
            var wasCleared = false
            for await batch in batches {
                guard playlist.clearCount == clears else {
                    scan.cancel()
                    wasCleared = true
                    break
                }
                if !batch.isEmpty { each(batch) }
                clears = playlist.clearCount
            }
            await scan.value.forEach(installAndApplySkin)
            return !wasCleared
        }

        for url in urls {
            guard playlist.clearCount == clears else { break }
            if url.isFileURL && AppConstants.Audio.playlistExtensions.contains(url.pathExtension.lowercased()) {
                guard await scanPendingURLs() else { return }
                do {
                    let result = try await loadAuthorizedPlaylistTracks(from: url, using: resourceAccessManager())
                    if !result.tracks.isEmpty {
                        each(result.tracks)
                        clears = playlist.clearCount
                    }
                    if result.skippedLocalCount > 0 {
                        mainView?.marquee.showTemporaryMessage(
                            "Playlist: skipped \(result.skippedLocalCount) local track(s) without explicit access.",
                            duration: AppConstants.Marquee.noticeDuration)
                    }
                } catch {
                    mainView?.marquee.showTemporaryMessage(
                        "Couldn't open playlist \(url.lastPathComponent): \(error.localizedDescription)",
                        duration: AppConstants.Marquee.noticeDuration)
                }
            } else {
                pendingScanURLs.append(url)
            }
        }
        _ = await scanPendingURLs()
    }

    /// Loads playlist metadata only after the user has separately authorized every local referenced file
    /// through a file or directory selection. Playlist paths by themselves never create resource grants.
    func loadAuthorizedPlaylistTracks(from playlistURL: URL, using manager: ResourceAccessManager) async throws
        -> (tracks: [TrackItem], skippedLocalCount: Int) {
        guard let sourceLease = try manager.acquireReadAccess(for: playlistURL) else {
            throw ResourceAccessError.accessDenied(playlistURL.lastPathComponent)
        }
        defer { sourceLease.close() }
        guard Self.isWithinExplicitDirectoryGrant(playlistURL, authorizedDirectories: [sourceLease.url]) else {
            throw ResourceAccessError.accessDenied(playlistURL.lastPathComponent)
        }

        // The lease URL is the granted root (often a parent directory), not necessarily the playlist file.
        var entries = await PlaylistIO.loadEntries(from: playlistURL, authorizedDirectories: [])
        let localEntries = entries.filter {
            $0.url.isFileURL && Self.isSupportedPlaylistEntry($0.url)
        }
        var scopeLeases: [String: ScopedAccessLease] = [:]
        var authorizedEntryIDs = Set<UUID>()

        // Acquire the most specific working scope. ResourceAccessManager falls back to a broader
        // explicit parent grant only when a narrower bookmark can no longer start its scope.
        func acquireScope(for entry: TrackItem) {
            do {
                let fileURL = entry.url.withoutPlaybackRange
                guard let lease = try manager.acquireReadAccess(for: fileURL) else { return }
                guard Self.isWithinExplicitDirectoryGrant(fileURL, authorizedDirectories: [lease.url]) else {
                    lease.close()
                    return
                }
                let key = lease.url.standardizedFileURL.path
                if scopeLeases[key] == nil {
                    scopeLeases[key] = lease
                } else {
                    lease.close()
                }
                authorizedEntryIDs.insert(entry.id)
            } catch {
                // A failed or revoked scope is handled by the explicit re-selection panel below.
            }
        }
        localEntries.forEach(acquireScope)

        let needingSelection = localEntries.filter { !authorizedEntryIDs.contains($0.id) }
        if !needingSelection.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            panel.directoryURL = playlistURL.deletingLastPathComponent()
            panel.prompt = "Grant Track Access"
            panel.message = "Playlist paths are untrusted. Select the local audio files or folders MacAmp may read; unselected local entries will be skipped."
            if panel.runModal() == .OK {
                let relevantSelections = panel.urls.filter { selected in
                    needingSelection.contains {
                        Self.selectedResourceCoversPlaylistEntry(selectedURL: selected,
                                                                  targetURL: $0.url.withoutPlaybackRange)
                    }
                }
                for selected in relevantSelections {
                    let selectedLease = try manager.adoptOpenPanelURL(selected)
                    do {
                        var isDirectory = ObjCBool(false)
                        guard FileManager.default.fileExists(atPath: selected.path, isDirectory: &isDirectory) else {
                            selectedLease.close()
                            continue
                        }
                        _ = try manager.remember(selected, kind: isDirectory.boolValue ? .directory : .file,
                                                 accessMode: .readOnly)
                        // Retain the NSOpenPanel-provided scope through CUE re-resolution and metadata
                        // reads; the persistent bookmark will be used on later launches.
                        let selectedKey = selectedLease.url.standardizedFileURL.path
                        if scopeLeases[selectedKey] == nil {
                            scopeLeases[selectedKey] = selectedLease
                        } else {
                            selectedLease.close()
                        }
                    } catch {
                        selectedLease.close()
                        throw error
                    }
                }
            }
        }
        // Re-attempt only entries that lacked a working grant. Newly selected resources are now persisted.
        needingSelection.forEach(acquireScope)

        // CUE may name a missing extension (for example .flac when the user has a .wav rip).
        // Re-resolve such alternatives only inside scopes that have already been granted.
        let authorizedDirectories = Array(scopeLeases.values.map(\.url))
        entries = await PlaylistIO.loadEntries(from: playlistURL, authorizedDirectories: authorizedDirectories)
        authorizedEntryIDs.removeAll()
        entries.filter {
            $0.url.isFileURL && Self.isSupportedPlaylistEntry($0.url)
        }.forEach(acquireScope)

        var authorizedEntries: [TrackItem] = []
        let unsupportedLocalCount = entries.filter {
            $0.url.isFileURL && !Self.isSupportedPlaylistEntry($0.url)
        }.count
        var skippedLocalCount = unsupportedLocalCount
        for entry in entries {
            guard entry.url.isFileURL else {
                authorizedEntries.append(entry) // HTTP(S) streams do not need a local grant
                continue
            }
            guard Self.isSupportedPlaylistEntry(entry.url) else { continue }
            let fileURL = entry.url.withoutPlaybackRange
            var isDirectory = ObjCBool(false)
            guard authorizedEntryIDs.contains(entry.id),
                  FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                skippedLocalCount += 1
                continue
            }
            authorizedEntries.append(entry)
        }
        defer { scopeLeases.values.forEach { $0.close() } }
        return (await TrackItem.resolveAll(authorizedEntries), skippedLocalCount)
    }

    /// Local playlist files must be media formats the app can process; remote stream URLs remain valid.
    nonisolated static func isSupportedPlaylistEntry(_ url: URL) -> Bool {
        guard url.isFileURL else { return true }
        return AppConstants.Audio.supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Whether a user-selected file/folder explicitly covers one playlist entry.
    /// A same-stem alternative audio extension is accepted for CUE converted-rip references.
    nonisolated static func selectedResourceCoversPlaylistEntry(selectedURL: URL, targetURL: URL) -> Bool {
        guard selectedURL.isFileURL, targetURL.isFileURL else { return false }
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: selectedURL.path, isDirectory: &isDirectory) else { return false }

        let selected = selectedURL.standardizedFileURL.resolvingSymlinksInPath()
        let target = targetURL.standardizedFileURL.resolvingSymlinksInPath()
        if isDirectory.boolValue {
            let prefix = selected.path.hasSuffix("/") ? selected.path : selected.path + "/"
            return target.path == selected.path || target.path.hasPrefix(prefix)
        }
        if target.path == selected.path { return true }

        let selectedExtension = selected.pathExtension.lowercased()
        let targetExtension = target.pathExtension.lowercased()
        guard AppConstants.Audio.supportedExtensions.contains(selectedExtension),
              AppConstants.Audio.supportedExtensions.contains(targetExtension) else { return false }
        return selected.deletingPathExtension().path == target.deletingPathExtension().path
    }

    /// Local paths inside a user-selected directory. Used for CUE FILE lines found during a recursive scan.
    nonisolated static func isWithinExplicitDirectoryGrant(_ fileURL: URL, authorizedDirectories: [URL]) -> Bool {
        guard fileURL.isFileURL else { return false }
        guard !authorizedDirectories.isEmpty else { return true } // Unsandboxed test/legacy scanner.
        let target = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        return authorizedDirectories.contains { directory in
            let root = directory.standardizedFileURL.resolvingSymlinksInPath().path
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return target == root || target.hasPrefix(prefix)
        }
    }

    /// Installing a plug-in runs its programs on this Mac, so it asks first (as Winamp's installers did)
    static let installPluginTitle = "Install plug-in"
    /// Plug-in programs aren't sandboxed or checked by Gatekeeper, and what their Info.plist says isn't enforced
    static let installPluginTrustNote = "Its programs run with the same access as MacAmp: install plug-ins only from sources you trust."
    static let installPluginTextLimit = 200

    /// Text from a package's manifest in the dialog: one line and clipped, so it can't stretch the dialog or forge lines in it
    static func manifestText(_ text: String) -> String {
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
        return line.count > installPluginTextLimit ? line.prefix(installPluginTextLimit) + "…" : line
    }

    func confirmAndInstallPlugin(_ path: String) {
        let url = URL(fileURLWithPath: path)
        // A preset pack only copies presets: nothing of it runs
        if let pack = PluginManager.skinPack(url) {
            guard Win32Dialog.confirm(title: Self.installPluginTitle,
                                      message: "Install \(Self.manifestText(pack.title))?\n\n\(pack.skins.count) skins go into the Skins folder and show up in the Skins menu. Skins of the same name are replaced.",
                                      confirmTitle: "Install", cancelTitle: "Cancel") else { return }
            let count = PluginManager.installSkins(pack.skins, into: skinManager.skinsDirectory)
            MainMenuManager.shared.updateStates()
            mainView?.marquee.showTemporaryMessage("Skins installed: \(count)", duration: AppConstants.Marquee.noticeDuration)
            return
        }
        if let pack = PluginManager.presetPack(url), pack.milkdrop {
            guard Win32Dialog.confirm(title: Self.installPluginTitle,
                                      message: "Install \(Self.manifestText(pack.title))?\n\nThe presets go into the MilkDrop preset folder and show up in the MilkDrop window's right-click menu.",
                                      confirmTitle: "Install", cancelTitle: "Cancel") else { return }
            mainView?.marquee.showTemporaryMessage("Installing MilkDrop presets...", duration: AppConstants.Marquee.noticeDuration)
            let folders = pack.folders, target = MilkdropView.presetsFolder
            Task { // thousands of files: off the main thread
                let count = await Task.detached { PluginManager.copyPresets(folders, extension: MilkdropView.fileExtension, into: target) }.value
                mainView?.marquee.showTemporaryMessage("MilkDrop presets installed: \(count)", duration: AppConstants.Marquee.noticeDuration)
            }
            return
        }
        if let pack = PluginManager.presetPack(url) {
            guard Win32Dialog.confirm(title: Self.installPluginTitle,
                                      message: "Install \(Self.manifestText(pack.title))?\n\nThe presets go into the AVS preset folder and show up in the AVS window's right-click menu.",
                                      confirmTitle: "Install", cancelTitle: "Cancel") else { return }
            let count = AVSPresets.importPresets(from: pack.folders)
            mainView?.marquee.showTemporaryMessage("AVS presets installed: \(count)", duration: AppConstants.Marquee.noticeDuration)
            return
        }
        guard let package = PluginManager.readPackage(url) else {
            _ = Win32Dialog.confirm(title: Self.installPluginTitle, message: "\(url.lastPathComponent) isn't a MacAmp plug-in.", confirmTitle: "OK", cancelTitle: "Cancel")
            return
        }
        let message: String
        switch package {
        case .converter(let plugin):
            let formats = Self.manifestText(plugin.extensions.sorted().map { $0.uppercased() }.joined(separator: ", "))
            let ripping = plugin.encoders.isEmpty ? ""
                : "\nFor CD ripping and Disk Writer: " + DiskWriterFormat.allCases.filter { plugin.encoders.contains($0.fileExtension) }.map(\.title).joined(separator: ", ") + "."
            message = "Install \(Self.manifestText(plugin.title))?\n\nIt adds: \(formats).\(ripping)\n\nMacAmp will run the plug-in's programs to convert these files for playback. \(Self.installPluginTrustNote)"
        case .general(let plugin):
            let network = plugin.usesNetwork
                ? " Its manifest declares internet access; this declaration is not enforced by macOS."
                : " Its manifest declares no internet access, but MacAmp cannot prevent it from using the network."
            let compat = plugin.incompatibilityReason.map { "\n\nNeeds a newer MacAmp: \(Self.manifestText($0))." } ?? ""
            let after = PluginManager.keepsEnabledOnUpdate(plugin) ? "The plug-in stays enabled and restarts." : "The plug-in is disabled after installation."
            let sound = plugin.kind == .dsp ? " It reads and changes the sound you play (Preferences ▸ Plug-ins ▸ DSP/Effect)." : ""
            let sourceAccess = plugin.api < 2
                ? " This legacy API 1 plug-in receives full local file paths and HTTP(S) source URLs in track and playlist events."
                : " API 2 sends current-track metadata only with track.metadata; local paths additionally require track.file / track.gain and HTTP(S) source URLs require track.stream-url."
            message = "Install \(Self.manifestText(plugin.title))?\n\nMacAmp will run the plug-in's program when you enable it.\(sound)\(network)\(sourceAccess) \(Self.installPluginTrustNote) \(after)\(compat)"
        }
        guard Win32Dialog.confirm(title: Self.installPluginTitle,
                                  message: message,
                                  confirmTitle: "Install", cancelTitle: "Cancel") else { return }
        do {
            let installed = try PluginManager.install(url)
            generalPlugins.installedPluginsChanged()
            if case .general(let plugin) = installed, generalPlugins.isEnabled(plugin) { generalPlugins.restart(plugin) }
            mainView?.marquee.showTemporaryMessage("Plug-in installed: \(package.title)", duration: AppConstants.Marquee.noticeDuration)
            MainMenuManager.shared.updateStates()
            if case .converter(let plugin) = package {
                // Its files already in the playlist (0:00, file names) get their length and tags now, not after a restart
                playlist.prefetchMetadata(for: playlist.tracks.filter { plugin.extensions.contains($0.url.pathExtension.lowercased()) }.map(\.id))
            }
        } catch {
            _ = Win32Dialog.confirm(title: Self.installPluginTitle, message: "Couldn't install it: \(error.localizedDescription)", confirmTitle: "OK", cancelTitle: "Cancel")
        }
    }

    nonisolated static func scanPaths(_ paths: [String]) async -> (tracks: [TrackItem], skins: [URL]) {
        var tracks: [TrackItem] = []
        let skins = await scanPaths(paths) { tracks += $0 }
        return (tracks, skins)
    }

    /// Hands the entries of `paths` to `found` in order, non-empty batches as they turn up; returns the skins among them.
    /// Files and playlists come with their tags read; a folder comes by file name (see scanFolder).
    nonisolated static func scanPaths(_ paths: [String], recursive: Bool = true, found: ([TrackItem]) -> Void) async -> [URL] {
        await scanURLs(paths.map { URL(fileURLWithPath: $0) }, recursive: recursive, found: found)
    }

    nonisolated static func scanURLs(_ urls: [URL], recursive: Bool = true,
                                     authorizedDirectories: [URL]? = nil,
                                     found: ([TrackItem]) -> Void) async -> [URL] {
        var skins: [URL] = []
        var loose: [TrackItem] = []
        func flush() async {
            guard !loose.isEmpty else { return }
            found(await TrackItem.resolveAll(loose))
            loose = []
        }
        let audioExtensions = AppConstants.Audio.supportedExtensions
        let skinExtensions = AppConstants.Audio.skinExtensions
        let playlistExtensions = AppConstants.Audio.playlistExtensions
        let fm = FileManager.default

        for url in urls {
            let path = url.path
            let ext = url.pathExtension.lowercased()

            if skinExtensions.contains(ext) {
                skins.append(url)
            } else if playlistExtensions.contains(ext) {
                if authorizedDirectories == nil {
                    // Legacy unsandboxed scanner entry point retained for tests and internal callers.
                    loose.append(contentsOf: await PlaylistIO.loadEntries(from: url, authorizedDirectories: nil))
                }
                // Production scans pass explicit roots; top-level playlists are handled by the
                // grant-aware loader on the main actor, never by this detached scanner.
                continue
            } else {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    // Unpacked skin folder?
                    if fm.fileExists(atPath: url.appendingPathComponent("MAIN.BMP").path) || fm.fileExists(atPath: url.appendingPathComponent("main.bmp").path) {
                        skins.append(url)
                        continue
                    }
                    await flush()
                    await scanFolder(url, recursive: recursive,
                                     authorizedDirectories: authorizedDirectories, found: found)
                } else if audioExtensions.contains(ext) {
                    loose += await PluginConversion.songs(of: url).map { TrackItem.entry(url: $0) }
                }
            }
        }
        await flush()
        return skins
    }

    /// A folder's audio files, recursively and in name order like Winamp's "Add directory", one directory per batch.
    /// They go in by file name: PlaylistModel.prefetchMetadata reads tags and lengths once they are in the list.
    private nonisolated static func scanFolder(_ folder: URL, recursive: Bool,
                                                authorizedDirectories: [URL]?,
                                                found: ([TrackItem]) -> Void) async {
        let audioExtensions = AppConstants.Audio.supportedExtensions
        let items = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        // The selected folder grant is authority for descendants only. CUE FILE lines outside its root
        // are untrusted references and are not passed to metadata readers or playback.
        let sheets = items.filter { $0.pathExtension.lowercased() == "cue" }
            .compactMap { cue -> (url: URL, entries: [TrackItem], references: Set<URL>)? in
                if let authorizedDirectories {
                    guard !authorizedDirectories.isEmpty,
                          isWithinExplicitDirectoryGrant(cue, authorizedDirectories: authorizedDirectories) else { return nil }
                }
                guard let data = try? Data(contentsOf: cue) else { return nil }
                let content = TextEncoding.decode(data)
                let entries = CueSheet.parse(content: content, baseURL: folder,
                                             authorizedDirectories: authorizedDirectories).filter { entry in
                    guard let authorizedDirectories else { return true }
                    return isWithinExplicitDirectoryGrant(entry.url.withoutPlaybackRange,
                                                          authorizedDirectories: authorizedDirectories)
                }
                let references = Set(CueSheet.referencedFiles(content: content, baseURL: folder,
                                                              authorizedDirectories: authorizedDirectories))
                return (cue, entries, references)
            }
        let covered = Set(sheets.flatMap { $0.references })
        var entries: [TrackItem] = []
        for item in items where !Task.isCancelled {
            // Do not follow symlinks during recursive scans; a link can escape the chosen scope or loop to an ancestor.
            if (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
            if let authorizedDirectories {
                guard !authorizedDirectories.isEmpty,
                      isWithinExplicitDirectoryGrant(item, authorizedDirectories: authorizedDirectories) else { continue }
            }
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                guard recursive else { continue }
                if !entries.isEmpty { found(entries) }
                entries = []
                await scanFolder(item, recursive: true, authorizedDirectories: authorizedDirectories, found: found)
            } else if let sheet = sheets.first(where: { $0.url == item }) {
                // CUE tracks are read now: prefetch would give them the album file's tags and length
                entries += await TrackItem.resolveAll(sheet.entries)
            } else if audioExtensions.contains(item.pathExtension.lowercased()), !covered.contains(item.standardizedFileURL) {
                entries += await PluginConversion.songs(of: item).map { TrackItem.entry(url: $0) }
            }
        }
        if !entries.isEmpty { found(entries) }
    }
    
    func installAndApplySkin(at url: URL) {
        if let installedURL = skinManager.installSkin(from: url) {
            persistence.state.activeSkinPath = installedURL.path
            persistence.saveSession()
        }
    }
    
    // MARK: - Opening from Finder (double-click, Open With, Services)
    
    
    /// Files opened from Finder. Winamp semantics: play them, or just add them when
    /// "Enqueue as default action" is on (or the Enqueue service was used).
    public func openFromFinder(_ urls: [URL], enqueue: Bool? = nil) {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else { return }
        let shouldEnqueue = enqueue ?? persistence.state.enqueueAsDefaultAction
        do {
            let manager = try resourceAccessManager()
            let leases = try fileURLs.map { try manager.adoptExternalURL($0) }
            var leasesTransferred = false
            defer { if !leasesTransferred { leases.forEach { $0.close() } } }
            try rememberSelectedResources(fileURLs, using: manager)
            // Keep the scope while the app finishes launching, rather than storing path-only URLs.
            guard isStarted else {
                pendingFinderOpens.append((fileURLs, shouldEnqueue, leases))
                leasesTransferred = true
                return
            }
            leasesTransferred = true
            processFinderOpens(fileURLs, enqueue: shouldEnqueue, leases: leases)
        } catch {
            mainView?.marquee.showTemporaryMessage("Couldn't access opened files: \(error.localizedDescription)")
        }
    }

    private func processFinderOpens(_ urls: [URL], enqueue shouldEnqueue: Bool, leases: [ScopedAccessLease]) {
        Task { @MainActor in
            defer { leases.forEach { $0.close() } }
            var first = true
            await collectTracks(fromURLs: urls) { batch in
                if first {
                    addOpenedTracks(batch, fromURLs: urls, enqueue: shouldEnqueue)
                } else {
                    playlist.add(tracks: batch)
                    plView.needsDisplay = true
                }
                first = false
            }
        }
    }

    func addOpenedTracks(_ tracks: [TrackItem], fromURLs urls: [URL], enqueue shouldEnqueue: Bool) {
        // Winamp: "Play" on a playlist file replaces the current list; "Enqueue" appends to it
        let opensPlaylistFile = urls.contains { AppConstants.Audio.playlistExtensions.contains($0.pathExtension.lowercased()) }
        if opensPlaylistFile && !shouldEnqueue {
            audioEngine.stop()
            playlist.clear()
        }
        playlist.add(tracks: tracks)
        plView.needsDisplay = true
        if !shouldEnqueue || audioEngine.status == .stopped && playlist.tracks.count == tracks.count {
            loadAndPlay(track: tracks[0])
            if let idx = playlist.tracks.firstIndex(where: { $0.id == tracks[0].id }) {
                plView.scrollToTrack(idx, centered: false)
            }
        }
        bringAllWindowsToFront()
    }
    
    func processPendingFinderOpens() {
        let pending = pendingFinderOpens
        pendingFinderOpens.removeAll()
        for item in pending {
            processFinderOpens(item.urls, enqueue: item.enqueue, leases: item.leases)
        }
    }
}
