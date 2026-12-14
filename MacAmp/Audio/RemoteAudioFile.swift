import Foundation
import AVFoundation
import AudioToolbox
import MacAmpObjC

/// What the file player plays: a local `AVAudioFile`, or a file read over the network (`RemoteAudioFile`)
protocol PlaybackSource: AnyObject {
    var processingFormat: AVAudioFormat { get }
    var length: AVAudioFramePosition { get }
}

extension AVAudioFile: PlaybackSource {}

public enum RemoteReadError: LocalizedError, Equatable {
    /// The server sends the whole file for a Range request: no seeking, so the track is downloaded instead
    case noRanges
    case http(Int)
    case timedOut
    case closed
    case unreadable(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .noRanges: return "The server can't send parts of a file"
        case .http(let code): return "Server answered HTTP \(code)"
        case .timedOut: return "The server stopped answering"
        case .closed: return "Closed"
        case .unreadable: return "Can't read this file over the network"
        }
    }
}

/// A file on an HTTP server read in blocks with Range requests and kept in memory only, never on disk
/// (VLC's http access with its prefetch filter, simplified): a read waits for the blocks it needs, the next ones are
/// fetched ahead of it, a dropped request is retried, and the oldest blocks are dropped past a few megabytes.
final class RemoteByteSource {
    static let blockSize: Int64 = 256 << 10
    /// Do not trust a remote server to advertise an effectively unbounded media file.
    static let maxFileSize: Int64 = 1 << 40
    /// Blocks fetched ahead of the last read (2 MB): seconds of FLAC, a minute of MP3
    static let readAhead: Int64 = 8
    /// At most this many read-ahead requests at once, so a small NAS isn't flooded
    static let parallelReadAhead = 2
    /// Blocks kept in memory (12 MB); the first one (headers) always stays
    static let maxBlocks = 48
    static let attempts = 3
    static let retryDelay: TimeInterval = 0.5
    static let timeout: TimeInterval = 20

    private let request: URLRequest
    private let session: URLSession
    private let condition = NSCondition()
    // Guarded by `condition`
    private var knownSize: Int64?
    private var blocks: [Int64: Data] = [:]
    private var recent: [Int64] = []
    private var loading: [Int64: Task<Void, Never>] = [:]
    private var prefetching: Set<Int64> = []
    private var errors: [Int64: Error] = [:]
    private var closed = false
    /// Bytes received from the server (for tests and the log)
    private(set) var bytesFetched: Int64 = 0

    init(request: URLRequest, session: URLSession = MacAmpNetwork.session) {
        self.request = request
        self.session = session
    }

    /// Fetches the first block and learns the file's size; call off the main thread
    func open() throws {
        _ = try block(0)
    }

    var size: Int64 { condition.withLock { knownSize ?? 0 } }

