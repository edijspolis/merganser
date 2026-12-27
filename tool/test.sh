#!/usr/bin/env bash
# Runs the tests of the engine, then those of the app:
#
#     tool/test.sh                            all of them
#     tool/test.sh test/history_test.dart     of the app, only these
#     tool/test.sh --far                      of the app, while git runs on a pretended server
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. tool/env.sh

# Everything happens in a folder that is thrown away, and your own git settings stay out of it.
TMPDIR=$(mktemp -d)
export TMPDIR GIT_CONFIG_GLOBAL="$TMPDIR/gitconfig"
trap 'rm -rf "$TMPDIR"' EXIT

if [ "${1:-}" = --far ]; then
    shift
    (cd engine && cargo build --release)
    export PRETEND_SERVER=$TMPDIR/server MERGANSER_MOUNTS=$TMPDIR/mounts MERGANSER_SSH=$PWD/tool/pretend/ssh MERGANSER_SERVER=$PWD/engine/target/release/merganser-server
    mkdir -p "$PRETEND_SERVER/home"
    echo "1 0 0:1 / / rw - fuse.sshfs me@far.test:/ rw" > "$MERGANSER_MOUNTS"
else
    (cd engine && cargo test && cargo build --release)
fi
flutter test "$@"
