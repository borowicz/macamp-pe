import SwiftUI
import AppKit

extension PreferencesView {
    // MARK: - Section 6: Skins
    // MARK: - Skins (docs/UI-screens/pref-skins.png)
    /// Inside a group box that fills the page (Input plug-ins, Skins, Bookmarks), as in 2.95: the list takes what the rest leaves,
    /// only it scrolls, and the page ends level with the tree
    static let fullPageHeight: CGFloat = 358

    var skinsSection: some View {
        Win32GroupBox("Skins") {
            VStack(alignment: .leading, spacing: 4) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        skinRow(AppConstants.Skins.baseTitle, url: nil)
                        if let hd = SkinManager.shared.baseHDSkinURL { skinRow(AppConstants.Skins.baseHDTitle, url: hd) }
                        ForEach(viewModel.installedSkins, id: \.self) { url in skinRow(SkinManager.listName(for: url), url: url) }
                    }
                    .padding(2) // the same inset as the plug-in lists
                    .overlayScrollers()
                }
                .frame(maxHeight: .infinity)
                .background(Color.white)
                .win32Sunken()
                ScrollView {
                    Text(skinDescription)
                        .font(.system(size: 11))
                        .foregroundColor(Win32Colors.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(3)
                        .textSelection(.enabled)
                        .overlayScrollers()
                }
                .frame(height: 64)
                .background(Win32Colors.dialogBg)
                .win32Sunken()
                HStack(spacing: 8) {
                    Win32Button("Set skins directory...", width: nil) { viewModel.chooseSkinsDirectory() }
                    Win32Checkbox("Random skin on play", isOn: setting(\.randomSkinOnPlay))
                    Spacer()
                }
                HStack {
                    Spacer()
                    Button("Get more skins") { PlayerCoordinator.shared.handleGetMoreSkins() }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }
            }
            .frame(height: Self.fullPageHeight)
        }
        .task(id: viewModel.selectedSkinURL) {
            let url = viewModel.selectedSkinURL
            skinDescription = await Task.detached { SkinManager.skinDescription(of: url) }.value
        }
    }

    private func skinRow(_ title: String, url: URL?) -> some View {
        let selected = viewModel.selectedSkinURL?.path == url?.path
        // A button, as PluginListBox's rows: it takes the first click on an inactive Preferences
        return Button { viewModel.selectSkin(url: url) } label: {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(selected ? .white : Win32Colors.text)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 15, alignment: .leading)
                .background(selected ? Win32Colors.selectionHighlight : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Setup ▸ File types (Winamp "File type setup")
/// Winamp's Bookmarks page: the list with Edit / Remove / Open / Enqueue below it (double-click opens).
struct BookmarksSection: View {
    @ObservedObject private var store = BookmarkStore.shared
    @State private var selection = Set<UUID>()


    private var selected: [Bookmark] { store.items.filter { selection.contains($0.id) } }

    var body: some View {
        Win32GroupBox("Bookmarks") {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if store.items.isEmpty {
                            Text("(no bookmarks) — add with ⌥I or the playlist's \"Bookmark item(s)\"")
                                .font(.system(size: 11))
                                .foregroundColor(Win32Colors.secondaryText)
                                .padding(4)
                        }
                        ForEach(store.items) { bookmark in
                            row(bookmark)
                        }
                    }
                    .padding(2)
                    .overlayScrollers()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white)
                .win32Sunken()

                HStack(spacing: 6) {
                    Win32Button("Edit", width: 75) { if let first = selected.first { edit(first) } }
                    Win32Button("Remove", width: 75) { store.remove(selection); selection = [] }
                    Spacer().frame(width: 8)
                    Win32Button("Restore Access", width: 92) { PlayerCoordinator.shared.restoreBookmarkAccess(selected) }
                    Win32Button("Open", width: 75) { PlayerCoordinator.shared.openBookmarks(selected, enqueue: false) }
                    Win32Button("Enqueue", width: 75) { PlayerCoordinator.shared.openBookmarks(selected, enqueue: true) }
                    Spacer(minLength: 0)
                }
                .disabled(selection.isEmpty)
            }
            .frame(height: PreferencesView.fullPageHeight)
        }
    }

    private func row(_ bookmark: Bookmark) -> some View {
        let isOn = selection.contains(bookmark.id)
        return Text(bookmark.title)
            .font(.system(size: 11))
            .lineLimit(1)
            .foregroundColor(isOn ? .white : Win32Colors.text)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 15, alignment: .leading)
            .background(isOn ? Win32Colors.selectionHighlight : Color.clear)
            .contentShape(Rectangle())
            .help(bookmark.url.isFileURL ? bookmark.url.path : bookmark.url.absoluteString)
            .onTapGesture(count: 2) { PlayerCoordinator.shared.openBookmarks([bookmark], enqueue: false) }
            .onTapGesture {
                // ⌘-click adds to the selection, like a Win32 multi-select list
                if NSEvent.modifierFlags.contains(.command) {
                    if isOn { selection.remove(bookmark.id) } else { selection.insert(bookmark.id) }
                } else {
                    selection = [bookmark.id]
                }
            }
    }

    /// Winamp's "Edit bookmark" dialog: Title and File
    private func edit(_ bookmark: Bookmark) {
        let location = bookmark.url.isFileURL ? bookmark.url.path : bookmark.url.absoluteString
        guard let values = Win32Dialog.promptFields(title: "Edit bookmark", fields: [("Title", bookmark.title), ("File", location)]) else { return }
        let title = values[0].trimmingCharacters(in: .whitespaces)
        let file = values[1].trimmingCharacters(in: .whitespaces)
        guard !file.isEmpty else { return }
        var updated = bookmark
        updated.title = title.isEmpty ? bookmark.title : title
        let updatedURL = file.contains("://")
            ? (URL(string: file) ?? bookmark.url)
            : URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
        if updatedURL != bookmark.url { updated.grantID = nil }
        updated.url = updatedURL
        store.update(updated)
    }
}
