# Claude Code Config Starter

Portable [Claude Code](https://claude.com/claude-code) configuration: global
context, a curated skill library, and a Linear-issue development pipeline. Clone
this repo on any machine, run `install.sh`, and Claude Code is ready with the
full setup.

This is Ali's fork of
[AidenSbVevo/claude-code-starter](https://github.com/AidenSbVevo/claude-code-starter)
(kept as the `upstream` remote). What differs from upstream: the hook *scripts*
moved to the private `agent-hooks` repo (one core per rule, shared with Cursor,
parity-tested) so this repo only registers them; `attribution` is suppressed;
`CLAUDE.md` imports a machine-local `git-identity.md`; and the installer keeps
each machine's own settings, adding the template to them. The one thing to
customize on a new machine is the "About the User" block in
[`CLAUDE.md`](CLAUDE.md).

> **This repo ships no hook scripts.** `settings.template.json` registers ten hooks by
> path under `~/.claude/hooks/`, but the scripts come from the separate,
> private [`agent-hooks`](https://github.com/AliChegini97/agent-hooks) repo —
> clone it to `~/phd/agent-hooks` and run its `install.sh` (step 4 below).
> Until you do, `install.sh` here prints "registered but not installed" for
> each one and Claude Code treats every missing script as a non-blocking hook
> error: tools still run, the guardrails are simply absent.

**Contents:** [Quick Start](#quick-start) ·
[New Machine Setup](#new-machine-setup) ·
[What's Included](#whats-included) ·
[Skill Library](#skill-library) ·
[The Dev Pipeline](#the-dev-pipeline) ·
[How It Works](#how-it-works) ·
[Customization](#customization)

## Quick Start

```bash
git clone git@github.com:AliChegini97/claude-code-starter.git ~/phd/claude-code-starter
cd ~/phd/claude-code-starter
./install.sh                  # links CLAUDE.md + skills into ~/.claude/, writes ~/.claude/settings.json, installs and updates the plugins
~/phd/agent-hooks/install.sh  # links the hook scripts that settings.template.json registers
claude                        # launch — everything is loaded
```

## New Machine Setup

```bash
# 1. Claude Code (requires Node.js 18+)
npm install -g @anthropic-ai/claude-code

# 2. Codex CLI — optional; only the cross-review skill uses it
#    (install per OpenAI's instructions, then authenticate)
codex login

# 3. Clone and install this config (the ~/phd/ paths below are the convention, not a requirement)
git clone git@github.com:AliChegini97/claude-code-starter.git ~/phd/claude-code-starter
cd ~/phd/claude-code-starter && ./install.sh

# 4. Hook scripts (private repo; settings.template.json only registers them)
git clone git@github.com:AliChegini97/agent-hooks.git ~/phd/agent-hooks
~/phd/agent-hooks/install.sh   # also seeds ~/.config/agent-identity.env
```

Step 2 is optional. Only `cross-review` uses Codex, and only when you ask for
a second opinion; without Codex that skill says so and stops, and nothing
substitutes for it. The rest of the pipeline does not depend on it.

## What's Included

### `settings.template.json` — permissions, hooks
A template: Claude Code never reads this file. `install.sh` builds
`~/.claude/settings.json` from it (see "How the settings file is built" below).

Full tool permissions (Bash/Read/Write/Edit/Glob/Grep/WebFetch/WebSearch/Task)
with a **deny list guarding the credential surface** — `Read(...)` rules for
the `agent-hooks` secret-path list (`.env*`, `~/.ssh`, `~/.aws`, `~/.config/gh*`,
`~/.kube`, the token files), an `Edit(...)` mirror for the same stores plus
`~/.gitconfig` and its per-tree fragments, and `Bash(sudo:*)`; regenerate from
`agent-hooks/docs/secret-paths-claude.md` — the SessionStart/guardrail hooks
below, and `attribution` set to empty strings so Claude never adds
Co-Authored-By / "Generated with" footers (the `attribution-veto` hook is the
backstop). It is **fully portable** — no machine-absolute paths and no
machine-taste keys — so the same tracked file works on every machine.

It deliberately sets **no model, effort level, output style or plugin list**,
and **no MCP tool permissions**: a connector's tool names carry a prefix that
differs per machine and per app (`mcp__<id>__…`), so a rule written here matches
nothing elsewhere. Approve connector tools on the machine where you use them;
the installer keeps those rules.

### How the settings file is built
`install.sh` builds one complete file on every run:

1. Start from the machine's own `~/.claude/settings.json`: whatever is there
   now (model, effort level, plugins, anything `/config` wrote).
2. Add the `~/.claude` access grant, and `theme`, `tui`, voice and push
   notifications as defaults, only where the key is absent.
3. Merge `settings.template.json` over that. The template wins on a key both
   set.
4. Back up the old file, write the result over it, and keep a copy as
   `settings.local.json` in this repo (gitignored).

Merging is **additive**: objects merge key by key and lists are joined without
duplicates. **Nothing a machine already has is removed.** A permission rule or
hook dropped from the template stays on a machine that has it until it is
deleted there by hand, in `~/.claude/settings.json`. Hooks are joined per
event; a machine hook gives way only when the template registers the same
command with the same matcher for that event, so that pair is never registered
twice.

**The copy, `settings.local.json`.** It is an output, not a place to set
values, and it is read in one case only: when `~/.claude/settings.json` is
missing or is not valid JSON, the installer starts from the copy instead, so a
lost or broken settings file is rebuilt as it was after the last install.
A `settings.local.json` left by the earlier installer, which read that file as
a source of machine values, is backed up to `~/.claude/backups/<timestamp>/`
before it is first replaced, and the installer says so. A value changed there
since the last install is not applied; set it in `~/.claude/settings.json`.

**When the build fails** (the template does not parse, or neither `jq` nor
`python3` is installed), a machine that has a settings file keeps it exactly
as it was, and the installer stops with the error. Only a machine with no
settings file gets a link to the template, so that the permissions and hooks
still apply.

**A linked settings file.** If `~/.claude/settings.json` is a link to your own
file (in a dotfiles repo, say), the installer reads and writes that file
through the link and leaves the link in place. If the folder the link points
into does not exist, or the build fails, the installer stops and leaves the
link as it was. `uninstall.sh` leaves such a link too; it removes only a link
that the installer itself made to the template.

Claude Code reads exactly five settings levels — managed, `--settings`,
`<project>/.claude/settings.local.json`, `<project>/.claude/settings.json`, and
`~/.claude/settings.json`. The installer never reads
`~/.claude/settings.local.json`: that path is the project-local file of
sessions started in the home folder. The access grant is written as a literal
path because settings files do not expand `$HOME`/`~`
([anthropics/claude-code#4276](https://github.com/anthropics/claude-code/issues/4276)).

### Changing your settings after installing
Your own changes are kept. Change a setting the way you normally would — in
Claude Code itself (`/config`, `/model`, `/plugin`) or by editing
`~/.claude/settings.json` — and the next `./install.sh` keeps it:

- **A plugin you add or enable** stays enabled, and the installer updates it
  along with the others.
- **A plugin you turn off** stays off, including one of the three this repo
  installs.
- **Anything you delete** from `~/.claude/settings.json` stays deleted, unless
  the template sets it.
- **A permission rule, hook or env var you add** stays.
- **Model, effort level, theme and the like** stay as you last set them.

Two things to know:

- **A key the template sets is reset to the template's value** on every install
  (for example the two env vars and `attribution`). To change one of those,
  change `settings.template.json`.
- **The installer never removes anything.** To drop a rule, hook or plugin from
  a machine, remove it there (in the app or in `~/.claude/settings.json`). If
  the template still has it, remove it from the template too, or the next
  install adds it back.

Do not edit `settings.local.json`; it is rewritten on every install.

### Plugins — installed by command, not listed in settings
`install.sh` holds the list (`PLUGINS=` near the top: `superpowers`,
`pr-review-toolkit`, `pyright-lsp`, all from `claude-plugins-official`). After
it has written the settings file it runs `claude plugin install <name>` for
each one; that command downloads the plugin if needed and writes its own
`enabledPlugins` entry. The installer prints one line per plugin, installed or
FAILED. A failed install writes no entry; a plugin that was already enabled
keeps its entry, so it stays on when a re-run has no network. A plugin you
turned off (`claude plugin disable <name>`) is left off and reported as such.
The step needs the `claude` command on `PATH`, and it is skipped, with a
warning, when the installer had to link the tracked `settings.template.json`.

**Updates.** `claude plugin install` leaves an installed plugin at its old
version, so the installer then refreshes the marketplace catalogs and runs
`claude plugin update <name>` for **every plugin enabled on the machine** — the
three above and any you added yourself. It prints one line per plugin (updated,
already at the latest version, or FAILED). A plugin that is enabled in the
settings but not installed on the machine is installed at this point. To update
plugins at any time, re-run `./install.sh`; an updated plugin takes effect
after Claude Code restarts.

### Hooks — registered here, implemented in `agent-hooks` (no scripts in this repo)
`settings.template.json` registers ten hook scripts by file name under `~/.claude/hooks/`.
The scripts live in the private `agent-hooks` repo (`~/phd/agent-hooks`): each
rule is implemented **once** as a platform-agnostic core with a thin Claude
Code adapter and a thin Cursor adapter, and a parity suite proves both editors
decide identically. `~/phd/agent-hooks/install.sh` symlinks the adapters in;
this installer only warns when a registered script is missing. The identity
hooks read the machine's tree→identity mapping from
`~/.config/agent-identity.env` (outside every repo, never committed) and no-op
where it is absent, so the registration itself stays portable.

- **`session-context.sh`** (SessionStart) — injects branch, behind-count vs
  freshly-fetched `origin/<default>` (fetch capped at ~5s, startup only), and
  dirty-file count; on startup also a `[starter-drift]` line when this repo,
  cursor-starter or agent-hooks is dirty. Installs the scratch excludes.
- **`identity-env.sh`** (SessionStart + CwdChanged) — writes the current
  tree's `GH_CONFIG_DIR` into `CLAUDE_ENV_FILE`, so plain `gh` inside `~/phd`
  or `~/work` uses that tree's login; leaving both trees clears it (`gh` is
  logged out there by design).
- **`attribution-veto.sh`** (PreToolUse: Bash, blocking) — denies `git commit`
  / `gh pr create|edit` whose text carries AI attribution (Co-Authored-By
  trailer, "Generated with <tool>", Cursor/Claude footers) — including inside
  files passed via `-F`/`--file`/`--body-file`/`--template`. One marker list
  for both editors. `settings.template.json` also sets `attribution` to empty so the
  model is never told to add a footer; the hook is the backstop.
- **`gate-guard.sh`** (PreToolUse: Bash, blocking) — when the worktree being
  pushed holds a ship-issue gate key (`.plans/<branch basename>.md` at its
  root), denies `git push` / `gh pr create` until
  `.plans/<branch basename>.approved` exists — the ship stop as a mechanism,
  not prose. Resolves the target repo from the command
  (`git -C`, `cd` chains) and the agent's cwd, so worktrees are gated too.
- **`scratch-guard.sh`** (PreToolUse: Bash) — asks for confirmation when a
  `git add` would stage `.plans/` or `.review/`; keeps both dirs in the
  shared `.git/info/exclude` (worktrees included).
- **`identity-guard.sh`** (PreToolUse: Bash, blocking) — denies
  `gh auth login|switch|setup-git|token`, identity-config writes
  (`git config user.*`, `-c user.*`, `--author`, `GIT_AUTHOR_*`, `GH_TOKEN=`),
  HTTPS GitHub remotes, the other tree's identity files, and `direnv exec`
  into another tree. Read forms (`git config user.email`) stay allowed.
- **`secrets-shell-guard.sh`** (PreToolUse: Bash, blocking) — the shell twin
  of the `Read(...)` deny list: command tokens under a secret path, `sudo`,
  keychain readers; `.env*` asks instead of denying.
- **`worktree-guard.sh`** (PreToolUse: Bash, blocking) — `git worktree add`
  must stay in the repo's identity tree and `git clone` in the session's tree
  (never `/tmp`, never `~/.cursor`).
- **`format-fast-check.sh`** (PostToolUse: Edit/Write) — runs the repo's own
  formatter (ruff/black/prettier/rustfmt/gofmt) on the edited file only, plus
  a fast lint; real findings are fed back to Claude (exit 2 — the edit
  stands); a crashing linter is never reported as findings.
- **`retro-nag.sh`** (Stop) — when a shipped issue (`.approved` marker
  present) has no `RETRO <branch basename>` line in `.review/journal.md`
  (ship-issue's one-line journal entry), blocks the
  stop **once** with a reminder (once per issue across both editors).

Every adapter allows on any internal error. The deliberate blocks are the
attribution veto, the ship gate, the identity / secrets / worktree denies, the
one-time retro reminder, and lint findings surfaced to the model. Cursor gets
the same rules from `~/.cursor/hooks.json` (cursor-starter), plus a
`tool-path-guard` for its editor and search tools; Claude covers that surface
with the `Read(...)`/`Edit(...)` deny rules instead.

### `CLAUDE.md` — global context
Loaded into every session: working environment, code standards, interaction
preferences, and the **dev-pipeline conventions** block (one-writer rule, real
stops, fresh-base, no AI attribution, `uv` for Python, scratch dirs,
superpowers interop, the debugging route) — the single home for standing rules
promoted by retros.

## Skill Library

Skills are ambient knowledge — each ships a `SKILL.md` whose description Claude
matches against your request. Say something that sounds like the trigger and
the skill activates on its own; you can also name one explicitly ("use the
handoff skill"). Each entry below: what the skill does, then *phrases that trigger it*.

### Dev pipeline

The disciplined Linear-issue → PR flow — design and Codex setup in
[The Dev Pipeline](#the-dev-pipeline) below.

- **`epic-planning`** — turns a goal, epic, or feature area into one-PR-sized
  Linear issues, each with acceptance criteria and verification commands;
  files them only after explicit approval.
  *"scope out the auth epic"*, *"break this into tickets"*
- **`ship-issue`** — takes a Linear issue to a reviewed PR under a short
  contract: a **start stop** where you set the size and choose whether the
  issue's claims are checked against today's code, a brief, tests first, one
  review round by fresh agents (one to three, by size and risk), a named
  scale run where the change needs one, and a **ship stop** before the PR is
  opened (machine-enforced by `gate-guard.sh`). Code and the run's records
  (brief, decisions, each agent's result, what each agent cost) are pushed to
  the work branch after each step by `scripts/record.sh`, so a run can be
  picked up on another machine; the records are removed before the merge. The **plan stop** waits
  only when something is open (a decision, a scope change, a contested
  design finding, or size L). One journal line per shipped
  issue; a retro only after a wave or an anomaly. Also runs from a spec path
  or plain description, and covers rework on a branch that already has a PR.
  *"start ABC-123"*, *"take ABC-42 to a PR"*
- **`execute-epic`** — the sequencer between epic-planning and ship-issue:
  re-derives epic state from Linear each session, picks the next unblocked
  issue in dependency order, drives it through ship-issue (its stops apply
  unchanged), records dispositions, rolls up the epic at the end.
  *"run the epic"*, *"next issue in the epic"*, *"continue the epic"*
- **`cross-review`** — decorrelated second opinion from local Codex (read-only
  `codex exec --profile review`) on a plan or a diff; findings triaged
  FIX / REBUT / ESCALATE with one bounded verification pass (discovery-only
  variant for pre-code artifacts). Runs only when asked and only with Codex
  installed; no other skill invokes it unasked.
  *"cross-review this diff"*, *"get a second opinion"*, *"ask codex"*

### Delivery

- **`linear-issues`** — creates, updates, comments on, and closes Linear
  issues in a consistent house style (TL;DR/Resolution header, type-specific
  bug/feature/research/infra sections), drafting from git/PR context and
  filing via the Linear MCP after approval.
  *"file a bug for this"*, *"write the resolution for ENG-142"*
- **`handoff`** — ends a long session cleanly instead of relying on
  auto-compaction: writes a curated `HANDOFF.md` at the repo root (reading
  order, git state, decisions made, things to avoid, next concrete action) so
  a fresh session can pick up at full speed.
  *"/handoff"*, *"context is filling — let's start fresh"*

## The Dev Pipeline

`epic-planning` → `execute-epic` → `ship-issue` (described in the
[Skill Library](#skill-library) above) implement a Linear-issue → PR flow
built on four ideas; `cross-review` is an optional second opinion on request. See
[`docs/project-workflow.md`](docs/project-workflow.md) for how Linear projects,
epics, and issues structure the work — and why we size each issue to one session
and one PR.

- **A contract, not a procedure.** ship-issue states what must be true before
  code, before a push and after the PR. It rests on four checks (the issue's
  facts where checked, one design review on risky designs, one review of the final diff, a
  run at real scale) and leaves out per-task reviews, second rounds,
  max-effort agents and multi-agent audits of the issue.
- **One writer.** One session or one implementer agent writes; reviewers are
  fresh agents that never see the writer's reasoning. Codex, when used,
  reviews read-only.
- **Stops are real.** Nothing is pushed, opened or posted until the **ship
  stop** is approved — never a banner walked past in the same turn. The
  **start stop** asks for the size and whether to fact-check the issue; the
  **plan stop** waits only when something is open (a decision, a scope
  change, a contested design finding, or size L).
- **Verifiers vs. critics.** Iterate unboundedly against verifiers (tests,
  types, lint — loop to green) but boundedly against critics: only the model
  review passes the skill lists, never an extra round; surviving
  disagreements go to the human at a stop.

The superpowers plugin stays outside ship-issue: inside a run only
test-driven-development and systematic-debugging are used. Before an issue
exists, brainstorming may produce a spec (`docs/specs/`, committed on the
work branch) and return control; plans stay scratch in `.plans/`. The
standing rules live in `CLAUDE.md`'s dev-pipeline block.

**Codex setup:** the recommended Codex configuration lives in the
[`codex/`](codex/) directory — `config.reference.toml` (global model/reasoning
to merge into `~/.codex/config.toml`) and `review.config.toml` (the read-only,
no-approvals, max-reasoning `review` profile — copy to
`~/.codex/review.config.toml`, which is where current Codex CLI reads
standalone profiles). cross-review invokes it with
`codex exec --profile review` and additionally hardcodes `--sandbox read-only`
per command — the one-writer rule is enforced belt-and-suspenders, not by the
profile alone.

## How It Works

`install.sh` creates **symlinks** from `~/.claude/` into this repo for
`CLAUDE.md` and `skills/`, and writes `~/.claude/settings.json` as a merged
real file (see `settings.template.json` above). Hook scripts are linked into
`~/.claude/hooks/` by `agent-hooks/install.sh`, not by this repo:

- Edits to skills and `CLAUDE.md` in the repo are reflected immediately — no
  re-install needed. Edits to `settings.template.json` need `./install.sh`; hook
  behaviour changes happen in `agent-hooks` (run its parity suite there).
- `git pull` on any machine updates everything (re-run `./install.sh` if
  `settings.template.json` changed).
- `install.sh` prunes dangling symlinks and backs up any real files it replaces.
- `uninstall.sh` removes only the symlinks, leaving backups and the merged
  `~/.claude/settings.json` intact.

## File Structure

```
claude-code-starter/
├── install.sh              # symlinks skills/CLAUDE.md; writes ~/.claude/settings.json; installs and updates plugins; checks registered hooks exist
├── uninstall.sh            # removes the symlinks (hook links: agent-hooks/uninstall.sh)
├── settings.template.json  # permissions, hooks, env, attribution (portable; no abs paths)
├── settings.local.json     # copy of the complete file the last install wrote (gitignored)
├── CLAUDE.md               # global session context + pipeline conventions
│                           # (hook scripts: ~/phd/agent-hooks — registered in settings.template.json)
├── skills.disabled         # skills kept in the repo but not linked by install.sh
├── codex/
│   └── config.reference.toml   # recommended Codex CLI setup for cross-review
└── skills/                 # ambient knowledge (auto-invoked)
    ├── epic-planning/ execute-epic/ ship-issue/ cross-review/
    └── linear-issues/ handoff/
```

**Plugins:** this repo ships no plugins of its own. `install.sh` installs
`superpowers`, `pr-review-toolkit` and `pyright-lsp` from the official
marketplace (`claude-plugins-official`) — see [Plugins](#plugins--installed-by-command-not-listed-in-settings).

## Customization

**Add a skill:**
```bash
mkdir skills/my-skill
$EDITOR skills/my-skill/SKILL.md   # frontmatter: name + description
./install.sh                        # re-run to symlink it
```

**Project-specific overrides:** create `.claude/settings.local.json` in any
project — gitignored, and it overrides these globals for that project only.

## Uninstall

```bash
cd ~/phd/claude-code-starter && ./uninstall.sh   # this repo's symlinks + nothing else
~/phd/agent-hooks/uninstall.sh                   # the hook symlinks, if wanted
```
