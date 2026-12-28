#!/usr/bin/env bash
# Takes the pictures of the README anew, into docs/. Needs Python with Pillow.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. tool/env.sh

TMPDIR=$(mktemp -d)
export TMPDIR GIT_CONFIG_GLOBAL="$TMPDIR/gitconfig" PICTURES="$TMPDIR/pictures"
trap 'rm -rf "$TMPDIR"' EXIT
mkdir "$PICTURES"

(cd engine && cargo build --release)
flutter test tool/draw_pictures.dart
mkdir -p docs
python3 - "$PICTURES" <<'END'
import pathlib, sys
from PIL import Image
for f in sorted(pathlib.Path(sys.argv[1]).glob("*.png")):
    Image.open(f).save(f"docs/{f.stem}.webp", quality=88, method=6)
END
ls -l docs
