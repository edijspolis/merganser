#!/usr/bin/env bash
# Makes a disk image for macOS, for Intel and Apple Silicon. Runs on a Mac.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. tool/env.sh
export LANG=en_US.UTF-8 # or CocoaPods complains

version=$(sed -n 's/^version: *\([^+ ]*\).*/\1/p' pubspec.yaml)
# only a package knows its version, and looks for newer ones
flutter build macos --release --dart-define=MERGANSER_VERSION="$version"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app=$work/image/Merganser.app
mkdir "$work/image"
ditto build/macos/Build/Products/Release/merganser.app "$app"
ln -s /Applications "$work/image/Applications"
# before it is signed, as nothing in there may change afterwards
assets=$app/Contents/Frameworks/App.framework/Resources/flutter_assets
dart tool/packing.dart licences "$app/Contents/Resources/licences" "$assets" x86_64-apple-darwin aarch64-apple-darwin
# without a certificate, Flutter leaves a permission for debuggers in the app, and this takes it out
codesign --force --sign - --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"

# the names are those that lib/model/updates.dart asks for
image=build/merganser_${version}_universal.dmg
hdiutil create -quiet -ov -volname "Merganser $version" -srcfolder "$work/image" -format UDZO "$image"
hdiutil verify -quiet "$image"

echo
echo "$image is ready, $(du -h "$image" | cut -f1 | tr -d ' ')."
dart tool/packing.dart origin "$image"
