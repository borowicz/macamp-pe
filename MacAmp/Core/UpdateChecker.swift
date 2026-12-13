import AppKit
import UpdaterCore

/// Winamp's "Check for new versions at startup": asks GitHub for the latest release, at most once a day, and offers
/// to download it. With the update key in Info.plist (the AppUpdater package's UpdaterCore) MacAmp checks the signed
/// update.json and replaces itself once it quits;
/// without the key, or where it can't replace itself (run from the disk image or a translocated copy), the disk image
/// is downloaded and opened for the user.
public enum UpdateChecker {
    public struct Release: Equatable {
        public let version: String
        public let notes: String
        public let dmg: URL
    }

    /// The startup check runs at most this often
    static let checkInterval: TimeInterval = 24 * 60 * 60
    /// Release notes in the offer are cut to this many characters
    static let notesLimit = 600
    static let diskImageSuffix = ".dmg"
    /// The latest release has no update.json (published without it): offer its disk image instead
    static let missingFeedStatus = 404
    static let dialogTitle = "MacAmp update"
    /// A progress line stays this long if no newer one replaces it (a stalled download)
    static let progressHold: TimeInterval = 10
    static let laterTitle = "Later"
    #if DEBUG
    /// shortcut: a local update.json (http://127.0.0.1:…) for trying the update by hand; Debug builds only
    static let debugFeedVariable = "MACAMP_UPDATE_FEED"
    #endif

