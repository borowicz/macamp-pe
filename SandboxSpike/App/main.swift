import AppKit
import SwiftUI

private enum ProbeConstants {
    static let serviceName = "com.macamp.sandbox-spike.ResourceProbeService"
}

@MainActor
final class ProbeModel: ObservableObject {
    @Published var report = "Choose a directory with at least one regular file. The app will pass a temporary bookmark to the XPC service."

    private var connection: NSXPCConnection?

    private var persistentBookmarkURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("MacAmpSandboxSpike/persistent-folder.bookmark")
    }

    func savePersistentReadOnlyBookmark() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder for a persistent bookmark"
        panel.message = "This creates an app-scoped read-only bookmark which survives app relaunch."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }

        do {
            let options: URL.BookmarkCreationOptions = [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
            let bookmark = try selectedURL.bookmarkData(
                options: options,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            try FileManager.default.createDirectory(
                at: persistentBookmarkURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try bookmark.write(to: persistentBookmarkURL, options: .atomic)
            report = "Saved an app-scoped read-only bookmark inside the app container. Quit and relaunch the spike, then resolve it to verify persistence."
        } catch {
            report = "Could not save the persistent bookmark:\n\(error)"
        }
    }

    func resolvePersistentReadOnlyBookmark() {
        do {
            let bookmark = try Data(contentsOf: persistentBookmarkURL)
            var isStale = false
            let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
            let resolvedURL = try URL(
                resolvingBookmarkData: bookmark,
                options: options,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            guard resolvedURL.startAccessingSecurityScopedResource() else {
                report = "The bookmark resolved, but startAccessingSecurityScopedResource() was denied."
                return
            }
            defer { resolvedURL.stopAccessingSecurityScopedResource() }

            let entries = try FileManager.default.contentsOfDirectory(
                at: resolvedURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )

            if isStale {
                let refreshed = try resolvedURL.bookmarkData(
                    options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                try refreshed.write(to: persistentBookmarkURL, options: .atomic)
            }

            report = """
            Persistent app-scoped bookmark
            ------------------------------
            Resolved: yes
            startAccessingSecurityScopedResource: yes
            Bookmark stale: \(isStale)
            Directory entries: \(entries.count)
            Bookmark refresh: \(isStale ? "updated" : "not needed")
            """
        } catch {
            report = "Could not resolve the persistent bookmark:\n\(error)"
        }
    }

    func run() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder for the sandbox probe"
        panel.message = "The XPC service will list the folder and test staged file access."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }

        do {
            // The OpenPanel grant is temporary. A plain bookmark transfers that grant to the XPC process.
            // It is intentionally not a persistent security-scoped bookmark.
            let bookmark = try selectedURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            selectedURL.stopAccessingSecurityScopedResource()
            inspect(bookmark)
        } catch {
            report = "Could not create an interprocess bookmark:\n\(error)"
        }
    }

    private func inspect(_ bookmark: Data) {
        connection?.invalidate()

        let connection = NSXPCConnection(serviceName: ProbeConstants.serviceName)
        connection.remoteObjectInterface = NSXPCInterface(with: ResourceProbeXPCProtocol.self)
        connection.invalidationHandler = { [weak self, weak connection] in
            guard let connection else { return }
            Task { @MainActor in
                if self?.connection === connection {
                    self?.connection = nil
                }
            }
        }
        connection.resume()
        self.connection = connection
        report = "Connected to the sandboxed XPC service. Running the probe…"

        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self] error in
            Task { @MainActor in
                self?.report = "XPC connection failed:\n\(error)"
                connection.invalidate()
            }
        }) as? ResourceProbeXPCProtocol else {
            report = "Could not create the XPC proxy."
            connection.invalidate()
            return
        }

        proxy.inspectFolder(bookmark) { [weak self] result in
            Task { @MainActor in
                self?.report = result
                connection.invalidate()
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var model = ProbeModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MacAmp App Sandbox Spike")
                .font(.title2.weight(.semibold))
            Text("A minimal sandboxed app passes a temporary folder bookmark to a separately sandboxed XPC service. The service stages one file into its own container before invoking a child process.")
                .foregroundStyle(.secondary)
            Button("Choose folder and run XPC probe", action: model.run)
                .keyboardShortcut(.defaultAction)
            HStack {
                Button("Save persistent read-only bookmark", action: model.savePersistentReadOnlyBookmark)
                Button("Resolve saved bookmark", action: model.resolvePersistentReadOnlyBookmark)
            }
            Divider()
            ScrollView {
                Text(model.report)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(22)
        .frame(minWidth: 620, minHeight: 420)
    }
}

@main
struct MacAmpSandboxSpikeApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
