#!/usr/bin/env bash
# Builds Merganser for Linux and starts it:
#
#     tool/run.sh                 opens the repository you had open last
#     tool/run.sh ~/code/thing    opens that one
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
. tool/env.sh

flutter build linux --release

# a relative path is relative to where you called this from
args=("$@")
if [ $# -gt 0 ]; then
  case "$1" in /*) ;; *) args[0]="$OLDPWD/$1" ;; esac
fi
exec build/linux/x64/release/bundle/merganser ${args[@]+"${args[@]}"}
