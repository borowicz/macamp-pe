import Foundation

/// `playlist.read`: the whole playlist, sent only to plug-ins that require it (it can be thousands of entries) when
/// they start, on `get`, and once its changes settle.
extension GeneralPluginHost {
    private var playlistReaders: [String] {
        processes.keys.filter { plugins[$0]?.requires.contains(Constants.playlistCapability) == true }
    }

    /// Called on every change to the playlist; the event goes out once, `playlistDelay` after the first of a burst
    func playlistChanged() {
        guard !playlistScheduled, !playlistReaders.isEmpty else { return }
        playlistScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.playlistDelay) { [weak self] in
            guard let self else { return }
            playlistScheduled = false
            let readers = playlistReaders
            guard !readers.isEmpty else { return }
            for id in readers {
                guard let plugin = plugins[id], let process = processes[id] else { continue }
                process.send(playlistEvent(for: plugin))
            }
        }
    }

    func sendPlaylist(to id: String) {
        guard playlistReaders.contains(id) else { return }
        guard let plugin = plugins[id] else { return }
        processes[id]?.send(playlistEvent(for: plugin))
    }

    private func playlistEvent(for plugin: PluginManager.General) -> [String: Any] {
        let requires = Set(plugin.requires)
        return ["event": "playlist", "tracks": actions.playlist().map {
            trackFields($0, api: plugin.api, requires: requires, includeMetadata: true)
        }]
    }
}
