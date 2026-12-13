import Foundation
import CryptoKit
import os

/// MacAmp plug-ins, Winamp's in_*.dll as separate programs: ~/Library/Application Support/MacAmp/Plug-ins/*.macampplugin.
/// MacAmp can't load unsigned code into itself, and a codec that crashes takes only its own process down.
/// Converter plug-ins turn a file MacAmp can't read into one it plays as usual. Other kinds and their contracts live in
/// Plugins+Kinds.swift; every package stays out of the MacAmp process.
enum PluginManager {
    struct Converter {
        let bundle: URL
        let title: String
        let audioExtensions: Set<String>
        let videoExtensions: Set<String>
        /// A plug-in's own tool instead of ffmpeg: prints "progress=<0...1>" lines, writes a WAV
        var renderer: URL?
        /// Formats its ffmpeg can write (MacAmpPluginEncoders: "ogg", "mp3"), for CD Ripping and Disk Writer
        var encoders: Set<String> = []
        /// Formats holding several songs (MacAmpPluginTrackExtensions: NSF, GBS...), listed as one entry per song
        var trackExtensions: Set<String> = []
        var ffmpeg: URL { bundle.appendingPathComponent("Contents/MacOS/ffmpeg") }
        var ffprobe: URL { bundle.appendingPathComponent("Contents/MacOS/ffprobe") }
        var extensions: Set<String> { audioExtensions.union(videoExtensions) }
    }

    /// Formats the FFmpeg plug-in adds: files with these extensions get "install the plug-in" instead of silence
    static let ffmpegFormats: Set<String> = ["mkv", "webm", "avi", "wmv", "asf", "flv", "mpg", "mpeg", "vob", "ts", "m2ts", "mts", "3gp", "ogv",
                                             "wma", "ape", "wv", "tta", "ac3", "dts", "mka", "amr", "dsf", "dff"]
    /// Tracker modules the Module plug-in (in_mod, libopenmpt) adds
    static let moduleFormats: Set<String> = ["mod", "xm", "s3m", "it", "mptm", "mtm", "669", "stm", "ult", "med", "okt", "far",
                                             "amf", "dmf", "psm", "umx"]

    /// Game console music the Chiptune plug-in (in_gme, Game_Music_Emu) adds
    static let chiptuneFormats: Set<String> = ["nsf", "nsfe", "spc", "gbs", "vgm", "vgz", "gym", "hes", "kss", "ay", "sap"]

    /// Plug-in formats MacAmp's Info.plist claims (Alternate): offered in File types while their plug-in is installed
    static var declaredFormats: Set<String> { ffmpegFormats.union(moduleFormats).union(chiptuneFormats) }

