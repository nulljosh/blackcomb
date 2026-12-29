#!/bin/bash
# Signs the apps GitHub built (artifact "store" of the store workflow) and makes the files to upload:
#   scripts/appstore.sh <folder with Blackcomb-iOS.zip and Blackcomb-macOS.zip> [out folder]
# The certificates and profiles are in ~/.appstoreconnect and never leave this Mac. It doesn't upload or submit.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KEYS=${KEYS:-$HOME/.appstoreconnect}; IN=$(cd "$1" && pwd); OUT=$(mkdir -p "${2:-build/appstore}" && cd "${2:-build/appstore}" && pwd)
PASS="$KEYS/ios/dist.p12.pass"; PRO="$KEYS/blackcomb"; TEAM=QMM486NPYC; ID=com.nulljosh.lucarne
WORK=$(mktemp -d); KC="$WORK/sign.keychain-db"; KP=$(uuidgen)
BEFORE=$(security list-keychains -d user | tr -d '" ')
cleanup() { security list-keychains -d user -s $BEFORE; security delete-keychain "$KC" 2>/dev/null || true; rm -rf "${WORK:?}"; }
trap cleanup EXIT

# On macOS 13 a new keychain sometimes can't find Apple's chain, however long you wait, so each one is tried on a small file first
keys() {
  security list-keychains -d user -s $BEFORE; security delete-keychain "$KC" 2>/dev/null || true
  KC="$WORK/sign$(uuidgen).keychain-db"   # a new name each time: a bad one is remembered by its path
  security create-keychain -p "$KP" "$KC"; security unlock-keychain -p "$KP" "$KC"; security set-keychain-settings "$KC"
  security import "$KEYS/ios/dist.p12" -k "$KC" -P "$(cat "$PASS")" -T /usr/bin/codesign > /dev/null
  security import "$KEYS/temida/installer.p12" -k "$KC" -P "$(cat "$PASS")" -T /usr/bin/productbuild -T /usr/bin/productsign > /dev/null
  security import "$KEYS/wwdr-g3.cer" -k "$KC" > /dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$KP" "$KC" > /dev/null
  security list-keychains -d user -s "$KC" $BEFORE
  WHO=$(security find-identity -v -p codesigning "$KC" | awk '/Apple Distribution/ {print $2; exit}')
  INST=$(security find-identity -v "$KC" | awk -F'"' '/Mac Developer Installer/ {print $2; exit}')
  [ -n "$WHO" ] && [ -n "$INST" ] || { echo "a signing certificate is missing"; exit 1; }
  cp /bin/ls "$WORK/try"; codesign --force -s "$WHO" "$WORK/try" 2> /dev/null && echo "keychain ready after $n"
}
for n in 1 2 3 4 5 6 7 8 9 10; do keys && break; [ $n = 10 ] && { echo "codesign can't use the certificate"; exit 1; }; sleep 15; done

# ours <project entitlements> <out> <app id key>: what the project asks for, plus the ids the store wants in the signature
ours() {
  cp "$1" "$2"; /usr/libexec/PlistBuddy -c "Delete :application-identifier" "$2" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :$3 string $TEAM.${4:-$ID}" -c "Add :com.apple.developer.team-identifier string $TEAM" "$2"
}

echo "iPhone"
mkdir "$WORK/Payload"; ditto -x -k "$IN/Blackcomb-iOS.zip" "$WORK/Payload"; APP="$WORK/Payload/Blackcomb.app"
[ "$(defaults read "$APP/Info.plist" CFBundleIdentifier)" = $ID ] && [ "$(ls "$APP/PlugIns")" = BlackcombShare.appex ] || { echo "not Blackcomb, or its extensions aren't the ones signed here"; exit 1; }
VERSION=$(defaults read "$APP/Info.plist" CFBundleShortVersionString)
cp "$PRO/IOS.profile" "$APP/embedded.mobileprovision"; xattr -cr "$APP"; chmod -R a+rX "$APP"
# the Share extension first: the app's signature covers it
EXT="$APP/PlugIns/BlackcombShare.appex"; cp "$PRO/SHARE.profile" "$EXT/embedded.mobileprovision"
ours "$HERE/../ios/ShareExtension/Share.entitlements" "$WORK/s.plist" application-identifier $ID.share
codesign --force --timestamp --entitlements "$WORK/s.plist" -s "$WHO" "$EXT"
ours "$HERE/../ios/Blackcomb.entitlements" "$WORK/i.plist" application-identifier
codesign --force --timestamp --entitlements "$WORK/i.plist" -s "$WHO" "$APP"
codesign --verify --strict "$APP"
(cd "$WORK" && rm -f "$OUT/Blackcomb-$VERSION.ipa" && zip -qry "$OUT/Blackcomb-$VERSION.ipa" Payload)

echo "Mac"
ditto -x -k "$IN/Blackcomb-macOS.zip" "$WORK/mac"; APP="$WORK/mac/Blackcomb.app"
[ "$(lipo -archs "$APP/Contents/MacOS/Blackcomb" | tr ' ' '\n' | sort | xargs)" = "arm64 x86_64" ] || { echo "not a universal build"; exit 1; }
cp "$PRO/MAC.profile" "$APP/Contents/embedded.provisionprofile"; xattr -cr "$APP"; chmod -R a+rX "$APP"
ours "$HERE/../ios/Blackcomb-macOS.entitlements" "$WORK/m.plist" com.apple.application-identifier
codesign --force --options runtime --timestamp --entitlements "$WORK/m.plist" -s "$WHO" "$APP"
codesign --verify --strict "$APP"
productbuild --component "$APP" /Applications --sign "$INST" --keychain "$KC" "$OUT/Blackcomb-$VERSION.pkg" > /dev/null
pkgutil --check-signature "$OUT/Blackcomb-$VERSION.pkg" | sed -n 2,3p
echo "ready: $OUT"
