import XCTest
import WebKit
import JavaScriptCore
@testable import Blackcomb

@MainActor
private func makeServices() -> Services {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    return Services(directory: dir, defaults: defaults)
}

final class ResolveTests: XCTestCase {
    func testEmpty() { XCTAssertNil(resolve("  ")) }
    func testFullURL() { XCTAssertEqual(resolve("http://a.b/c")?.absoluteString, "http://a.b/c") }
    func testBareHost() { XCTAssertEqual(resolve("apple.com")?.absoluteString, "https://apple.com") }
    func testSearch() { XCTAssertEqual(resolve("hello world")?.absoluteString, "https://www.google.com/search?q=hello%20world") }
    func testWordIsSearch() { XCTAssertTrue(resolve("swift")!.absoluteString.hasPrefix("https://www.google.com/search")) }
    func testSearchUsesChosenEngine() {
        XCTAssertEqual(resolve("hello", engine: .brave)?.absoluteString, "https://search.brave.com/search?q=hello")
    }
    func testEveryEngineBuildsAQuery() {
        for engine in SearchEngine.allCases {
            let url = resolve("a b", engine: engine)
            XCTAssertEqual(url?.scheme, "https", engine.name)
            XCTAssertTrue(url?.absoluteString.contains("q=a%20b") ?? false, engine.name)
        }
    }
}

@MainActor
final class TabsTests: XCTestCase {
    func testAddAndClose() {
        let t = Tabs(services: makeServices())
        t.add(""); XCTAssertEqual(t.pages.count, 2); XCTAssertEqual(t.current, t.pages[1].id)
        t.close(t.pages[1]); XCTAssertEqual(t.pages.count, 1); XCTAssertEqual(t.current, t.pages[0].id)
    }
    func testNeverClosesLast() { let t = Tabs(services: makeServices()); t.close(t.pages[0]); XCTAssertEqual(t.pages.count, 1) }

    func testMoveAndCloseOthers() {
        let t = Tabs(services: makeServices())
        t.add(""); t.add("")
        let ids = t.pages.map(\.id)
        t.move(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(t.pages.map(\.id), [ids[2], ids[0], ids[1]])
        XCTAssertEqual(t.current, ids[2], "moving a tab does not switch tabs")
        t.closeOthers(than: t.pages[1])
        XCTAssertEqual(t.pages.map(\.id), [ids[0]])
        XCTAssertEqual(t.current, ids[0])
    }

    func testIconCandidatesBiggestFirst() {
        let html = """
        <link rel="icon" href="/small.ico">
        <link rel="mask-icon" href="/mask.png"><link rel="icon" href="/drawn.svg">
        <link href="//cdn.example/big.png" sizes="180x180" rel="apple-touch-icon">
        <link rel='apple-touch-icon' sizes='120x120' href='mid.png'>
        """
        let found = SiteIcons.candidates(html: html, base: URL(string: "https://site.example/a/")!)
        XCTAssertEqual(found.map(\.absoluteString), ["https://cdn.example/big.png", "https://site.example/a/mid.png", "https://site.example/small.ico"])
    }

    func testLaunchStartsOnStartPage() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(["https://a.example", "https://b.example"], forKey: "tabs.urls")
        let t = Tabs(services: makeServices(), restore: true, defaults: defaults)
        XCTAssertEqual(t.pages.count, 1)
        XCTAssertNil(t.page.web.url, "old tabs are not reopened")
    }

    func testPrivateTabUsesNonPersistentStore() {
        let t = Tabs(services: makeServices())
        t.add("", isPrivate: true)
        XCTAssertTrue(t.page.isPrivate)
        XCTAssertFalse(t.page.web.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(t.pages[0].web.configuration.websiteDataStore.isPersistent)
    }

    func testNewWindowLinkOpensATab() {
        let t = Tabs(services: makeServices())
        t.pages[0].onNewTab?(URL(string: "https://example.com")!)
        XCTAssertEqual(t.pages.count, 2)
    }
}

@MainActor
final class LibraryTests: XCTestCase {
    private func library() -> Library {
        Library(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    func testBookmarkToggleAndPersistence() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lib = Library(directory: dir)
        lib.toggleBookmark(title: "Apple", url: "https://apple.com")
        XCTAssertTrue(lib.isBookmarked("https://apple.com"))
        XCTAssertEqual(Library(directory: dir).bookmarks.count, 1, "saved to disk")
        lib.toggleBookmark(title: "Apple", url: "https://apple.com")
        XCTAssertFalse(lib.isBookmarked("https://apple.com"))
        XCTAssertEqual(Library(directory: dir).bookmarks.count, 0)
    }

    func testHistoryMovesRepeatVisitToTop() {
        let lib = library()
        lib.record(title: "A", url: "https://a.example")
        lib.record(title: "B", url: "https://b.example")
        lib.record(title: "A again", url: "https://a.example")
        XCTAssertEqual(lib.history.map(\.url), ["https://a.example", "https://b.example"])
        XCTAssertEqual(lib.history.first?.title, "A again")
    }

    func testHistoryIsCapped() {
        let lib = library()
        for i in 0..<(Library.historyLimit + 25) { lib.record(title: "p\(i)", url: "https://x.example/\(i)") }
        XCTAssertEqual(lib.history.count, Library.historyLimit)
        XCTAssertEqual(lib.history.first?.url, "https://x.example/\(Library.historyLimit + 24)")
    }

    func testClearAndRemoveHistory() {
        let lib = library()
        lib.record(title: "A", url: "https://a.example")
        lib.record(title: "B", url: "https://b.example")
        lib.removeHistory([lib.history[0]])
        XCTAssertEqual(lib.history.count, 1)
        lib.clearHistory()
        XCTAssertTrue(lib.history.isEmpty)
    }

    func testEmptyTitleFallsBackToURL() {
        let lib = library()
        lib.record(title: "", url: "https://a.example")
        XCTAssertEqual(lib.history[0].title, "https://a.example")
    }

    func testSavedPagesPersistAndReplaceByAddress() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lib = Library(directory: dir)
        lib.savePage(title: "A", url: "https://a.example", text: "first")
        lib.savePage(title: "B", url: "https://b.example", text: "second")
        lib.savePage(title: "A again", url: "https://a.example", text: "third")
        XCTAssertEqual(lib.saved.map(\.text), ["third", "second"])
        XCTAssertTrue(lib.isSaved("https://a.example"))
        let again = Library(directory: dir)
        XCTAssertEqual(again.saved.count, 2, "saved to disk")
        again.removeSaved([again.saved[0]])
        XCTAssertEqual(Library(directory: dir).saved.map(\.url), ["https://b.example"])
    }
}

final class StartPageTests: XCTestCase {
    func testSiteNameDropsWwwAndCase() {
        XCTAssertEqual(siteName("https://www.Apple.com/mac"), "apple.com")
        XCTAssertEqual(siteName("not a url"), "not a url")
    }

