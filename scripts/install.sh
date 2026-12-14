#!/bin/bash
# ビルドして ~/Applications に置き、Claude Code の hook を登録して起動する。
# hook の登録は ~/.claude/settings.json を書き換える（控え: settings.json.claude-pet.bak）。
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-app.sh

DEST="$HOME/Applications/ClaudePet.app"
mkdir -p "$HOME/Applications"
pkill -x ClaudePet 2>/dev/null || true
rm -rf "$DEST"
cp -R build/ClaudePet.app "$DEST"

"$DEST/Contents/MacOS/ClaudePet" install-hooks
open "$DEST"
