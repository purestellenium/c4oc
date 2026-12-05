#!/usr/bin/env bash
# On the Nest box: pull the latest main, reassemble everything, restart.
# Games in progress are in memory, so a restart ends them.
set -euo pipefail
cd "$(dirname "$0")/.."
git pull --ff-only
make -C asm clean
make -C asm
systemctl restart c4oc
systemctl --no-pager status c4oc | head -5
