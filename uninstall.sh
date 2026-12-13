#!/usr/bin/env bash
# Remove the symlinks and the hooks block. Leaves your data in ai-modes/ alone.
set -euo pipefail
DEST="${CLAUDE_DIR:-$HOME/.claude}"
for m in pair solve study debt phase; do [ -L "$DEST/skills/$m" ] && rm -f "$DEST/skills/$m"; done
for h in safe-run mode-set mode-guard mode-banner pair-unlock debt spec-check; do
  [ -L "$DEST/hooks/$h.sh" ] && rm -f "$DEST/hooks/$h.sh"
done
[ -L "$DEST/AI-PLAYBOOK.md" ] && rm -f "$DEST/AI-PLAYBOOK.md"
for r in ai-modes; do [ -L "$DEST/rules/$r.md" ] && rm -f "$DEST/rules/$r.md"; done
if [ -e "$DEST/settings.json" ] && command -v jq >/dev/null; then
  # Remove only our entries; other hooks stay, and events left empty are dropped.
  jq 'def ours: [.hooks[]?.command // ""] | any(test("mode-(guard|banner)\\.sh"));
      if .hooks then .hooks |= (map_values([.[] | select(ours | not)]) | with_entries(select(.value | length > 0))) else . end' \
    "$DEST/settings.json" > "$DEST/settings.json.new"
  mv "$DEST/settings.json.new" "$DEST/settings.json"
fi
echo "uninstalled. ai-modes/ data left in place."
