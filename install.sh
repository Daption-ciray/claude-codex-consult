#!/usr/bin/env bash
# Install the codex_consult_session skill into ~/.claude/skills/.
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)/skills/codex_consult_session"
DEST_DIR="$HOME/.claude/skills"
DEST="$DEST_DIR/codex_consult_session"

[ -d "$SRC" ] || { echo "ERROR: $SRC not found (run from the cloned repo root)" >&2; exit 1; }

mkdir -p "$DEST_DIR"
rm -rf "$DEST"
cp -R "$SRC" "$DEST_DIR/"
chmod +x "$DEST/codex_consult.sh"

echo "Installed -> $DEST"
echo
echo "Verify:   bash \"$DEST/codex_consult.sh\" selftest"
echo "          bash \"$DEST/codex_consult.sh\" check"
echo "Use:      /codex_consult_session   (inside Claude Code)"
