# Blackcomb roadmap

## Next
- [x] Share extension: send a link from Safari to a Blackcomb tab or the second Pair pane (2.1.0).
- [ ] kmp/ port for Android/Windows/Linux (see native fleet rollout)
- [x] Submit 2.0.0 for review (iOS and Mac), 2026-12-29. It replaces the 1.2.0 submission.

## Gaps against other browsers (research pass 2026-12-29)
Fixed in the next version: page dialogs, password sites, Choose File on the Mac, sign-in pop-ups, camera, microphone and location, plain http and router pages, links from private tabs staying private, asking before another app opens, Try Again on a failed page, Command-click and middle-click, long press to open in a tab, Print, pull to refresh, Web Inspector, back and forward lists, tab menu, find shortcuts, localhost, being offered links on the Mac.

Still open:
- [ ] Test on real devices: camera, microphone, location, Choose File, Print, pop-up sign-in.
- [ ] Default browser on iPhone and iPad (needs Apple's `web-browser` entitlement, requested by hand), and a Make Default button on the Mac.
- [ ] Passkeys on any site (needs Apple's `web-browser.public-key-credential` entitlement).
- [ ] Reopen the tabs from last time. Today a launch starts on the start page on purpose: Joshua's call.
- [ ] Bookmarks: edit, folders, reorder, import and export. History grouped by day, clearing by time range.
- [ ] More than one window on the Mac.
- [ ] Pinned tabs, drag to reorder the top strip, mute a tab and show which one is playing.
- [ ] Address bar: arrow keys through suggestions, complete the top match.
- [ ] Find in page: number of matches.
- [ ] Save a page, image or linked file from the context menu (WebKit's own Download items do nothing on the Mac).
- [ ] `window.print()` from a page's own print button.
- [ ] Error pages: certificate details and a way past them.
- [ ] Tracker blocking: a longer list and a per-site switch.
- [ ] Reader for the page in front, without saving it first. Dark pages that follow the system.
- [ ] Sound that keeps playing with the iPhone locked (App Review may ask why).
- [ ] Larger text sizes: check the toolbar, start tiles and tab chips.
- [ ] In Pair, a pop-up from the left page opens as a tab behind the pair.
- [ ] Web notifications: WebKit offers apps no way to do this yet.
- Still skipped on purpose: sync, VPN, AI chat, extensions, password manager, ads.

## Gap matrix (mobbin pass 2026-11-07)
Compared against App Store screens of Safari, Chrome, Edge, Firefox, Brave, DuckDuckGo, Orion, Arc Search, Opera, Aloha. One row per minor version, daily use first. Skipped on purpose: sync, VPN, AI chat, extensions, password manager, ads.

| # | Gap | Who has it | Size | Status |
|---|-----|-----------|------|--------|
| 1 | Downloads: save files (Mac ~/Downloads, iOS Files), a Downloads list | all ten | M | done in 1.1.0 |
| 2 | Address bar suggestions from your own history and bookmarks as you type | Safari, Chrome, Edge, Firefox, Orion | M | done in 1.1.0 |
| 3 | Keyboard: reopen closed tab (Shift-Cmd-T), Cmd-1..9 tabs, Cmd +/- zoom, Ctrl-Tab | Safari, Chrome, Orion (Mac) | S | done in 1.1.0 |
| 4 | Site icons on Favorites tiles and tabs, fetched from the site itself and kept on the device | Safari, Chrome, Orion, DDG | M | done in 1.1.0 |
| 5 | Fire button: close every tab and clear site data in one step | DuckDuckGo, Brave | S | done in 1.1.0 |
| 6 | Automatic HTTPS upgrade | Orion, DuckDuckGo, Brave | S | done in 1.2.0 |
| 7 | Tab overview grid with search (iPhone and iPad; Shift-Cmd-Backslash on Mac) | Safari, Chrome, Orion, Edge | L | done in 1.2.0 |
| 8 | Translate the page on device (Translation framework; Control-Cmd-T) | Chrome, Safari, Edge | L | done in 1.2.0; a long page takes ~30 s, translate visible text first if that bothers anyone |
| 9 | Tab groups (... menu, Tab Groups) | Safari, Orion | L | done in 1.2.0 |
| - | Unified title bar, tab close buttons, default Favorites, blue icon in dark mode | Safari | S | done (bd2fe27 and next) |

## Ingested 2026-10-30

## Ingested 2026-11-03

## Ingested 2026-11-06

## Ingested 2026-11-13
- [ ] Needs hotkey support (command r for refresh etc all the obvious).
- [ ] Needs top bar to be able to drag the window around.

## Ingested 2026-11-14

## Ingested 2026-11-18

## Ingested 2026-12-14

## Ingested 2026-12-17
- [x] (Note "Blackcomb") Look at Aside, "the browser built to do real work for you". Link only, no comment given. https://aside.com/ Opened the site on 2026-12-28. What it adds beyond the tagline (scheduled routines, an assistant that works with files and other apps) is all part of a built-in assistant, which is skipped on purpose; Automation on the Mac is Blackcomb's answer. No new gap for the matrix.

## Ingested 2026-12-19
- [ ] (Note "Blackcomb") Landing page should show some crazy three.js demo in the hero background, within the existing browser demo. It should show loading some crazy complex sites.

## Ingested 2026-12-22
- [ ] (Note "Blackcomb") Copy iOS (Safari). Search bar at bottom.
