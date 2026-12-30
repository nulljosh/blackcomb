import Foundation

struct Bookmark: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var added = Date()
}

struct HistoryItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var visited = Date()
}

/// A page kept for later: its text is stored so it reads without a connection.
struct SavedPage: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var text: String
    var saved = Date()
}

/// Bookmarks, history and the reading list, saved as small JSON files. Private tabs never reach this.
@MainActor
final class Library: ObservableObject {
    static let historyLimit = 500

    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var history: [HistoryItem] = []
    @Published private(set) var saved: [SavedPage] = []
    private let directory: URL

    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Blackcomb" + (Profile.name.map { "-" + $0 } ?? ""), isDirectory: true)
    }

    init(directory: URL = Library.defaultDirectory) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        bookmarks = load("bookmarks.json") ?? []
        history = load("history.json") ?? []
        saved = load("saved.json") ?? []
        tellWatch()
    }

    /// The watch carries the newest pages of the reading list.
    private func tellWatch() {
        #if os(iOS)
        WatchLink.shared.send(summary: "", rows: saved.prefix(12).map { ["title": $0.title, "detail": URL(string: $0.url)?.host() ?? "", "body": String($0.text.prefix(2500))] })
        #endif
    }

    // MARK: Reading list

    func isSaved(_ url: String) -> Bool { saved.contains { $0.url == url } }

    /// Newest first. Saving an address again replaces the earlier copy.
    func savePage(title: String, url: String, text: String) {
        saved.removeAll { $0.url == url }
        saved.insert(SavedPage(title: title.isEmpty ? url : title, url: url, text: text), at: 0)
        save(saved, to: "saved.json")
        tellWatch()
    }

    func removeSaved(_ items: [SavedPage]) {
        let ids = Set(items.map(\.id))
        saved.removeAll { ids.contains($0.id) }
        save(saved, to: "saved.json")
        tellWatch()
    }

    // MARK: Bookmarks

    func isBookmarked(_ url: String) -> Bool { bookmarks.contains { $0.url == url } }

    /// Adds the page, or removes it if it is already saved.
    func toggleBookmark(title: String, url: String) {
        if let i = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: i)
        } else {
            bookmarks.insert(Bookmark(title: title.isEmpty ? url : title, url: url), at: 0)
        }
        save(bookmarks, to: "bookmarks.json")
    }

    /// Appends in order, skipping addresses already bookmarked.
    func addBookmarks(_ items: [Bookmark]) {
        bookmarks += items.filter { !isBookmarked($0.url) }
        save(bookmarks, to: "bookmarks.json")
    }

    func removeBookmarks(_ items: [Bookmark]) {
        let ids = Set(items.map(\.id))
        bookmarks.removeAll { ids.contains($0.id) }
        save(bookmarks, to: "bookmarks.json")
    }

    // MARK: Suggestions

    /// What the address bar offers as you type: your bookmarks, then your history, matching the title or
    /// the address. A site whose name starts with what you typed comes first. Nothing leaves the device.
    func suggestions(for query: String, limit: Int = 6) -> [Bookmark] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        func bare(_ url: String) -> String {
            var s = url.lowercased()
            for p in ["https://", "http://", "www."] where s.hasPrefix(p) { s.removeFirst(p.count) }
            return s
        }
        var seen = Set<String>()
        let all = bookmarks.map { ($0.title, $0.url) } + history.map { ($0.title, $0.url) }
        let hits = all.enumerated().compactMap { i, item -> (Int, Int, Bookmark)? in
            let (title, url) = item
            guard seen.insert(url).inserted else { return nil }
            let b = bare(url)
            if b.hasPrefix(q) { return (0, i, Bookmark(title: title, url: url)) }
            if b.contains(q) || title.lowercased().contains(q) { return (1, i, Bookmark(title: title, url: url)) }
            return nil
        }
        return hits.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.prefix(limit).map(\.2)
    }

    // MARK: History

    /// Newest first. Visiting a page again moves it to the top instead of duplicating it.
    func record(title: String, url: String) {
        // A page can give itself a title or an address of any size; neither belongs in a file read at every launch.
        guard url.utf8.count <= 8192 else { return }
        let title = title.count > 300 ? String(title.prefix(300)) : title
        history.removeAll { $0.url == url }
        history.insert(HistoryItem(title: title.isEmpty ? url : title, url: url), at: 0)
        if history.count > Library.historyLimit { history.removeLast(history.count - Library.historyLimit) }
        save(history, to: "history.json")
    }

    func removeHistory(_ items: [HistoryItem]) {
        let ids = Set(items.map(\.id))
        history.removeAll { ids.contains($0.id) }
        save(history, to: "history.json")
    }

    func clearHistory() {
        history = []
        save(history, to: "history.json")
    }

    // MARK: Storage

    private func load<T: Decodable>(_ name: String) -> T? {
        let file = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        // Keep a copy of a file we cannot read, so the next save cannot destroy it.
        try? FileManager.default.copyItem(at: file, to: file.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))"))
        return nil
    }

    private func save<T: Encodable>(_ value: T, to name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