    /// The plug-in a format needs, for "install the ... plug-in" when it's missing
    static func missingPlugin(for ext: String) -> String? {
        ffmpegFormats.contains(ext) ? "FFmpeg" : moduleFormats.contains(ext) ? "Module" : chiptuneFormats.contains(ext) ? "Chiptune" : nil
    }

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacAmp/Plug-ins", isDirectory: true)
    }

    static let lock = NSLock()
    nonisolated(unsafe) static var packageCache: [Package]?

    /// Installed converters (read once, again after an install)
    static var converters: [Converter] {
        lock.lock(); defer { lock.unlock() }
        return packagesLocked.compactMap(\.converter)
    }

    static func reload() {
        lock.lock(); packageCache = nil; lock.unlock()
        PluginConversion.forgetInfo()
    }

    static let kindKey = "MacAmpPluginKind", titleKey = "MacAmpPluginTitle"

    /// The bundle's Info.plist when it is a MacAmp plug-in of this kind
    static func info(_ bundle: URL, kind: String) -> [String: Any]? {
        guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              info[kindKey] as? String == kind else { return nil }
        return info
    }

    static func title(_ info: [String: Any], _ bundle: URL) -> String {
        info[titleKey] as? String ?? bundle.deletingPathExtension().lastPathComponent
    }

    static func read(_ bundle: URL) -> Converter? {
        guard let info = info(bundle, kind: "converter") else { return nil }
        // A tool name only, never a path out of the bundle
        let renderer = (info["MacAmpPluginRenderer"] as? String).flatMap { $0.isEmpty || $0.contains("/") ? nil : $0 }
            .map { bundle.appendingPathComponent("Contents/MacOS/\($0)") }
        let converter = Converter(bundle: bundle, title: title(info, bundle),
                                  audioExtensions: Set((info["MacAmpPluginAudioExtensions"] as? [String] ?? []).map { $0.lowercased() }),
                                  videoExtensions: Set((info["MacAmpPluginVideoExtensions"] as? [String] ?? []).map { $0.lowercased() }),
                                  renderer: renderer,
                                  encoders: Set((info["MacAmpPluginEncoders"] as? [String] ?? []).map { $0.lowercased() }),
                                  trackExtensions: Set((info["MacAmpPluginTrackExtensions"] as? [String] ?? []).map { $0.lowercased() }))
        let tools = renderer.map { [$0] } ?? [converter.ffmpeg, converter.ffprobe]
        guard tools.allSatisfy({ FileManager.default.isExecutableFile(atPath: $0.path) }) else { return nil }
        return converter
    }

    /// Kinds "avs-presets" and "milkdrop-presets": a pack of presets (Contents/Resources/<folder>/…), installed into
    /// that visualizer's preset folder. Returns its title, whether it is MilkDrop's, and the folders it brings.
    static func presetPack(_ bundle: URL) -> (title: String, milkdrop: Bool, folders: [URL])? {
        let milkdrop = info(bundle, kind: "milkdrop-presets")
        guard let info = milkdrop ?? info(bundle, kind: "avs-presets") else { return nil }
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? []
        return (title(info, bundle), milkdrop != nil, folders)
    }

    /// Kind "skins": a pack of skins (Contents/Resources/…, .msz / .wsz, folders allowed), e.g. the HD skins.
    /// Returns its title and the skin files it brings.
    static func skinPack(_ bundle: URL) -> (title: String, skins: [URL])? {
        guard let info = info(bundle, kind: "skins") else { return nil }
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        let skins = (FileManager.default.enumerator(at: resources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { AppConstants.Audio.skinExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return (title(info, bundle), skins)
    }

    /// Copies a pack's skins into the Skins folder. Unlike presets, a skin of the same name is replaced: a newer pack
    /// brings newer skins. Returns how many were copied.
    static func installSkins(_ skins: [URL], into folder: URL) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return skins.filter { skin in
            let target = folder.appendingPathComponent(skin.lastPathComponent)
            do {
                let staged = try StagedFile(for: target)
                defer { staged.discard() }
                try fm.copyItem(at: skin, to: staged.url)
                try staged.install(at: target, options: .usingNewMetadataOnly)
                return true
            } catch {
                return false
            }
        }.count
    }

    /// Copies preset files with this extension, or folders of them (keeping their subfolders), into `folder`;
    /// presets already there stay as they are. Returns how many were copied.
    nonisolated static func copyPresets(_ urls: [URL], extension ext: String, into folder: URL) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var copied = 0
        func copy(_ url: URL, into destination: URL) {
            // A pack's link would be copied as a link to anywhere on disk: presets are plain files and folders
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let target = destination.appendingPathComponent(url.lastPathComponent, isDirectory: true)
                try? fm.createDirectory(at: target, withIntermediateDirectories: true)
                for item in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles])) ?? [] {
                    copy(item, into: target)
                }
            } else if url.pathExtension.lowercased() == ext {
                let target = destination.appendingPathComponent(url.lastPathComponent)
                guard !fm.fileExists(atPath: target.path) else { return }
                if (try? fm.copyItem(at: url, to: target)) != nil { copied += 1 }
            }
        }
        for url in urls { copy(url, into: folder) }
        return copied
    }

    static var extensions: Set<String> { converters.reduce(into: Set<String>()) { $0.formUnion($1.extensions) } }
    static var videoExtensions: Set<String> { converters.reduce(into: Set<String>()) { $0.formUnion($1.videoExtensions) } }

    /// The installed plug-in whose ffmpeg writes this format ("ogg", "mp3")
    static func encoder(for ext: String) -> Converter? {
        converters.first { $0.renderer == nil && $0.encoders.contains(ext) }
    }

    static func converter(for url: URL) -> Converter? {
        guard url.isFileURL else { return nil }
        let ext = url.pathExtension.lowercased()
        return converters.first { $0.extensions.contains(ext) }
    }

    /// A new version of an enabled General plug-in stays enabled (and restarts) unless it needs a newer MacAmp
    /// or asks for the network the installed version didn't use; a first install is always disabled.
    @MainActor static func keepsEnabledOnUpdate(_ plugin: General) -> Bool {
        guard plugin.isCompatible, PersistenceManager.shared.state.generalPluginEnabled[plugin.id] == true,
              let installed = general.first(where: { $0.id == plugin.id }) else { return false }
        return installed.usesNetwork || !plugin.usesNetwork
    }

    /// Copies a plug-in into the Plug-ins folder (replacing an older copy) and clears the "downloaded from the
    /// internet" mark so macOS lets MacAmp run its programs. Called only after the user confirms.
    @MainActor static func install(_ bundle: URL) throws -> Package {
        guard let package = readPackage(bundle) else { throw CocoaError(.fileReadCorruptFile) }
        let keepEnabled = package.general.map(keepsEnabledOnUpdate) ?? false
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(bundle.lastPathComponent)
        if let plugin = package.general {
            let bundles = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            if let conflict = bundles.first(where: {
                $0.pathExtension == Constants.bundleExtension && $0.standardizedFileURL.path != target.standardizedFileURL.path
                    && readGeneral($0)?.id == plugin.id
            }) {
                throw PluginConversion.PluginError(message: "Plug-in ID \(plugin.id) already belongs to \(conflict.lastPathComponent).")
            }
        }
        if bundle.standardizedFileURL.path != target.standardizedFileURL.path {
            let staged = try StagedFile(for: target)
            defer { staged.discard() }
            try fm.copyItem(at: bundle, to: staged.url)
            guard let copy = readPackage(staged.url), copy.general?.id == package.general?.id else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try staged.install(at: target, options: .usingNewMetadataOnly)
        }
        let paths = [target.path] + (FileManager.default.enumerator(atPath: target.path)?.compactMap { $0 as? String }.map { target.appendingPathComponent($0).path } ?? [])
        for path in paths { removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) }
        reload()
        guard let installed = readPackage(target) else { throw CocoaError(.fileReadCorruptFile) }
        switch installed {
        case .general(let plugin): PersistenceManager.shared.state.generalPluginEnabled[plugin.id] = keepEnabled
        case .converter: break
        }
        PersistenceManager.shared.scheduleSave()
        return installed
    }
}

