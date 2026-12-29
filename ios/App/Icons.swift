import ImageIO
import SwiftUI
import WebKit

/// Site icons for Favorites, Recent and tabs. Learned from a page you load, and for a favorite not visited yet asked
/// from that site itself. Fetched without cookies and kept as small files on the device. No icon service is ever asked.
@MainActor
final class SiteIcons: ObservableObject {
    @Published private var cache: [String: Image] = [:]
    private var missing = Set<String>()
    private var asked = Set<String>()
    /// Sites whose icon is big enough to fill a whole tile.
    private var large = Set<String>()
    private let folder: URL

    init(directory: URL) {
        folder = directory.appendingPathComponent("icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ key: String) -> URL { folder.appendingPathComponent(key + ".img") }

    /// The icon for a page's site, if one was learned.
    func icon(for address: String) -> Image? {
        guard let key = SiteKey.key(for: URL(string: address)) else { return nil }
        if let hit = cache[key] { return hit }
        guard !missing.contains(key) else { return nil }
        guard let data = try? Data(contentsOf: file(key)), let image = Self.image(data) else {
            missing.insert(key)
            return nil
        }
        if Self.fillsTile(data) { large.insert(key) }
        DispatchQueue.main.async { self.cache[key] = image }
        return image
    }

    /// True when the icon is a rich one that should cover the tile, not sit in the middle of it.
    func fills(_ address: String) -> Bool { SiteKey.key(for: URL(string: address)).map(large.contains) ?? false }

    /// The largest bitmap icon the page links to, else /favicon.ico.
    static let linkScript = """
    (() => {
      let best = null, size = -1;
      for (const l of document.querySelectorAll('link[rel~="icon"], link[rel^="apple-touch-icon"]')) {
        if (!l.href || /\\.svg(\\?|$)/i.test(l.href)) continue;
        const s = parseInt(((l.sizes && l.sizes.value) || '').split('x')[0]) || (/apple/.test(l.rel) ? 180 : 16);
        if (s > size) { size = s; best = l.href; }
      }
      return best || (location.origin + '/favicon.ico');
    })()
    """

    /// Called after a normal tab finishes loading. Private tabs never get here.
    func learn(from web: WKWebView) async {
        guard let key = SiteKey.key(for: web.url), cache[key] == nil,
              !FileManager.default.fileExists(atPath: file(key).path) else { return }
        let found = try? await web.evaluateJavaScript(Self.linkScript)
        guard let href = found as? String, let url = URL(string: href) else { return }
        await keep(url, for: key)
    }

    /// For a favorite that has no icon yet: reads that site's own front page for the icons it names. Once a launch.
    func fetch(for address: String) async {
        guard let page = URL(string: address), page.scheme == "https", let key = SiteKey.key(for: page),
              cache[key] == nil, !FileManager.default.fileExists(atPath: file(key).path),
              asked.insert(key).inserted else { return }
        var named: [URL] = []
        if let (data, response) = try? await Self.session.data(for: Self.request(page)), let base = response.url {
            named = Self.candidates(html: String(decoding: data.prefix(400_000), as: UTF8.self), base: base)
        }
        for url in named.prefix(3) + ["/apple-touch-icon.png", "/favicon.ico"].compactMap({ URL(string: $0, relativeTo: page)?.absoluteURL }) {
            if await keep(url, for: key) { return }
        }
    }

    /// Icon links in a page, biggest first. Vector and mask icons are left out: they cannot be drawn here.
    nonisolated static func candidates(html: String, base: URL) -> [URL] {
        func attribute(_ name: String, _ tag: Substring) -> String? {
            guard let found = tag.firstMatch(of: try! Regex("(?i)\\s\(name)\\s*=\\s*[\"']([^\"']*)[\"']")),
                  let value = found.output[1].substring else { return nil }
            return value.replacingOccurrences(of: "&amp;", with: "&")
        }
        let tags = html.matches(of: try! Regex("(?i)<link\\b[^>]*>")).map { html[$0.range] }
        let sized: [(Int, URL)] = tags.compactMap { tag in
            guard let rel = attribute("rel", tag)?.lowercased(), rel.contains("icon"), !rel.contains("mask"),
                  let href = attribute("href", tag), let url = URL(string: href, relativeTo: base)?.absoluteURL,
                  url.pathExtension.lowercased() != "svg" else { return nil }
            let stated = attribute("sizes", tag).flatMap { Int($0.lowercased().prefix(while: \.isNumber)) }
            return (stated ?? (rel.contains("apple-touch") ? 180 : rel.contains("fluid") ? 128 : 16), url)
        }
        return sized.enumerated().sorted { $0.element.0 == $1.element.0 ? $0.offset < $1.offset : $0.element.0 > $1.element.0 }.map { $0.element.1 }
    }

    /// Nothing is kept or sent: no cookies, no cache on disk.
    private static let session = URLSession(configuration: .ephemeral)
    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        // Sites hand their large touch icons to a phone.
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        return request
    }

    @discardableResult
    private func keep(_ url: URL, for key: String) async -> Bool {
        guard url.scheme == "https", SiteKey.key(for: url) != nil,
              let (data, response) = try? await Self.session.data(for: Self.request(url)),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 512_000,
              let image = Self.image(data) else { return false }
        try? data.write(to: file(key), options: .atomic)
        missing.remove(key)
        if Self.fillsTile(data) { large.insert(key) }
        cache[key] = image
        return true
    }

    static func fillsTile(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int else { return false }
        return width >= 57
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cache = [:]
        missing = []
        asked = []
        large = []
    }

    static func image(_ data: Data) -> Image? {
        #if os(macOS)
        NSImage(data: data).flatMap { $0.isValid && $0.size.width >= 8 ? Image(nsImage: $0) : nil }
        #else
        UIImage(data: data).flatMap { $0.size.width >= 8 ? Image(uiImage: $0) : nil }
        #endif
    }
}
