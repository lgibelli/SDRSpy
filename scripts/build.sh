#!/bin/bash
# Builds the release version into build/, signed only for this Mac, and checks it.
#   scripts/build.sh            prints where it is
# The build number comes from the version: 0.1.2 is 102. BUILD_NUMBER in the environment replaces it.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -n 's/^ *MARKETING_VERSION: "\([0-9.]*\)".*/\1/p' project.yml)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "project.yml has no version like 1.2.3" >&2; exit 1; }
IFS=. read -r major minor patch <<<"$version"
number=${BUILD_NUMBER:-$((major * 10000 + minor * 100 + patch))}
xcodegen generate >&2
rm -rf build/Build/Products/Release
xcodebuild -project SDRSpy.xcodeproj -scheme SDRSpy -configuration Release -derivedDataPath build \
  CURRENT_PROJECT_VERSION="$number" build | grep -E "error:|BUILD" >&2
app=build/Build/Products/Release/SDRSpy.app
scripts/check-release.sh "$app" >&2
[ "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = "$number" ] || { echo "the build number isn't $number" >&2; exit 1; }
echo "$app"
