import Foundation
import Darwin

final class ResourceProbeService: NSObject, ResourceProbeXPCProtocol {
    func inspectFolder(_ bookmark: Data, reply: @escaping (String) -> Void) {
        do {
            var isStale = false
            let folderURL = try URL(
                resolvingBookmarkData: bookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            let started = folderURL.startAccessingSecurityScopedResource()
            defer {
                if started {
                    folderURL.stopAccessingSecurityScopedResource()
                }
            }

            guard started else {
                reply("XPC service could not start scoped access to the selected folder.")
                return
            }

            let entries = try FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )
            let parentURL = folderURL.deletingLastPathComponent()
            let parentProbe: String
            do {
                _ = try FileManager.default.contentsOfDirectory(
                    at: parentURL,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                parentProbe = "PARENT_ACCESS_ALLOWED"
            } catch {
                parentProbe = "PARENT_ACCESS_DENIED"
            }

            guard let source = entries.first(where: { url in
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }) else {
                reply("""
                XPC folder probe
                ----------------
                Scoped access: yes
                Directory entries: \(entries.count)
                Parent directory probe: \(parentProbe)
                No regular file found for child-process check.
                Bookmark stale: \(isStale)
                """)
                return
            }

            let sourceValues = try source.resourceValues(forKeys: [.fileSizeKey])
            let sampleLimit = 64 * 1024
            let sourceHandle = try FileHandle(forReadingFrom: source)
            defer { try? sourceHandle.close() }
            let sample = try sourceHandle.read(upToCount: sampleLimit) ?? Data()

            let stagingDirectory = try serviceStagingDirectory()
            let stagedURL = stagingDirectory.appendingPathComponent("sandbox-probe-sample.bin")
            try sample.write(to: stagedURL, options: .atomic)

            let childURL = try childExecutableURL()
            let originalResult = runChild(childURL, reading: source)
            let stagedResult = runChild(childURL, reading: stagedURL)

            reply("""
            XPC folder probe
            ----------------
            Scoped access: yes
            Directory entries: \(entries.count)
            Parent directory probe: \(parentProbe)
            Sample source size: \(sourceValues.fileSize ?? -1)
            Staged bytes: \(sample.count) (maximum \(sampleLimit))
            Child original read: \(originalResult)
            Child staged read: \(stagedResult)
            Bookmark stale: \(isStale)
            """)
        } catch {
            reply("XPC probe failed: \(error)")
        }
    }

    private func serviceStagingDirectory() throws -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent("MacAmpSandboxSpike/Staging", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    private func childExecutableURL() throws -> URL {
        guard let executableURL = Bundle.main.executableURL else {
            throw ProbeError.childExecutableMissing
        }
        let childURL = executableURL.deletingLastPathComponent().appendingPathComponent("SandboxProbeChild")
        guard FileManager.default.isExecutableFile(atPath: childURL.path) else {
            throw ProbeError.childExecutableMissing
        }
        return childURL
    }

    private func runChild(_ childURL: URL, reading fileURL: URL) -> String {
        let process = Process()
        process.executableURL = childURL
        process.arguments = [fileURL.path]

        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        do {
            try process.run()
            process.waitUntilExit()
            let stdout = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let stderr = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return "exit=\(process.terminationStatus); \((stdout + stderr).trimmingCharacters(in: .whitespacesAndNewlines))"
        } catch {
            return "launch failed: \(error)"
        }
    }
}

private enum ProbeError: Error {
    case childExecutableMissing
}

final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ResourceProbeXPCProtocol.self)
        connection.exportedObject = ResourceProbeService()
        connection.resume()
        return true
    }
}

let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
RunLoop.current.run()
