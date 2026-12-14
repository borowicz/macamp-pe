import Foundation
import AVFoundation
import MacAmpObjC

extension AudioEngine {
    // MARK: - Internet Radio

    /// Opens (or re-opens) the network connection for `streamURL` and starts feeding the decoder.
    func startStreamSession() {
        guard let url = streamURL else { return }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        icySession?.stop()
        streamSessionToken += 1
        let token = streamSessionToken
        streamNeedsRestart = false

        // HLS (a .m3u8 left after resolving playlists) is read segment by segment; everything else is one ICY connection
        let session: RadioStreamSession = url.pathExtension.lowercased() == "m3u8" ? HLSStreamSession(url: url) : ICYStreamSession(url: url)
        icySession = session

        session.onMetadataUpdate = { [weak self] artist, title, bitrate, sampleRate, isSong in
            guard let self, self.streamSessionToken == token else { return }
            // A song's title comes with the audio at the stream's live edge; the seconds queued before it (stations
            // send 3–17 s at once on connect) play first, so the title shows when its song is heard
            let delay = isSong && self.isStreamNodeStarted ? self.streamBufferedSeconds : 0
            // A reconnect keeps the queued audio playing, so only a new station or Stop drops the title
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.streamURL == url else { return }
                self.updateCurrentMetadata(title: title, artist: artist, bitrate: bitrate, sampleRate: sampleRate)
                self.onMetadataUpdate?(artist, title, bitrate, sampleRate, isSong)
            }
        }

        if streamPlayer == nil {
            // Decoder lives on the session's serial delegate queue
            final class DecoderBox { var decoder: StreamDecoder?; var failed = false }
            let box = DecoderBox()
            session.onAudioData = { [weak self, weak session] data in
                guard !box.failed else { return }
                if box.decoder == nil {
                    let contentType = session?.contentType
                    guard StreamDecoder.canDecode(contentType: contentType),
                          let decoder = try? StreamDecoder(contentType: contentType) else {
                        box.failed = true
                        DispatchQueue.main.async { self?.fallBackToAVPlayer(token: token) }
                        return
                    }
                    decoder.onFormatReady = { format in
                        DispatchQueue.main.async { self?.connectStreamNode(format: format, token: token) }
                    }
                    decoder.onBuffer = { buffer in
                        DispatchQueue.main.async { self?.scheduleStreamBuffer(buffer, token: token) }
                    }
                    box.decoder = decoder
                }
                do {
                    try box.decoder?.feed(data)
                } catch {
                    box.failed = true
                    DispatchQueue.main.async { self?.fallBackToAVPlayer(token: token) }
                }
            }
        }

        session.onFinished = { [weak self] error in
            DispatchQueue.main.async { self?.handleStreamFinished(error: error, token: token) }
        }
        session.start()

        if streamPlayer == nil && status == .playing {
            onStreamEvent?(AppConstants.Audio.bufferingMessage)
        }
    }

    private func connectStreamNode(format: AVAudioFormat, token: Int) {
        guard token == streamSessionToken else { return }
        if streamFormat != format {
            // A different format can't be appended to buffers already queued on the node
            resetStreamNode()
            MacAmpObjC.disconnectOutput(in: engine, node: streamNode)
            _ = MacAmpObjC.connect(in: engine, from: streamNode, to: sourceMixer, fromBus: AudioNodeBus.main, toBus: AudioNodeBus.stream, format: format)
            streamFormat = format
        }
    }

    private func scheduleStreamBuffer(_ buffer: AVAudioPCMBuffer, token: Int) {
        guard token == streamSessionToken, streamFormat == buffer.format else { return }
        reconnectAttempts = 0
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        let nodeToken = streamNodeToken
        let scheduled = MacAmpObjC.scheduleBuffer(on: streamNode, buffer: buffer) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.streamNodeToken == nodeToken else { return }
                self.streamBufferedSeconds = max(0, self.streamBufferedSeconds - seconds)
            }
        }
        if scheduled {
            streamBufferedSeconds += seconds
        }
        startStreamNodeIfReady()
    }

    func startStreamNodeIfReady() {
        guard status == .playing, !isStreamNodeStarted, streamBufferedSeconds >= AudioEngine.streamPrebufferSeconds else { return }
        guard ensureEngineRunning() else {
            stopInternal(fade: false)
            onStreamEvent?(AppConstants.Audio.outputUnavailableMessage)
            return
        }
        guard MacAmpObjC.play(streamNode) else { return }
        isStreamNodeStarted = true
        fadeInFromSilence()
    }

    /// Drops everything queued on streamNode.
    func resetStreamNode() {
        streamNodeToken += 1
        MacAmpObjC.stop(streamNode)
        streamBufferedSeconds = 0
        isStreamNodeStarted = false
    }

    func teardownStream() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        streamSessionToken += 1
        icySession?.stop()
        icySession = nil
        streamPlayer?.pause()
        streamPlayer = nil
        resetStreamNode()
        streamURL = nil
        streamElapsed = 0
        streamNeedsRestart = false
    }

    private func handleStreamFinished(error: Error?, token: Int) {
        guard token == streamSessionToken, isStreaming else { return }
        guard status == .playing else {
            // Connection ended before Play (between load() and play()) or while paused: reconnect on play()
            streamNeedsRestart = true
            return
        }

        guard reconnectAttempts < AudioEngine.maxReconnectAttempts else {
            print("AudioEngine: stream lost after \(reconnectAttempts) reconnect attempts")
            onStreamEvent?(AppConstants.Audio.streamLostMessage)
            stopInternal(fade: false)
            return
        }
        reconnectAttempts += 1
        onStreamEvent?(AppConstants.Audio.reconnectingMessage(reconnectAttempts, AudioEngine.maxReconnectAttempts))
        // Buffered audio keeps playing while we wait; the new session appends to the same node
        let work = DispatchWorkItem { [weak self] in
            guard let self, token == self.streamSessionToken, self.status == .playing else { return }
            self.startStreamSession()
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + AudioEngine.reconnectDelay, execute: work)
    }

    /// Ogg Vorbis, fMP4 / encrypted HLS and other formats the decoder can't take: play via AVPlayer (bypasses EQ/DSP/visualizer).
    private func fallBackToAVPlayer(token: Int) {
        guard token == streamSessionToken, let url = streamURL, streamPlayer == nil else { return }
        print("AudioEngine: stream format not decodable in-engine, falling back to AVPlayer")
        resetStreamNode()
        // Keep the ICY session for metadata only
        icySession?.onAudioData = nil
        let player = AVPlayer(url: url)
        player.volume = engine.mainMixerNode.outputVolume
        streamPlayer = player
        if status == .playing {
            player.play()
        }
    }

    /// Radio time counts only while sound comes out: not while connecting, prebuffering or reconnecting with nothing left
    private var isStreamAudible: Bool {
        if let player = streamPlayer { return player.timeControlStatus == .playing }
        return isStreamNodeStarted && streamBufferedSeconds > 0
    }

    func startStreamTimer() {
        playbackTimer?.invalidate()
        let timer = Timer(timeInterval: AppConstants.Audio.streamTimerInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard self.status == .playing, self.isStreamAudible else { return }
            self.streamElapsed += AppConstants.Audio.streamTimerInterval
            self.onTimeUpdate?(self.streamElapsed)
        }
        timer.tolerance = AppConstants.Audio.streamTimerTolerance
        RunLoop.main.add(timer, forMode: .common)
        playbackTimer = timer
    }
}
