#!/bin/bash
# Builds North.app with the local macOS SDK (Command Line Tools is enough).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/Sources"
RES="$ROOT/Resources"
APP="$ROOT/build/North.app"
SDK="${SDK:-$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX*.sdk 2>/dev/null | sort -V | tail -1)}"
TARGET="arm64-apple-macosx15.0"

if [ -z "$SDK" ]; then
  echo "SDK not found" >&2
  exit 1
fi

SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(find "$SRC" -name '*.swift' | sort)

if [ "${#SOURCES[@]}" -eq 0 ]; then
  echo "No Swift sources found in $SRC" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -sdk "$SDK" -target "$TARGET" \
  -O -whole-module-optimization \
  -F "$SDK/System/Library/Frameworks" \
  -framework SwiftUI \
  -framework AppKit \
  -framework WebKit \
  -framework Combine \
  -framework AuthenticationServices \
  -framework PhotosUI \
  -framework UniformTypeIdentifiers \
  -o "$APP/Contents/MacOS/North" \
  "${SOURCES[@]}"

cp "$RES"/*.txt "$APP/Contents/Resources/"

# Build the app icon from the provided PNG, if available.
# The icon is capped at 256x256 and only the base sizes are emitted to keep
# the resulting ICNS small.
ICON_SRC="${ICON_SRC:-/Users/ved/Downloads/north-icon.png}"
if [ -f "$ICON_SRC" ]; then
  ICONSET_DIR="$(mktemp -d)"
  mkdir -p "$ICONSET_DIR/North.iconset"
  ICON_SRC_SMALL="$ICONSET_DIR/source-256.png"
  sips -z 256 256 "$ICON_SRC" --out "$ICON_SRC_SMALL"
  for s in 16 32 128 256; do
    sips -z $s $s "$ICON_SRC_SMALL" --out "$ICONSET_DIR/North.iconset/icon_${s}x${s}.png"
  done
  iconutil -c icns -o "$APP/Contents/Resources/North.icns" "$ICONSET_DIR/North.iconset"
  rm -rf "$ICONSET_DIR"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>North</string>
	<key>CFBundleName</key>
	<string>North</string>
	<key>CFBundleExecutable</key>
	<string>North</string>
	<key>CFBundleIconFile</key>
	<string>North.icns</string>
	<key>CFBundleIdentifier</key>
	<string>com.north.browser</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleVersion</key>
	<string>1.1</string>
	<key>CFBundleShortVersionString</key>
	<string>1.1</string>
	<key>LSMinimumSystemVersion</key>
	<string>11.0</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"
