# Blackcomb roadmap

## Next
- Recommended next feature after 1.2.0 (2026-12-22, for Joshua to confirm; not picked yet): the Share extension below, as 1.3.0. It is the top open item and the one deferred from 1.0.0 as real native functionality. Its build needs a signed extension target and an app group, which are signing changes that need Joshua.
- [ ] Share extension: send a link from Safari to a Blackcomb tab or the second Pair pane. Dropped from 1.0.0 because it needs an app group and a signed extension target.
- [ ] Share extension: send a link from Safari to a Blackcomb tab or the second Pair pane. Dropped from 1.0.0 because it needs an app group and a signed extension target. Until then the Shortcuts actions Open in Blackcomb and Open in Pair (iPhone and iPad) take a link; the extension itself needs Joshua's yes.
- [ ] kmp/ port for Android/Windows/Linux (see native fleet rollout)
- [x] App Store preview video: prepare the editing and cutting steps only (Joshua's choice). `sh preview.sh cut` makes the listing file from a recording. No video has been filmed yet; `sh preview.sh record` is there for when Joshua wants one.
- [ ] Submit 1.2.0 for review (iOS and Mac). Needs Joshua's yes; the Mac build carries Automation (network.server entitlement, off by default).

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
- [x] (Note "Blackcomb") "What's next?" Pick the next feature after 1.2.0. Picked (owner said pick one small feature): Copy Link, in the More menu and Site menu (Shift-Cmd-C). The Share extension stays open under Next.

## Ingested 2026-12-17
- [ ] (Note "Blackcomb") Look at Aside, "the browser built to do real work for you". Link only, no comment given. https://aside.com/
- [ ] (Note "Bugle Blackcomb Atlin") App names only, no detail. Question: which job was this for?

## Ingested 2026-12-19
- [ ] (Note "Blackcomb") Landing page should show some crazy three.js demo in the hero background, within the existing browser demo. It should show loading some crazy complex sites.

## Ingested 2026-12-22
- [ ] (Note "Blackcomb") Copy iOS (Safari). Search bar at bottom.
