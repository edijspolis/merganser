#!/usr/bin/env bash
# Takes the pictures of the README anew, into docs/, and the one that GitHub shows with a link to the project: put
# docs/social-preview.png into the settings there by hand. Needs Python with Pillow.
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
    if f.stem == "social-preview":  # GitHub doesn't take WebP for this one
        Image.open(f).convert("RGB").save(f"docs/{f.name}", optimize=True)
    else:
        Image.open(f).save(f"docs/{f.stem}.webp", quality=88, method=6)
END
ls -l docs
