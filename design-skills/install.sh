#!/usr/bin/env bash
# Install the design skills (awwwards, stageshow) into ~/.claude/skills.
# For cloud boxes that don't have them. Re-run to update; it overwrites files
# in place and leaves anything else in the target folders alone.
#
#   ./design-skills/install.sh                    # into ~/.claude/skills
#   SKILLS_DIR=/path ./design-skills/install.sh   # elsewhere
set -euo pipefail

SRC=$(cd "$(dirname "$0")" && pwd)
DEST=${SKILLS_DIR:-$HOME/.claude/skills}
mkdir -p "$DEST"

installed=""
for d in "$SRC"/*/; do
  name=$(basename "$d")
  [ -f "$d/SKILL.md" ] || continue
  mkdir -p "$DEST/$name"
  cp -R "$d." "$DEST/$name/"
  installed="$installed $name"
done

if [ -f "$DEST/stageshow/package.json" ]; then
  if command -v npm >/dev/null 2>&1; then
    (cd "$DEST/stageshow" && npm install --include=optional --no-audit --no-fund)
  else
    echo "warning: npm not found — stageshow installed without node_modules; run 'npm install --include=optional' in $DEST/stageshow" >&2
  fi
fi

echo ""
echo "installed into $DEST:"
for n in $installed; do echo "  $n -> $DEST/$n"; done
