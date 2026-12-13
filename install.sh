#!/usr/bin/env bash
# Install the AI usage modes into ~/.claude (or $CLAUDE_DIR).
#
# FALLBACK for people who do not use the plugin: /plugin marketplace add CsabaKarsai/ai-modes
# is the supported install. This refuses to run when the plugin is installed.
#
# Symlinks the skills, hooks and playbook back to this repo, so editing a mode
# in place shows up as a diff here. Anything replaced is backed up first.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/claude"
DEST="${CLAUDE_DIR:-$HOME/.claude}"
BACKUP="$DEST/backups/ai-modes-$(date -u +%Y%m%dT%H%M%SZ)"

command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

# The plugin and this script would each register the hooks, so everything would run twice.
if { jq -e '(.plugins // {}) | keys | any(test("^ai-modes@"))' "$DEST/plugins/installed_plugins.json" ||
     jq -e '(.enabledPlugins // {}) | keys | any(test("^ai-modes@"))' "$DEST/settings.json"; } >/dev/null 2>&1; then
  echo "ai-modes is installed as a Claude Code plugin; use that and do not run install.sh." >&2
  echo "To switch to this script instead, remove the plugin first: /plugin uninstall ai-modes" >&2
  exit 1
fi

# Data dir was named ai-mode before; move it once so sessions, debt log and guard.conf carry over.
[ -d "$DEST/ai-mode" ] && [ ! -e "$DEST/ai-modes" ] && mv "$DEST/ai-mode" "$DEST/ai-modes"
mkdir -p "$DEST"/{hooks,skills,rules,ai-modes/sessions,ai-modes/unlocked,backups}

keep() { [ -e "$1" ] && [ ! -L "$1" ] && { mkdir -p "$BACKUP"; cp -a "$1" "$BACKUP/"; }; return 0; }
link() { keep "$2"; rm -rf "$2"; ln -s "$1" "$2"; }

for m in pair solve study debt; do link "$SRC/skills/$m" "$DEST/skills/$m"; done
# Retired by earlier versions (phases, spec checking): drop our own dangling links.
for stale in "$DEST/skills/phase" "$DEST/hooks/spec-check.sh"; do [ -L "$stale" ] && rm -f "$stale"; done
for h in "$SRC"/hooks/*.sh; do chmod +x "$h"; link "$h" "$DEST/hooks/$(basename "$h")"; done
link "$SRC/AI-PLAYBOOK.md" "$DEST/AI-PLAYBOOK.md"
for r in "$SRC"/rules/*.md; do link "$r" "$DEST/rules/$(basename "$r")"; done

SETTINGS="$DEST/settings.json"
[ -e "$SETTINGS" ] || echo '{}' > "$SETTINGS"
keep "$SETTINGS"
# Replace only our own entries (identified by the script they run) and keep every other hook.
# The hook definitions come from the plugin's hooks.json, pointed at the linked scripts.
jq -s '
  def ours: [.hooks[]?.command // ""] | any(test("mode-(guard|banner)\\.sh"));
  .[0] as $cur
  | (.[1].hooks | walk(if type == "string" then gsub("\\$\\{CLAUDE_PLUGIN_ROOT\\}"; "$HOME/.claude") else . end)) as $add
  | $cur | .hooks = (reduce ($add | keys[]) as $ev (($cur.hooks // {});
      .[$ev] = ([(.[$ev] // [])[] | select(ours | not)] + $add[$ev])))
' "$SETTINGS" "$SRC/hooks/hooks.json" > "$SETTINGS.new"
mv "$SETTINGS.new" "$SETTINGS"

echo "installed into $DEST"
[ -d "$BACKUP" ] && echo "replaced files backed up to $BACKUP"

# The modes section now loads from rules/ai-modes.md. An older install appended it to
# CLAUDE.md; a second copy there would load the rules twice.
if grep -q '^## AI usage modes' "$DEST/CLAUDE.md" 2>/dev/null; then
  echo
  echo "Remove the '## AI usage modes' section from $DEST/CLAUDE.md:"
  echo "it now loads from $DEST/rules/ai-modes.md."
fi

echo
echo "Verify inside Claude Code (not a plain shell - hooks only run there):"
echo "  ask Claude to write a file while in pair; it should be denied."
