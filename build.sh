#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
DEST="${1:-$ROOT/../Mac位置修改.app}"
BUILD="${MACLOCATION_BUILD_DIR:-$ROOT/.build}"
case "$DEST" in *.app) ;; *) echo 'Build destination must be an .app bundle.' >&2; exit 1;; esac
mkdir -p "$BUILD" "$(dirname "$DEST")"
if [[ -e "$DEST" || -L "$DEST" ]]; then
  if [[ -L "$DEST" || "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null)" != local.movepin.desktop ]]; then
    echo 'Refusing to replace an unrelated bundle.' >&2; exit 1
  fi
fi
WORK="$(/usr/bin/mktemp -d "$BUILD/build.XXXXXXXX")"
STAGE="$(/usr/bin/mktemp -d "$(dirname "$DEST")/.mac-location.XXXXXXXX")"
trap '/bin/rm -rf "$WORK"; if [[ ! -e "$STAGE/prior.app" ]]; then /bin/rm -rf "$STAGE"; fi' EXIT
APP="$STAGE/Mac位置修改.app"
mkdir -p "$APP/Contents/"{MacOS,Helpers,Resources}
xcrun swiftc -O -swift-version 5 "$ROOT/LocationCore.swift" "$ROOT/Tests/main.swift" -o "$WORK/tests"
"$WORK/tests"
xcrun swiftc -O -swift-version 5 "$ROOT/UILogic.swift" "$ROOT/Tests/UILogic/main.swift" -o "$WORK/ui-tests"
"$WORK/ui-tests"
xcrun swiftc -O -swift-version 5 "$ROOT/AutoUpdater.swift" "$ROOT/Tests/AutoUpdater/main.swift" -o "$WORK/updater-tests"
"$WORK/updater-tests"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
for ARCH in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -sdk "$SDK" -target "$ARCH-apple-macos13.0" "$ROOT/LocationCore.swift" "$ROOT/Helper/main.swift" -o "$WORK/helper-$ARCH"
done
HELPER="$APP/Contents/Helpers/MacLocationHelper"
lipo -create "$WORK/helper-arm64" "$WORK/helper-x86_64" -output "$HELPER"
chmod 755 "$HELPER"
codesign --force --sign - --identifier local.movepin.desktop.helper --options runtime "$HELPER"
HASH="$(/usr/bin/shasum -a 256 < "$HELPER")"; HASH="${HASH%% *}"
[[ "$HASH" =~ ^[[:xdigit:]]{64}$ ]]
SIZE="$(/usr/bin/stat -f %z "$HELPER")"
printf 'let expectedHelperSHA256 = "%s"\nlet expectedHelperSize = %s\n' "$HASH" "$SIZE" > "$WORK/PinnedHelper.swift"
xcrun swiftc -O -swift-version 5 "$ROOT/PrivilegedAction.swift" "$WORK/PinnedHelper.swift" "$ROOT/Tests/HelperIntegrity/main.swift" -o "$WORK/test-helper"
"$WORK/test-helper" "$HELPER"
for ARCH in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -sdk "$SDK" -target "$ARCH-apple-macos13.0" -framework AppKit -framework CoreLocation -framework CoreServices -framework MapKit -framework QuartzCore "$ROOT/PrivilegedAction.swift" "$WORK/PinnedHelper.swift" "$ROOT/UILogic.swift" "$ROOT/AutoUpdater.swift" "$ROOT/GlassComponents.swift" "$ROOT/main.swift" -o "$WORK/gui-$ARCH"
done
lipo -create "$WORK/gui-arm64" "$WORK/gui-x86_64" -output "$APP/Contents/MacOS/MacLocation"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/AppIcon.icns" "$ROOT/AuthorQR.png" "$ROOT/LICENSE" "$ROOT/ORIGINAL-LICENSE" "$APP/Contents/Resources/"
chmod 755 "$APP/Contents/MacOS/MacLocation"
codesign --force --sign - --options runtime --entitlements "$ROOT/Entitlements.plist" "$APP"
codesign --verify --deep --strict --all-architectures "$APP"
[[ "$(shasum -a 256 < "$HELPER")" == "$HASH  -" ]]
if [[ -e "$DEST" ]]; then mv "$DEST" "$STAGE/prior.app"; fi
if ! mv "$APP" "$DEST"; then
  if [[ -e "$STAGE/prior.app" ]]; then mv "$STAGE/prior.app" "$DEST"; fi
  exit 1
fi
if [[ -e "$STAGE/prior.app" ]]; then /bin/rm -rf "$STAGE/prior.app"; fi
echo "Built: $DEST"
