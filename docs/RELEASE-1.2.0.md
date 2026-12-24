# Blackcomb 1.2.0: submission checklist

Status: prepared, not submitted. Submitting 1.2.0 for iPhone and Mac needs Joshua's yes. Nothing in App Store Connect has been changed.

## Before submitting

- [ ] Joshua's yes to submit 1.2.0 for iPhone and Mac (see `roadmap.md`, Next).
- [ ] Check in App Store Connect (record 6809355192) that the 1.2.0 builds for iOS and macOS are uploaded and processed. This could not be checked from the repo.
- [ ] Paste the `whatsNew` text from `metadata/version/1.2.0/en-US.json` into the What's New field on both platforms.
- [ ] Screenshots: the Mac set is in `launch/gallery`. Add iPhone screenshots of the tab overview, tab groups and Translate Page, at the sizes App Store Connect asks for.
- [ ] iPhone visual check in the simulator is not done yet: start page, tab overview, Pair, downloads to Files, dark mode.
- [ ] App preview video is not done yet. It is a separate roadmap item and does not block submission.

## App Review notes (Mac build)

- The Mac build includes Automation. It is off by default. When on, it only listens on the local machine (127.0.0.1), needs a token, refuses requests that carry an Origin header, and never lists or acts on private tabs.
- The `network.server` entitlement is there for the local listener. Say this in the review notes so it is not a surprise.
- Check `landing/privacy.html` still matches the app. Nothing should leave the device except normal browsing.

## Left alone on purpose

- No signing, entitlement, workflow or bundle changes. The version is already `1.2.0` in `ios/project.yml`.
- No changes to the app name, price, icon or listing name.
- `metadata/version/1.1.0/en-US.json` already names Automation in its description, though Mac 1.1.0 is live. Check the live Mac listing matches what you want.