    func testSnippetSkipsTheTitleLineAndIsShort() {
        let body = String(repeating: "word ", count: 100)
        let page = SavedPage(title: "T", url: "https://a.example/x", text: "T\n\n\(body)")
        XCTAssertEqual(page.host, "a.example")
        XCTAssertFalse(page.snippet.hasPrefix("T "))
        XCTAssertLessThanOrEqual(page.snippet.count, 160)
        XCTAssertEqual(SavedPage(title: "T", url: "u", text: "").snippet, "")
    }
}

@MainActor
final class ReaderTests: XCTestCase {
    func testPageTextKeepsTheArticleAndDropsTheChrome() async throws {
        let page = Page("", services: makeServices())
        let empty = await page.pageText()
        XCTAssertNil(empty, "nothing loaded")
        let body = (0..<12).map { "<p>Paragraph \($0) says enough to pass the short-page check.</p>" }.joined()
        page.web.loadHTMLString("<nav>Menu</nav><article><h1>Title</h1>\(body)</article><footer>Foot</footer>",
                                baseURL: URL(string: "https://example.com"))
        for _ in 0..<100 where page.web.isLoading { try await Task.sleep(for: .milliseconds(50)) }
        let extracted = await page.pageText()
        let text = try XCTUnwrap(extracted)
        XCTAssertTrue(text.hasPrefix("Title\n\nParagraph 0"))
        XCTAssertTrue(text.contains("Paragraph 11"))
        XCTAssertFalse(text.contains("Menu"))
        XCTAssertFalse(text.contains("Foot"))
    }
}

@MainActor
final class SettingsTests: XCTestCase {
    func testSettingsPersist() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let a = Settings(defaults: defaults)
        XCTAssertTrue(a.blockTrackers, "blocking is on by default")
        XCTAssertEqual(a.engine, .google)
        a.engine = .brave
        a.blockTrackers = false
        a.homepage = "https://example.com"
        XCTAssertFalse(a.sideTabs, "tabs start along the top")
        a.sideTabs = true
        let b = Settings(defaults: defaults)
        XCTAssertEqual(b.engine, .brave)
        XCTAssertFalse(b.blockTrackers)
        XCTAssertTrue(b.sideTabs)
        XCTAssertEqual(b.homepage, "https://example.com")
    }

    func testBlockerFollowsTheSetting() {
        let services = makeServices()
        XCTAssertTrue(services.blocker.enabled)
        services.settings.blockTrackers = false
        XCTAssertFalse(services.blocker.enabled)
    }
}

@MainActor
final class ContentBlockerTests: XCTestCase {
    func testRulesAreValidJSONWithOneRulePerDomain() throws {
        let data = Data(ContentBlocker.rulesJSON.utf8)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(rules.count, ContentBlocker.blockedDomains.count)
        for rule in rules {
            XCTAssertNotNil(rule["trigger"])
            XCTAssertEqual((rule["action"] as? [String: String])?["type"], "block")
        }
    }

    func testWebKitCompilesTheRules() async throws {
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let list = try await store.compileContentRuleList(forIdentifier: "test-\(UUID().uuidString)",
                                                          encodedContentRuleList: ContentBlocker.rulesJSON)
        XCTAssertNotNil(list)
    }
}

@MainActor
final class PageAsksTests: XCTestCase {
    /// WebKit only calls a delegate method whose name it knows, and a near miss compiles without a word.
    func testWebKitCanAskForEverything() {
        let page = Page("", services: makeServices())
        var names = ["webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:",
                     "webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:",
                     "webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:",
                     "webView:didReceiveAuthenticationChallenge:completionHandler:",
                     "webViewDidClose:"]
        #if os(macOS)
        names.append("webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:")
        #else
        names.append("webView:contextMenuConfigurationForElement:completionHandler:")
        #endif
        for name in names { XCTAssertTrue(page.responds(to: NSSelectorFromString(name)), name) }
    }

    func testPopupStaysTiedToItsOpener() async throws {
        let t = Tabs(services: makeServices())
        let opener = t.page
        t.add("")   // a neighbour, so closing the pop-up has somewhere wrong to go
        t.current = opener.id
        opener.web.loadHTMLString("<p>opener</p>", baseURL: URL(string: "https://example.com"))
        try await Task.sleep(for: .seconds(2))
        let tied = try await opener.web.evaluateJavaScript("window.open('about:blank') !== null") as? Bool
        XCTAssertEqual(tied, true)
        XCTAssertEqual(t.pages.count, 3)
        t.close(t.page)
        XCTAssertEqual(t.current, opener.id)
    }

    func testLinksFromAPrivateTabStayPrivate() {
        let t = Tabs(services: makeServices())
        t.add("", isPrivate: true)
        let mine = t.page
        mine.onNewTab?(URL(string: "https://example.com")!)
        XCTAssertTrue(t.page.isPrivate)
        mine.onBackgroundTab?(URL(string: "https://example.org")!)
        XCTAssertTrue(t.pages.last!.isPrivate)
        XCTAssertNotEqual(t.page.id, t.pages.last!.id, "a background tab does not come forward")
    }

