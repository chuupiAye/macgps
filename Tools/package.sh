#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="${1:-$root/../}"
mkdir -p "$dest"
dest="$(cd "$dest" && pwd)"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$root/Info.plist")"
label="Mac位置修改-$version"
stage="$(mktemp -d "${TMPDIR:-/tmp}/maclocation-release.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
userdir="$stage/$label"
srcdir="$stage/Mac位置修改源码"
mkdir -p "$userdir" "$srcdir" "$stage/verify"
app="$userdir/Mac位置修改.app"
MACLOCATION_BUILD_DIR="$stage/build" bash "$root/build.sh" "$app"
cp "$root/Docs/使用说明.txt" "$root/Docs/真机验收.txt" "$userdir/"
rsync -a --exclude '.build/' --exclude '.git/' --exclude '.DS_Store' "$root/" "$srcdir/"
ditto -c -k --norsrc --keepParent "$userdir" "$stage/$label.zip"
ditto -c -k --norsrc --keepParent "$srcdir" "$stage/Mac位置修改源码-$version.zip"
ditto -x -k "$stage/$label.zip" "$stage/verify/"
ditto -x -k "$stage/Mac位置修改源码-$version.zip" "$stage/verify/"
diff -qr "$srcdir" "$stage/verify/Mac位置修改源码"
diff -qr "$userdir" "$stage/verify/$label"
checked="$stage/verify/$label/Mac位置修改.app"
codesign --verify --deep --strict --all-architectures "$checked"
for binary in "$checked/Contents/MacOS/MacLocation" "$checked/Contents/Helpers/MacLocationHelper"; do
    test -x "$binary"
    archs=" $(lipo -archs "$binary") "
    [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]]
done
cp "$stage/$label.zip" "$stage/Mac位置修改源码-$version.zip" "$dest/"
(cd "$dest" && shasum -a 256 "$label.zip" "Mac位置修改源码-$version.zip" > "$label-SHA256.txt")
printf 'Verified archives: %s/%s.zip\n' "$dest" "$label"
