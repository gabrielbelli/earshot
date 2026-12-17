#!/bin/sh
# Builds Earshot.app, universal (Apple Silicon and Intel), ad-hoc signed.
# With a version, also writes the release archive the Homebrew cask installs:
#
#   ./build.sh            # build/Earshot.app, version "dev"
#   ./build.sh 2.0.0      # also dist/earshot-2.0.0.zip and its SHA-256
#
# EARSHOT_BUILD_DIR sets the output folder (default: build). The app is put together in a
# temporary folder and replaces the old one only once it is signed, so a failed build keeps the
# last good app.
set -eu
cd "$(dirname "$0")"

usage() {
    echo "usage: ./build.sh [VERSION]   VERSION is N.N.N, for example 2.0.0" >&2
    exit 2
}
[ $# -le 1 ] || usage
version="${1:-dev}"
printf '%s\n' "$version" | grep -Eq '^(dev|[0-9]+\.[0-9]+\.[0-9]+)$' || usage
build_number="$version"
[ "$version" = dev ] && build_number=0

# The plugin inside the app carries the same version, so Stream Deck sees an update as one.
plugin_version=$(sed -n 's/^  "Version": "\(.*\)",$/\1/p' streamdeck/com.gabrielbelli.earshot.sdPlugin/manifest.json)
if [ "$version" != dev ] && [ "$plugin_version" != "$version.0" ]; then
    echo "the Stream Deck manifest says $plugin_version, not $version.0" >&2
    exit 1
fi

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
# The Stream Deck plugin, packaged as Stream Deck installs it (double-click the file).
streamdeck/make-profile.sh >/dev/null
# The device drawings, shared by the plugin and the Settings window.
cp -R streamdeck/com.gabrielbelli.earshot.sdPlugin/art "$app/Contents/Resources/art"
(cd streamdeck && zip -q -X -r "$app/Contents/Resources/Earshot.streamDeckPlugin" com.gabrielbelli.earshot.sdPlugin -x '*.DS_Store')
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
