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
