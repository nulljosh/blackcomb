import Foundation

/// Links the Share extension leaves for the app. The extension and the app share one app group
/// suite, so the extension writes here and the app takes the links the next time it comes forward.
/// The app group must be registered with Apple before the extension ships (see roadmap.md, Share extension).
enum ShareInbox {
    static let suiteName = "group.com.nulljosh.lucarne"
    static let key = "pendingLinks"

    /// Adds a web link to the inbox. Anything that is not http or https is ignored.
    static func add(_ url: URL, to defaults: UserDefaults?) {
        guard let defaults, isWebLink(url) else { return }
        var pending = defaults.stringArray(forKey: key) ?? []
        pending.append(url.absoluteString)
        defaults.set(pending, forKey: key)
    }

    /// Returns the waiting links and clears the inbox.
    static func take(from defaults: UserDefaults?) -> [URL] {
        guard let defaults else { return [] }
        let pending = defaults.stringArray(forKey: key) ?? []
        defaults.removeObject(forKey: key)
        return pending.compactMap(URL.init(string:)).filter(isWebLink)
    }

    private static func isWebLink(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }
}
