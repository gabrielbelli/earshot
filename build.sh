#!/bin/sh
# Builds Earshot.app, universal (Apple Silicon and Intel), ad-hoc signed.
# With a version, also writes the release archive the Homebrew cask installs:
#
#   ./build.sh            # build/Earshot.app, version "dev"
#   ./build.sh 1.1.1      # also dist/earshot-1.1.1.zip and its SHA-256
#
# EARSHOT_BUILD_DIR sets the output folder (default: build). The app is put together in a
# temporary folder and replaces the old one only once it is signed, so a failed build keeps the
# last good app.
set -eu
cd "$(dirname "$0")"

usage() {
    echo "usage: ./build.sh [VERSION]   VERSION is N.N.N, for example 1.1.1" >&2
    exit 2
}
[ $# -le 1 ] || usage
version="${1:-dev}"
printf '%s\n' "$version" | grep -Eq '^(dev|[0-9]+\.[0-9]+\.[0-9]+)$' || usage
build_number="$version"
[ "$version" = dev ] && build_number=0

out="${EARSHOT_BUILD_DIR:-build}"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/Earshot.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

# Must agree with LSMinimumSystemVersion in Info.plist.
for arch in arm64 x86_64; do
    swiftc -O -warnings-as-errors -target "$arch-apple-macos14.0" Sources/*.swift -o "$stage/Earshot-$arch"
done
lipo -create "$stage/Earshot-arm64" "$stage/Earshot-x86_64" -output "$app/Contents/MacOS/Earshot"

swiftc -warnings-as-errors scripts/make-icon.swift -o "$stage/make-icon"
"$stage/make-icon" "$app/Contents/Resources/AppIcon.icns"
sed -e "s/__VERSION__/$version/g" -e "s/__BUILD__/$build_number/g" Info.plist > "$app/Contents/Info.plist"
codesign --force --sign - --identifier com.gabrielbelli.Earshot "$app"

mkdir -p "$out"
rm -rf "$out/Earshot.app"
mv "$app" "$out/Earshot.app"
echo "built $out/Earshot.app ($version)"

[ "$version" = dev ] && exit 0
mkdir -p dist
# ditto keeps the bundle intact and, with --norsrc, leaves this machine's extended attributes behind.
ditto -c -k --norsrc --keepParent "$out/Earshot.app" "dist/earshot-$version.zip"
shasum -a 256 "dist/earshot-$version.zip"
