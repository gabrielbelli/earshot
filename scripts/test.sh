#!/bin/sh
# Builds and runs the tests. They use invented devices only: no audio default is changed, no USB
# device is opened, and settings are kept in memory, so nothing is written to disk.
# Sources/main.swift, which starts the app, is left out.
set -eu
cd "$(dirname "$0")/.."

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

sources=""
for file in Sources/*.swift; do
    [ "$file" = Sources/main.swift ] || sources="$sources $file"
done

# shellcheck disable=SC2086 # the file names contain no spaces
swiftc -warnings-as-errors $sources Tests/*.swift -o "$out/earshot-tests"
"$out/earshot-tests"
