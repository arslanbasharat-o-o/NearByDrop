#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
source_app="${1:?Pass the built Debug Nearby Drop.app path}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/publisher"
php "$root/diagnostics/hostinger/tests/announcements.php" "$scratch/publisher"
app="$scratch/Nearby Drop Tests.app"
ditto "$source_app" "$app"
test_id="com.arslanbasharat.NearByDrop.WorkspaceTests.$RANDOM$RANDOM"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $test_id" "$app/Contents/Info.plist"
binary="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")"
codesign --force --deep --sign - "$app" >/dev/null 2>&1
NEARBYDROP_SELF_TEST=1 XCODE_RUNNING_FOR_PREVIEWS=1 \
NEARBYDROP_PHP_FEED="$scratch/publisher/interop-feed.json" \
NEARBYDROP_PHP_PUBLIC="$(cat "$scratch/publisher/interop-public.txt")" \
"$app/Contents/MacOS/$binary" --test-workspace