    /// Copies up to `count` bytes at `offset` into `buffer`, waiting for the network; fewer at the end of the file
    func read(at offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws -> Int {
        guard offset >= 0, count > 0 else { return 0 }
        let (requestedEnd, overflow) = offset.addingReportingOverflow(Int64(count))
        let end = min(size, overflow ? Int64.max : requestedEnd)
        guard offset < end else { return 0 }
        var position = offset
        var copied = 0
        while position < end {
            let index = position / Self.blockSize
            let data = try block(index)
            let start = Int(position - index * Self.blockSize)
            let n = min(data.count - start, Int(end - position))
            guard n > 0 else { break }
            data.withUnsafeBytes { buffer.advanced(by: copied).copyMemory(from: $0.baseAddress!.advanced(by: start), byteCount: n) }
            copied += n
            position += Int64(n)
        }
        if end > offset { readAhead(after: (end - 1) / Self.blockSize) }
        return copied
    }

    func close() {
        condition.withLock {
            closed = true
            loading.values.forEach { $0.cancel() }
            loading = [:]
            blocks = [:]
            condition.broadcast()
        }
    }

    // MARK: Blocks

    private func block(_ index: Int64) throws -> Data {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(Self.timeout)
        while true {
            if closed { throw RemoteReadError.closed }
            if let data = blocks[index] {
                recent.removeAll { $0 == index }
                recent.append(index)
                return data
            }
            if let error = errors.removeValue(forKey: index) { throw error }
            if loading[index] == nil { startLoading(index) }
            prefetching.remove(index) // someone waits for it now
            if !condition.wait(until: deadline) { throw RemoteReadError.timedOut }
        }
    }

    private func readAhead(after index: Int64) {
        condition.withLock {
            guard !closed, let size = knownSize else { return }
            var next = index + 1
            while next <= index + Self.readAhead, next * Self.blockSize < size, prefetching.count < Self.parallelReadAhead {
                if blocks[next] == nil, loading[next] == nil {
                    prefetching.insert(next)
                    startLoading(next)
                }
                next += 1
            }
        }
    }

    /// Call with the lock held
    private func startLoading(_ index: Int64) {
        loading[index] = Task.detached(priority: .userInitiated) { [weak self] in
            var lastError: Error = RemoteReadError.timedOut
            for attempt in 0..<Self.attempts {
                guard let self, !Task.isCancelled else { return }
                do {
                    let data = try await self.fetch(index)
                    self.finish(index, data: data, error: nil)
                    return
                } catch RemoteReadError.noRanges {
                    lastError = RemoteReadError.noRanges
                    break
                } catch {
                    lastError = error
                    if Task.isCancelled { return }
                    try? await Task.sleep(nanoseconds: UInt64(Self.retryDelay * Double(attempt + 1) * 1_000_000_000))
                }
            }
            self?.finish(index, data: nil, error: lastError)
        }
    }

    private func finish(_ index: Int64, data: Data?, error: Error?) {
        condition.withLock {
            loading[index] = nil
            prefetching.remove(index)
            guard !closed else { return }
            if let data {
                blocks[index] = data
                recent.append(index)
                bytesFetched += Int64(data.count)
                while blocks.count > Self.maxBlocks, let oldest = recent.first(where: { $0 != 0 }) {
                    recent.removeAll { $0 == oldest }
                    blocks[oldest] = nil
                }
            } else if let error {
                errors[index] = error
            }
            condition.broadcast()
        }
    }

    private func fetch(_ index: Int64) async throws -> Data {
        guard index >= 0 else { throw RemoteReadError.noRanges }
        let start = index * Self.blockSize
        let size = condition.withLock { knownSize }
        let end = min(size ?? Int64.max, start + Self.blockSize) - 1
        var request = request
        request.timeoutInterval = Self.timeout
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw RemoteReadError.http(0)
        }

        let expectedLength: Int64?
        switch http.statusCode {
        case 206:
            guard let range = Self.parseContentRange(http.value(forHTTPHeaderField: "Content-Range")),
                  range.start == start,
                  range.end == min(range.total - 1, start + Self.blockSize - 1),
                  size == nil || range.total == size else {
                bytes.task.cancel()
                throw RemoteReadError.noRanges
            }
            expectedLength = range.end - range.start + 1
        case 200 where index == 0:
            // Some small servers ignore Range; accept only a complete file that fits in one block.
            guard http.expectedContentLength < 0 || http.expectedContentLength <= Self.blockSize else {
                bytes.task.cancel()
                throw RemoteReadError.noRanges
            }
            expectedLength = http.expectedContentLength >= 0 ? http.expectedContentLength : nil
        case 200:
            bytes.task.cancel()
            throw RemoteReadError.noRanges
        default:
            bytes.task.cancel()
            throw RemoteReadError.http(http.statusCode)
        }

        let maximumBytes = expectedLength ?? Self.blockSize
        var data = Data()
        data.reserveCapacity(Int(maximumBytes))
        for try await byte in bytes {
            guard Int64(data.count) < maximumBytes else {
                bytes.task.cancel()
                throw RemoteReadError.noRanges
            }
            data.append(byte)
        }
        guard expectedLength == nil || Int64(data.count) == expectedLength else { throw RemoteReadError.noRanges }
        condition.withLock {
            if http.statusCode == 200 { knownSize = Int64(data.count) }
            else if knownSize == nil, let total = Self.parseContentRange(http.value(forHTTPHeaderField: "Content-Range"))?.total {
                knownSize = total
            }
        }
        return data
    }

