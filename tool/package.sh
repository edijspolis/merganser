#!/usr/bin/env bash
# Makes an install package for Debian, Ubuntu, Mint and their relatives, and says how to install it.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. tool/env.sh

version=$(sed -n 's/^version: *\([^+ ]*\).*/\1/p' pubspec.yaml)
# only a package knows its version, and looks for newer ones
stamp=$(date +%s)
flutter build linux --release --dart-define=MERGANSER_VERSION="$version" --dart-define=MERGANSER_BUILD="$stamp"

# The part that runs on servers brings everything it needs, as they may be older than this computer.
target=x86_64-unknown-linux-gnu
(cd engine && RUSTFLAGS="-C target-feature=+crt-static" cargo build --release --locked --bin merganser-server --target $target)

arch=$(dpkg --print-architecture)
package=build/merganser_${version}_$arch.deb

# It is put together away from the project, whose drive may not know about permissions.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
umask 022
root=$work/root
app=$root/usr/lib/merganser
doc=$root/usr/share/doc/merganser
mkdir -p "$root/DEBIAN" "$root/usr/bin" "$app" "$doc"
cp -r --no-preserve=mode,ownership build/linux/*/release/bundle/. "$app"
cp -r --no-preserve=mode,ownership linux/packaging/share "$root/usr"
cp --no-preserve=mode,ownership engine/target/$target/release/merganser-server "$app"
# a running program looks here to see whether another one took its place
echo "$version $stamp" > "$app/version"
chmod 755 "$app/merganser" "$app/merganser-server"
ln -s ../lib/merganser/merganser "$root/usr/bin/merganser"
strip --strip-unneeded "$app/merganser" "$app"/lib/*_plugin.so

cat > "$doc/copyright" <<END
Merganser
Copyright (C) 2026 Edijs Polis
Source code: https://github.com/edijspolis/merganser

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU General Public License for more details.

The whole text of the licence is in /usr/share/common-licenses/GPL-3

Merganser contains these parts made by others:

- Flutter and its packages. Their licences are in
  /usr/lib/merganser/data/flutter_assets/NOTICES.Z (zcat < NOTICES.Z)
- The fonts Funnel Display, Funnel Sans and JetBrains Mono, under the SIL Open
  Font License. It is in /usr/lib/merganser/data/flutter_assets/assets/fonts
- Rust libraries. Their names and licences are in
  /usr/share/doc/merganser/rust-libraries.gz
END
dart tool/packing.dart rust "$work/rust"
gzip -9n < "$work/rust" > "$doc/rust-libraries.gz"

# which packages the program needs, found by looking at what it links to
mkdir "$work/debian"
printf 'Source: merganser\n\nPackage: merganser\nArchitecture: any\n' > "$work/debian/control"
needs=$(cd "$work" && dpkg-shlibdeps -O --ignore-missing-info -l"$app/lib" "$app/merganser" "$app"/lib/*.so 2> "$work/log" | sed -n 's/^shlibs:Depends=//p')
[ -n "$needs" ] || { cat "$work/log" >&2; exit 1; }
# it opens these by name, which that can't see
needs="$needs, libegl1, libgl1, libgles2"

cat > "$root/DEBIAN/control" <<END
Package: merganser
Version: $version
Architecture: $arch
Maintainer: $(git config user.name || id -un)
Installed-Size: $(du -ks "$root/usr" | cut -f1)
Depends: $needs, git (>= 1:2.34)
Recommends: openssh-client
Suggests: git-lfs
Section: vcs
Priority: optional
Description: fast git client where your history is a river
 Every branch is a stream, and a duck shows where you are. Look through the
 history, commit files or single lines, settle merge conflicts by picking a
 side, push and pull.
END

# older systems can't read the compression that Ubuntu prefers
dpkg-deb --root-owner-group -Zxz --build "$root" "$package" > /dev/null

echo
echo "$package is ready, $(du -h "$package" | cut -f1). Install it with:"
echo "    sudo apt install --reinstall ./$package"
echo "and remove it with:"
echo "    sudo apt remove merganser"
