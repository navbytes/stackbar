#!/bin/sh
# Builds the signed Stackbar.app with its widget from this checkout and installs
# it on this Mac:
#   - /Applications/Stackbar.app (replacing a running copy)
#   - stackbarctl linked into ~/.local/bin
#   - the first-party plugins' signed bundles, which Stackbar installs from
#     the store on first run (scripts/embed-stackbarkit.sh)
#
# Needs Xcode 26, xcodegen (brew install xcodegen) and an Xcode account for
# the team in project.yml. The first run on a Mac may need
# STACKBAR_ALLOW_PROVISIONING=1 to let Xcode register the App IDs.
set -eu
cd "$(dirname "$0")/.."
[ "$(uname)" = Darwin ] || { echo "install: run this on a Mac" >&2; exit 1; }
command -v xcodegen >/dev/null || { echo "install: brew install xcodegen" >&2; exit 1; }

DERIVED=build/xcode
DEST=${STACKBAR_INSTALL_DIR:-/Applications}
PROVISIONING=""
[ -n "${STACKBAR_ALLOW_PROVISIONING:-}" ] && PROVISIONING=-allowProvisioningUpdates

xcodegen generate --quiet
# shellcheck disable=SC2086
xcodebuild -quiet -project Stackbar.xcodeproj -scheme Stackbar -configuration Release \
    -destination 'platform=macOS' -derivedDataPath "$DERIVED" -skipPackagePluginValidation $PROVISIONING build
APP="$DERIVED/Build/Products/Release/Stackbar.app"
[ -d "$APP" ] || { echo "install: xcodebuild produced no $APP" >&2; exit 1; }

swift build -c release --product stackbarctl
scripts/embed-stackbarkit.sh "$APP" "$(swift build -c release --show-bin-path)"
# The store, links and update feed of this build (Packaging/distribution.json).
python3 scripts/distribution.py plist "$APP/Contents/Info.plist"

# Adding files invalidates the app's signature. Prefer a local Developer ID
# Application certificate for the same team (when present in the Keychain) so
# local installs keep the same Privacy/TCC designated requirement as released
# builds; otherwise keep the identity Xcode used.
XCODE_IDENTITY=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)
TEAM=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p' | head -1)
IDENTITY="${STACKBAR_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && [ -n "$TEAM" ] && [ "$TEAM" != "not set" ]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n "s/.*\"\(Developer ID Application:.*(${TEAM})\)\".*/\1/p" | head -1)
fi
[ -n "$IDENTITY" ] || IDENTITY="$XCODE_IDENTITY"
[ -n "$IDENTITY" ] || IDENTITY=-

sign() { codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$@"; }

if [ "$IDENTITY" != "$XCODE_IDENTITY" ]; then
    rm -f "$APP/Contents/embedded.provisionprofile" "$APP/Contents/PlugIns/StackbarWidget.appex/Contents/embedded.provisionprofile"
    SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
    if [ -d "$SPARKLE" ]; then
        for xpc in "$SPARKLE"/Versions/B/XPCServices/*.xpc; do
            [ -d "$xpc" ] && sign --preserve-metadata=entitlements "$xpc"
        done
        sign "$SPARKLE/Versions/B/Autoupdate"
        sign "$SPARKLE/Versions/B/Updater.app"
    fi
    for framework in "$APP"/Contents/Frameworks/*.framework "$APP"/Contents/Frameworks/*.dylib; do
        [ -e "$framework" ] && sign "$framework"
    done
    WIDGET_ENTITLEMENTS=$(mktemp -t stackbar-widget)
    sed 's/\$(AppIdentifierPrefix)//' Packaging/Widget.entitlements > "$WIDGET_ENTITLEMENTS"
    python3 scripts/distribution.py entitlements "$WIDGET_ENTITLEMENTS"
    sign --entitlements "$WIDGET_ENTITLEMENTS" "$APP/Contents/PlugIns/StackbarWidget.appex"
    rm -f "$WIDGET_ENTITLEMENTS"
    APP_ENTITLEMENTS=$(mktemp -t stackbar-entitlements)
    cp Packaging/Stackbar.entitlements "$APP_ENTITLEMENTS"
    python3 scripts/distribution.py entitlements "$APP_ENTITLEMENTS"
    sign "$APP/Contents/MacOS/stackbarctl"
    sign --entitlements "$APP_ENTITLEMENTS" "$APP"
    rm -f "$APP_ENTITLEMENTS"
else
    ENTITLEMENTS=$(mktemp -t stackbar-entitlements)
    codesign -d --entitlements - --xml "$APP" > "$ENTITLEMENTS" 2>/dev/null
    sign "$APP/Contents/MacOS/stackbarctl"
    sign --entitlements "$ENTITLEMENTS" "$APP"
    rm -f "$ENTITLEMENTS"
fi
codesign --verify --deep --strict "$APP"

osascript -e 'tell application id "io.navbytes.stackbar" to quit' >/dev/null 2>&1 || true
pkill -x Stackbar 2>/dev/null || true
rm -rf "$DEST/Stackbar.app"
ditto "$APP" "$DEST/Stackbar.app"

mkdir -p "$HOME/.local/bin"
ln -sf "$DEST/Stackbar.app/Contents/MacOS/stackbarctl" "$HOME/.local/bin/stackbarctl"
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "install: add ~/.local/bin to PATH to use stackbarctl" ;; esac

open "$DEST/Stackbar.app"
echo "installed $DEST/Stackbar.app"
"$DEST/Stackbar.app/Contents/MacOS/stackbarctl" doctor
