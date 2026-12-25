import Foundation

/// Links the Share extension leaves for the app. The extension and the app share one app group
/// suite, so the extension writes here and the app takes the links the next time it comes forward.
/// The app group must be registered with Apple before the extension ships (see roadmap.md, Share extension).
enum ShareInbox {
    static let suiteName = "group.com.nulljosh.lucarne"
    static let key = "pendingLinks"

    static let pairKey = "pendingPairLinks"

    /// Adds a web link to the inbox, for a new tab or the second Pair pane.
    /// Anything that is not http or https is ignored.
    static func add(_ url: URL, pair: Bool = false, to defaults: UserDefaults?) {
        guard let defaults, isWebLink(url) else { return }
        let slot = pair ? pairKey : key
        var pending = defaults.stringArray(forKey: slot) ?? []
        pending.append(url.absoluteString)
        defaults.set(pending, forKey: slot)
    }

    /// Returns the waiting links for that destination and clears them.
    static func take(pair: Bool = false, from defaults: UserDefaults?) -> [URL] {
        guard let defaults else { return [] }
        let slot = pair ? pairKey : key
        let pending = defaults.stringArray(forKey: slot) ?? []
        defaults.removeObject(forKey: slot)
        return pending.compactMap(URL.init(string:)).filter(isWebLink)
    }

    private static func isWebLink(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }
}
