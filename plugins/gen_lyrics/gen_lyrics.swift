import Foundation
import AVFoundation

private enum Constants {
    static let windowID = "lyrics"
    static let windowTitle = "Lyrics"
    static let windowHeight = 290
    static let fontKey = "font"
    static let sizeKey = "size"
    static let alignKey = "align"
    static let skinFont = "Skin font"
    static let defaultSize = 10
    static let sizeRange = 7...24
    static let defaultAlign = "left"
    static let noLyrics = "No lyrics found"
    static let streamMessage = "No lyrics for streams"
    static let loadingMessage = "Loading lyrics..."
    static let userAgent = "MacAmp Lyrics/1.0"
    static let baseURL = URL(string: "https://lrclib.net")!
    static let getPath = "/api/get"
    static let searchPath = "/api/search"
    static let requestTimeout: TimeInterval = 15
    static let maxResponseBytes = 2 << 20
    static let cacheVersion = "v1"
    static let positiveExtension = "txt"
    static let negativeExtension = "none"
    static let id3HeaderSize = 10
    static let millisecondsPerSecond = 1_000
    static let secondsPerMinute = 60
    static let timerLead: TimeInterval = 0.005
}

private final class Output: @unchecked Sendable {
    private let lock = NSLock()

    func send(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        lock.lock()
        FileHandle.standardOutput.write(data)
        lock.unlock()
    }
}

private struct TrackInfo: Equatable {
    let url: String
    let file: URL?
    let title: String
    let artist: String
    let duration: Int
    let stream: Bool

    var key: String { "\(url)\u{0}\(artist)\u{0}\(title)\u{0}\(duration)\u{0}\(stream)" }
}

private struct StyleState: Equatable {
    var font: String? = nil
    var size: Int = Constants.defaultSize
    var align: String = Constants.defaultAlign
}

private struct LyricsDocument: Equatable {
    struct Line: Equatable {
        let time: TimeInterval
        let text: String
    }

    let plainLines: [String]
    let lines: [Line]

    var isSynced: Bool { !lines.isEmpty }
    var displayLines: [String] { isSynced ? lines.map(\.text) : plainLines }

    static func parse(_ source: String) -> LyricsDocument {
        let rawLines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var offset: TimeInterval = 0
        var timed: [(time: TimeInterval, order: Int, text: String)] = []
        var plain: [String] = []

        for (order, rawLine) in rawLines.enumerated() {
            var rest = rawLine[...]
            var times: [TimeInterval] = []
            var hasMetadata = false
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                rest = rest[rest.index(after: close)...]
                if let time = timestamp(tag) {
                    times.append(time)
                } else if tag.lowercased().hasPrefix(LRCConstants.offsetPrefix),
                          let milliseconds = Double(tag.dropFirst(LRCConstants.offsetPrefix.count)) {
                    offset = milliseconds / LRCConstants.millisecondsPerSecond
                    hasMetadata = true
                } else if metadataTag(tag) {
                    hasMetadata = true
                } else {
                    break
                }
            }
            let text = String(rest).trimmingCharacters(in: .whitespaces)
            if !times.isEmpty {
                timed += times.map { ($0, order, text) }
            } else if !hasMetadata {
                plain.append(rawLine)
            }
        }

        let lines = timed.sorted { $0.time == $1.time ? $0.order < $1.order : $0.time < $1.time }
            .map { Line(time: max(0, $0.time - offset), text: $0.text) } // positive [offset:] shows lines earlier
        return LyricsDocument(plainLines: lines.isEmpty ? plain : [], lines: lines)
    }

    func currentLineIndex(at time: TimeInterval) -> Int? {
        guard let first = lines.first, time >= first.time else { return nil }
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return low - 1
    }

    func nextLineTime(after time: TimeInterval) -> TimeInterval? {
        lines.first { $0.time > time }?.time
    }

    private static func timestamp(_ value: String) -> TimeInterval? {
        let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Double(parts[0]), minutes >= 0 else { return nil }
        let secondsParts = parts[1].split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let seconds = Double(secondsParts[0]), (0..<60).contains(seconds) else { return nil }
        let fraction: Double
        if secondsParts.count == 2 {
            let digits = secondsParts[1]
            guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let value = Double("0." + digits) else { return nil }
            fraction = value
        } else {
            fraction = 0
        }
        return minutes * LRCConstants.secondsPerMinute + seconds + fraction
    }

    private static func metadataTag(_ value: String) -> Bool {
        guard let colon = value.firstIndex(of: ":") else { return false }
        return LRCConstants.metadataTags.contains(value[..<colon].lowercased())
    }

    private enum LRCConstants {
        static let offsetPrefix = "offset:"
        static let millisecondsPerSecond = 1_000.0
        static let secondsPerMinute = 60.0
        static let metadataTags: Set<String> = ["ar", "al", "ti", "au", "by", "re", "ve", "length"]
    }
}

