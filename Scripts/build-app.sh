#!/bin/zsh
# Builds "Nesta FTP Client.app" with SwiftPM only (no Xcode needed).
#   Scripts/build-app.sh [debug|release]      default: release
# Signing: ad-hoc by default. For Developer ID:  SIGN_IDENTITY="Developer ID Application: …" Scripts/build-app.sh
set -euo pipefail

ROOT="${0:A:h:h}"
CONFIG="${1:-release}"
APP_NAME="Nesta FTP Client"
OUT="$ROOT/build"
APP="$OUT/$APP_NAME.app"

# The macOS 27 SDK implements SwiftUI's @State as a macro whose plugin ships only with Xcode.
# Pin the newest Command Line Tools SDK that does not need it.
if [[ -z "${SDKROOT:-}" ]]; then
  for v in 26.5 26 15.2; do
    if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX$v.sdk" ]]; then
      export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX$v.sdk"; break
    fi
  done
fi
echo "▸ SDK: ${SDKROOT:-default}"

echo "▸ swift build -c $CONFIG"
swift build --package-path "$ROOT" -c "$CONFIG" --arch arm64 --product NestaFTPClient
BIN="$(swift build --package-path "$ROOT" -c "$CONFIG" --arch arm64 --show-bin-path)/NestaFTPClient"

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NestaFTPClient"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

# Version = {major}.{minor:02}.{build:03}, e.g. 1.01.002. Resources/version holds "major.minor";
# Resources/build-number is incremented by every release build (debug builds and NO_BUMP=1 reuse it).
BASE_VERSION="$(tr -d ' \n' < "$ROOT/Resources/version")"
BUILD="$(tr -d ' \n' < "$ROOT/Resources/build-number")"
if [ "$CONFIG" = "release" ] && [ -z "${NO_BUMP:-}" ]; then BUILD=$((BUILD + 1)); echo "$BUILD" > "$ROOT/Resources/build-number"; fi
MAJOR="${BASE_VERSION%%.*}"; MINOR="${BASE_VERSION#*.}"
VERSION="$(printf '%d.%02d.%03d' "$MAJOR" "$((10#$MINOR))" "$BUILD")"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
echo "▸ Version $VERSION (build $BUILD)"
printf 'APPL????' > "$APP/Contents/PkgInfo"

cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
echo "▸ Compiling String Catalog"
python3 -I "$ROOT/Scripts/xcstrings2strings.py" "$ROOT/Resources/Localizable.xcstrings" "$APP/Contents/Resources"
for f in "$ROOT"/Resources/InfoPlist/*.strings; do
  lang="$(basename "$f" .strings)"; mkdir -p "$APP/Contents/Resources/$lang.lproj"
  plutil -convert binary1 -o "$APP/Contents/Resources/$lang.lproj/InfoPlist.strings" "$f"
done

echo "▸ Signing (Hardened Runtime)"
codesign --force --options runtime --timestamp=none \
  --entitlements "$ROOT/Resources/NestaFTPClient.entitlements" \
  --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"

echo "✔ Built: $APP"