/// Shared cache across plug-in conversions, downloaded Subsonic / media server tracks and General Purpose plug-in caches.
enum CacheStore {
    static let defaultLimit: Int64 = 1 << 30
    static let limits: [(bytes: Int64, title: String)] = [
        (256 << 20, "256 MB"),
        (512 << 20, "512 MB"),
        (1 << 30, "1 GB"),
        (2 << 30, "2 GB"),
        (4 << 30, "4 GB"),
    ]
    static var folders: [URL] { [PluginConversion.cacheFolder, Subsonic.cacheFolder, UPnP.cacheFolder, GeneralPluginHost.cacheRoot] }

    private static func isTemporary(_ url: URL) -> Bool {
        url.lastPathComponent.contains(".partial.")
    }

    private static func files(in folders: [URL]) -> [(url: URL, size: Int64, date: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        return folders.flatMap { folder in
            ((FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)?.allObjects as? [URL]) ?? [])
                .compactMap { url -> (url: URL, size: Int64, date: Date)? in
                    guard !isTemporary(url),
                          let v = try? url.resourceValues(forKeys: Set(keys)),
                          v.isRegularFile == true else { return nil }
                    return (url, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
                }
        }
    }

    static func size(in folders: [URL] = folders) -> Int64 {
        files(in: folders).reduce(0) { $0 + $1.size }
    }

    /// Updates a cached file's modification date so eviction follows last playback (LRU).
    static func touch(_ url: URL, in folders: [URL] = folders) {
        let target = url.standardizedFileURL.path
        let inCache = folders.contains { folder in
            let base = folder.standardizedFileURL.path
            let prefix = base.hasSuffix("/") ? base : base + "/"
            return target.hasPrefix(prefix)
        }
        guard inCache else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Keeps the newest files across all cache folders up to `limit` bytes; `keeping`, the active playing file and `.partial.` files stay.
    @discardableResult
    static func trim(limit: Int64 = PersistenceManager.shared.state.cacheLimitBytes,
                     keeping: URL? = nil,
                     active: URL? = nil,
                     folders: [URL] = folders) -> Int64 {
        let currentActive = active ?? (Thread.isMainThread ? MainActor.assumeIsolated { activeFile() } : nil)
        let protected = Set([keeping, currentActive].compactMap { $0?.standardizedFileURL })
        var total: Int64 = 0
        var freed: Int64 = 0
        for file in files(in: folders).sorted(by: { $0.date > $1.date }) {
            total += file.size
            if (limit <= 0 || total > limit), !protected.contains(file.url.standardizedFileURL) {
                if (try? FileManager.default.removeItem(at: file.url)) != nil {
                    freed += file.size
                }
            }
        }
        return freed
    }

    @discardableResult
    static func clear(keeping: URL? = nil, active: URL? = nil, folders: [URL] = folders) -> Int64 {
        trim(limit: 0, keeping: keeping, active: active, folders: folders)
    }

    @MainActor static func activeFile() -> URL? {
        guard AudioEngine.shared.status != .stopped, let url = AudioEngine.shared.currentMetadata?.url else { return nil }
        if RemoteTrack.isTrack(url) { return RemoteTrack.cacheFile(for: url) }
        let local = url.withoutPlaybackRange
        return PluginConversion.needsConversion(local) ? PluginConversion.cachedOutput(for: local) : local
    }

    /// Downloads into a cache file, then trims the cache to its limit; `check` sees the answer and the downloaded file before it's kept
    static func download(_ request: URLRequest, to file: URL, check: (URLResponse, URL) throws -> Void) async throws -> URL {
        guard !MacAmpNetwork.isOffline else { throw MacAmpNetwork.offlineError }
        let (temp, response) = try await MacAmpNetwork.session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        try check(response, temp)
        let folder = file.deletingLastPathComponent()
        let root = folder.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temp, to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let (limit, active) = await MainActor.run { (PersistenceManager.shared.state.cacheLimitBytes, activeFile()) }
        trim(limit: limit, keeping: file, active: active)
        return file
    }

    static func formattedSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = bytes < (1 << 20) ? [.useKB] : bytes < (1 << 30) ? [.useMB] : [.useGB]
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: bytes)
    }
}