    func testClearingHistoryForgetsClosedTabs() {
        let t = Tabs(services: makeServices())
        t.add("https://example.com")
        t.page.web.loadHTMLString("<p>x</p>", baseURL: URL(string: "https://example.com"))
        t.close(t.page)
        t.clearHistory()
        XCTAssertTrue(t.closed.isEmpty)
    }

    func testLocalhostIsAnAddress() {
        XCTAssertEqual(resolve("localhost:3000/a")?.absoluteString, "http://localhost:3000/a")
        XCTAssertEqual(resolve("localhost")?.absoluteString, "http://localhost")
        XCTAssertTrue(resolve("localhost tutorial")!.absoluteString.contains("google.com"))
    }

    func testAFailedLoadCanBeRetried() {
        let page = Page("", services: makeServices())
        let url = URL(string: "https://nowhere.invalid/")!
        page.webView(page.web, didFailProvisionalNavigation: nil,
                     withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost,
                                        userInfo: [NSURLErrorFailingURLErrorKey: url]))
        XCTAssertEqual(page.failedURL, url)
        XCTAssertEqual(page.address, url.absoluteString)
        page.webView(page.web, didStartProvisionalNavigation: nil)
        page.webView(page.web, didFail: nil, withError: NSError(domain: "WebKitErrorDomain", code: 102))
        XCTAssertNil(page.errorMessage, "a download is not an error")
    }
}

@MainActor
final class NavigationFailureTests: XCTestCase {
    func testFailuresAreVisibleAndClearOnNavigation() {
        let page = Page("", services: makeServices())
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        page.webView(page.web, didFailProvisionalNavigation: nil, withError: error)
        XCTAssertEqual(page.errorMessage, error.localizedDescription)
        page.webView(page.web, didStartProvisionalNavigation: nil)
        XCTAssertNil(page.errorMessage)
        page.webView(page.web, didFail: nil, withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        XCTAssertNil(page.errorMessage)
        page.loading = true
        page.webViewWebContentProcessDidTerminate(page.web)
        XCTAssertNotNil(page.errorMessage)
        XCTAssertFalse(page.loading)
    }
}

final class SiteKeyTests: XCTestCase {
    func testNormaliseLowercasesAndStripsWww() {
        XCTAssertEqual(SiteKey.normalise("WWW.Example.COM"), "example.com")
        XCTAssertEqual(SiteKey.normalise("example.com."), "example.com")
        XCTAssertEqual(SiteKey.normalise("www"), "www")
    }
    func testKeyForURLDropsPortAndRejectsOtherSchemes() {
        XCTAssertEqual(SiteKey.key(for: URL(string: "https://www.Apple.com:8443/a?b=1")), "apple.com")
        XCTAssertNil(SiteKey.key(for: URL(string: "mailto:a@b.c")))
        XCTAssertNil(SiteKey.key(for: URL(string: "about:blank")))
        XCTAssertNil(SiteKey.key(for: nil))
    }
    func testChainWalksToParents() {
        XCTAssertEqual(SiteKey.chain("a.b.example.com"), ["a.b.example.com", "b.example.com", "example.com"])
        XCTAssertEqual(SiteKey.chain("localhost"), ["localhost"])
    }
}

@MainActor
final class SiteRulesTests: XCTestCase {
    private func dir() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testStoresAndReloadsRules() {
        let d = dir()
        let sites = SiteRules(directory: d)
        sites.set(SiteRule(zoom: 1.4, forceDark: true), forKey: "WWW.Example.com")
        let again = SiteRules(directory: d)
        XCTAssertEqual(again.rule(forKey: "example.com").zoom, 1.4)
        XCTAssertTrue(again.rule(for: URL(string: "https://www.example.com/x")).forceDark)
        XCTAssertTrue(again.rule(for: URL(string: "https://other.org")).isDefault)
    }

    func testSubdomainsInheritAndOwnRuleWins() {
        let sites = SiteRules(directory: dir())
        sites.set(SiteRule(blockImages: true), forKey: "example.com")
        XCTAssertTrue(sites.rule(forKey: "docs.example.com").blockImages)
        sites.set(SiteRule(blockScripts: true), forKey: "docs.example.com")
        XCTAssertFalse(sites.rule(forKey: "docs.example.com").blockImages)
        XCTAssertTrue(sites.rule(forKey: "docs.example.com").blockScripts)
    }

    func testDefaultRuleIsNotStored() {
        let d = dir()
        let sites = SiteRules(directory: d)
        sites.set(SiteRule(blockPopups: true), forKey: "a.example")
        XCTAssertEqual(sites.rules.count, 1)
        sites.reset(key: "a.example")
        XCTAssertTrue(sites.rules.isEmpty)
        XCTAssertTrue(SiteRules(directory: d).rules.isEmpty)
    }

    func testChangeCallbackFires() {
        let sites = SiteRules(directory: dir())
        var count = 0
        sites.onChange = { count += 1 }
        sites.set(SiteRule(forceDark: true), forKey: "a.example")
        XCTAssertEqual(count, 1)
    }

    func testZoomIsClampedAndPopupsRule() {
        XCTAssertEqual(SiteRule(zoom: 9).pageZoom, 2.0)
        XCTAssertEqual(SiteRule(zoom: 0.1).pageZoom, 0.5)
        XCTAssertFalse(SiteRule(blockPopups: true).allowsNewWindow(userTappedLink: false))
        XCTAssertTrue(SiteRule(blockPopups: true).allowsNewWindow(userTappedLink: true))
        XCTAssertTrue(SiteRule().allowsNewWindow(userTappedLink: false))
    }

    func testImageRulesJSON() throws {
        XCTAssertNil(SiteRules.imageRulesJSON([:]))
        XCTAssertNil(SiteRules.imageRulesJSON(["a.example": SiteRule(forceDark: true)]))
        let json = try XCTUnwrap(SiteRules.imageRulesJSON(["b.example": SiteRule(blockImages: true),
                                                           "a.example": SiteRule(blockImages: true)]))
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(rules.count, 1)
        let trigger = try XCTUnwrap(rules[0]["trigger"] as? [String: Any])
        XCTAssertEqual(trigger["if-domain"] as? [String], ["*a.example", "*b.example"])
        XCTAssertEqual(trigger["resource-type"] as? [String], ["image"])
    }

