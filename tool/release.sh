#!/usr/bin/env bash
# Prepares a release of the version in pubspec.yaml: builds the package, and writes latest.json, by which every
# installed Merganser finds out about it. The packages for macOS and Windows are made on such computers; put them into
# build/release/<version>/ first, each with the .origin file that was made with it, or nobody there hears about this version. Then it helps to publish both on GitHub, and does nothing there by itself.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

no() { echo "$*" >&2; exit 1; }
home=https://github.com/edijspolis/merganser
version=$(sed -n 's/^version: *\([^+ ]*\).*/\1/p' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || no "The version in pubspec.yaml has to be three numbers, such as 1.6.0."

# what is published has to be what is in the repository
[ -z "$(git status --porcelain)" ] || no "Commit your changes first, or the release would have something in it that the repository doesn't."
git fetch --quiet --tags origin
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || no "Switch to main and push it first, as the release is made from what is on GitHub."
last=$(git tag --list 'v*' | sort -V | tail -1)
if [ -n "$last" ]; then
    [ "v$version" != "$last" ] || no "$version was released already. Raise the version in pubspec.yaml."
    [ "$(printf '%s\n' "$last" "v$version" | sort -V | tail -1)" = "v$version" ] || no "$version is older than $last, so nobody would hear about it."
fi

# the part of CHANGELOG.md under the heading of this version
notes=$(awk -v h="## $version" '$0 == h {on = 1; next} /^## / {on = 0} on' CHANGELOG.md | sed -e '/./,$!d')
[ -n "$notes" ] || no "Write down what is new in CHANGELOG.md first, under the heading \"## $version\"."

arch=$(dpkg --print-architecture)
name=merganser_${version}_$arch.deb
to=build/release/$version
mkdir -p "$to"

# what each system calls its package in latest.json, and the file; lib/model/updates.dart knows the same
files=("$arch=$name")
missing=()
others=()
for one in "macos=merganser_${version}_universal.dmg" "windows_x64=merganser_${version}_windows_x64.zip"; do
    if [ -f "$to/${one#*=}" ]; then
        files+=("$one")
        others+=("$to/${one#*=}")
    else
        missing+=("${one#*=}")
    fi
done
# all of them have to be made from what is published, and this takes less time than finding out later
. tool/env.sh
[ ${#others[@]} = 0 ] || dart tool/packing.dart check "${others[@]}" || no "Nothing was made."

bash tool/package.sh > /dev/null
cp "build/$name" "$to/$name"
version=$version notes=$notes python3 - "$to" "${files[@]}" <<'END'
import hashlib, json, os, sys
to, *files = sys.argv[1:]
packages = {}
for one in files:
    system, name = one.split("=", 1)
    data = open(os.path.join(to, name), "rb").read()
    packages[system] = {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
latest = {"version": os.environ["version"], "notes": os.environ["notes"], "packages": packages}
with open(os.path.join(to, "latest.json"), "w", encoding="utf-8") as f:
    json.dump(latest, f, ensure_ascii=False, indent=2)
END

# a page of GitHub with everything filled in but the files
ask=$(version=$version notes=$notes python3 -c 'import os, urllib.parse as u; v = os.environ["version"]; print(u.urlencode({"tag": "v" + v, "target": "main", "title": "Merganser " + v, "body": os.environ["notes"]}))')
echo "Merganser $version is ready in $to."
for one in ${missing[@]+"${missing[@]}"}; do
    echo "WITHOUT $one: put it there and run this again, or nobody on that system hears about $version."
done
echo "To publish it:"
echo
echo "1. Open this page:"
echo "   $home/releases/new?$ask"
echo "2. Drag these files into it, and no others, as latest.json only fits them: latest.json ${files[*]#*=}"
echo "3. Leave \"Set as the latest release\" ticked, and publish."
echo
echo "From then on, every installed Merganser that is older tells about it within a day. Those before 1.6.0 can't,"
echo "and on macOS and Windows those before 1.8.1."
