# ai-modes — System Design

Status: **As Built**.

Related: `README.md` (user guide), `claude/AI-PLAYBOOK.md` (which mode when).

## 1. Purpose

ai-modes decides **who writes what** in a Claude Code session and records what was delegated,
enforcing the first with hooks rather than instructions. It is a framework for that and nothing
else: it prescribes no development workflow (spec-driven or otherwise), so it keeps working
whichever way of building software turns out to win.

Non-goals:
- No workflow. No phases, specs, plans, freezes or verification: how a change is investigated,
  specified, tested or shipped is the project's and `CLAUDE.md`'s business.
- No knowledge of git branches, worktrees, languages or skill areas.
- Nothing in shared repos. ai-modes and everything it reads or writes stay on this machine.
- No protection against a determined agent. The guard is a heuristic against drift; the
  tamper check makes bypasses visible and reverts them.
- No policing of what leaves the machine (commit text, PRs, tickets).

## 2. Components (As Built)

| Component | Kind | Responsibility |
|---|---|---|
| `hooks/mode-banner.sh` | `UserPromptSubmit` hook | Applies `/solve`, `/pair`, `/study` typed by the user; tamper check; refreshes state files; injects the active mode's rules into context every turn. |
| `hooks/mode-set.sh` | script | Writes the session state file and appends to `events.tsv`. Run only by the banner. |
| `hooks/mode-guard.sh` | `PreToolUse` hook on `Write\|Edit\|NotebookEdit\|Bash` | Denies writes the active mode does not allow; denies the agent switching modes or writing mode state, in every mode. |
| `hooks/pair-unlock.sh` | script (agent-callable) | Adds a path to the session's pair unlock list; refuses guard code and mode state. |
| `hooks/debt.sh` | script | Records decisions and gaps; reports them plus mode-switch statistics and their provenance. |
| `hooks/hooks.json`, `.claude-plugin/` | plugin manifests | Register the two hooks and the skills as a Claude Code plugin; the repo root doubles as the marketplace. |
| `install.sh` | fallback installer | Symlinks and hook merge for non-plugin use; refuses when the plugin is installed. |
| `hooks/safe-run.sh` | wrapper | Fail-open: skips a hook script that does not parse. |
| `rules/ai-modes.md` | user-level rule | Names the modes in every session and states that they decide who types, not the workflow. |
| `skills/{pair,solve,study,debt}` | user-only skills | Confirm a switch in one line and carry the mode's standing instructions. They do not switch. |

### State (`~/.claude/ai-modes/`)

| Path | Content |
|---|---|
| `sessions/<session-id>` | Active mode. Absent file = `pair`; a `phase:mode` file from an older version reads as its mode. |
| `unlocked/<session-id>` | Absolute paths unlocked as scaffolding in pair mode. |
| `events.tsv` | `time, session, from, to, source` with source `user`, `direct` or `revert`; 4-column legacy rows count as `user`; `phase:mode` values from older rows read as their mode. |
| `debt.md` | Decisions and gaps. |
| `guard.conf` | Optional override of the built-in exempt paths and document patterns; never created by the tooling. |

## 3. Behaviour (As Built)

1. **Switching is user-only.** The banner hook fires only on prompts the user submits, so a
   switch it applies is user-made by construction. The guard denies the agent running the
   switch script (command position only; reading it stays allowed) and writing anything under
   `~/.claude/ai-modes/`, in every mode.
2. **Tamper check.** Every prompt compares the session file with the last user-made switch.
   A mismatch is restored, shown as `[AI-MODE ALERT]`, logged as `revert` and counted by
   `/debt`. A deleted session file is not restored: it falls back to `pair`, the safe
   direction.
3. **Session-scoped, resumable.** State is keyed by session ID. `claude --resume` keeps the
   ID, so a resumed session continues in its mode. `--fork-session` starts on the default
   (accepted). State files untouched for 30 days are pruned; every prompt refreshes them.
   Why 30 days: the longest observed session spanned 17.7 days (73 sessions measured).
4. **Guard code is not exempt.** `~/.claude/` is exempt tooling except the hooks and mode
   skills, which follow the active mode (locked in pair, editable in solve) so the agent cannot
   quietly rewrite its own guard.
5. **Modes decide who types.** `pair` locks every write until a path is unlocked as agreed
   scaffolding; `study` allows only documents; `solve` denies nothing. Which work gets which
   mode is the user's call, made by typing a command; no list of technologies exists.
6. **Debt is recorded deliberately.** Decisions and gaps are written by the agent through
   `debt.sh` (solve) or from a recall pass; nothing is inferred from files touched.

7. **Subagents.** Their tool calls reach the guard with the parent's session ID (plus an
   `agent_id` the guard ignores; verified in `solve` only), so they follow the parent's mode and
   unlock list. They do not receive the banner, so only the guard's rules apply to them; mode
   instructions and debt logging do not, and relaying them by prompt is unenforceable. Known
   weakness, documented rather than patched: use `solve` for multi-agent work.

8. **Plugin or script, never both.** Code locates itself (`realpath` of the running script), so the
   same files work from the plugin cache or from `~/.claude/hooks`. Helper paths are given to the
   agent by the banner, and skills use `${CLAUDE_SKILL_DIR}`, so nothing assumes `~/.claude/hooks`.
   Plugin commands are namespaced (`/ai-modes:solve`); the banner accepts both forms. The guard's
   self-protection covers both locations. State stays in `~/.claude/ai-modes/` because the plugin
   directory is replaced on update. `install.sh` fails when the plugin is installed; if both end up
   registered anyway, the banner warns.

## 4. Key decisions

| Decision | Alternatives | Why this one |
|---|---|---|
| No workflow layer (phases, freezes, spec checks) | Keep a light spec-driven flow in the framework | Whether spec-driven development is the future is open; the framework must stay valid either way. Workflow belongs to the project and `CLAUDE.md`. |
| State is the bare mode, tolerant of a `phase:mode` leftover | Migrate files, or reject old values | Running sessions and old `events.tsv` rows keep working with no migration step. |
| Switch applied by the prompt hook | Agent-run script | User-only by construction. |
| Tamper check before applying a typed switch | Switch first | A switch builds on the restored state. |
| Remove the leak scan and the no-`--no-verify` rule with the spec tooling | Keep them as general hygiene | User decision: they exist to protect the spec tooling and are policy about shared text, not about who does the work. |
| Subagents inherit the mode; no relay instructions | Treat subagents as always `solve`, or have the parent add mode text to their prompts | Always-`solve` would bypass the `pair` and `study` locks; prompt relay depends on the model complying and cannot be enforced. |
| Plugin as the primary distribution, `install.sh` as fallback | Script only; plugin only | Updates, versioning and removal come with the plugin; the script stays for people who do not use plugins. |
| Helper paths from the banner and `${CLAUDE_SKILL_DIR}` | A `bin/` directory on PATH | `bin/` does not exist in the script install; self-location works in both. |
| `rules/ai-modes.md` not shipped in the plugin | Find a way to ship rules | No plugin component for rules was found; the per-turn banner already covers every session. |
| Fail-open wrapper | Fail-closed | A broken guard cannot be repaired with the tools it blocks. |
