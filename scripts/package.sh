#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
swift build --package-path "$project_dir" --configuration release --arch arm64 --arch x86_64
bin_dir="$(swift build --package-path "$project_dir" --configuration release --arch arm64 --arch x86_64 --show-bin-path)"
dist_dir="${1:-$project_dir/dist}"
if [[ "$dist_dir" != /* ]]; then
    dist_dir="$project_dir/$dist_dir"
fi
app_dir="$dist_dir/Folio.app"
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT
staged_app="$build_dir/Folio.app"

mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources" "$build_dir/AppIcon.iconset" "$dist_dir"
cp "$bin_dir/Folio" "$staged_app/Contents/MacOS/Folio"
cp "$project_dir/scripts/Info.plist" "$staged_app/Contents/Info.plist"
swift "$project_dir/scripts/Icon.swift" "$build_dir/AppIcon.iconset"
/usr/bin/iconutil --convert icns --output "$staged_app/Contents/Resources/AppIcon.icns" "$build_dir/AppIcon.iconset"
/usr/bin/codesign --force --sign - "$staged_app"
/usr/bin/codesign --verify --strict "$staged_app"
/usr/bin/ditto -c -k --keepParent "$staged_app" "$build_dir/Folio-macOS.zip"
/usr/bin/ditto "$staged_app" "$app_dir"
mv -f "$build_dir/Folio-macOS.zip" "$dist_dir/Folio-macOS.zip"

printf '%s\n' "$app_dir" "$dist_dir/Folio-macOS.zip"
