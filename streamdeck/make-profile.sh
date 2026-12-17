#!/bin/sh
# Writes the picker profile the Earshot plugin switches to: profiles/Earshot Picker.streamDeckProfile,
# for a 15-key Stream Deck. Every key is a picker key; the plugin decides what each one shows from
# its position (Back, Output and Mic down the left column, devices on the others).
set -eu
cd "$(dirname "$0")"
plugin=com.gabrielbelli.earshot.sdPlugin
version=$(sed -n 's/^  "Version": "\(.*\)",$/\1/p' "$plugin/manifest.json")
profile=7B1E0A52-4C3D-5E8F-9A61-2D4C6E8F0A13
page=3C9D2E41-6B7A-5F80-8E12-4A6B8C0D2E57
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

dir="$stage/Profiles/$profile.sdProfile"
mkdir -p "$dir/Profiles/$page"
printf '%s' '{"AppVersion":"6.5.0","DeviceModel":"20GBA9901","DeviceSettings":null,"FormatVersion":1,"OSType":"macOS","OSVersion":"14.0","RequiredPlugins":["com.gabrielbelli.earshot"]}' > "$stage/package.json"
lower=$(printf '%s' "$profile" | tr 'A-F' 'a-f')
lowpage=$(printf '%s' "$page" | tr 'A-F' 'a-f')
printf '{"Device":{"Model":"20GBA9901","UUID":"%s"},"Name":"Earshot Picker","Pages":{"Current":"00000000-0000-0000-0000-000000000000","Default":"%s","Pages":["%s"]},"Version":"3.0"}' \
    "$lower" "$lowpage" "$lowpage" > "$dir/manifest.json"

actions=""
n=0
for row in 0 1 2; do
    for col in 0 1 2 3 4; do
        id=$(printf '5E0A%04X-0000-5000-8000-0000000000%02X' "$n" "$n" | tr 'A-F' 'a-f')
        [ -n "$actions" ] && actions="$actions,"
        actions="$actions\"$col,$row\":{\"ActionID\":\"$id\",\"LinkedTitle\":true,\"Name\":\"Picker key\",\"Plugin\":{\"Name\":\"Earshot\",\"UUID\":\"com.gabrielbelli.earshot\",\"Version\":\"$version\"},\"Resources\":null,\"Settings\":{},\"State\":0,\"States\":[{}],\"UUID\":\"com.gabrielbelli.earshot.slot\"}"
        n=$((n + 1))
    done
done
printf '{"Controllers":[{"Actions":{%s},"Type":"Keypad"}],"Icon":"","Name":""}' "$actions" > "$dir/Profiles/$page/manifest.json"

mkdir -p "$plugin/profiles"
out="$PWD/$plugin/profiles/Earshot Picker.streamDeckProfile"
rm -f "$out"
(cd "$stage" && zip -q -X -D -r "$out" package.json Profiles)
echo "wrote $plugin/profiles/Earshot Picker.streamDeckProfile"