    func testWebKitCompilesImageRules() async throws {
        let json = try XCTUnwrap(SiteRules.imageRulesJSON(["example.com": SiteRule(blockImages: true)]))
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let list = try await store.compileContentRuleList(forIdentifier: "test-\(UUID().uuidString)", encodedContentRuleList: json)
        XCTAssertNotNil(list)
    }

    func testPageAppliesZoomRule() {
        let services = makeServices()
        services.sites.set(SiteRule(zoom: 1.5), forKey: "example.com")
        let page = Page("", services: services)
        page.web.loadHTMLString("<p>x</p>", baseURL: URL(string: "https://example.com"))
        page.applyZoom()
        XCTAssertEqual(page.web.pageZoom, 1.5)
        page.web.loadHTMLString("<p>x</p>", baseURL: URL(string: "https://other.org"))
        page.applyZoom()
        XCTAssertEqual(page.web.pageZoom, 1.0)
    }

    func testDarkScriptIsInjectedOnlyWhenRuleIsOn() async {
        let services = makeServices()
        services.sites.set(SiteRule(forceDark: true, blockScripts: true), forKey: "example.com")
        let page = Page("", services: services)
        let prefs = WKWebpagePreferences()
        let request = URLRequest(url: URL(string: "https://example.com/")!)
        let (policy, out) = await page.decide(request: request, preferences: prefs)
        XCTAssertEqual(policy, .allow)
        XCTAssertFalse(out.allowsContentJavaScript)
        XCTAssertEqual(page.web.configuration.userContentController.userScripts.count, 1)
        let plain = await page.decide(request: URLRequest(url: URL(string: "https://other.org/")!), preferences: WKWebpagePreferences())
        XCTAssertTrue(plain.1.allowsContentJavaScript)
        XCTAssertEqual(page.web.configuration.userContentController.userScripts.count, 0)
        let http = await page.decide(request: URLRequest(url: URL(string: "http://example.org/")!), preferences: WKWebpagePreferences())
        XCTAssertEqual(http.1.preferredHTTPSNavigationPolicy, .automaticFallbackToHTTP, "HTTPS first")
    }
}

@MainActor
final class PairTests: XCTestCase {
    func testSplitIsClampedAndSwapKeepsBothPages() {
        let t = Tabs(services: makeServices())
        t.startPair(second: "")
        let pair = try! XCTUnwrap(t.pair)
        let a = pair.first.id, b = pair.second.id
        XCTAssertEqual(a, t.page.id, "the current tab is the first pane")
        pair.setSplit(0.01); XCTAssertEqual(pair.split, 0.25)
        pair.setSplit(0.99); XCTAssertEqual(pair.split, 0.75)
        pair.setSplit(0.6); XCTAssertEqual(pair.split, 0.6)
        pair.swap()
        XCTAssertEqual(pair.first.id, b); XCTAssertEqual(pair.second.id, a)
    }

    func testLayoutAxisAndDragFraction() {
        XCTAssertTrue(PairModel.sideBySide(width: 1024, height: 768))
        XCTAssertFalse(PairModel.sideBySide(width: 390, height: 844))
        XCTAssertTrue(PairModel.sideBySide(width: 834, height: 1194, roomy: true), "iPad portrait still goes side by side")
        XCTAssertEqual(PairModel.fraction(offset: 100, length: 400), 0.25)
        XCTAssertEqual(PairModel.fraction(offset: 10, length: 0), 0.5)
    }

    func testStartingAgainReusesPairAndEndClearsIt() {
        let t = Tabs(services: makeServices())
        t.startPair(second: "")
        let first = t.pair
        t.startPair(second: "")
        XCTAssertTrue(first === t.pair)
        t.endPair()
        XCTAssertNil(t.pair)
    }

    func testIncomingLinksRoute() {
        let t = Tabs(services: makeServices())
        let url = URL(string: "https://example.com")!
        t.open(IncomingLink(url: url, destination: .tab))
        XCTAssertEqual(t.pages.count, 2)
        t.open(IncomingLink(url: url, destination: .pair))
        XCTAssertNotNil(t.pair)
    }

    func testServicesQueueIncomingLinks() {
        let s = makeServices()
        s.receive(URL(string: "https://example.com")!, in: .float)
        XCTAssertEqual(s.incoming.count, 1)
        XCTAssertEqual(s.incoming[0].destination, .float)
    }
}

final class FloatPrefsTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func testOpacityNeverLeavesTheRange() {
        XCTAssertEqual(FloatPrefs.clampOpacity(0), 0.2)
        XCTAssertEqual(FloatPrefs.clampOpacity(5), 1.0)
        XCTAssertEqual(FloatPrefs.clampOpacity(0.5), 0.5)
    }

    func testSavedFrameIsKeptWhenOnScreen() {
        var p = FloatPrefs()
        p.remember(CGRect(x: 100, y: 120, width: 500, height: 400))
        XCTAssertEqual(p.resolvedFrame(screens: [screen]), CGRect(x: 100, y: 120, width: 500, height: 400))
    }

    func testOffScreenFrameFallsBackToTopRight() {
        var p = FloatPrefs()
        p.remember(CGRect(x: 9000, y: 9000, width: 500, height: 400))
        let r = p.resolvedFrame(screens: [screen])
        XCTAssertTrue(screen.contains(r))
        XCTAssertEqual(r.size, FloatPrefs.defaultSize)
        XCTAssertEqual(FloatPrefs().resolvedFrame(screens: [screen]), r)
    }

    func testTinySavedFrameGrowsToMinimum() {
        var p = FloatPrefs()
        p.remember(CGRect(x: 10, y: 10, width: 50, height: 50))
        XCTAssertEqual(p.resolvedFrame(screens: [screen]).size, FloatPrefs.minSize)
    }

