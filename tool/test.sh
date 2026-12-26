#!/usr/bin/env bash
# Runs the tests of the engine, then those of the app:
#
#     tool/test.sh                            all of them
#     tool/test.sh test/history_test.dart     of the app, only these
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. tool/env.sh

# Everything happens in a folder that is thrown away, and your own git settings stay out of it.
TMPDIR=$(mktemp -d)
export TMPDIR GIT_CONFIG_GLOBAL="$TMPDIR/gitconfig"
trap 'rm -rf "$TMPDIR"' EXIT

(cd engine && cargo test && cargo build --release --lib)
flutter test "$@"
