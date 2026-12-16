import Foundation

/// A Winamp bookmark: a file or stream with its display title (winamp.bm kept the same two fields).
public struct Bookmark: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var title: String
    public var url: URL
    /// The persistent grant used to reopen a local resource; nil for streams and legacy bookmarks.
    public var grantID: UUID?

    public init(title: String, url: URL, grantID: UUID? = nil) {
        self.title = title
        self.url = url
        self.grantID = grantID
    }
}

/// Bookmarks menu / Preferences ▸ Bookmarks, saved with the session.
@MainActor
public final class BookmarkStore: ObservableObject {
    public static let shared = BookmarkStore()

    @Published public private(set) var items: [Bookmark]
    private var persistence: PersistenceManager { PersistenceManager.shared }

    init() {
        items = PersistenceManager.shared.state.bookmarks
    }

    /// Winamp "Add current as bookmark" / "Bookmark item(s)"; a local bookmark stores a matching persistent grant ID.
    public func add(_ tracks: [TrackItem], using accessManager: ResourceAccessManager? = nil) {
        var changed = false
        for track in tracks {
            let grantID = track.url.isFileURL
                ? accessManager?.grantID(authorizingReadAccessTo: track.url)
                : nil
            if let index = items.firstIndex(where: { $0.url == track.url }) {
                if let grantID, items[index].grantID != grantID {
                    items[index].grantID = grantID
                    changed = true
                }
            } else {
                // Streams carry a placeholder artist ("Internet Stream"); the station name alone is the bookmark.
                items.append(Bookmark(title: track.url.isFileURL ? track.displayName : track.title,
                                      url: track.url, grantID: grantID))
                changed = true
            }
        }
        if changed { save() }
    }

    public func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        save()
    }

    public func update(_ bookmark: Bookmark) {
        guard let index = items.firstIndex(where: { $0.id == bookmark.id }) else { return }
        items[index] = bookmark
        save()
    }

    private func save() {
        persistence.state.bookmarks = items
        persistence.saveSession()
        MainMenuManager.shared.updateStates()
    }
}
