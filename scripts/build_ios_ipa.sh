#!/bin/bash
# Build an unsigned device IPA for signing with a sideloading tool.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root/app"
flutter build ios --release --no-codesign

app_bundle="$PWD/build/ios/iphoneos/Runner.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_bundle/Info.plist")
build_number=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app_bundle/Info.plist")
platform=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms:0' "$app_bundle/Info.plist")
if [[ "$platform" != 'iPhoneOS' ]]; then
  echo 'Expected a device build, not a simulator build.' >&2
  exit 1
fi

output_dir="$PWD/build/ios/ipa"
mkdir -p "$output_dir"
ipa_path="$output_dir/fuckssj-v${version}+${build_number}-unsigned.ipa"
staging_dir=$(mktemp -d)
trap 'rm -rf "$staging_dir"' EXIT
mkdir "$staging_dir/Payload"
ditto "$app_bundle" "$staging_dir/Payload/Runner.app"
ditto -c -k --norsrc --keepParent "$staging_dir/Payload" "$ipa_path"
shasum -a 256 "$ipa_path"
echo "Unsigned IPA: $ipa_path"