private struct LRCLIBLyrics: Decodable {
    let syncedLyrics: String?
    let plainLyrics: String?

    var best: String? {
        [syncedLyrics, plainLyrics].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
}

private struct LookupError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private enum LyricsFinder {
    static func find(track: TrackInfo, cache: URL?, offline: Bool) async throws -> String? {
        // Formats AVFoundation cannot open (MOD, WMA, MKV) still fall through to sidecar .lrc and LRCLIB
        if let file = track.file, let embedded = try? await embeddedLyrics(in: file) { return embedded }
        if let file = track.file {
            let lrc = file.deletingPathExtension().appendingPathExtension("lrc")
            if let text = try? String(contentsOf: lrc, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        guard !offline else { return nil }

        let key = cacheKey(artist: track.artist, title: track.title, duration: track.duration)
        let positive = cache?.appendingPathComponent(key).appendingPathExtension(Constants.positiveExtension)
        let negative = cache?.appendingPathComponent(key).appendingPathExtension(Constants.negativeExtension)
        if let positive, let cached = try? String(contentsOf: positive, encoding: .utf8) { return cached }
        if let negative, FileManager.default.fileExists(atPath: negative.path) { return nil }

        let lyrics = try await fetch(artist: track.artist, title: track.title, duration: track.duration)
        if let cache {
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            if let lyrics, let positive {
                try? lyrics.write(to: positive, atomically: true, encoding: .utf8)
            } else if let negative {
                try? Data().write(to: negative, options: .atomic)
            }
        }
        return lyrics
    }

    private static func embeddedLyrics(in file: URL) async throws -> String? {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        if let id3 = id3Lyrics(data) { return id3 }

        let asset = AVURLAsset(url: file)
        let formats = try await asset.load(.availableMetadataFormats)
        for format in formats {
            for item in try await asset.loadMetadata(for: format) {
                let key = ((item.key as? String) ?? item.identifier?.rawValue ?? "").lowercased()
                guard key.contains("uslt") || key.contains("sylt") || key.contains("©lyr") || key.contains("%a9lyr")
                        || key.contains("lyrics") || key.contains("unsyncedlyrics") else { continue }
                if let value = try? await item.load(.stringValue) {
                    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { return text }
                }
            }
        }
        return nil
    }

    private static func fetch(artist: String, title: String, duration: Int) async throws -> String? {
        // /api/get answers 400 without an artist or with duration 0 (untagged files), so those go straight to search
        if !artist.isEmpty, !title.isEmpty {
            var get = URLComponents(url: Constants.baseURL.appendingPathComponent(Constants.getPath), resolvingAgainstBaseURL: false)!
            get.queryItems = [URLQueryItem(name: "artist_name", value: artist), URLQueryItem(name: "track_name", value: title)]
                + (duration > 0 ? [URLQueryItem(name: "duration", value: String(duration))] : [])
            let (data, response) = try await request(get.url!)
            if response.statusCode == 200, let lyrics = try JSONDecoder().decode(LRCLIBLyrics.self, from: data).best { return lyrics }
        }
        let query = [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty else { return nil }
        var search = URLComponents(url: Constants.baseURL.appendingPathComponent(Constants.searchPath), resolvingAgainstBaseURL: false)!
        search.queryItems = [URLQueryItem(name: "q", value: query)]
        let (searchData, searchResponse) = try await request(search.url!)
        guard searchResponse.statusCode == 200 else { throw LookupError("LRCLIB returned HTTP \(searchResponse.statusCode)") }
        return try JSONDecoder().decode([LRCLIBLyrics].self, from: searchData).compactMap(\.best).first
    }

    private static func request(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: Constants.requestTimeout)
        request.setValue(Constants.userAgent, forHTTPHeaderField: "User-Agent")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Constants.requestTimeout
        let (bytes, response) = try await URLSession(configuration: config).bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw LookupError("LRCLIB returned an invalid response") }
        guard response.expectedContentLength <= Int64(Constants.maxResponseBytes) || response.expectedContentLength < 0 else {
            bytes.task.cancel()
            throw LookupError("LRCLIB response exceeds the 2 MiB limit")
        }
        let chunkSize = 16 << 10
        var chunk: [UInt8] = []
        chunk.reserveCapacity(chunkSize)
        var data = Data()
        data.reserveCapacity(min(Constants.maxResponseBytes, chunkSize))
        for try await byte in bytes {
            guard data.count + chunk.count < Constants.maxResponseBytes else {
                bytes.task.cancel()
                throw LookupError("LRCLIB response exceeds the 2 MiB limit")
            }
            chunk.append(byte)
            if chunk.count == chunkSize {
                data.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        if !chunk.isEmpty { data.append(contentsOf: chunk) }
        return (data, http)
    }

    private static func cacheKey(artist: String, title: String, duration: Int) -> String {
        let bytes = Data("\(Constants.cacheVersion)\u{0}\(artist.lowercased())\u{0}\(title.lowercased())\u{0}\(duration)".utf8)
        let offset: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        let hash = bytes.reduce(offset) { ($0 ^ UInt64($1)) &* prime }
        return String(format: "%016llx", hash)
    }

    private static func id3Lyrics(_ file: Data) -> String? {
        guard file.count >= Constants.id3HeaderSize, String(decoding: file.prefix(3), as: UTF8.self) == "ID3" else { return nil }
        let version = Int(file[3])
        guard (2...4).contains(version) else { return nil }
        let tagSize = synchsafe(file[6..<10])
        guard tagSize > 0, Constants.id3HeaderSize + tagSize <= file.count else { return nil }
        var tag = Data(file[Constants.id3HeaderSize..<(Constants.id3HeaderSize + tagSize)])
        if file[5] & 0x80 != 0 { tag = deunsynchronize(tag) }
        var index = extendedHeaderEnd(tag, version: version, flags: file[5])
        let headerSize = version == 2 ? 6 : 10
        while index + headerSize <= tag.count {
            let idLength = version == 2 ? 3 : 4
            let id = String(decoding: tag[index..<(index + idLength)], as: UTF8.self)
            if id.unicodeScalars.allSatisfy({ $0.value == 0 }) { break }
            let size: Int
            if version == 2 {
                size = Int(tag[index + 3]) << 16 | Int(tag[index + 4]) << 8 | Int(tag[index + 5])
            } else if version == 4 {
                size = synchsafe(tag[(index + 4)..<(index + 8)])
            } else {
                size = bigEndian32(tag[(index + 4)..<(index + 8)])
            }
            let start = index + headerSize
            guard size >= 0, start + size <= tag.count else { break }
            let payload = Data(tag[start..<(start + size)])
            if id == "USLT" || id == "ULT", let lyrics = unsynchronizedLyrics(payload) { return lyrics }
            if id == "SYLT" || id == "SLT", let lyrics = synchronizedLyrics(payload) { return lyrics }
            index = start + size
        }
        return nil
    }

    private static func unsynchronizedLyrics(_ payload: Data) -> String? {
        guard payload.count > 4 else { return nil }
        let encoding = payload[0]
        let content = Data(payload.dropFirst(4))
        let (_, lyrics) = splitTerminated(content, encoding: encoding)
        return decoded(lyrics, encoding: encoding)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    private static func synchronizedLyrics(_ payload: Data) -> String? {
        guard payload.count > 6 else { return nil }
        let encoding = payload[0]
        let timestampFormat = payload[4]
        let (_, afterDescriptor) = splitTerminated(Data(payload.dropFirst(6)), encoding: encoding)
        var remaining = afterDescriptor
        var plain: [String] = []
        var synced: [String] = []
        while !remaining.isEmpty {
            let (textData, afterText) = splitTerminated(remaining, encoding: encoding)
            guard let text = decoded(textData, encoding: encoding), afterText.count >= 4 else { break }
            let milliseconds = bigEndian32(afterText.prefix(4))
            plain.append(text)
            if timestampFormat == 2 { synced.append(lrcTimestamp(milliseconds) + text) }
            remaining = Data(afterText.dropFirst(4))
        }
        let result = timestampFormat == 2 ? synced.joined(separator: "\n") : plain.joined(separator: "\n")
        return result.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    }

    private static func splitTerminated(_ data: Data, encoding: UInt8) -> (Data, Data) {
        let wide = encoding == 1 || encoding == 2
        let width = wide ? 2 : 1
        var index = 0
        while index + width <= data.count {
            let isTerminator = wide ? data[index] == 0 && data[index + 1] == 0 : data[index] == 0
            if isTerminator { return (Data(data[..<index]), Data(data.dropFirst(index + width))) }
            index += width
        }
        return (data, Data())
    }

    private static func decoded(_ data: Data, encoding: UInt8) -> String? {
        switch encoding {
        case 0: String(data: data, encoding: .isoLatin1)
        case 1: String(data: data, encoding: .utf16)
        case 2: String(data: data, encoding: .utf16BigEndian)
        case 3: String(data: data, encoding: .utf8)
        default: nil
        }
    }

    private static func lrcTimestamp(_ milliseconds: Int) -> String {
        let totalSeconds = milliseconds / Constants.millisecondsPerSecond
        let minutes = totalSeconds / Constants.secondsPerMinute
        let seconds = totalSeconds % Constants.secondsPerMinute
        let hundredths = milliseconds % Constants.millisecondsPerSecond / 10
        return String(format: "[%02d:%02d.%02d]", minutes, seconds, hundredths)
    }

    private static func extendedHeaderEnd(_ tag: Data, version: Int, flags: UInt8) -> Int {
        guard flags & 0x40 != 0, tag.count >= 4 else { return 0 }
        let size = version == 4 ? synchsafe(tag.prefix(4)) : bigEndian32(tag.prefix(4)) + 4
        return min(size, tag.count)
    }

    private static func deunsynchronize(_ data: Data) -> Data {
        var output = Data()
        var index = 0
        while index < data.count {
            output.append(data[index])
            if data[index] == 0xff, index + 1 < data.count, data[index + 1] == 0 { index += 1 }
            index += 1
        }
        return output
    }

    private static func synchsafe<T: DataProtocol>(_ bytes: T) -> Int {
        bytes.reduce(0) { ($0 << 7) | Int($1 & 0x7f) }
    }

    private static func bigEndian32<T: DataProtocol>(_ bytes: T) -> Int {
        bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
    }
}

private final class LyricsPlugin: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MacAmpLyrics")
    private let output = Output()

    private var offline = false
    private var cacheURL: URL?
    private var style = StyleState()
    private var windowVisible = false

    private var track: TrackInfo?
    private var playbackState = "stopped"
    private var anchorPosition: TimeInterval = 0
    private var anchorUptime: TimeInterval = ProcessInfo.processInfo.systemUptime

    private var generation = 0
    private var lookupTask: Task<Void, Never>?
    private var loadedTrackKey: String?
    private var loadedOffline = false
    private var document: LyricsDocument?
    private var selectedLine: Int?
    private var lineTimer: DispatchWorkItem?

    func run() {
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let keepRunning = queue.sync { handle(event) }
            if !keepRunning { return }
        }
        queue.sync { cancelWork() }
    }

    private func handle(_ event: [String: Any]) -> Bool {
        switch event["event"] as? String {
        case "hello":
            offline = (event["offline"] as? Bool) ?? false
            if let path = event["cache"] as? String, !path.isEmpty {
                cacheURL = URL(fileURLWithPath: path, isDirectory: true)
            }
            output.send([
                "cmd": "window",
                "id": Constants.windowID,
                "title": Constants.windowTitle,
                "height": Constants.windowHeight,
            ])
            if let settings = event["settings"] as? [String: Any] {
                style = parseStyle(settings)
            }
            sendStyle()

        case "settings":
            let wasOffline = offline
            if let value = event["offline"] as? Bool { offline = value }
            if let settings = event["settings"] as? [String: Any] {
                let nextStyle = parseStyle(settings)
                if nextStyle != style {
                    style = nextStyle
                    sendStyle()
                }
            }
            if wasOffline, !offline, windowVisible, document == nil, track != nil {
                startLookup()
            }

        case "track":
            let nextTrack = TrackInfo(
                url: event["url"] as? String ?? "",
                file: (event["file"] as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) },
                title: event["title"] as? String ?? "",
                artist: event["artist"] as? String ?? "",
                duration: Int(((event["duration"] as? NSNumber)?.doubleValue ?? 0).rounded()),
                stream: (event["stream"] as? Bool) ?? false
            )
            track = nextTrack
            loadedTrackKey = nil
            document = nil
            selectedLine = nil
            cancelWork()
            if windowVisible { startLookup() }

        case "state":
            playbackState = event["state"] as? String ?? "stopped"
            anchorPosition = (event["position"] as? NSNumber)?.doubleValue ?? 0
            anchorUptime = ProcessInfo.processInfo.systemUptime
            cancelTimer()
            if windowVisible { updateSyncedLine() }

        case "seek":
            anchorPosition = (event["position"] as? NSNumber)?.doubleValue ?? 0
            anchorUptime = ProcessInfo.processInfo.systemUptime
            cancelTimer()
            if windowVisible { updateSyncedLine() }

        case "window_shown":
            guard event["window"] as? String == Constants.windowID else { return true }
            windowVisible = true
            if let track, loadedTrackKey == track.key, !(loadedOffline && !offline && document == nil) {
                updateSyncedLine()
            } else {
                startLookup()
            }

        case "window_hidden":
            guard event["window"] as? String == Constants.windowID else { return true }
            windowVisible = false
            cancelWork()

        case "window_click":
            guard event["window"] as? String == Constants.windowID,
                  let line = (event["line"] as? NSNumber)?.intValue,
                  let document, document.isSynced, document.lines.indices.contains(line) else { return true }
            output.send(["cmd": "seek", "seconds": document.lines[line].time])

        case "quit":
            cancelWork()
            return false

        default:
            break
        }
        return true
    }

    private func parseStyle(_ settings: [String: Any]) -> StyleState {
        var next = style
        if let rawFont = settings[Constants.fontKey] as? String {
            next.font = rawFont == Constants.skinFont || rawFont.isEmpty ? nil : rawFont
        }
        if let number = settings[Constants.sizeKey] as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID() {
            let size = number.intValue
            if Constants.sizeRange.contains(size) { next.size = size }
        }
        if let rawAlign = settings[Constants.alignKey] as? String {
            let lowered = rawAlign.lowercased()
            if ["left", "center", "right"].contains(lowered) { next.align = lowered }
        }
        return next
    }

    private func sendStyle() {
        output.send([
            "cmd": "window_style",
            "window": Constants.windowID,
            "font": style.font ?? NSNull(),
            "size": style.size,
            "align": style.align,
        ])
    }

    private func showLines(_ lines: [String]) {
        selectedLine = nil
        output.send(["cmd": "window_lines", "window": Constants.windowID, "lines": lines])
    }

    private func startLookup() {
        cancelWork()
        document = nil
        selectedLine = nil
        guard let track else {
            loadedTrackKey = nil
            showLines([Constants.noLyrics])
            return
        }
        if track.stream {
            loadedTrackKey = track.key
            loadedOffline = offline
            showLines([Constants.streamMessage])
            return
        }
        generation += 1
        let currentGen = generation
        let cache = cacheURL
        let isOffline = offline
        showLines([Constants.loadingMessage])
        lookupTask = Task { [weak self] in
            let outcome: Result<String?, Error>
            do {
                outcome = .success(try await LyricsFinder.find(track: track, cache: cache, offline: isOffline))
            } catch {
                outcome = .failure(error)
            }
            guard !Task.isCancelled, let self else { return }
            self.queue.async {
                guard self.generation == currentGen, self.windowVisible else { return }
                self.lookupTask = nil
                self.loadedTrackKey = track.key
                self.loadedOffline = isOffline
                switch outcome {
                case .success(let text?):
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        self.document = nil
                        self.showLines([Constants.noLyrics])
                    } else {
                        let parsed = LyricsDocument.parse(trimmed)
                        self.document = parsed
                        self.showLines(parsed.displayLines)
                        self.updateSyncedLine()
                    }
                case .success(nil):
                    self.document = nil
                    self.showLines([Constants.noLyrics])
                case .failure(let error):
                    // The window is for lyrics, not diagnostics: a failed lookup reads as "not found", details go to stderr
                    FileHandle.standardError.write(Data("gen_lyrics: \(error.localizedDescription)\n".utf8))
                    self.document = nil
                    self.showLines([Constants.noLyrics])
                }
            }
        }
    }

    private func currentPosition() -> TimeInterval {
        guard playbackState == "playing" else { return anchorPosition }
        return anchorPosition + max(0, ProcessInfo.processInfo.systemUptime - anchorUptime)
    }

    private func updateSyncedLine(minPosition: TimeInterval? = nil) {
        cancelTimer()
        guard windowVisible, let document, document.isSynced else { return }
        let position = max(currentPosition(), minPosition ?? 0)
        let index = document.currentLineIndex(at: position)
        if index != selectedLine {
            selectedLine = index
            output.send(["cmd": "window_select", "window": Constants.windowID, "line": index ?? NSNull()])
        }
        guard playbackState == "playing", let next = document.nextLineTime(after: position) else { return }
        let delay = max(Constants.timerLead, next - position)
        let work = DispatchWorkItem { [weak self] in
            self?.lineTimer = nil
            self?.updateSyncedLine(minPosition: next)
        }
        lineTimer = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelTimer() {
        lineTimer?.cancel()
        lineTimer = nil
    }

    private func cancelWork() {
        generation += 1
        lookupTask?.cancel()
        lookupTask = nil
        cancelTimer()
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

LyricsPlugin().run()
