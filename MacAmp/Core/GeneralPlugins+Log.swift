import Foundation

/// Appends plug-in lifecycle, stderr, and `error` lines to `~/Library/Logs/MacAmp/Plug-ins/<id>.log`.
/// Writes run on a dedicated background queue with no timers and a single `.1` rotation at `maxBytes`.
final class GeneralPluginLog: @unchecked Sendable {
    enum Constants {
        /// Rotate `<id>.log` to `<id>.log.1` when a write would exceed 512 KiB
        static let maxBytes = 512 * 1024
    }

    static let shared = GeneralPluginLog()

    private let root: URL
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "MacAmp.GeneralPlugin.log", qos: .utility)

    init(root: URL = GeneralPluginLog.defaultRoot, maxBytes: Int = Constants.maxBytes) {
        self.root = root
        self.maxBytes = maxBytes
    }

    static var defaultRoot: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/MacAmp/Plug-ins", isDirectory: true)
    }

    static func sanitizedFileName(for pluginID: String) -> String {
        let cleaned = pluginID.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let base = (cleaned.isEmpty || cleaned == "." || cleaned == "..") ? "plugin" : cleaned
        return "\(base).log"
    }

    func fileURL(for pluginID: String) -> URL {
        root.appendingPathComponent(Self.sanitizedFileName(for: pluginID))
    }

    func rotatedFileURL(for pluginID: String) -> URL {
        root.appendingPathComponent(Self.sanitizedFileName(for: pluginID) + ".1")
    }

    func hasLog(for pluginID: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: pluginID).path)
    }

    func append(_ message: String, for pluginID: String) {
        let timestamp = Self.timestamp()
        let lines = message.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "[\(timestamp)] \($0)\n" }
            .joined()
        let payload = Data(lines.utf8)
        let target = fileURL(for: pluginID)
        let rotated = rotatedFileURL(for: pluginID)
        let folder = root
        let limit = maxBytes

        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            if fm.fileExists(atPath: target.path) {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            }
            if let attrs = try? fm.attributesOfItem(atPath: target.path),
               let size = attrs[.size] as? Int,
               size + payload.count > limit {
                try? fm.removeItem(at: rotated)
                try? fm.moveItem(at: target, to: rotated)
            }
            if !fm.fileExists(atPath: target.path) {
                fm.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            if let handle = try? FileHandle(forWritingTo: target) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: payload)
            }
        }
    }

    func flush() {
        queue.sync {}
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}
