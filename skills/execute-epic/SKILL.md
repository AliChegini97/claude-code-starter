---
name: execute-epic
description: "Run an epic end-to-end: read its child issues from Linear, pick the next unblocked one in dependency order, drive it through ship-issue, record the disposition, then pause and name the next one. Use when the user wants to run, execute, continue, or work through an epic, asks for the 'next issue in the epic', or resumes an epic in a fresh session. Not for single issues (ship-issue) or creating issues (epic-planning)."
---

# execute-epic — epic → sequenced ship-issue runs

epic-planning ends at "report the created IDs"; ship-issue intakes one ID.
This skill is the sequencer between them: it owns issue *order* and epic
*state*, and delegates each issue's actual execution to `ship-issue`,
unmodified. Its only stop of its own is the pause after each issue, and it
never bypasses ship-issue's: an epic-level "keep going" answers nothing
ship-issue asks. The start stop and ship stop of ship-issue always wait; its
plan stop waits when something is open.

## Input

One of:

- A Linear parent issue or project (the epic).
- A spec doc under `docs/specs/` that names one — resolve the epic it points
  to, and carry the spec as context into every issue that links it.

If neither is given, ask which epic — don't guess from recent conversation.

## State — Linear, never conversation memory

Linear is the source of truth for execution state. At the start of every
session — and on any resume, however confident the conversation looks —
re-derive it: list the epic's child issues with their states and blocking
relations. Never act on a remembered issue list; re-read it (issues get
closed, re-scoped, or added by other sessions between runs — a stale list
ships the wrong thing).

## The loop

1. **Pick** the next unblocked issue in dependency order: not Done/Canceled,
   no open PR of its own, no open blockers. Ties: dependency depth, then
   priority, then epic order.
2. **Announce** it — ID, title, one line on why it's next — before touching
   anything.
3. **Invoke `ship-issue`** for it. Its start stop and ship stop wait on
   every issue; its plan stop waits when ship-issue says something is open.
4. **Record the disposition** after each run: update the spec doc's ledger
   table when one exists (issue → disposition/PR); Linear remains
   authoritative either way.
5. **Pause** — after each issue, as described below.

## Stop conditions and pause points

Stop (and summarize) when:

- No unblocked issues remain — everything left is blocked or done.
- A blocker only the user can resolve (missing credential, product decision,
  a contested stop) — surface it and stop rather than inventing an answer.
- The user says stop.

After each issue ships, record the disposition and pause: give the roll-up
below, name the next unblocked issue and recommend starting it in a fresh
session — "ABC-12 shipped; ABC-13 is next unblocked; a new session is cheaper
than continuing here." State is re-read from Linear at every start, so nothing is lost, and a
new session does not carry the finished issue's context into the next one.
The user decides: on "continue here", continue.

## One writer, one branch

One issue at a time by default. Finish an issue — or park it at a stop and
say so — before starting the next (two live branches means two rebases
against a moving base and a merge-order fight nobody planned). Several issues
at once only when the user asks, and then as ship-issue's Wave variant:
issues whose files do not overlap, each in its own worktree. A parked issue
stays in the summary as its own line, never silently absorbed.

## Re-scoping mid-epic

ship-issue files sibling issues for real-but-out-of-scope work at its ship
stop. Those siblings join the epic's pool automatically at the next state
read (step 1 re-lists from Linear) — no manual bookkeeping, and no dropping
them because they weren't in the original decomposition.

## End-of-epic (or end-of-session) summary

Always close with a full roll-up, one row per child issue:

`issue | disposition` — disposition is one of: PR # (shipped), no-code
(closed without a PR, with the reason), blocked (on what), remaining (not
started).

Nothing silently dropped: every issue that was in the pool at any point this
session appears in the table.

## When NOT to use this skill

- One issue, no sequencing needed → `ship-issue` directly.
- Creating or re-scoping the issues themselves → `epic-planning`.
- A question about the epic's status → read Linear and answer; no loop
  needed.