/// Converting a file once with a converter plug-in (Caches/MacAmp/Converted), then playing the result:
/// audio → FLAC (lossless); video → MP4, its streams copied when macOS decodes them, else H.264 (the Mac's
/// hardware encoder) / AAC; text subtitles → mov_text. All audio tracks and subtitles come along.
enum PluginConversion {
    static var cacheFolder: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = caches.appendingPathComponent("MacAmp", isDirectory: true)
        let folder = root.appendingPathComponent("Converted", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        return folder
    }

    /// Progress (0...1) of a running conversion, for the marquee and the video window
    @MainActor static var onProgress: ((URL, Double) -> Void)?

    static func needsConversion(_ url: URL) -> Bool { PluginManager.converter(for: url) != nil }

    static func cacheKey(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let song = url.song.map { "|track=\($0)" } ?? "" // nothing added for other files: their cache stays valid
        let stamp = "\(url.standardizedFileURL.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)\(song)"
        return Insecure.MD5.hash(data: Data(stamp.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The converted file if it's in the cache already
    static func cachedOutput(for url: URL) -> URL? {
        let key = cacheKey(url)
        return ["mp4", "flac", "wav"].map { cacheFolder.appendingPathComponent("\(key).\($0)") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static let log = Logger(subsystem: "com.macamp", category: "PluginConversion")

    /// CoreAudio's FLAC decoder rejects 384 kHz (and FLAC caps at 655,350 Hz); DSD64 decodes at 352.8 kHz, DSD128+ higher.
    static let maxAudioSampleRate = 352_800

    struct Stream: Decodable {
        let index: Int
        let codec_type: String?
        let codec_name: String?
        let sample_rate: String?
        let height: Int?
        let disposition: [String: Int]?
        var sampleRate: Int? { sample_rate.flatMap(Int.init) }
    }
    struct Probe: Decodable {
        struct Format: Decodable { let duration: String?; let tags: [String: String]? }
        let streams: [Stream]
        let format: Format?
        var duration: Double { Double(format?.duration ?? "") ?? 0 }
        /// Real picture streams (not album art in an audio file)
        var video: [Stream] { streams.filter { $0.codec_type == "video" && $0.disposition?["attached_pic"] != 1 } }
        var audio: [Stream] { streams.filter { $0.codec_type == "audio" } }
        var textSubtitles: [Stream] { streams.filter { $0.codec_type == "subtitle" && PluginConversion.textSubtitles.contains($0.codec_name ?? "") } }
    }

    /// Codecs an MP4 carries that macOS plays as they are
    static let copyVideo: Set<String> = ["h264", "hevc", "vp9", "av1"]
    static let copyAudio: Set<String> = ["aac", "mp3", "ac3", "eac3", "alac"]
    static let textSubtitles: Set<String> = ["subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text"]

    /// The ffmpeg arguments for one file (input, output and progress added by `convert`)
    static func arguments(for probe: Probe) -> (args: [String], ext: String) {
        guard let video = probe.video.first else {
            let audio = probe.audio.first
            let rate = audio?.sampleRate
            let resample = rate.map { $0 > maxAudioSampleRate } ?? false
            log.debug("Audio conversion: codec=\(audio?.codec_name ?? "unknown", privacy: .public) sampleRate=\(rate ?? 0) resample=\(resample)")
            let ar = resample ? ["-ar", "\(maxAudioSampleRate)"] : []
            return (["-map", "0:a:0", "-vn", "-sn"] + ar + ["-c:a", "flac", "-map_metadata", "0"], "flac")
        }
        var args = ["-map", "0:\(video.index)"]
        if copyVideo.contains(video.codec_name ?? "") {
            args += ["-c:v", "copy"] + (video.codec_name == "hevc" ? ["-tag:v", "hvc1"] : [])
        } else {
            let height = video.height ?? 0
            let rate = height >= 1000 ? "8M" : height >= 700 ? "5M" : "2500k"
            args += ["-c:v", "h264_videotoolbox", "-b:v", rate, "-pix_fmt", "yuv420p"]
        }
        for (i, stream) in probe.audio.enumerated() {
            args += ["-map", "0:\(stream.index)"]
            args += copyAudio.contains(stream.codec_name ?? "") ? ["-c:a:\(i)", "copy"] : ["-c:a:\(i)", "aac", "-b:a:\(i)", "192k"]
        }
        for stream in probe.textSubtitles { args += ["-map", "0:\(stream.index)"] }
        if !probe.textSubtitles.isEmpty { args += ["-c:s", "mov_text"] }
        return (args + ["-map_metadata", "0"], "mp4")
    }

    static func probe(_ url: URL, with converter: PluginManager.Converter) async throws -> Probe {
        let data = try await run(converter.ffprobe, ["-v", "error", "-print_format", "json", "-show_streams", "-show_format", url.path])
        return try JSONDecoder().decode(Probe.self, from: data)
    }

    /// Converts once (cached); cancelling the task stops ffmpeg and leaves no partial file
    static func convert(_ url: URL) async throws -> URL {
        if let cached = cachedOutput(for: url) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path) // recently used
            return cached
        }
        guard let converter = PluginManager.converter(for: url) else { throw CocoaError(.fileReadUnsupportedScheme) }
        if let renderer = converter.renderer { return try await render(url, with: renderer) }
        let probe = try await probe(url, with: converter)
        let (args, ext) = arguments(for: probe)
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        let output = cacheFolder.appendingPathComponent("\(cacheKey(url)).\(ext)")
        let partial = output.deletingPathExtension().appendingPathExtension("partial.\(ext)")
        try? FileManager.default.removeItem(at: partial)
        let duration = probe.duration
        do {
            _ = try await run(converter.ffmpeg, ["-nostdin", "-y", "-v", "error", "-i", url.path] + args
                              + ["-progress", "pipe:1", "-nostats", partial.path]) { line in
                // "out_time_us=12345678" every half second
                guard duration > 0, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
                let fraction = min(1, max(0, us / 1_000_000 / duration))
                Task { @MainActor in onProgress?(url, fraction) }
            }
            try FileManager.default.moveItem(at: partial, to: output)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        let (limit, active) = await MainActor.run { (PersistenceManager.shared.state.cacheLimitBytes, CacheStore.activeFile()) }
        CacheStore.trim(limit: limit, keeping: output, active: active)
        return output
    }

    /// Encodes into DiskWriter's private staging directory.
    static func encode(_ wav: URL, to output: URL, codec: String, kbps: Int, with encoder: PluginManager.Converter) async throws {
        _ = try await run(encoder.ffmpeg, ["-nostdin", "-y", "-v", "error", "-i", wav.path, "-c:a", codec, "-b:a", "\(kbps)k", output.path])
    }

    /// Tags into an Ogg / MP3 file with the plug-in's ffmpeg: the audio is copied, not encoded again
    static func retag(_ url: URL, tags: [String: String], with encoder: PluginManager.Converter) async throws {
        let staged = try StagedFile(for: url)
        defer { staged.discard() }
        let metadata = tags.sorted { $0.key < $1.key }.flatMap { ["-metadata", "\($0.key)=\($0.value)"] }
        _ = try await run(encoder.ffmpeg, ["-nostdin", "-y", "-v", "error", "-i", url.path, "-map", "0", "-c", "copy"] + metadata + [staged.url.path])
        try staged.install(at: url)
    }

    /// Length and tags of a file only a plug-in reads, without converting it: for the playlist before it plays
    struct Info: Sendable, Equatable {
        let duration: TimeInterval
        let artist: String
        let title: String
        /// Songs in the file (the renderer's "tracks=" line)
        var tracks = 1
    }

    /// A file holding several songs as one URL per song (file#track=N); any other file as it is
    static func songs(of url: URL) async -> [URL] {
        guard url.song == nil, let converter = PluginManager.converter(for: url),
              converter.trackExtensions.contains(url.pathExtension.lowercased()),
              let count = await info(for: url)?.tracks, count > 1 else { return [url] }
        return (1...count).map { url.withSong($0) }
    }

    /// Asked once per file (a playlist reads length and tags separately, often at the same time). A plug-in without
    /// this (an older in_mod) answers nil and the playlist keeps the file name and 0:00 until the file plays.
    static func info(for url: URL) async -> Info? {
        guard let converter = PluginManager.converter(for: url) else { return nil }
        return await infoCache.task(for: cacheKey(url)) { await readInfo(url, with: converter) }.value
    }

    static func forgetInfo() { infoCache.clear() }

    private static func readInfo(_ url: URL, with converter: PluginManager.Converter) async -> Info? {
        if let renderer = converter.renderer {
            // "--info" first: an older renderer then fails on it as a file name instead of writing over `url`
            guard let data = try? await run(renderer, ["--info"] + songArguments(url) + [url.path]) else { return nil }
            var fields: [String: String] = [:]
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                guard let eq = line.firstIndex(of: "=") else { continue }
                fields[String(line[..<eq])] = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            }
            guard let duration = fields["duration"].flatMap(Double.init) else { return nil }
            return Info(duration: duration, artist: fields["artist"] ?? "", title: fields["title"] ?? "",
                        tracks: fields["tracks"].flatMap { Int($0) } ?? 1)
        }
        guard let probe = try? await probe(url, with: converter) else { return nil }
        // Tag names vary by format (title, TITLE, Title)
        let tags = Dictionary((probe.format?.tags ?? [:]).map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        return Info(duration: probe.duration, artist: tags["artist"] ?? "", title: tags["title"] ?? "")
    }

    private static let infoCache = InfoCache()

    private final class InfoCache: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [String: Task<Info?, Never>] = [:]
        func task(for key: String, _ make: @escaping @Sendable () async -> Info?) -> Task<Info?, Never> {
            lock.lock(); defer { lock.unlock() }
            if let task = tasks[key] { return task }
            let task = Task { await make() }
            tasks[key] = task
            return task
        }
        func clear() { lock.lock(); tasks = [:]; lock.unlock() }
    }

    /// "--track N" for one song of a file (in_gme); nothing otherwise, so in_mod's renderer gets what it always got
    private static func songArguments(_ url: URL) -> [String] { url.song.map { ["--track", "\($0)"] } ?? [] }

    /// What a renderer prints before each progress fraction (scripts/in_mod/openmpt-render.c)
    static let rendererProgress = "progress="

    /// A plug-in's own renderer (in_mod): `<tool> <input> <output.wav>`, progress as "progress=<0...1>" lines.
    /// shortcut: WAV, 10 MB a minute, where FLAC would be half; fine for modules of a few minutes, revisit if people
    /// render hour-long ones
    static func render(_ url: URL, with tool: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        let output = cacheFolder.appendingPathComponent("\(cacheKey(url)).wav")
        let partial = output.deletingPathExtension().appendingPathExtension("partial.wav")
        try? FileManager.default.removeItem(at: partial)
        do {
            _ = try await run(tool, songArguments(url) + [url.path, partial.path]) { line in
                guard line.hasPrefix(rendererProgress), let fraction = Double(line.dropFirst(rendererProgress.count)) else { return }
                Task { @MainActor in onProgress?(url, min(1, max(0, fraction))) }
            }
            try FileManager.default.moveItem(at: partial, to: output)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        let (limit, active) = await MainActor.run { (PersistenceManager.shared.state.cacheLimitBytes, CacheStore.activeFile()) }
        CacheStore.trim(limit: limit, keeping: output, active: active)
        return output
    }

    struct PluginError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Runs a plug-in program; stdout comes back (or line by line to `onLine`), stderr becomes the error message
    static func run(_ tool: URL, _ arguments: [String], onLine: (@Sendable (String) -> Void)? = nil) async throws -> Data {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let collected = LockedData(), errors = LockedData()
        running.insert(process)
        defer { running.remove(process) }
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            collected.append(chunk)
            if let onLine, let text = String(data: chunk, encoding: .utf8) { text.split(separator: "\n").forEach { onLine(String($0)) } }
        }
        // Read while it runs: a full stderr pipe would stop the program for good
        err.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { errors.append(chunk, keepingLast: errorTail) }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                process.terminationHandler = { p in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    collected.append(out.fileHandleForReading.readDataToEndOfFile())
                    errors.append(err.fileHandleForReading.readDataToEndOfFile(), keepingLast: errorTail)
                    let message = String(decoding: errors.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if p.terminationReason == .uncaughtSignal { continuation.resume(throwing: CancellationError()) }
                    else if p.terminationStatus != 0 { continuation.resume(throwing: PluginError(message: message.isEmpty ? "\(tool.lastPathComponent) failed" : message)) }
                    else { continuation.resume(returning: collected.data) }
                }
                do { try process.run() } catch { continuation.resume(throwing: error); return }
                if Task.isCancelled { process.terminate() } // Stop came before the program started
            }
        } onCancel: {
            // terminate() before launch raises an Objective-C exception
            if process.isRunning { process.terminate() }
        }
    }

    /// The end of a program's stderr kept for its error message (ffmpeg says what went wrong last)
    private static let errorTail = 4096

    /// Plug-in programs at work, so Stop can end a conversion
    private static let running = RunningProcesses()

    /// Stop pressed during "Converting for playback": end it (nothing is cached, no partial file stays)
    static func cancelAll() { running.terminateAll() }

    private final class RunningProcesses: @unchecked Sendable {
        private let lock = NSLock()
        private var processes: [ObjectIdentifier: Process] = [:]
        func insert(_ p: Process) { lock.lock(); processes[ObjectIdentifier(p)] = p; lock.unlock() }
        func remove(_ p: Process) { lock.lock(); processes[ObjectIdentifier(p)] = nil; lock.unlock() }
        func terminateAll() { lock.lock(); let all = Array(processes.values); lock.unlock(); all.filter(\.isRunning).forEach { $0.terminate() } }
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        func append(_ chunk: Data, keepingLast limit: Int = .max) {
            lock.lock(); storage.append(chunk); if storage.count > limit { storage = storage.suffix(limit) }; lock.unlock()
        }
        var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
    }
}

/// One song of a file that holds several (NSF, GBS...), as a fragment on the file URL: `game.nsf#track=3` (from 1).
/// Like a CUE track's `#t=`, every song keeps its own URL in the playlist, the session and bookmarks.
extension URL {
    var song: Int? {
        guard isFileURL, let fragment, fragment.hasPrefix(Self.songFragment), let n = Int(fragment.dropFirst(Self.songFragment.count)), n > 0 else { return nil }
        return n
    }

    func withSong(_ n: Int) -> URL {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)
        components?.fragment = Self.songFragment + String(n)
        return components?.url ?? self
    }

    private static let songFragment = "track="
}
