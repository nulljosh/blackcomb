# Blackcomb

v2.1.0, WebKit browser. Named after the mountain above Whistler (Blackcomb, 2026-10-18; before that Madobe, Lucarne, Nook). Bundle id stays com.nulljosh.lucarne and the Cloudflare Worker stays `madobe`; everything else says Blackcomb. One xcodegen target for iOS and macOS, a handful of SwiftUI files. No web build (it's a browser). Plain English words and Vancouver's best-known peaks (Grouse, Seymour, Cypress) are all taken on the App Store; the probe log is in memory.

## Files

- `ios/App/BlackcombApp.swift`: app entry and the menu commands (New Tab, Private Tab, Find, Bookmarks, History, Settings).
- `ios/App/Browser.swift`: `resolve()` (input to URL, uses the chosen `SearchEngine`), `Page` (one `WKWebView` + navigation/UI delegate; opens `target=_blank` links as tabs, hands mailto:/tel: to the system), `Tabs` (open tabs; a launch starts on the start page, only tab groups are kept between launches).
- `ios/App/PageUI.swift`: what a page asks for (alert, confirm, prompt, HTTP password, Choose File, long press menu, Print). WebKit calls these by exact name and a near miss compiles silently, so `PageAsksTests` checks each one.
- `ios/App/Library.swift`: bookmarks and history as two JSON files in Application Support (history capped at 500, newest first, repeat visits move to the top).
- `ios/App/Services.swift`: `Settings` (engine, homepage, tracker blocking), `ContentBlocker` (WebKit content rule list of ad and tracking hosts), `Services` (shared state and the open sheet).
- `ios/App/Views.swift`: browser chrome, address suggestions, tab strip, find bar. `ios/App/Panels.swift`: Bookmarks, History and Settings. `ios/App/Downloads.swift`: WKDownload delegate, Downloads list. `ios/App/Icons.swift`: site icons learned from visited pages, or for a favorite asked from its own site; kept on device. `ios/App/TabGrid.swift`: tab overview. `ios/App/Translate.swift`: Translate Page on device (Translation framework, text nodes in the defaultClient world).
- `ios/App/SiteRules.swift`: per-site rules (`SiteRule`, `SiteKey`, `SiteRules` store, image-block rule JSON, `RuleListHost`) and the Site Rules sheet. Applied in `Page.decide` (scripts, dark user script, zoom) and a content rule list (images).
- `ios/App/SideTabs.swift`: tabs and Favorites down the side (`Settings.sideTabs`, Shift-Command-L); Mac, and iPad at full width.
- `ios/App/Start.swift`: the start page a new tab shows (search, reading list, bookmarks, recent, what the app does). Shown while `page.web.url` is nil; an empty homepage setting means the start page.
- `ios/App/Welcome.swift`: the first-launch welcome (Stocks style, three rows: clear your tracks, see what is open, stays on your device), shown once over the browser via `hasSeenWelcome`, skipped when `BLACKCOMB_PROFILE` is set. The boot fade (0.5s, skipped under Reduce Motion) lives in `ios/App/Views.swift` `BrowserView` and covers the welcome too.
- `ios/App/Reader.swift`: the reading list. `Page.textScript`/`pageText()` pull the article text, `Library.savePage` keeps it in `saved.json`, `ReaderView` reads it offline with a text size and read-aloud (`Speaker`, AVSpeechSynthesizer).
- `ios/App/Pair.swift`: `PairModel` (split, swap, layout rule) shared; `PairView` is iOS only.
- `ios/App/Float.swift`: `FloatPrefs` (opacity, click-through, saved frame) shared; `FloatController` and `FloatView` (floating NSPanel plus menu bar item) are macOS only.
- `ios/App/Automation.swift`: macOS only. `HTTPRequest` parser, `AutomationAPI` (tool table, auth, REST at `/api`, MCP JSON-RPC at `/mcp`, one `respond()` so they cannot drift), `Automation` (NWListener on loopback port 47329, token in `automation-token` beside the library, the tools), `AutomationSection` (Settings). Off by default (`Settings.automation`); `BLACKCOMB_AUTOMATION=1` and `BLACKCOMB_AUTOMATION_PORT` force it on for QA. Needs the `network.server` entitlement. Refuses any request with an Origin header or a Host other than 127.0.0.1/localhost:port, and never lists or acts on private tabs. `Page.perform/load` wait for a load to finish. `Services.agentActive` lights the address bar.
- `ios/App/Engine.swift`: Blackcomb's own JavaScript engine (reader, parser, tree-walking interpreter). It answers what is typed in the address bar (`Engine.answer`, the row in `Suggestions`). Pages never run on it: App Store rule 2.5.6 requires WebKit's engine. Every run has a step budget, so no input can hang the app. Checked against Safari's engine (`jsc`) on 33,000 generated cases.
- `ios/App/EngineFast.swift`: the engine's fast lane. Functions and loops that only do maths run as register instructions on doubles; anything else falls back to `Engine.swift`, so both must give the same answers.
- `ios/App/EngineJIT.swift` (Intel Macs, and what both share) and `ios/App/EngineJITArm.swift` (M chips): the speed compiler. The fast lane's instructions are tidied, then turned into machine code. On iPhone and iPad, and wherever the system refuses memory that can be run, the loop in `EngineFast.swift` runs them instead. `sh tools/jit/check.sh` runs `tools/jit/cases.js` with and without it and then random maths against Safari's engine; add `race` to time it against the other browsers' engines. CI does both on an Intel Mac and an M chip. `BLACKCOMB_NOJIT=1` switches it off.
- `ios/App/Intents.swift`: App Intents (Open in Blackcomb; Open in Float Window on Mac; Open in Pair on iPhone and iPad). Links queue in `Services.incoming`.
- `ios/ShareExtension/`: Share extension for iPhone and iPad (target and scheme `BlackcombShare`). Leaves links in `ios/App/ShareInbox.swift`. Embedded in the iPhone and iPad app; app group `group.com.nulljosh.lucarne`, bundle ID `com.nulljosh.lucarne.share`.
- `BLACKCOMB_PROFILE=name` env var gives a throwaway library, defaults and cookie store for QA runs.
- `ios/Tests/BlackcombTests.swift`: resolve, tabs, library, settings, a real WebKit compile of the blocker rules, and (macOS) the automation parser, auth and MCP/REST routing.
- `worker/index.js`: `/go?u=` demo proxy for the landing (strips frame-blocking headers; GET, iframe-only, no cookies, frame sandboxed without allow-same-origin).
- `landing/`: the icon's mountain as hero and footer (mountains.js moves it: tap to ski, drag to change the time, gondola), with a browser window inside the hero showing made-up pages (hero.js) and the feature cells; start.html stands alone; `privacy.html` and `support.html` are the URLs App Store Connect uses. Deployed via `deploy.sh`.
- `preview.sh`: App Store preview video. `sh preview.sh record` films the iPhone simulator, `sh preview.sh cut [start] [length]` makes the 886x1920 file for the listing.

## Build

```bash
cd ios && xcodegen generate
xcodebuild test -project Blackcomb.xcodeproj -scheme Blackcomb -destination 'platform=macOS'
xcodebuild build -project Blackcomb.xcodeproj -scheme Blackcomb -destination 'generic/platform=iOS Simulator'
```

Windows and Linux (`kmp/`, Java 17 and Gradle 8.10): `cd kmp && gradle jvmTest` tests the shared code, `gradle run` opens the desktop window. The desktop window keeps bookmarks and history in `.blackcomb` in the home folder. The Android app is its own project in `kmp/android/` (needs the Android SDK): `cd kmp/android && gradle assembleDebug`. It compiles the shared code and `Store.kt` from `kmp/src`. The Kotlin core check builds it, and it has no app icon yet.

## Rules

- Automation is a Mac-only feature that changes the entitlements (`network.server`). Do not attach it to a build under review without Joshua's yes, and keep it off by default.
- WebKit does the browsing and the OS keeps its own data. History and bookmarks are ours, stay on the device, and are never sent anywhere. Private tabs use a non-persistent data store and record nothing.
- Why this is no longer "one file, nothing saved": Apple rejected 1.0.0 under 4.3(a) (spam: looks like other apps) and macOS under 4.2 (minimum functionality: not different from a web view). The fix is real native features, not metadata. Keep `landing/privacy.html` true whenever storage changes.
- Keep `landing/support.html` a real support page: App Review rejected the old support URL (1.5) for not offering a way to ask for help.
- ASC record 6809355192 (created 2026-09-07, iOS platform added; macOS platform added later, both 1.0.0). Bundle com.nulljosh.lucarne. Installed name must match the App Store name: `CFBundleName` and `CFBundleDisplayName` are both Blackcomb (2.3.8 rejected a build that still said Lucarne). Rename the ASC listing only in the same step as attaching a build that carries the new name; the iOS build in review still installs as Madobe.

## The loop

Current resume state: `docs/LOOP-HANDOFF.md`.
