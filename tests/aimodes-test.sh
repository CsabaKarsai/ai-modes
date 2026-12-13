#!/usr/bin/env bash
# Tests for the ai-modes hooks: user-only switching, the guard, pair-unlock, tamper detection,
# the debt report, install/uninstall. Runs the hooks from this checkout against a throwaway HOME,
# so your real ~/.claude is never touched. Usage: tests/aimodes-test.sh  (needs bash and jq).
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/claude/hooks"
T=$(mktemp -d)
export HOME=$T
mkdir -p $T/.claude/hooks $T/.claude/ai-modes/sessions $T/.claude/ai-modes/unlocked
for h in $REPO/*.sh; do ln -s $h $T/.claude/hooks/$(basename $h); done
B=$T/.claude/hooks/mode-banner.sh G=$T/.claude/hooks/mode-guard.sh
E=$T/.claude/ai-modes/events.tsv S=$T/.claude/ai-modes/sessions
pass=0 fail=0
ok(){ if [ "$2" = "$3" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $1 | want [$3] got [$2]"; fi; }
banner(){ jq -nc --arg s "$1" --arg p "$2" '{session_id:$s,prompt:$p}' | bash $B; }
mode(){ cat $S/$1 2>/dev/null || echo none; }
guard(){ local r; r=$(jq -nc --arg s "$1" --arg t "$2" --arg c "$3" --arg f "$4" \
  '{session_id:$s,tool_name:$t,tool_input:{command:$c,file_path:$f},cwd:"/tmp"}' | bash $G \
  | jq -r '.hookSpecificOutput.permissionDecision // "allow"'); echo "${r:-allow}"; }

# A: user switches through the prompt hook
banner s1 "/solve" | head -1 >/dev/null;               ok "raw /solve switches"        "$(mode s1)" solve
ok "row tagged user" "$(tail -1 $E | cut -f5)" user
banner s1 "<command-message>pair</command-message>
<command-name>/pair</command-name>" >/dev/null;         ok "tag form switches"          "$(mode s1)" pair
banner s1 "please /solve this" >/dev/null;             ok "mid-sentence ignored"       "$(mode s1)" pair
banner s1 "/solver idea" >/dev/null;                   ok "prefix word ignored"        "$(mode s1)" pair
banner s1 "/phase implement" >/dev/null;               ok "/phase is not a command"    "$(mode s1)" pair
banner s2 "hello" >/dev/null;                          ok "no file created"            "$(mode s2)" none
out=$(banner s1 "/study now"); ok "banner shows study"  "$(printf '%s' "$out" | command grep -c 'AI-MODE: study')" 1
ok "banner has no phase line" "$(printf '%s' "$out" | command grep -ci 'phase\|spec')" 0
out=$(banner s2 "hello");      ok "fresh: banner pair"  "$(printf '%s' "$out" | command grep -c 'AI-MODE: pair')" 1

# A: guard denies agent switching and state writes in every mode
SW='~/.claude/hooks/mode-set.sh'
for m in solve pair study; do
  printf '%s' $m > $S/g1
  ok "$m: run switch"        "$(guard g1 Bash "$SW solve" "")" deny
  ok "$m: env+bash switch"   "$(guard g1 Bash "A=1 bash $SW solve" "")" deny
  ok "$m: subshell switch"   "$(guard g1 Bash "x=\$($SW solve)" "")" deny
  ok "$m: chained switch"    "$(guard g1 Bash "cd /tmp && ./mode-set.sh solve" "")" deny
  ok "$m: read allowed"      "$(guard g1 Bash "cat $SW" "")" allow
  ok "$m: grep allowed"      "$(guard g1 Bash "grep -n x claude/hooks/mode-set.sh" "")" allow
  ok "$m: redirect state"    "$(guard g1 Bash "printf solve > ~/.claude/ai-modes/sessions/g1" "")" deny
  ok "$m: Write state"       "$(guard g1 Write "" "$T/.claude/ai-modes/guard.conf")" deny
done
printf pair > $S/g1
ok "pair: guard code via symlink locked" "$(guard g1 Edit "" "$T/.claude/hooks/mode-guard.sh")" deny
ok "pair: other ~/.claude still exempt"  "$(guard g1 Write "" "$T/.claude/projects/x/memory/a.md")" allow
printf solve > $S/g1
ok "solve: guard code editable"          "$(guard g1 Edit "" "$T/.claude/hooks/mode-guard.sh")" allow
ok "solve: ordinary write allowed"       "$(guard g1 Write "" "/tmp/x.py")" allow
ok "solve: redirect allowed"             "$(guard g1 Bash "echo x > /tmp/x.py" "")" allow

# The guard per mode
printf pair > $S/g2
ok "pair: write locked"                  "$(guard g2 Write "" "/tmp/a.py")" deny
ok "pair: redirect locked"               "$(guard g2 Bash "echo x > /tmp/a.py" "")" deny
ok "pair: tee locked"                    "$(guard g2 Bash "echo x | tee /tmp/a.py" "")" deny
ok "pair: sed -i locked"                 "$(guard g2 Bash "sed -i s/a/b/ /tmp/a.py" "")" deny
ok "pair: read allowed"                  "$(guard g2 Bash "cat /tmp/a.py" "")" allow
ok "pair: no session = pair"             "$(guard nosess Write "" "/tmp/a.py")" deny
printf 'plan:pair' > $S/g2
ok "leftover phase:mode reads as mode"   "$(guard g2 Write "" "/tmp/a.py")" deny
printf 'implement:solve' > $S/g2
ok "leftover implement:solve is solve"   "$(guard g2 Write "" "/tmp/a.py")" allow
printf study > $S/g2
ok "study: code locked"                  "$(guard g2 Write "" "/tmp/a.py")" deny
ok "study: notes writable"               "$(guard g2 Write "" "/tmp/notes.md")" allow
ok "study: redirect to code locked"      "$(guard g2 Bash "echo x > /tmp/a.py" "")" deny
ok "no frozen paths: spec dir writable"  "$(guard g2 Write "" "/tmp/repo/.requirements/c1/REQUIREMENTS.md")" allow
printf solve > $S/g2
ok "solve: .requirements writable"       "$(guard g2 Write "" "/tmp/repo/.requirements/c1/REQUIREMENTS.md")" allow
ok "solve: --no-verify not policed"      "$(guard g2 Bash "git push --no-verify" "")" allow
ok "solve: attribution not policed"      "$(guard g2 Bash "git commit -m 'x' -m 'Co-Authored-By: Claude'" "")" allow
ok "solve: mcp write not inspected"      "$(guard g2 mcp__github__create_issue "" "")" allow

# pair-unlock
printf pair > $S/u1
out=$(cd /tmp && CLAUDE_CODE_SESSION_ID=u1 bash $T/.claude/hooks/pair-unlock.sh $T/.claude/hooks/mode-guard.sh $T/.claude/ai-modes/x /tmp/ok.py 2>&1)
ok "unlock refuses guard+state" "$(printf '%s' "$out" | command grep -c refused)" 2
ok "unlock keeps normal path"   "$(cat $T/.claude/ai-modes/unlocked/u1)" /tmp/ok.py
ok "unlocked path writable"     "$(guard u1 Write "" "/tmp/ok.py")" allow
ok "other path still locked"    "$(guard u1 Write "" "/tmp/other.py")" deny

# C: tamper detection
banner c1 "/pair" >/dev/null
printf solve > $S/c1                                   # direct file write
out=$(banner c1 "next")
ok "tamper restored"        "$(mode c1)" pair
ok "tamper alert shown"     "$(printf '%s' "$out" | command grep -c 'AI-MODE ALERT')" 1
ok "revert logged"          "$(tail -1 $E | cut -f3-5 | tr '\t' ' ')" "solve pair revert"
CLAUDE_CODE_SESSION_ID=c1 bash $T/.claude/hooks/mode-set.sh solve >/dev/null   # direct script call
ok "direct row tagged"      "$(tail -1 $E | cut -f5)" direct
banner c1 "next" >/dev/null; ok "direct call reverted" "$(mode c1)" pair
printf 'garbage' > $S/c1;   banner c1 "next" >/dev/null; ok "invalid value restored" "$(mode c1)" pair
CLAUDE_CODE_SESSION_ID=c1 AI_MODE_SOURCE=user bash $T/.claude/hooks/mode-set.sh implement:pair >/dev/null 2>&1
ok "mode-set rejects phase:mode"   "$(mode c1)" pair
printf '2026-01-01T00:00:00Z\tl1\tpair\tsolve\n' >> $E; printf solve > $S/l1
banner l1 "next" >/dev/null; ok "legacy 4-column row trusted" "$(mode l1)" solve
printf '2026-01-01T00:00:00Z\tl2\tplan:pair\timplement:solve\tuser\n' >> $E; printf implement:solve > $S/l2
out=$(banner l2 "next"); ok "leftover phase:mode: no revert" "$(mode l2)" implement:solve
ok "leftover phase:mode: banner is solve" "$(printf '%s' "$out" | command grep -c 'AI-MODE: solve')" 1
banner l2 "/pair" >/dev/null; ok "switch from leftover state" "$(mode l2)" pair
ok "switch row holds bare modes" "$(tail -1 $E | cut -f3-5 | tr '\t' ' ')" "solve pair user"
rm $S/c1; banner c1 "next" >/dev/null; ok "deleted file stays pair" "$(mode c1)" none

# install.sh / uninstall.sh keep other user-level hooks
I=$T/inst; mkdir -p $I
jq -n '{model:"x",hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"other-guard.sh"}]},
  {matcher:"Write|Edit|NotebookEdit|Bash|mcp__.*",hooks:[{type:"command",command:"$HOME/.claude/hooks/safe-run.sh $HOME/.claude/hooks/mode-guard.sh"}]}],
  Stop:[{hooks:[{type:"command",command:"notify.sh"}]}]}}' > $I/settings.json
(CLAUDE_DIR=$I bash $REPO/../../install.sh >/dev/null 2>&1; CLAUDE_DIR=$I bash $REPO/../../install.sh >/dev/null 2>&1)
ok "install keeps other PreToolUse" "$(jq '[.hooks.PreToolUse[].hooks[].command | select(.=="other-guard.sh")] | length' $I/settings.json)" 1
ok "install keeps Stop hook"        "$(jq '.hooks.Stop | length' $I/settings.json)" 1
ok "install keeps other settings"   "$(jq -r .model $I/settings.json)" x
ok "guard entry once"               "$(jq '[.hooks.PreToolUse[].hooks[].command | select(test("mode-guard"))] | length' $I/settings.json)" 1
ok "old matcher replaced"           "$(jq -r '.hooks.PreToolUse[] | select(.hooks[].command | test("mode-guard")) | .matcher' $I/settings.json | command grep -c 'mcp__')" 0
ok "banner entry once"              "$(jq '[.hooks.UserPromptSubmit[].hooks[].command | select(test("mode-banner"))] | length' $I/settings.json)" 1
ok "installs four skills"           "$(ls $I/skills | tr '\n' ' ')" "debt pair solve study "
ok "no spec-check or phase skill"   "$(ls $I/hooks $I/skills | command grep -c 'spec-check\|phase')" 0
CLAUDE_DIR=$I bash $REPO/../../uninstall.sh >/dev/null 2>&1
ok "uninstall removes ours"         "$(jq '[.. | strings | select(test("mode-(guard|banner)"))] | length' $I/settings.json)" 0
ok "uninstall keeps other hooks"    "$(jq -c '[.hooks.PreToolUse[].hooks[].command, .hooks.Stop[].hooks[].command]' $I/settings.json)" '["other-guard.sh","notify.sh"]'
ok "uninstall drops empty events"   "$(jq '.hooks | has("UserPromptSubmit")' $I/settings.json)" false
ok "uninstall leaves no links"      "$(find $I/skills $I/hooks -type l | wc -l | tr -d ' ')" 0

# Plugin mode: hooks run from a plugin-shaped directory under the plugin cache, commands are namespaced
P=$T/.claude/plugins/cache/mk/ai-modes/0.1.0; mkdir -p $(dirname $P); cp -r $REPO/.. $P
PB=$P/hooks/mode-banner.sh PG=$P/hooks/mode-guard.sh
pbanner(){ jq -nc --arg s "$1" --arg p "$2" '{session_id:$s,prompt:$p}' | CLAUDE_PLUGIN_ROOT=$P bash $PB; }
pguard(){ local r; r=$(jq -nc --arg s "$1" --arg t "$2" --arg c "$3" --arg f "$4" \
  '{session_id:$s,tool_name:$t,tool_input:{command:$c,file_path:$f},cwd:"/tmp"}' | CLAUDE_PLUGIN_ROOT=$P bash $PG \
  | jq -r '.hookSpecificOutput.permissionDecision // "allow"'); echo "${r:-allow}"; }
pbanner pl1 "/ai-modes:solve" >/dev/null;   ok "plugin: namespaced /solve"    "$(mode pl1)" solve
pbanner pl1 "<command-message>ai-modes:pair</command-message>
<command-name>/ai-modes:pair</command-name>" >/dev/null; ok "plugin: namespaced tag form" "$(mode pl1)" pair
pbanner pl1 "/ai-modes:study now" >/dev/null; ok "plugin: namespaced /study"   "$(mode pl1)" study
pbanner pl1 "/solve" >/dev/null;            ok "plugin: bare form still works"  "$(mode pl1)" solve
pbanner pl1 "/ai-modes:bogus" >/dev/null;   ok "plugin: unknown ignored"        "$(mode pl1)" solve
pbanner pl1 "/other:solve" >/dev/null;      ok "plugin: other namespace ignored" "$(mode pl1)" solve
ok "plugin: switch row logged as user"      "$(tail -1 $E | cut -f3-5 | tr '\t' ' ')" "study solve user"
pbanner pl2 "/ai-modes:pair" >/dev/null
out=$(pbanner pl2 "hi"); ok "plugin: banner names plugin helper"  "$(printf '%s' "$out" | command grep -c "$P/hooks/pair-unlock.sh")" 1
ok "plugin: no leftover placeholder"        "$(printf '%s' "$out" | command grep -c '@HOOKS@')" 0
printf pair > $S/pl2
ok "plugin: guard code locked in pair"      "$(pguard pl2 Edit "" "$P/hooks/mode-guard.sh")" deny
ok "plugin: skill locked in pair"           "$(pguard pl2 Edit "" "$P/skills/solve/SKILL.md")" deny
ok "plugin: pair write locked"              "$(pguard pl2 Write "" "/tmp/a.py")" deny
ok "plugin: pair state write denied"        "$(pguard pl2 Bash "printf solve > ~/.claude/ai-modes/sessions/pl2" "")" deny
out=$(jq -nc '{session_id:"pl2",tool_name:"Write",tool_input:{file_path:"/tmp/a.py"},cwd:"/tmp"}' | CLAUDE_PLUGIN_ROOT=$P bash $PG | jq -r '.hookSpecificOutput.permissionDecisionReason')
ok "plugin: deny message names plugin helper" "$(printf '%s' "$out" | command grep -c "$P/hooks/pair-unlock.sh")" 1
printf solve > $S/pl2
ok "plugin: solve edits guard code"         "$(pguard pl2 Edit "" "$P/hooks/mode-guard.sh")" allow
out=$(cd /tmp && CLAUDE_CODE_SESSION_ID=pl3 bash $P/hooks/pair-unlock.sh $P/hooks/mode-guard.sh $P/skills/pair/SKILL.md /tmp/ok2.py 2>&1)
ok "plugin: unlock refuses guard code"      "$(printf '%s' "$out" | command grep -c refused)" 2
ok "plugin: manifests valid JSON"           "$(jq -e . $P/.claude-plugin/plugin.json $P/hooks/hooks.json $REPO/../../.claude-plugin/marketplace.json >/dev/null 2>&1; echo $?)" 0
ok "plugin: hooks.json uses plugin root"    "$(jq -r '[.hooks[][].hooks[].command] | all(contains("${CLAUDE_PLUGIN_ROOT}"))' $P/hooks/hooks.json)" true
ok "plugin: skills use skill dir, not HOME" "$(command grep -rc 'HOME/.claude/hooks' $P/skills | awk -F: '{s+=$2} END {print s+0}')" 0
# Both install paths registered: the plugin's banner warns
jq -n '{hooks:{UserPromptSubmit:[{hooks:[{type:"command",command:"$HOME/.claude/hooks/safe-run.sh $HOME/.claude/hooks/mode-banner.sh"}]}]}}' > $T/.claude/settings.json
out=$(pbanner pl4 "hi"); ok "plugin+manual: warning shown"   "$(printf '%s' "$out" | command grep -c 'AI-MODES WARNING')" 1
out=$(jq -nc '{session_id:"pl4",prompt:"hi"}' | bash $PB); ok "manual only: no warning"   "$(printf '%s' "$out" | command grep -c 'AI-MODES WARNING')" 0
jq -n '{hooks:{UserPromptSubmit:[{hooks:[{type:"command",command:"\"${CLAUDE_PLUGIN_ROOT}/hooks/mode-banner.sh\""}]}]}}' > $T/.claude/settings.json
out=$(pbanner pl4 "hi"); ok "plugin only: no warning"        "$(printf '%s' "$out" | command grep -c 'AI-MODES WARNING')" 0
rm -f $T/.claude/settings.json

# install.sh refuses when the plugin is installed, by either record, and writes nothing
for rec in installed enabled; do
  X=$T/inst-$rec; mkdir -p $X/plugins
  if [ $rec = installed ]; then jq -n '{version:2,plugins:{"ai-modes@mk":[{scope:"user"}]}}' > $X/plugins/installed_plugins.json
  else jq -n '{enabledPlugins:{"ai-modes@mk":true}}' > $X/settings.json; fi
  out=$(CLAUDE_DIR=$X bash $REPO/../../install.sh 2>&1); rc=$?
  ok "install refuses ($rec plugin)"   "$rc" 1
  ok "install refusal names plugin"    "$(printf '%s' "$out" | command grep -c 'installed as a Claude Code plugin')" 1
  ok "install refusal writes nothing"  "$(ls $X | command grep -cE '^(hooks|skills|rules|ai-modes)$')" 0
done
X=$T/inst-other; mkdir -p $X/plugins; jq -n '{version:2,plugins:{"other@mk":[{}]}}' > $X/plugins/installed_plugins.json
CLAUDE_DIR=$X bash $REPO/../../install.sh >/dev/null 2>&1; ok "install ok with unrelated plugins" "$?" 0
ok "install registers plugin-root-free hooks" "$(jq -r '[.hooks[][].hooks[].command] | map(contains("CLAUDE_PLUGIN_ROOT")) | any' $X/settings.json)" false
ok "install hook commands point at linked scripts" "$(jq -r '[.hooks[][].hooks[].command] | all(contains("$HOME/.claude/hooks/"))' $X/settings.json)" true
ok "install no longer copies guard.conf" "$(ls $X/ai-modes)" "$(printf 'sessions\nunlocked')"

# debt: records and reports; mode counts ignore phase-only legacy rows
D=$T/.claude/ai-modes/debt.md
CLAUDE_CODE_SESSION_ID=d1 bash $T/.claude/hooks/debt.sh add decision db "chose X over Y" "latency" >/dev/null
CLAUDE_CODE_SESSION_ID=d1 bash $T/.claude/hooks/debt.sh add gap db "why the retry" >/dev/null
ok "debt rows written"            "$(wc -l < $D | tr -d ' ')" 2
: > $E
printf 't\tx\tpair\tsolve\tuser\nt\tx\tsolve\tpair\tuser\nt\tx\tplan:pair\timplement:pair\tuser\nt\tx\tpair\tsolve\tdirect\nt\tx\tsolve\tpair\trevert\n' >> $E
rep=$(bash $T/.claude/hooks/debt.sh report)
ok "debt lists decision"          "$(printf '%s' "$rep" | command grep -c 'chose X over Y')" 1
ok "debt lists gap"               "$(printf '%s' "$rep" | command grep -c 'why the retry')" 1
ok "debt counts overrides"        "$(printf '%s' "$rep" | command grep -c 'pair -> solve overrides: 1')" 1
ok "debt ignores phase-only row"  "$(printf '%s' "$rep" | command grep -c 'switched to pair   *1 times')" 1
ok "debt shows provenance"        "$(printf '%s' "$rep" | command grep -c 'switches not made by the user: 1 direct, 1 reverted')" 1

echo "pass=$pass fail=$fail"
rm -rf "$T"
[ "$fail" -eq 0 ]
