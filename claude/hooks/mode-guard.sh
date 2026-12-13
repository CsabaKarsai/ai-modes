#!/usr/bin/env bash
# PreToolUse guard: enforces the active AI-usage mode on file-writing tools.
#
#   pair  (default) -> every write denied until the path is explicitly unlocked
#                      as agreed scaffolding (see pair-unlock.sh)
#   study           -> only notes writable; the user types every line of code
#   solve           -> nothing denied
#
# In every mode the agent may not switch modes or write ~/.claude/ai-modes/, and the
# guard's own hooks and mode skills follow the active mode instead of being exempt.
#
# Knows nothing about languages, frameworks or skill areas. Which work deserves
# the learning tax is decided by which mode was chosen, not by this script.
set -uo pipefail

ROOT="$HOME/.claude/ai-modes"
# shellcheck source=/dev/null
[ -f "$ROOT/guard.conf" ] && . "$ROOT/guard.conf"
: "${EXEMPT:=^$HOME/\.claude/|^/tmp/claude-|/\.git/}"
: "${NOTES_OK:=\.(md|markdown|txt|rst|adoc)$}"
# Where this script really lives: ~/.claude/hooks via install.sh, the plugin's hooks/ directory as a plugin.
PLUGIN_ROOT=$(dirname "$(dirname "$(realpath "${BASH_SOURCE[0]}")")")
HOOKS="$PLUGIN_ROOT/hooks"

IN=$(cat)
SID=$(jq -r  '.session_id // ""'           <<<"$IN")
TOOL=$(jq -r '.tool_name // ""'            <<<"$IN")
FP=$(jq -r   '.tool_input.file_path // ""' <<<"$IN")
CMD=$(jq -r  '.tool_input.command // ""'   <<<"$IN")
CWD=$(jq -r  '.cwd // ""'                  <<<"$IN")

# State is the mode; absent = pair. A leftover "phase:mode" file from an older install reads as its mode.
MODE=pair
[ -n "$SID" ] && [ -s "$ROOT/sessions/$SID" ] && MODE=$(cat "$ROOT/sessions/$SID")
MODE="${MODE#*:}"
UNLOCKED="$ROOT/unlocked/$SID"

# Resolve a possibly-relative target against the session's working directory.
abspath() {
  local p="$1"
  case "$p" in
    /*) ;;
    "~/"*) p="$HOME/${p#\~/}" ;;
    *) [ -n "$CWD" ] && p="$CWD/$p" ;;
  esac
  realpath -m "$p" 2>/dev/null || printf '%s' "$p"
}

deny() {
  jq -n --arg r "${1//@HOOKS@/$HOOKS}" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}

PAIR_MSG='pair mode. Writes are locked here. This mode was chosen to learn this task, so the load-bearing lines belong to the user.

Decide together first: state the constraints, name the real alternatives (names only, no verdict,
and never invent options to fill the format), ask which one wins and why, then WAIT for the answer.
Mark the delta, then agree the split - which lines carry the mechanism (theirs), which are scaffolding (yours).

Then, for each file that is agreed scaffolding, unlock it and write it:
  @HOOKS@/pair-unlock.sh PATH

Never unlock the load-bearing part. Describe it in words, name the file and the location, then wait.
Do not route around this with a Bash redirect, heredoc or an in-place edit.
For speed instead of learning right now, the user types /solve.'

STUDY_MSG='study mode. Only notes and documents are writable - the user types every line of code.
Explain what to write and why, then wait for them to produce it, then review what they wrote.
Do not route around this with a Bash redirect, heredoc or an in-place edit.'

SWITCH_MSG='Mode switches are user-only: the user types /solve, /pair or /study and the prompt hook applies it.
Do not run mode-set.sh or write ~/.claude/ai-modes/ yourself, in any mode.'

# Hardcoded rather than in guard.conf, because guard.conf is itself state the agent must not rewrite.
STATE_RE='^('"$HOME"'|~|\$HOME)/\.claude/ai-modes/'
# Guard code is wherever it is installed: ~/.claude/{hooks,skills} (install.sh) or the plugin directory.
RE_ESC=$(printf '%s' "$PLUGIN_ROOT" | sed 's/[][\\.*^$+?(){}|]/\\&/g')
SELF_RE='^('"$HOME"'|~|\$HOME)/\.claude/(hooks|skills/(pair|solve|study|debt))/|^'"$RE_ESC"'/(hooks|skills)/'
# mode-set.sh in command position (line start or after ; & | ( ` $( ), past env assignments and wrappers.
RUN_SWITCH_RE='(^|[;&|(`]|\$\()[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*((bash|sh|zsh|exec|env|command|source|\.)[[:space:]]+)*[^[:space:];&|]*mode-set\.sh'

# Decide for one write target.
check() {
  local raw="$1" p; p=$(abspath "$raw")
  # Mode state is written only by the hooks, never by the agent, whatever the mode.
  if printf '%s\n%s' "$p" "$raw" | grep -Eq "$STATE_RE"; then deny "$SWITCH_MSG"; fi
  # The guard's own code is not exempt tooling: it follows the active mode like any project file.
  if ! printf '%s\n%s' "$p" "$raw" | grep -Eq "$SELF_RE"; then
    printf '%s' "$p"   | grep -Eq "$EXEMPT" && return 0
    printf '%s' "$raw" | grep -Eq "$EXEMPT" && return 0
  fi
  case "$MODE" in
    solve) ;;   # nothing is denied and nothing is logged
    study) printf '%s' "$p" | grep -Eq "$NOTES_OK" || deny "$STUDY_MSG" ;;
    *)     grep -qxF "$p" "$UNLOCKED" 2>/dev/null || deny "$PAIR_MSG" ;;   # pair, and any unreadable state
  esac
  return 0
}

case "$TOOL" in
  Write|Edit|NotebookEdit)
    [ -n "$FP" ] && check "$FP"
    ;;
  Bash)
    [ -z "$CMD" ] && exit 0
    # Switching is the user's alone: only the prompt hook runs mode-set.sh; reading it stays allowed.
    if printf '%s' "$CMD" | grep -Eq "$RUN_SWITCH_RE"; then deny "$SWITCH_MSG"; fi
    # A redirect not preceded by '-', so an arrow in ordinary text is not a write.
    TARGETS=$(
      { printf '%s' "$CMD" | grep -Eo '(^|[^-])>>?[[:space:]]*[^[:space:];|&()<]+' \
            | sed -E 's/^[^>]*>>?[[:space:]]*//'
        printf '%s' "$CMD" | grep -Eo '(^|[[:space:]])tee[[:space:]]+(-a[[:space:]]+)?[^[:space:];|&()<]+' \
            | sed -E 's/^[[:space:]]*tee[[:space:]]+(-a[[:space:]]+)?//'
        printf '%s' "$CMD" | grep -Eo 'sed[[:space:]]+-i[^;|&]*' | grep -Eo '[^[:space:]]+$'
      } 2>/dev/null | sort -u
    )
    [ -z "$TARGETS" ] && exit 0
    while IFS= read -r T; do
      [ -z "$T" ] && continue
      case "$T" in /dev/*) continue ;; esac
      # Ignore anything not shaped like a path: format specifiers, fds, operators.
      case "$T" in *[!A-Za-z0-9_./~-]*) continue ;; esac
      check "$T"
    done <<< "$TARGETS"
    ;;
esac
exit 0
