import SwiftUI
import WebKit

enum SearchEngine: String, CaseIterable, Identifiable {
    case google, duckDuckGo, brave, ecosia, startpage
    var id: String { rawValue }

    var name: String {
        switch self {
        case .duckDuckGo: "DuckDuckGo"
        case .brave: "Brave Search"
        case .ecosia: "Ecosia"
        case .startpage: "Startpage"
        case .google: "Google"
        }
    }

    private var base: String {
        switch self {
        case .duckDuckGo: "https://duckduckgo.com/"
        case .brave: "https://search.brave.com/search"
        case .ecosia: "https://www.ecosia.org/search"
        case .startpage: "https://www.startpage.com/do/search"
        case .google: "https://www.google.com/search"
        }
    }

    func searchURL(_ query: String) -> URL? {
        var c = URLComponents(string: base)!
        c.queryItems = [URLQueryItem(name: "q", value: query)]
        return c.url
    }
}

/// Turns what the user typed into a URL: a scheme-less host gets https, anything else becomes a search.
func resolve(_ input: String, engine: SearchEngine = .google) -> URL? {
    let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return nil }
    if s.contains("://"), let u = URL(string: s) { return u }
    // A server on this machine has no certificate.
    if s.range(of: #"^(localhost|127\.0\.0\.1)(:\d+)?(/\S*)?$"#, options: .regularExpression) != nil { return URL(string: "http://" + s) }
    if !s.contains(" "), s.contains("."), let u = URL(string: "https://" + s) { return u }
    return engine.searchURL(s)
}

/// Hands a non-web link (mailto:, tel:, an app's own scheme) to the system.
func openExternally(_ url: URL) {
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
}

