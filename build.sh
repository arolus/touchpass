#!/bin/bash
# Пересобирает бинарь touchpass и app-бандл TouchPass.app.
# Бандл нужен для стабильной идентичности (Touch ID / Keychain / статус-бар).
set -euo pipefail
cd "$(dirname "$0")"

# Version lives in VERSION (MAJOR.MINOR.PATCH) and goes into the bundle's
# Info.plist. A new VERSION pushed to the public mirror triggers a CI release
# that every installed copy auto-updates to, so bumping is deliberate:
# plain ./build.sh builds the version as-is; ./build.sh --bump increments PATCH.
if [ "${1:-}" = "--bump" ]; then
    PREV="$(tr -d '[:space:]' < VERSION)"
    MAJOR="${PREV%%.*}"
    MINOR="$(echo "$PREV" | cut -d. -f2)"
    PATCH="$(echo "$PREV" | cut -d. -f3)"
    VERSION="$MAJOR.$MINOR.$((PATCH + 1))"
    printf '%s\n' "$VERSION" > VERSION
else
    VERSION="$(tr -d '[:space:]' < VERSION)"
fi

echo "==> Компиляция touchpass $VERSION (swift build)..."
swift build -c release
BIN=".build/release/touchpass"

echo "==> Сборка TouchPass.app..."
APP="TouchPass.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
sed "s|__VERSION__|$VERSION|g" assets/Info.plist > "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/touchpass"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# The Safari web extension (context menu search). SwiftPM cannot build an .appex,
# so it is assembled by hand: a small binary with the extension entry point, the
# plist and the web resources.
echo "==> Building the Safari extension..."
APPEX="$APP/Contents/PlugIns/TouchPassSafari.appex"
mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
sed "s|__VERSION__|$VERSION|g" SafariExtension/Info.plist > "$APPEX/Contents/Info.plist"
cp -R SafariExtension/Resources/ "$APPEX/Contents/Resources/"
sed -i '' "s|__VERSION__|$VERSION|g" "$APPEX/Contents/Resources/manifest.json"
swiftc -O -parse-as-library -application-extension -target "$(uname -m)-apple-macos14.0" \
    -module-name TouchPassSafari -Xlinker -e -Xlinker _NSExtensionMain \
    SafariExtension/Handler.swift Sources/TouchPassCore/VideoLink.swift Sources/TouchPassCore/VideoInbox.swift -o "$APPEX/Contents/MacOS/TouchPassSafari"

# Signing. With the ARSIDIAN Developer ID certificate in the keychain and the
# provisioning profile in assets/, the bundle is signed by the team: a stable
# identity, so Accessibility / Screen Recording grants and Keychain access
# survive updates, and the 2FA items can live in iCloud Keychain. Without them
# (another machine, CI) it falls back to the old ad-hoc signature, with no
# entitlements — restricted entitlements without a profile would kill the app.
# The identity lives in a dedicated keychain (~/.appstoreconnect/developer-id/):
# codesign in a background session (tmux, launchd) cannot use a key in the
# login keychain without the login password. Its random password is a login
# keychain item (service com.arsidian.signing-keychain), readable here without
# prompts. If it is ever lost, rebuild the keychain from devid.key + devid.cer
# in the same folder (covered by secrets-backup) — see README.
TEAM_ID="K8ZZA5DA72"
PROFILE="assets/TouchPass.provisionprofile"
SIGN_DIR="$HOME/.appstoreconnect/developer-id"
SIGN_KC="$SIGN_DIR/signing.keychain-db"
IDENTITY=""
SIGN_PASS="$(security find-generic-password -s com.arsidian.signing-keychain -w 2>/dev/null || true)"
if [ -f "$SIGN_KC" ] && [ -n "$SIGN_PASS" ]; then
    security unlock-keychain -p "$SIGN_PASS" "$SIGN_KC"
    # codesign resolves identities only through the search list: append the
    # signing keychain once, keeping the existing entries.
    if ! security list-keychains -d user | grep -q "$SIGN_KC"; then
        eval "security list-keychains -d user -s $(security list-keychains -d user | tr '\n' ' ') \"$SIGN_KC\""
    fi
    # By SHA-1, not by name: unambiguous even if a copy shows up in another keychain.
    IDENTITY="$(security find-identity -v -p codesigning "$SIGN_KC" 2>/dev/null \
        | sed -n "s/^ *[0-9]*) \([0-9A-F]\{40\}\) \"Developer ID Application: .*($TEAM_ID)\"/\1/p" | head -1)"
fi
if [ -n "$IDENTITY" ] && [ -f "$PROFILE" ] && [ "${TOUCHPASS_ADHOC:-}" != "1" ]; then
    echo "==> Signing with the ARSIDIAN Developer ID ($TEAM_ID)"
    cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
    # Inside out: the app's signature seals the already signed extension.
    codesign --force --options runtime --timestamp --keychain "$SIGN_KC" \
        --entitlements SafariExtension/TouchPassSafari.entitlements --sign "$IDENTITY" "$APPEX"
    codesign --force --options runtime --timestamp --keychain "$SIGN_KC" \
        --entitlements assets/TouchPass.entitlements --sign "$IDENTITY" "$APP"
    codesign --verify --strict "$APP"
else
    echo "==> Ad-hoc signature (no Developer ID certificate or profile here)"
    codesign --force --entitlements SafariExtension/TouchPassSafari.entitlements --sign - "$APPEX" 2>/dev/null || true
    codesign --force --sign - "$APP" 2>/dev/null || echo "⚠️ codesign failed (not critical)"
fi

echo "==> Готово: $(pwd)/$APP (версия $VERSION)"
echo "    Настройка (GUI): ./$APP/Contents/MacOS/touchpass"