    /// Parses a single byte range, for example "bytes 0-262143/7056044".
    static func parseContentRange(_ contentRange: String?) -> (start: Int64, end: Int64, total: Int64)? {
        guard let contentRange else { return nil }
        let parts = contentRange.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bytes" else { return nil }
        let rangeAndTotal = String(parts[1]).split(separator: "/", omittingEmptySubsequences: false)
        guard rangeAndTotal.count == 2,
              let total = Int64(rangeAndTotal[1].trimmingCharacters(in: .whitespaces)),
              total > 0, total <= maxFileSize else { return nil }
        let bounds = rangeAndTotal[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2,
              let start = Int64(bounds[0].trimmingCharacters(in: .whitespaces)),
              let end = Int64(bounds[1].trimmingCharacters(in: .whitespaces)),
              start >= 0, end >= start, end < total else { return nil }
        return (start, end, total)
    }
}

/// A network file decoded by Core Audio as it is read (`AudioFileOpenWithCallbacks` + `ExtAudioFile` over
/// `RemoteByteSource`): real length, exact seeking, EQ and the visualizer as for a local file, nothing on disk.
/// The engine schedules it through `schedule(on:...)` the way it schedules a segment of an `AVAudioFile`.
/// shortcut: an MP3 without a Xing / Info header is read through once on open (Core Audio counts its frames; memory only),
/// a second or so on a home network; estimate the length from the bitrate if long untagged mixes are slow to start.
final class RemoteAudioFile: PlaybackSource {
    /// Types Core Audio decodes itself; others (Ogg, APE, WMA, DSF...) go through the converter plug-in, which needs the whole file
    static let streamableTypes: [String: AudioFileTypeID] = [
        "mp3": kAudioFileMP3Type, "mp2": kAudioFileMP2Type, "m4a": kAudioFileM4AType, "m4b": kAudioFileM4AType,
        "mp4": kAudioFileMPEG4Type, "aac": kAudioFileAAC_ADTSType, "flac": kAudioFileFLACType,
        "wav": kAudioFileWAVEType, "aif": kAudioFileAIFFType, "aiff": kAudioFileAIFFType, "aifc": kAudioFileAIFCType,
        "caf": kAudioFileCAFType,
    ]
    /// Frames per scheduled buffer (~0.37 s at 44.1 kHz)
    static let chunkFrames: AVAudioFrameCount = 16_384
    /// Buffers decoded ahead of what is heard (~9 s): rides out a slow moment of the network
    static let buffersAhead = 24
    /// Buffers ready before the node (re)starts, after a seek or running dry (~1 s)
    static let primeBuffers = 3

    let processingFormat: AVAudioFormat
    let length: AVAudioFramePosition
    /// kbps as Core Audio reports it, 0 if unknown
    let bitrate: Int
    let artist: String
    let title: String
    let source: RemoteByteSource
    private let fileID: AudioFileID
    private let extFile: ExtAudioFileRef
    /// Every ExtAudioFile call runs here, one feed at a time
    private let queue = DispatchQueue(label: "MacAmp.RemoteAudioFile", qos: .userInitiated)

