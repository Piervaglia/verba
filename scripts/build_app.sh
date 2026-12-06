#!/bin/sh
# Builds Verba.app with the Command Line Tools alone: no Xcode, no xcodebuild.
#
#   scripts/build_app.sh             build/Verba.app, signed ad hoc
#   SIGN_IDENTITY="Name" scripts/…   signed with that identity instead
#
# The Xcode project stays the reference build. This is the same sources through
# SwiftPM (Package.swift), with the bundle put together by hand: executable,
# Info.plist, icon, signature.
#
# Signing matters more than it looks. macOS ties the Accessibility and
# Microphone grants to the code identity. An ad hoc signature ("-") is a hash
# of the binary, so every rebuild is a new app to macOS and both grants have to
# be given again. A named identity keeps them across rebuilds.
set -eu
cd "$(dirname "$0")/.."

APP_NAME="${APP_NAME:-Verba}"
BUNDLE_ID="${BUNDLE_ID:-com.pierluigivagliante.detta}"
VERSION="${VERSION:-2.0.0}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
# Where a copy given to others looks for updates (see Sources/Verba/Settings/Updater.swift). Empty
# for a build made on this Mac, which then never checks. Set by scripts/release.sh.
UPDATE_URL="${UPDATE_URL:-}"
# The public half of the key updates are signed with (scripts/sign_update.swift). An update
# that does not carry a valid signature for it is refused.
UPDATE_KEY="${UPDATE_KEY:-}"
ARCH="$(uname -m)"

swift build -c release --arch "$ARCH"
BIN_DIR="$(swift build -c release --arch "$ARCH" --show-bin-path)"

APP="build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Verba" "$APP/Contents/MacOS/$APP_NAME"

# FluidAudio_FluidAudio.bundle is deliberately left out. It holds the lexicon of
# FluidAudio's text to speech, which Verba never calls: it only transcribes. And
# SwiftPM's generated accessor looks for it at the root of the app, where a
# signed bundle may not keep loose files, so copying it into Resources would
# put it somewhere nothing reads.

# The icon straight from the asset catalog's PNGs, which already carry the
# names iconutil expects. actool would do this, and actool is Xcode's.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
cp Sources/Verba/Assets.xcassets/AppIcon.appiconset/icon_*.png "$ICONSET/"
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>$APP_NAME</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$APP_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$BUILD</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>DettaUpdateURL</key>
	<string>$UPDATE_URL</string>
	<key>DettaUpdateKey</key>
	<string>$UPDATE_KEY</string>
	<key>NSMicrophoneUsageDescription</key>
	<string>$APP_NAME records your voice while you hold the dictation shortcut. Depending on the engine chosen in Settings it is transcribed on this Mac, or sent to Groq or ElevenLabs.</string>
	<key>NSSpeechRecognitionUsageDescription</key>
	<string>$APP_NAME transcribes what you dictate on this Mac.</string>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Files written from a sandboxed shell come out quarantined, and LaunchServices
# refuses to open a quarantined app that is not notarized. This one was just
# compiled here, so there is nothing for the quarantine to vouch for.
xattr -cr "$APP"

# Ad hoc, the designated requirement would be the hash of this very binary, and
# macOS files the Accessibility and Microphone grants under that requirement:
# the next build is a stranger and both grants are gone. So it is stated here
# instead, as the bundle identifier alone, which every build of this app meets.
#
# The price, said plainly: any program signed on this Mac under the same
# identifier meets it too, and would inherit the two grants without asking. A
# named certificate does not have that hole, so with SIGN_IDENTITY set the
# requirement is left to codesign, which ties it to the certificate.
if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --options runtime --timestamp=none \
        --entitlements Support/Verba.entitlements \
        -r="designated => identifier \"$BUNDLE_ID\"" \
        --sign - "$APP"
else
    codesign --force --options runtime --timestamp=none \
        --entitlements Support/Verba.entitlements \
        --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict "$APP"

echo "Built $APP ($BUNDLE_ID, build $BUILD, signed: $SIGN_IDENTITY)"