    /// "0.10" is newer than "0.9": compared number by number
    public static func isNewer(_ version: String, than current: String) -> Bool {
        let a = version.split(separator: ".").map { Int($0) ?? 0 }, b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The release from GitHub's reply; nil when it has no disk image of ours
    public static func parse(_ data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]],
              let link = assets.compactMap({ $0["browser_download_url"] as? String })
                .first(where: { $0.hasPrefix(AppConstants.App.releaseDownloadPrefix) && $0.hasSuffix(diskImageSuffix) }),
              let dmg = URL(string: link) else { return nil }
        let notes = (json["body"] as? String ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
                       notes: notes.count > notesLimit ? notes.prefix(notesLimit) + "…" : notes, dmg: dmg)
    }

    public static func isDue(last: Date?, now: Date = Date()) -> Bool {
        last.map { now.timeIntervalSince($0) >= checkInterval } ?? true
    }

    /// Downloads `url` to `target` (replacing it), reporting percent done on the main actor.
    static func download(_ url: URL, to target: URL, progress: @escaping @MainActor (Int) -> Void) async throws {
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let task = MacAmpNetwork.session.downloadTask(with: url) { file, response, error in
                // The temporary file is gone once this returns: move it here
                done.resume(with: Result {
                    guard let file else { throw error ?? URLError(.unknown) }
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
                    _ = try? FileManager.default.removeItem(at: target) // the same release downloaded before
                    try FileManager.default.moveItem(at: file, to: target)
                })
            }
            observation = task.progress.observe(\.fractionCompleted) { taskProgress, _ in
                let percent = Int(taskProgress.fractionCompleted * 100)
                Task { @MainActor in progress(percent) }
            }
            task.resume()
        }
    }

    /// The self-update source when MacAmp may replace itself: the key is in Info.plist and the app's folder takes the
    /// new copy. Nil: the disk image way.
    static func selfUpdate(bundle: Bundle = .main) -> UpdateConfiguration? {
        guard let configuration = UpdateConfiguration(bundle: bundle).map(withDebugFeed),
              UpdateInstaller.obstacle(for: configuration.appURL) == nil else { return nil }
        return configuration
    }

    private static func withDebugFeed(_ configuration: UpdateConfiguration) -> UpdateConfiguration {
        #if DEBUG
        if let feed = ProcessInfo.processInfo.environment[debugFeedVariable].flatMap(URL.init(string:)) {
            return UpdateConfiguration(feedURL: feed, publicKey: configuration.publicKey,
                                       bundleIdentifier: configuration.bundleIdentifier, name: configuration.name,
                                       version: configuration.version, build: configuration.build, appURL: configuration.appURL)
        }
        #endif
        return configuration
    }

    /// The last percentage shown, so the song title line changes only when it does
    @MainActor private static var shownPercent = -1
    /// Installs the update waiting for MacAmp to quit ("Later")
    @MainActor private static var quitObserver: NSObjectProtocol?

    @MainActor
    private static func showProgress(_ version: String, _ percent: Int?) {
        let marquee = PlayerCoordinator.shared.mainView?.marquee
        guard let percent else {
            shownPercent = -1
            marquee?.showTemporaryMessage("Downloading MacAmp \(version)...", duration: progressHold)
            return
        }
        guard percent != shownPercent else { return }
        shownPercent = percent
        marquee?.showTemporaryMessage("Downloading MacAmp \(version): \(percent)%", duration: progressHold)
    }

    private static func cut(_ notes: String) -> String {
        notes.count > notesLimit ? notes.prefix(notesLimit) + "…" : notes
    }

    /// `manual`: the Check now button, which always asks and always answers. At startup: only when the setting is on,
    /// the last check is a day old, and silently unless there is a new version.
    @MainActor
    public static func check(manual: Bool) async {
        let persistence = PersistenceManager.shared
        if !manual {
            guard persistence.state.checkForUpdates, !MacAmpNetwork.isOffline, isDue(last: persistence.state.lastUpdateCheck) else { return }
        }
        if let configuration = selfUpdate() {
            await checkSigned(configuration, manual: manual)
        } else {
            await checkDiskImage(manual: manual)
        }
    }

    static func fallsBackToDiskImage(_ error: Error) -> Bool {
        (error as? UpdateError) == .badResponse(missingFeedStatus)
    }

    /// update.json → Download → the checked copy waits next to the app → Restart now, or install when quitting.
    @MainActor
    private static func checkSigned(_ configuration: UpdateConfiguration, manual: Bool) async {
        let persistence = PersistenceManager.shared
        var reportsErrors = manual, downloading = false
        do {
            if MacAmpNetwork.isOffline { throw MacAmpNetwork.offlineError }
            let manifest: UpdateManifest
            do {
                manifest = try await UpdateFeed.latest(for: configuration, session: MacAmpNetwork.session)
            } catch where fallsBackToDiskImage(error) {
                return await checkDiskImage(manual: manual)
            }
            persistence.state.lastUpdateCheck = Date()
            persistence.scheduleSave()
            let current = AppConstants.App.version
            guard UpdatePolicy.isNewer(manifest, than: configuration) else {
                if manual { Win32Dialog.inform(title: dialogTitle, message: "MacAmp \(current) is the latest version.") }
                return
            }
            guard Win32Dialog.confirm(title: dialogTitle,
                                      message: "MacAmp \(manifest.version) is available (this is \(current)).\n\n\(cut(manifest.notes))",
                                      confirmTitle: "Download", cancelTitle: laterTitle) else { return }
            reportsErrors = true
            downloading = true
            showProgress(manifest.version, nil)
            let update = try await UpdatePreparer.prepare(manifest, for: configuration, session: MacAmpNetwork.session) { fraction in
                Task { @MainActor in showProgress(manifest.version, Int(fraction * 100)) }
            }
            downloading = false
            PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage("MacAmp \(manifest.version) downloaded")
            if Win32Dialog.confirm(title: dialogTitle, message: "MacAmp \(manifest.version) is ready to install.",
                                   confirmTitle: "Restart now", cancelTitle: laterTitle) {
                try UpdateInstaller.start(update, replacing: configuration.appURL, relaunch: true)
                NSApp.terminate(nil)
            } else {
                installWhenQuitting(update, replacing: configuration.appURL)
            }
        } catch {
            if downloading { PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage("Download failed") }
            if reportsErrors { Win32Dialog.inform(title: dialogTitle, message: "Could not get the new version: \(error.localizedDescription)") }
        }
    }

    /// "Later": the script swaps the copy in after MacAmp quits, without opening it again.
    @MainActor
    private static func installWhenQuitting(_ update: PreparedUpdate, replacing app: URL) {
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                              object: nil, queue: .main) { _ in
            do { try UpdateInstaller.start(update, replacing: app, relaunch: false) }
            catch { NSLog("MacAmp update not installed: \(error.localizedDescription)") }
        }
    }

    /// GitHub's latest release → Download → the disk image opens in Finder; the user drags MacAmp to Applications.
    @MainActor
    private static func checkDiskImage(manual: Bool) async {
        let persistence = PersistenceManager.shared
        var reportsErrors = manual, downloading = false
        do {
            if MacAmpNetwork.isOffline { throw MacAmpNetwork.offlineError }
            var request = URLRequest(url: AppConstants.App.latestRelease)
            request.timeoutInterval = 15
            let (data, response) = try await MacAmpNetwork.data(for: request, maximumBytes: 2 << 20)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            persistence.state.lastUpdateCheck = Date()
            persistence.scheduleSave()
            let current = AppConstants.App.version
            guard let release = parse(data), isNewer(release.version, than: current) else {
                if manual { Win32Dialog.inform(title: dialogTitle, message: "MacAmp \(current) is the latest version.") }
                return
            }
            guard Win32Dialog.confirm(title: dialogTitle,
                                      message: "MacAmp \(release.version) is available (this is \(current)).\n\n\(release.notes)",
                                      confirmTitle: "Download", cancelTitle: laterTitle) else { return }
            reportsErrors = true // the user asked for the download: say so if it fails
            let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let target = downloads.appendingPathComponent(release.dmg.lastPathComponent)
            // Progress in the main window's song title line, where Winamp showed a stream buffering
            downloading = true
            showProgress(release.version, nil)
            try await download(release.dmg, to: target) { showProgress(release.version, $0) }
            PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage("MacAmp \(release.version) downloaded")
            NSWorkspace.shared.open(target) // Finder shows the disk image: drag MacAmp to Applications
        } catch {
            if downloading { PlayerCoordinator.shared.mainView?.marquee.showTemporaryMessage("Download failed") }
            if reportsErrors { Win32Dialog.inform(title: dialogTitle, message: "Could not get the new version: \(error.localizedDescription)") }
        }
    }
}