    func testPersistence() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertEqual(FloatPrefs.load(defaults), FloatPrefs())
        var p = FloatPrefs()
        p.opacity = 0.4; p.clickThrough = true; p.remember(CGRect(x: 1, y: 2, width: 300, height: 220))
        p.save(defaults)
        XCTAssertEqual(FloatPrefs.load(defaults), p)
        defaults.set(try! JSONEncoder().encode(FloatPrefs(opacity: 0.0)), forKey: FloatPrefs.key)
        XCTAssertEqual(FloatPrefs.load(defaults).opacity, 0.2, "a hand-edited value is clamped")
    }
}


#if os(macOS)
@MainActor
final class AutomationTests: XCTestCase {
    private let port: UInt16 = 47329
    private func request(_ path: String, method: String = "POST", body: String = "", headers: [String: String] = [:]) -> HTTPRequest {
        var h = ["host": "127.0.0.1:47329", "authorization": "Bearer secret"]
        h.merge(headers) { _, new in new }
        return HTTPRequest(method: method, path: path, headers: h, body: Data(body.utf8))
    }
    private func respond(_ req: HTTPRequest) async -> HTTPResponse {
        await AutomationAPI.respond(req, token: "secret", port: port) { name, _ in .text("ran \(name)") }
    }
    private func object(_ r: HTTPResponse) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:] }

    func testParseWaitsForTheWholeBody() {
        let head = "POST /mcp HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\n"
        guard case .needMore = HTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nHost: x".utf8)) else { return XCTFail("headers unfinished") }
        guard case .needMore = HTTPRequest.parse(Data((head + "he").utf8)) else { return XCTFail("body unfinished") }
        guard case .done(let req) = HTTPRequest.parse(Data((head + "hello").utf8)) else { return XCTFail("complete") }
        XCTAssertEqual(req.method, "POST"); XCTAssertEqual(req.path, "/mcp"); XCTAssertEqual(String(decoding: req.body, as: UTF8.self), "hello")
        guard case .bad = HTTPRequest.parse(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) else { return XCTFail("chunked") }
    }

    func testNeedsTheToken() async {
        let none = await respond(request("/api/tabs_list", headers: ["authorization": ""]))
        XCTAssertEqual(none.status, 401)
        let wrong = await respond(request("/api/tabs_list", headers: ["authorization": "Bearer nope"]))
        XCTAssertEqual(wrong.status, 401)
    }

    func testRefusesBrowsersAndOtherHosts() async {
        let origin = await respond(request("/mcp", headers: ["origin": "https://evil.example"]))
        XCTAssertEqual(origin.status, 403)
        let rebind = await respond(request("/mcp", headers: ["host": "evil.example:47329"]))
        XCTAssertEqual(rebind.status, 403)
    }

    func testMCPListsAndCallsTools() async {
        let list = await respond(request("/mcp", body: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let names = ((object(list)["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        XCTAssertTrue(["navigate", "read_page", "click", "type", "screenshot"].allSatisfy(names.contains))
        let call = await respond(request("/mcp", body: #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"navigate","arguments":{"url":"a.com"}}}"#))
        let text = (((object(call)["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"]) as? String
        XCTAssertEqual(text, "ran navigate")
        let hello = await respond(request("/mcp", body: #"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#))
        XCTAssertEqual((object(hello)["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
        let note = await respond(request("/mcp", body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertEqual(note.status, 202)
        let get = await respond(request("/mcp", method: "GET"))
        XCTAssertEqual(get.status, 405)
    }

    func testRESTRunsTheSameTools() async {
        let ok = await respond(request("/api/tabs_list"))
        XCTAssertEqual(ok.status, 200)
        let nope = await respond(request("/api/nope"))
        XCTAssertEqual(nope.status, 404)
        let bad = await respond(request("/api/navigate", body: "[1]"))
        XCTAssertEqual(bad.status, 400)
        let index = await respond(request("/api", method: "GET"))
        XCTAssertEqual((object(index)["tools"] as? [[String: Any]])?.count, AutomationAPI.tools.count)
    }
}
#endif

@MainActor
final class FavoritesSeedTests: XCTestCase {
    func testSeedsOnceAndDeletedStayGone() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let s = Services(directory: dir, defaults: defaults)
        XCTAssertEqual(s.library.bookmarks.first?.title, "Google")
        XCTAssertEqual(s.library.bookmarks.count, Services.defaultFavorites.count)
        s.library.removeBookmarks(s.library.bookmarks)
        XCTAssertTrue(Services(directory: dir, defaults: defaults).library.bookmarks.isEmpty, "not seeded twice")
    }
}

final class ShareInboxTests: XCTestCase {
    func testLinksRoundTripAndOnlyWebLinksAreKept() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        ShareInbox.add(URL(string: "https://example.com/a")!, to: defaults)
        ShareInbox.add(URL(string: "file:///etc/passwd")!, to: defaults)
        ShareInbox.add(URL(string: "http://example.org")!, to: defaults)
        XCTAssertEqual(ShareInbox.take(from: defaults).map(\.absoluteString), ["https://example.com/a", "http://example.org"])
        XCTAssertTrue(ShareInbox.take(from: defaults).isEmpty, "taking clears the inbox")
    }

    func testPairLinksAreKeptApartFromTabLinks() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        ShareInbox.add(URL(string: "https://example.com/pair")!, pair: true, to: defaults)
        XCTAssertTrue(ShareInbox.take(from: defaults).isEmpty)
        XCTAssertEqual(ShareInbox.take(pair: true, from: defaults).map(\.absoluteString), ["https://example.com/pair"])
        XCTAssertTrue(ShareInbox.take(pair: true, from: defaults).isEmpty, "taking clears the inbox")
    }

    func testNoSuiteMeansNoLinks() {
        ShareInbox.add(URL(string: "https://example.com")!, to: nil)
        XCTAssertTrue(ShareInbox.take(from: nil).isEmpty)
    }
}

final class DownloadNameTests: XCTestCase {
    func testUniqueAndSafeNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(Downloads.destination(for: "a.pdf", in: dir).lastPathComponent, "a.pdf")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("a.pdf").path, contents: Data())
        XCTAssertEqual(Downloads.destination(for: "a.pdf", in: dir).lastPathComponent, "a 2.pdf")
        XCTAssertEqual(Downloads.destination(for: "../../etc/passwd", in: dir).deletingLastPathComponent().path, dir.path)
        XCTAssertEqual(Downloads.destination(for: ".hidden", in: dir).lastPathComponent, "hidden")
        XCTAssertEqual(Downloads.destination(for: "", in: dir).lastPathComponent, "Download")
    }
}

@MainActor
final class TabKeysTests: XCTestCase {
    func testSelectCycleAndReopen() {
        let t = Tabs(services: makeServices())
        t.add(""); t.add("")
        t.select(number: 1); XCTAssertEqual(t.current, t.pages[0].id)
        t.select(number: 9); XCTAssertEqual(t.current, t.pages[2].id)
        t.select(number: 7); XCTAssertEqual(t.current, t.pages[2].id, "no seventh tab: stays put")
        t.cycle(1); XCTAssertEqual(t.current, t.pages[0].id, "wraps")
        t.cycle(-1); XCTAssertEqual(t.current, t.pages[2].id)
        t.reopenClosed(); XCTAssertEqual(t.pages.count, 3, "nothing closed yet")
    }
}

@MainActor
final class SuggestionTests: XCTestCase {
    func testPrefixFirstDedupedAndCapped() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lib = Library(directory: dir)
        lib.record(title: "Some news about GitHub", url: "https://news.example.com/github")
        lib.record(title: "GitHub", url: "https://github.com/")
        lib.toggleBookmark(title: "GitHub", url: "https://github.com/")
        let s = lib.suggestions(for: "git")
        XCTAssertEqual(s.first?.url, "https://github.com/", "host prefix wins")
        XCTAssertEqual(s.count, 2, "bookmark and history copy of one address show once")
        XCTAssertTrue(lib.suggestions(for: "  ").isEmpty)
        for i in 0..<20 { lib.record(title: "git \(i)", url: "https://e.com/\(i)") }
        XCTAssertEqual(lib.suggestions(for: "git").count, 6)
    }
}

@MainActor
final class BurnTests: XCTestCase {
    func testBurnLeavesOneTabAndBookmarks() async {
        let s = makeServices()
        let t = Tabs(services: s)
        t.add(""); t.add("")
        s.library.record(title: "x", url: "https://x.com/")
        let marks = s.library.bookmarks.count
        await t.burn()
        XCTAssertEqual(t.pages.count, 1)
        XCTAssertTrue(s.library.history.isEmpty)
        XCTAssertEqual(s.library.bookmarks.count, marks)
        XCTAssertTrue(t.closed.isEmpty)
    }
}

@MainActor
final class TabGroupTests: XCTestCase {
    func testNewSwitchDelete() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let t = Tabs(services: makeServices(), restore: true, defaults: defaults)
        t.add(""); XCTAssertEqual(t.pages.count, 2)
        t.newGroup(named: "  Work  ")
        XCTAssertEqual(t.activeGroupName, "Work")
        XCTAssertEqual(t.pages.count, 1, "a new group starts with one tab")
        t.newGroup(named: "")
        XCTAssertEqual(t.activeGroupName, "Group 2")
        let again = Tabs(services: makeServices(), restore: true, defaults: defaults)
        XCTAssertEqual(again.groups.map(\.name), ["Work", "Group 2"], "groups survive a relaunch")
        XCTAssertNil(again.activeGroup, "a launch starts on the main tab, not inside a group")
        t.deleteGroup(t.activeGroup!)
        XCTAssertNil(t.activeGroup)
        XCTAssertEqual(t.groups.map(\.name), ["Work"])
    }
}

@MainActor
final class LiveAddressTests: XCTestCase {
    private func wait(for done: () -> Bool) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Sites like YouTube move between pages without loading one. The address has to follow, but never over your typing.
    func testAddressFollowsInPageMoves() async throws {
        let page = Page("", services: makeServices())
        await page.perform { page.web.loadHTMLString("<title>A</title>", baseURL: URL(string: "https://example.com/a")) }
        XCTAssertEqual(page.address, "https://example.com/a")
        _ = try await page.web.evaluateJavaScript("history.pushState({}, '', '/b'); 1")
        await wait { page.address == "https://example.com/b" }
        XCTAssertEqual(page.address, "https://example.com/b")

        page.editing = true
        page.address = "cats"
        _ = try await page.web.evaluateJavaScript("history.pushState({}, '', '/c'); 1")
        await wait { page.web.url?.path == "/c" }
        XCTAssertEqual(page.address, "cats")
    }
}

/// Blackcomb's own JavaScript engine. The answers here are what Safari's engine gives for the same text.
final class EngineTests: XCTestCase {
    private func value(_ source: String) -> String? {
        if case .value(let v) = Engine.run(source) { return v }
        return nil
    }

    func testNumbers() {
        XCTAssertEqual(value("0.1+0.2"), "0.30000000000000004")
        XCTAssertEqual(value("2**3**2"), "512")
        XCTAssertEqual(value("-7%3"), "-1")
        XCTAssertEqual(value("1e21"), "1e+21")
        XCTAssertEqual(value("(1.005).toFixed(2)"), "1.00")
        XCTAssertEqual(value("-1>>>0"), "4294967295")
        XCTAssertEqual(value("[]+{}"), "[object Object]")
        XCTAssertEqual(value("Math.round(-2.5)"), "-2")
    }

    func testLanguage() {
        XCTAssertEqual(value("let f=n=>n<2?n:f(n-1)+f(n-2); f(15)"), "610")
        XCTAssertEqual(value("let fs=[]; for(let i=0;i<3;i++) fs.push(()=>i); fs.map(f=>f())"), "[0, 1, 2]")
        XCTAssertEqual(value("let {p,q:{r},...s}={p:1,q:{r:2},t:3}; [p,r,s]"), "[1, 2, {t: 3}]")
        XCTAssertEqual(value("try { null.x } catch { 'caught' }"), "caught")
        XCTAssertEqual(value("function f(){ try { return 1 } finally { return 2 } } f()"), "2")
        XCTAssertEqual(value("[10,9,1].sort()"), "[1, 10, 9]")
        XCTAssertEqual(value("JSON.stringify({a:[1,'x',null]})"), "{\"a\":[1,\"x\",null]}")
        XCTAssertEqual(value("`a${[1,2].map(x=>x*2)}b`"), "a2,4b")
    }

    /// Sums and loops take the fast lane (EngineFast.swift), which must answer exactly as the slow one would.
    func testFastLane() {
        XCTAssertEqual(value("function fib(n){return n<2?n:fib(n-1)+fib(n-2)} fib(80)"), "23416728348467684")
        XCTAssertEqual(value("let s=0; for(let i=0;i<1000;i++){s=(s+i*i)%1000003} s"), value("let s=0, i=0; while(i<1000){s=(s+i*i)%1000003; i++; 'no'} s"))
        XCTAssertEqual(value("const p=[]; for(let i=0;i<100;i++)p.push(true); let c=0; for(let i=2;i<100;i++){if(p[i]){c++; for(let j=i*i;j<100;j+=i)p[j]=false}} c"), "25")
        XCTAssertEqual(value("const a=[0.1]; let was=0; for(let i=0;i<1;i++){was=a[0]++} [was,a[0]]"), "[0.1, 1.1]")
        XCTAssertEqual(value("function f(x){return Math.floor(x)} f(1.5); Math.floor=()=>7; f(1.5)"), "7")
        XCTAssertNil(value("let s = ++s; s"))
        XCTAssertEqual(value("function f(){ return x; var x = 1 } typeof f()"), "undefined")
    }

    /// Nothing typed in the address bar may hang or crash the app.
    func testHostileInputEnds() {
        for source in ["while(true){}", "let f=()=>f(); f()", "let s='a'; while(true) s+=s", "let a=[]; while(true) a.push(a)",
                       String(repeating: "(", count: 5000), String(repeating: "[", count: 5000), "'a'.repeat(1e9)", "new Array(1e9)",
                       "let o={}; o.o=o; JSON.stringify(o)", "let a=[]; a[0]=a; a+''", String(repeating: "-", count: 9000) + "1",
                       "for(;;){try{throw 1}catch{}}", "[1,2,3].sort(()=>{while(true){}})", "`${`${`${1}`}`}`".padding(toLength: 30000, withPad: "+1", startingAt: 0)] {
            let started = Date()
            if case .value = Engine.run(source) { XCTFail("gave an answer: \(source.prefix(40))") }
            XCTAssertLessThan(Date().timeIntervalSince(started), 5, String(source.prefix(40)))
        }
    }

    func testAddressBarOnlyAnswersSums() {
        XCTAssertEqual(Engine.answer("2+2"), "4")
        XCTAssertEqual(Engine.answer("10/4"), "2.5")
        XCTAssertEqual(Engine.answer("100-37"), "63")
        XCTAssertEqual(Engine.answer("[1,2,3].map(x=>x*2)"), "[2, 4, 6]")
        for typed in ["apple.com", "weather vancouver", "2026-12-25", "604-555-0199", "node.js", "c++", "what is 2+2?", "42", "https://a.b/c?d=1+2"] {
            XCTAssertNil(Engine.answer(typed), typed)
        }
    }
}

@MainActor
private func script(_ page: Page, _ source: String) async -> String {
    await withCheckedContinuation { done in
        page.web.evaluateJavaScript(source) { value, error in
            done.resume(returning: value.map { "\($0)" } ?? "error: \(error?.localizedDescription ?? "nothing")")
        }
    }
}

@MainActor
final class WebSetupTests: XCTestCase {
    func testSitesSeeSafari() async {
        let page = Page("", services: makeServices())
        let agent = await script(page, "navigator.userAgent")
        XCTAssertTrue(agent.contains("Safari/") && agent.contains("Version/"), agent)
    }

    func testHistoryRefusesGiantTitlesAndAddresses() {
        let lib = Library(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        lib.record(title: String(repeating: "t", count: 100_000), url: "https://a.example")
        lib.record(title: "big", url: "https://a.example/?" + String(repeating: "q", count: 100_000))
        XCTAssertEqual(lib.history.count, 1)
        XCTAssertEqual(lib.history.first?.title.count, 300)
    }
}

/// Heavy pages in a real web view on screen: WebGL, three.js, films, and pages built to flood or stall the browser.
/// three.js and the films come from the network, so this only runs when BLACKCOMB_QA is set (the Mac job in CI sets it).
/// A machine without a graphics card or a connection skips the test and says so; it does not pass by default.
@MainActor
final class WebQATests: XCTestCase {
    private var windows: [AnyObject] = []

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BLACKCOMB_QA"] != nil, "set BLACKCOMB_QA to run")
    }

    private func show(_ html: String) async -> Page {
        let page = Page("", services: makeServices())
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.web
        window.orderFrontRegardless()
        windows.append(window)
        #endif
        await page.perform { page.web.loadHTMLString(html, baseURL: URL(string: "https://qa.blackcomb.example/")) }
        return page
    }

    /// Asks the page for `window.result` until it has one.
    private func result(_ page: Page, seconds: Int = 60) async -> String {
        for _ in 0..<(seconds * 2) {
            let r = await script(page, "window.result || ''")
            if !r.isEmpty { return r }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return "timeout"
    }

    func testWebGLDraws() async throws {
        let page = await show("""
        <canvas id=c width=64 height=64></canvas><script>
        const gl = c.getContext('webgl2') || c.getContext('webgl');
        if (!gl || gl.isContextLost() || !gl.getParameter(gl.VERSION)) window.result = 'none'; else {
          gl.clearColor(1, 0, 0, 1); gl.clear(gl.COLOR_BUFFER_BIT);
          const px = new Uint8Array(4); gl.readPixels(32, 32, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px);
          window.result = Array.from(px).join(',') + ' ' + gl.getParameter(gl.VERSION);
        }</script>
        """)
        let r = await result(page, seconds: 20)
        print("QA: WebGL \(r)")
        try XCTSkipIf(r == "none", "this machine gives web pages no WebGL")
        XCTAssertTrue(r.hasPrefix("255,0,0,255"), r)
    }

    func testThreeJSScene() async throws {
        let page = await show("""
        <script type=module>
        try {
          const THREE = await import('https://unpkg.com/three@0.160.0/build/three.module.js');
          const renderer = new THREE.WebGLRenderer({ antialias: true });
          renderer.setSize(800, 500); document.body.appendChild(renderer.domElement);
          const scene = new THREE.Scene(), camera = new THREE.PerspectiveCamera(60, 1.6, 0.1, 1000);
          camera.position.z = 60;
          scene.add(new THREE.AmbientLight(0xffffff, 1), new THREE.DirectionalLight(0xffffff, 2));
          const shape = new THREE.TorusKnotGeometry(1, 0.35, 64, 12);
          for (let i = 0; i < 2000; i++) {
            const m = new THREE.Mesh(shape, new THREE.MeshStandardMaterial({ color: Math.random() * 0xffffff }));
            m.position.set(Math.random() * 100 - 50, Math.random() * 60 - 30, Math.random() * 60 - 30);
            scene.add(m);
          }
          const gl = renderer.getContext(), started = performance.now();
          for (let f = 0; f < 30; f++) { scene.rotation.y += 0.02; renderer.render(scene, camera); gl.finish(); }
          const ms = (performance.now() - started) / 30;
          const px = new Uint8Array(800 * 500 * 4); gl.readPixels(0, 0, 800, 500, gl.RGBA, gl.UNSIGNED_BYTE, px);
          let lit = 0; for (let i = 0; i < px.length; i += 4) if (px[i] + px[i + 1] + px[i + 2] > 0) lit++;
          window.result = JSON.stringify({ lit, ms: Math.round(ms), triangles: renderer.info.render.triangles });
        } catch (e) { window.result = 'failed: ' + e; }
        </script>
        """)
        let r = await result(page, seconds: 120)
        print("QA: three.js, 2000 meshes: \(r)")
        try XCTSkipIf(r.hasPrefix("failed") || r == "timeout", "three.js did not load or draw here: \(r)")
        let lit = (try? JSONSerialization.jsonObject(with: Data(r.utf8)) as? [String: Any])?["lit"] as? Int ?? 0
        XCTAssertGreaterThan(lit, 10_000, "the scene drew almost nothing: \(r)")
    }

    private func film(_ source: String, _ name: String) async throws {
        let page = await show("""
        <video id=v muted playsinline width=640 src="\(source)"></video><script>
        v.addEventListener('error', () => window.result = 'failed: ' + (v.error && v.error.message));
        v.addEventListener('timeupdate', () => { if (v.currentTime > 2) window.result = JSON.stringify({ at: v.currentTime, width: v.videoWidth, height: v.videoHeight, full: !!document.fullscreenEnabled || !!v.webkitSupportsFullscreen }); });
        v.play().catch(e => window.result = 'failed: ' + e);
        </script>
        """)
        let r = await result(page, seconds: 90)
        print("QA: \(name): \(r)")
        try XCTSkipIf(r.hasPrefix("failed") || r == "timeout", "\(name) did not play here: \(r)")
        XCTAssertTrue(r.contains("\"width\":") && !r.contains("\"width\":0"), r)
    }

    func testFilmPlays() async throws { try await film("https://media.w3.org/2010/05/sintel/trailer.mp4", "MP4 film") }

    func testStreamPlays() async throws {
        try await film("https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8", "live stream (HLS)")
    }

    /// A page that opens windows by itself gets none; one that rewrites its address 5,000 times leaves the app answering.
    func testFloodsAreContained() async {
        let services = makeServices()
        let tabs = Tabs(services: services)
        let page = tabs.page
        await page.perform { page.web.loadHTMLString("<script>for (let i = 0; i < 300; i++) window.open('https://example.com/' + i)</script>", baseURL: URL(string: "https://qa.blackcomb.example/")) }
        try? await Task.sleep(for: .seconds(2))
        print("QA: 300 window.open calls opened \(tabs.pages.count - 1) tabs")
        XCTAssertEqual(tabs.pages.count, 1)

        let started = Date()
        _ = await script(page, "for (let i = 0; i < 5000; i++) { try { history.pushState({}, '', '/p' + i) } catch (e) { break } } document.title = 'x'.repeat(2e6); 1")
        try? await Task.sleep(for: .seconds(1))
        print("QA: address flood ended at \(page.address.suffix(12)) in \(Date().timeIntervalSince(started)) s, title \(page.title.count) characters")
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    /// A script that never ends must not take the app with it: the wait gives up and the tab can still be told to leave.
    func testEndlessScriptLeavesTheAppAlive() async {
        let page = await show("<p>before</p><script>setTimeout(() => { for (;;) {} }, 100)</script>")
        try? await Task.sleep(for: .seconds(1))
        let started = Date()
        await page.load("https://example.com", timeout: 8)
        print("QA: leaving a page stuck in a loop took \(Date().timeIntervalSince(started)) s, now at \(page.address)")
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
    }

    /// How long a short sum takes in Blackcomb's engine and in a fresh JavaScriptCore, the engine Safari uses.
    func testEngineTimes() {
        func time(_ work: () -> Void) -> Double {
            let started = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<200 { work() }
            return Double(DispatchTime.now().uptimeNanoseconds - started) / 200 / 1000
        }
        let ours = time { _ = Engine.run("(17*3+2)/5") }
        let theirs = time { _ = JSContext()?.evaluateScript("(17*3+2)/5") }
        let heavy = "let f=n=>n<2?n:f(n-1)+f(n-2); f(18)"
        let oursHeavy = time { _ = Engine.run(heavy) }
        let theirsHeavy = time { _ = JSContext()?.evaluateScript(heavy) }
        print("QA: a sum, microseconds: Blackcomb \(Int(ours)), JavaScriptCore \(Int(theirs)). fib(18): Blackcomb \(Int(oursHeavy)), JavaScriptCore \(Int(theirsHeavy))")
    }
}