/// Puts a link on the clipboard.
func copyToPasteboard(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

@MainActor
final class Page: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let web: WKWebView
    let isPrivate: Bool
    private let services: Services
    @Published var address = ""
    @Published var title = ""
    @Published var loading = false
    @Published var errorMessage: String?
    @Published var canBack = false
    @Published var canForward = false
    @Published var secure = false
    /// How much of the page has arrived, 0 to 1. Drawn as the line under the address.
    @Published var progress = 0.0
    /// True while this page's address field has the cursor, so a page that moves on doesn't type over you.
    var editing = false
    private var watches: [NSKeyValueObservation] = []
    /// A link asked for a new window (target=_blank). The tab list opens it as a tab.
    var onNewTab: ((URL) -> Void)?
    /// Command-click, middle-click or the long press menu: a tab that opens behind this one.
    var onBackgroundTab: ((URL) -> Void)?
    /// A script asked for a new window. The new page is built already and must stay tied to this one.
    var onAdopt: ((Page, _ background: Bool) -> Void)?
    /// A script closed its own window.
    var onClose: ((Page) -> Void)?
    /// Opened by another page's script, so it shows its web view even before it has an address.
    private(set) var isPopup = false
    /// The tab whose link or script opened this one. Closing this one goes back there.
    var openerID: UUID?
    /// Dialogs opened one straight after another, and when the last was answered (PageUI.swift).
    var dialogs = 0
    var lastAnswer = Date.distantPast
    /// The address that did not load, for Try Again.
    private(set) var failedURL: URL?
    /// Something worth saving changed (a page finished loading).
    var onChange: (() -> Void)?
    /// Callers waiting for the current load to end (the automation server). Resumed by didFinish, didFail or a timeout.
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// `start` nil opens the homepage, "" opens nothing.
    init(_ start: String? = nil, services: Services = .shared, isPrivate: Bool = false,
         popup: WKWebViewConfiguration? = nil) {
        self.services = services
        self.isPrivate = isPrivate
        // A script's new window must use the configuration WebKit hands over, which keeps the opener's cookies.
        let config = popup ?? WKWebViewConfiguration()
        if popup == nil {
            config.websiteDataStore = isPrivate ? .nonPersistent() : services.dataStore
        } else {
            config.userContentController = WKUserContentController()   // its own site rules, not the opener's
        }
        isPopup = popup != nil
        // WebKit leaves "Safari" off its user agent, and sites that look for it serve an old or cut-down page.
        let os = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        #if os(iOS)
        config.applicationNameForUserAgent = "Version/\(os).0 Mobile/15E148 Safari/604.1"
        config.allowsInlineMediaPlayback = true                  // a film plays in the page on iPhone, as in Safari
        #else
        config.applicationNameForUserAgent = "Version/\(os).0 Safari/605.1.15"
        #endif
        config.preferences.isElementFullscreenEnabled = true       // the full screen button in film players
        config.preferences.javaScriptCanOpenWindowsAutomatically = false   // a page opens a window when you click, not by itself
        web = BrowserWebView(frame: .zero, configuration: config)
        #if os(macOS)
        web.allowsMagnification = true                           // pinch to zoom on a trackpad
        #endif
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isInspectable = true                                  // Safari's Develop menu can inspect pages
        #if os(iOS)
        let pull = UIRefreshControl()
        pull.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
        web.scrollView.refreshControl = pull
        #endif
        services.blocker.register(web)
        services.siteBlocker.register(web)
        // The navigation delegate only speaks when a load starts and ends. Watching the web view also catches
        // what happens between, and sites that change address without loading one (YouTube, GitHub).
        watches = [watch(\.url), watch(\.title), watch(\.isLoading), watch(\.canGoBack), watch(\.canGoForward),
                   watch(\.hasOnlySecureContent),
                   web.observe(\.estimatedProgress) { [weak self] _, _ in
                       MainActor.assumeIsolated { if let self { self.progress = self.web.estimatedProgress } }
                   }]
        go(start ?? services.settings.homepage)
    }

    /// Applies the zoom from this site's rule to the page on screen.
    func applyZoom() { web.pageZoom = services.sites.rule(for: web.url).pageZoom }

    /// Command-plus, minus and zero. The zoom is kept as this site's rule, like Safari remembers it per site;
    /// a private tab only zooms the page in front of you.
    func zoom(by step: Double?) {
        let next = step.map { (((web.pageZoom + $0) * 10).rounded() / 10) } ?? 1
        web.pageZoom = min(max(next, SiteRule.zoomRange.lowerBound), SiteRule.zoomRange.upperBound)
        guard !isPrivate, let key = SiteKey.key(for: web.url) else { return }
        var rule = services.sites.rule(for: web.url)
        rule.zoom = web.pageZoom
        services.sites.set(rule, forKey: key)
    }

    func go(_ input: String) {
        guard let u = resolve(input, engine: services.settings.engine) else { return }
        editing = false   // what was typed has been sent, so the address may follow the page again
        web.load(URLRequest(url: u))
    }

    /// Reload, or another try at the address that failed.
    func reload() {
        if errorMessage != nil, let failedURL { web.load(URLRequest(url: failedURL)) } else { web.reload() }
    }

    private func endPull() {
        #if os(iOS)
        web.scrollView.refreshControl?.endRefreshing()
        #endif
    }

    /// Runs `action` (a load, back, forward or reload) and returns once the page finishes or fails, or after `timeout`.
    func perform(timeout: TimeInterval = 20, _ action: () -> Void) async {
        let id = UUID()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiters[id] = c
            action()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.waiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    /// Loads what the user would have typed and waits for it.
    func load(_ input: String, timeout: TimeInterval = 20) async {
        guard resolve(input, engine: services.settings.engine) != nil else { return }
        await perform(timeout: timeout) { go(input) }
    }

    private func flushWaiters() {
        let all = waiters
        waiters = [:]
        for c in all.values { c.resume() }
    }

    private func watch<Value>(_ key: KeyPath<WKWebView, Value>) -> NSKeyValueObservation {
        web.observe(key) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } }
    }

    private func sync() {
        if !editing { address = (errorMessage == nil ? nil : failedURL?.absoluteString) ?? web.url?.absoluteString ?? address }
        title = web.title.flatMap { $0.isEmpty ? nil : $0 } ?? web.url?.host() ?? "New Tab"
        loading = web.isLoading
        canBack = web.canGoBack
        canForward = web.canGoForward
        secure = web.url?.scheme == "https" && web.hasOnlySecureContent
    }

    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { errorMessage = nil; failedURL = nil; dialogs = 0; sync() }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        sync()
        if !isPrivate, let url = w.url, url.scheme == "https" || url.scheme == "http" {
            services.library.record(title: title, url: url.absoluteString)
            Task { await services.icons.learn(from: w) }
        }
        onChange?()
        endPull()
        flushWaiters()
    }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) {
        sync()
        let error = e as NSError
        // Cancelled, turned into a download (WebKit's code 102) or handed to the media player (204): not failures.
        if error.code != NSURLErrorCancelled, !(error.domain == "WebKitErrorDomain" && [102, 204].contains(error.code)) {
            errorMessage = e.localizedDescription
            failedURL = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            if !editing, let failedURL { address = failedURL.absoluteString }
        }
        endPull()
        flushWaiters()
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        webView(w, didFail: n, withError: e)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        errorMessage = "This page stopped responding. Reload to try again."
        flushWaiters()
    }

    /// Web links stay in the tab; mailto:, tel: and other schemes go to the system.
    /// Page loads also pick up the site's rules: scripts on or off, a dark look, zoom.
    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if action.shouldPerformDownload { return (.download, preferences) }
        if opensBehind(action), action.targetFrame != nil, let url = action.request.url, let onBackgroundTab {
            onBackgroundTab(url)
            return (.cancel, preferences)
        }
        return await decide(request: action.request, mainFrame: action.targetFrame?.isMainFrame ?? true,
                            tapped: action.navigationType == .linkActivated && action.sourceFrame.isMainFrame,
                            preferences: preferences)
    }

    /// Command-click, or a middle click on the Mac.
    private func opensBehind(_ action: WKNavigationAction) -> Bool {
        guard action.navigationType == .linkActivated else { return false }
        #if os(macOS)
        if action.buttonNumber == 4 { return true }
        #endif
        return action.modifierFlags.contains(.command)
    }

    /// What the page cannot show, or what the server marks as an attachment, is saved as a download.
    func webView(_ w: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        if response.isForMainFrame, disposition.lowercased().hasPrefix("attachment") { return .download }
        return response.canShowMIMEType ? .allow : .download
    }

    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        services.downloads.adopt(download)
    }

    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        services.downloads.adopt(download)
    }

    /// The decision behind the delegate call, kept apart so tests can run it without a real navigation.
    func decide(request: URLRequest, mainFrame: Bool = true, tapped: Bool = false,
                preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let url = request.url, let scheme = url.scheme?.lowercased() else { return (.allow, preferences) }
        if ["http", "https"].contains(scheme) {
            if mainFrame { applyRules(for: url, to: preferences) }
            return (.allow, preferences)
        }
        if ["about", "blob", "data", "file"].contains(scheme) { return (.allow, preferences) }
        // A tapped mail, phone or text link goes straight there. Anything else opens another app only after a yes.
        if tapped && ["mailto", "tel", "sms"].contains(scheme) {
            openExternally(url)
        } else if await mayLeave(for: scheme) {
            openExternally(url)
        }
        return (.cancel, preferences)
    }

    private func applyRules(for url: URL, to preferences: WKWebpagePreferences) {
        let rule = services.sites.rule(for: url)
        // HTTPS first: an http:// address is tried over https, falling back to http only if that fails.
        preferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP
        preferences.allowsContentJavaScript = !rule.blockScripts
        let controller = web.configuration.userContentController
        controller.removeAllUserScripts()
        if rule.forceDark {
            controller.addUserScript(WKUserScript(source: SiteRule.darkScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        web.pageZoom = rule.pageZoom
    }

    func webView(_ w: WKWebView, createWebViewWith config: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let rule = services.sites.rule(for: w.url)
        guard rule.allowsNewWindow(userTappedLink: action.navigationType == .linkActivated) else { return nil }
        let background = opensBehind(action)
        if let onAdopt {
            let child = Page("", services: services, isPrivate: isPrivate, popup: config)
            onAdopt(child, background)
            return child.web
        }
        if let url = action.request.url { onNewTab?(url) }
        return nil
    }
}

/// A named set of tabs you can switch to, like Safari's tab groups. Only addresses are kept.
struct TabGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var urls: [String] = []
}

/// The open tabs. A launch starts on the start page; only tab groups are kept between launches.
@MainActor
final class Tabs: ObservableObject {
    @Published var pages: [Page]
    @Published var current: UUID
    /// Two pages in one window (iPhone and iPad). Nil when not pairing.
    @Published var pair: PairModel?
    private let services: Services
    private let defaults: UserDefaults?
    /// Addresses of recently closed tabs, newest last, for Reopen Closed Tab. Private tabs are never kept.
    @Published private(set) var closed: [String] = []
    @Published private(set) var groups: [TabGroup] = []
    /// The group on screen; nil is the main set of tabs.
    @Published private(set) var activeGroup: UUID?
    private var mainURLs: [String] = []

    init(services: Services = .shared, restore: Bool = false, defaults: UserDefaults = .standard) {
        self.services = services
        self.defaults = restore ? defaults : nil
        let start = [Page(services: services)]
        pages = start
        current = start[0].id
        // ponytail: groups keep the tabs they held when last switched away from; the tabs on screen are not kept.
        if restore {
            groups = defaults.data(forKey: "tabs.groups").flatMap { try? JSONDecoder().decode([TabGroup].self, from: $0) } ?? []
        }
        for p in start { wire(p) }
    }

    var page: Page { pages.first { $0.id == current } ?? pages[0] }

    private func wire(_ p: Page) {
        // A page that keeps opening windows stops at 100 tabs.
        p.onNewTab = { [weak self, weak p] url in
            if let self, self.pages.count < 100 { self.add(url.absoluteString, isPrivate: p?.isPrivate ?? false) }
        }
        p.onBackgroundTab = { [weak self, weak p] url in
            if let self, self.pages.count < 100 { self.add(url.absoluteString, isPrivate: p?.isPrivate ?? false, background: true) }
        }
        p.onAdopt = { [weak self, weak p] child, background in
            child.openerID = p?.id
            if let self, self.pages.count < 100 { self.insert(child, background: background) }
        }
        p.onClose = { [weak self] p in self?.close(p) }
        p.onChange = { [weak self] in self?.save() }
    }

    func add(_ start: String? = nil, isPrivate: Bool = false, background: Bool = false) {
        insert(Page(start, services: services, isPrivate: isPrivate), background: background)
    }

    private func insert(_ p: Page, background: Bool) {
        wire(p)
        pages.append(p)
        if !background { current = p.id }
        save()
    }

    /// Clearing history also forgets the closed tabs and the icons of the sites visited.
    func clearHistory() {
        closed = []
        services.library.clearHistory()
        services.icons.removeAll()
    }

    func close(_ p: Page) {
        guard pages.count > 1, let i = pages.firstIndex(where: { $0.id == p.id }) else { return }
        if !p.isPrivate, let url = p.web.url?.absoluteString {
            closed.append(url)
            if closed.count > 20 { closed.removeFirst() }
        }
        pages.remove(at: i)
        if current == p.id { current = pages.first { $0.id == p.openerID }?.id ?? pages[min(i, pages.count - 1)].id }
        save()
    }

    /// Drag to reorder in the side list.
    func move(from source: IndexSet, to destination: Int) {
        pages.move(fromOffsets: source, toOffset: destination)
    }

    func closeOthers(than page: Page) {
        current = page.id
        for other in pages where other.id != page.id { close(other) }
    }

    /// The fire button: every tab closes, history, cookies and site data go, and one fresh tab is left.
    /// Bookmarks, the reading list and site rules stay.
    func burn() async {
        closed = []
        pair = nil
        let fresh = Page(services: services)
        wire(fresh)
        pages = [fresh]
        current = fresh.id
        save()
        services.library.clearHistory()
        services.icons.removeAll()
        await services.dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    var activeGroupName: String? { activeGroup.flatMap { a in groups.first { $0.id == a }?.name } }

    /// Puts the tabs on screen away in their group and brings out the other group's tabs.
    func switchGroup(to id: UUID?) {
        guard id != activeGroup else { return }
        let urls = pages.filter { !$0.isPrivate }.compactMap { $0.web.url?.absoluteString }
        if let a = activeGroup, let i = groups.firstIndex(where: { $0.id == a }) { groups[i].urls = urls } else { mainURLs = urls }
        activeGroup = id
        let next = id.flatMap { g in groups.first { $0.id == g }?.urls } ?? mainURLs
        let fresh = next.isEmpty ? [Page(services: services)] : next.map { Page($0, services: services) }
        for p in fresh { wire(p) }
        pages = fresh
        current = fresh[0].id
        closed = []
        save()
    }

    func newGroup(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = TabGroup(name: trimmed.isEmpty ? "Group \(groups.count + 1)" : String(trimmed.prefix(40)))
        groups.append(group)
        switchGroup(to: group.id)
    }

    func deleteGroup(_ id: UUID) {
        if activeGroup == id { switchGroup(to: nil) }
        groups.removeAll { $0.id == id }
        save()
    }

    func reopenClosed() {
        guard let url = closed.popLast() else { return }
        add(url)
    }

    /// Command-1 to 8 pick that tab; Command-9 is always the last one, like Safari.
    func select(number n: Int) {
        let i = n == 9 ? pages.count - 1 : n - 1
        if pages.indices.contains(i) { current = pages[i].id }
    }

    /// Control-Tab and Control-Shift-Tab, wrapping around.
    func cycle(_ step: Int) {
        guard let i = pages.firstIndex(where: { $0.id == current }) else { return }
        current = pages[(i + step + pages.count) % pages.count].id
    }

    /// Opens a link that arrived from outside the window. Float is handled by the Mac window code.
    func open(_ link: IncomingLink) {
        switch link.destination {
        case .tab, .float: add(link.url.absoluteString)
        case .pair: startPair(second: link.url.absoluteString)
        }
    }

    /// Splits the window: the current tab on one side, `second` (or the homepage) on the other.
    func startPair(second: String? = nil) {
        if let pair {
            if let second { pair.second.go(second) }
            return
        }
        let p = Page(second, services: services, isPrivate: page.isPrivate)
        p.onNewTab = { [weak p] url in p?.go(url.absoluteString) }
        pair = PairModel(first: page, second: p)
    }

    func endPair() { pair = nil }

    private func save() {
        guard let defaults else { return }
        defaults.set(try? JSONEncoder().encode(groups), forKey: "tabs.groups")
    }
}

#if os(macOS)
struct WebView: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ v: WKWebView, context: Context) {}
}
#else
struct WebView: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ v: WKWebView, context: Context) {}
}
#endif