    /// Opens the file over the network (headers only), off the main thread
    static func open(_ request: URLRequest, type: String) async throws -> RemoteAudioFile {
        let source = RemoteByteSource(request: request)
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try source.open()
                return try RemoteAudioFile(source: source, type: type)
            }.value
        } onCancel: {
            source.close()
        }
    }

    private init(source: RemoteByteSource, type: String) throws {
        self.source = source
        let client = Unmanaged.passUnretained(source).toOpaque()
        var id: AudioFileID?
        var status = AudioFileOpenWithCallbacks(client, Self.readProc, nil, Self.sizeProc, nil, Self.streamableTypes[type] ?? 0, &id)
        guard status == noErr, let id else { source.close(); throw RemoteReadError.unreadable(status) }
        var ext: ExtAudioFileRef?
        status = ExtAudioFileWrapAudioFileID(id, false, &ext)
        guard status == noErr, let ext else { AudioFileClose(id); source.close(); throw RemoteReadError.unreadable(status) }
        fileID = id
        extFile = ext

        var fileFormat = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileDataFormat, &size, &fileFormat)
        guard fileFormat.mSampleRate > 0, fileFormat.mChannelsPerFrame > 0,
              let client = AVAudioFormat(standardFormatWithSampleRate: fileFormat.mSampleRate, channels: fileFormat.mChannelsPerFrame) else {
            ExtAudioFileDispose(ext); AudioFileClose(id); source.close()
            throw RemoteReadError.unreadable(kAudioFileUnsupportedDataFormatError)
        }
        var clientFormat = client.streamDescription.pointee
        status = ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientFormat)
        guard status == noErr else { ExtAudioFileDispose(ext); AudioFileClose(id); source.close(); throw RemoteReadError.unreadable(status) }
        processingFormat = client

        var frames: Int64 = 0
        size = UInt32(MemoryLayout<Int64>.size)
        ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileLengthFrames, &size, &frames)
        length = frames

        var rate: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        bitrate = AudioFileGetProperty(id, kAudioFilePropertyBitRate, &size, &rate) == noErr ? Int(rate / 1000) : 0

        var info: Unmanaged<CFDictionary>?
        size = UInt32(MemoryLayout<CFDictionary?>.size)
        let tags = AudioFileGetProperty(id, kAudioFilePropertyInfoDictionary, &size, &info) == noErr
            ? (info?.takeRetainedValue() as? [String: Any]) ?? [:] : [:]
        artist = TextEncoding.repairCyrillic(tags[kAFInfoDictionary_Artist] as? String ?? "")
        title = TextEncoding.repairCyrillic(tags[kAFInfoDictionary_Title] as? String ?? "")
    }

    deinit {
        ExtAudioFileDispose(extFile)
        AudioFileClose(fileID)
        source.close()
    }

    private static let readProc: AudioFile_ReadProc = { client, position, count, buffer, actual in
        let source = Unmanaged<RemoteByteSource>.fromOpaque(client).takeUnretainedValue()
        do {
            actual.pointee = UInt32(try source.read(at: position, count: Int(count), into: buffer))
            return noErr
        } catch {
            actual.pointee = 0
            return kAudioFileUnspecifiedError
        }
    }

    private static let sizeProc: AudioFile_GetSizeProc = { client in
        Unmanaged<RemoteByteSource>.fromOpaque(client).takeUnretainedValue().size
    }

    // MARK: Feeding a player node

    /// One run of decoding into a node; `cancel()` ends it (the node was stopped or rescheduled)
    final class Feed {
        private let lock = NSLock()
        private var cancelled = false
        private var pending = 0
        private var finished = false
        private var starved = true
        fileprivate let credits = DispatchSemaphore(value: RemoteAudioFile.buffersAhead)

        var isCancelled: Bool { lock.withLock { cancelled } }

        func cancel() {
            lock.withLock { cancelled = true }
            credits.signal()
        }

        /// A buffer went to the node; true when the node may (re)start: enough is queued, or there is nothing more to come
        fileprivate func scheduled(last: Bool) -> Bool {
            lock.withLock {
                pending += 1
                finished = finished || last
                guard starved, pending >= RemoteAudioFile.primeBuffers || finished else { return false }
                starved = false
                return true
            }
        }

        /// A buffer was heard: .done after the last one, .starved when the network fell behind
        fileprivate func played() -> PlayedState {
            let state: PlayedState = lock.withLock {
                pending -= 1
                if cancelled || pending > 0 { return .playing }
                if finished { return .done }
                starved = true
                return .starved
            }
            credits.signal()
            return state
        }

        /// The range ended early (end of file, read error): nothing more will come. Whether to start the node with what
        /// is queued, and whether the track is already over (nothing queued at all)
        fileprivate func endEarly() -> (ready: Bool, done: Bool) {
            lock.withLock {
                finished = true
                if cancelled { return (false, false) }
                if pending == 0 { return (true, true) }
                guard starved else { return (false, false) }
                starved = false
                return (true, false)
            }
        }
    }

    fileprivate enum PlayedState { case playing, starved, done }

    /// Decodes frames [start, start + frames) and schedules them on `node` a few seconds ahead of playback.
    /// `ready`: enough is queued, the node can play; `starved`: it ran dry mid-way (network), pause it until `ready`;
    /// `done`: the last frame was heard; `failed`: the network gave up (`done` follows once the queued audio is heard).
    /// All of them come on an arbitrary thread.
    func schedule(on node: AVAudioPlayerNode, from start: AVAudioFramePosition, frames: AVAudioFrameCount,
                  ready: @escaping () -> Void, starved: @escaping () -> Void,
                  done: @escaping () -> Void, failed: @escaping (Error) -> Void) -> Feed {
        let feed = Feed()
        let format = processingFormat
        queue.async { [self] in
            var status = ExtAudioFileSeek(extFile, start)
            var remaining = frames
            while status == noErr, remaining > 0 {
                feed.credits.wait()
                if feed.isCancelled { return }
                let want = min(Self.chunkFrames, remaining)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: want) else { break }
                buffer.frameLength = want // the buffer list's byte sizes follow frameLength
                var got = want
                status = ExtAudioFileRead(extFile, &got, buffer.mutableAudioBufferList)
                if feed.isCancelled { return }
                guard status == noErr, got > 0 else { break }
                buffer.frameLength = got
                remaining -= min(remaining, got)
                let last = remaining == 0
                let queued = MacAmpObjC.scheduleBuffer(on: node, buffer: buffer) {
                    switch feed.played() {
                    case .playing: break
                    case .starved: starved()
                    case .done: done()
                    }
                }
                guard queued else { break }
                if feed.scheduled(last: last) { ready() }
            }
            guard remaining > 0, !feed.isCancelled else { return }
            if status != noErr { failed(RemoteReadError.unreadable(status)) }
            // Shorter than its length said, or the network gave up: end with what is queued
            let end = feed.endEarly()
            if end.ready { ready() }
            if end.done { done() }
        }
        return feed
    }
}
