---
name: ship-issue
description: "Take one Linear issue (or a spec path, or a plain description) to a reviewed pull request: a short brief, tests first, one review round, and a stop for the user's approval before anything is pushed. Use when asked to start, implement, work on, fix or ship an issue ('start ABC-123', 'work this issue', 'take ABC-42 to a PR'), and before pushing more code to a branch that already has a PR (review comments, rework, a follow-up fix). Not for questions about a ticket, Linear edits without code, or docs-only changes."
---

# ship-issue

A contract, not a procedure. How you get there is your judgement. A repo's `CLAUDE.md` wins
where it speaks, including when it names its own ship process; the global `CLAUDE.md` applies
throughout.

These rules bind the main session, and only the main session stops for the user. Every agent's
prompt says: do only this task; start no agents or cloud runs, push nothing, write nothing to
Linear; when a fact in the brief proves wrong or something needs the user's decision, finish
what does not depend on it and return the question to the main session instead of deciding.

**Does not apply** to docs-only and comment-only changes, to config changes that set no flag
below, or to commits in the starter repos that hold this file: show the diff, ask, push.

## Record

- **Brief:** `.plans/<ISSUE-ID>.md` in the main checkout (the first path `git worktree list`
  prints; a short slug when there is no issue), at most 150 lines. Command output, findings,
  results and drafts go in files under `.plans/<ISSUE-ID>/` and are cited by path. Send suite,
  test and verification output straight to a file there and read only its tail or the failing
  lines, never the whole output. A later step needs only these files.
- **Gate key:** `.plans/<branch basename>.md` (the part after the last `/`) at the root of the
  worktree being pushed. While it exists, the ship-gate hook blocks a push until
  `.plans/<branch basename>.approved` sits beside it. As the first action on the branch, check
  whether the key exists (this disk ignores case): if it does, keep it (it may be the brief);
  if not, create it with one line naming the brief's path. Then delete any `.approved` beside
  it: that marker is written only after the user's yes. With no key the push is unguarded.
- **Journal:** one line per shipped issue in the main checkout's `.review/journal.md`:
  `RETRO <branch basename> (<ISSUE-ID>): size, flags, fact-check on/off, session model,
  agents with their models, findings fixed/rebutted, mutants caught/survived, one lesson or
  none`. The prefix is what the reminder hook looks for; the line is not a retro. If the push
  came from another worktree, append it to that worktree's `.review/journal.md` too.

## Size and risk (recommended by rule, decided by the user)

- **S:** at most 2 product files (tests and docs not counted) and no `contract` or `science`
  flag. A bug fix inside those limits is S.
- **L:** a new pipeline process, module or on-disk format, or more than one session of work.
- **M:** everything else, and anything in doubt.

If the diff grows past what the brief planned or gains a flag, review it at the size and flags
the rules then give, and say so at the ship stop.

Flags, independent of size: `gate` security, permission or fail-open logic; `contract` a new
or changed on-disk format, schema or public interface; `science` a default that changes
results, or a numeric result; `scale` an I/O path, memory, runtime or executor configuration;
`infra` infrastructure as code or a migration.

## Before any code

1. Read the issue, its relations and its comments (a separate call; the target branch and
   earlier corrections are usually there), and take the acceptance criteria and verification
   commands from them. Where criteria are missing or cannot be checked, derive them and mark
   them derived.
2. Resolve the base branch, never assume it: the issue's stated target, else the repo's
   documented base, else `git symbolic-ref --short refs/remotes/origin/HEAD`. Fetch it fresh.

**Start stop, every time.** Before any deeper work, ask in at most 15 lines per issue and wait.
An item the answer leaves out is asked again, never assumed:

- **Size and flags:** your estimate from the issue as written, the rule behind it, and the
  agents each plausible size would run (brief, code, design review, review).
- **Fact-check** of the issue's claims: if someone else wrote the issue, say that it will be
  checked. If the user wrote it, ask: give its age and whether `git log` on the base shows
  commits since then to the files it names (do not open them), and recommend the check only
  when it does or the design rests on a diagnosis or a measured number.
- **Base branch** (both answers where the issue and the repo's docs disagree), any criteria you
  derived, and any open issue that blocks or overlaps this one (step 5).

Steps 3 and 6 are done by the main session for S. For M and L one agent does both, given the
issue ID, the start stop's answers (size, flags, base, fact-check on or off), the ref to read
code at, any derived criteria, the brief's path and this file's path for steps 3 and 6. It
writes the brief on its recommended defaults and returns its path, each correction that changes
scope, the decisions for the user, and any size or flag the start stop did not have. The main
session then reads the brief, not the code; a design finding or a user's answer the brief alone
cannot settle goes to one fresh agent, which amends the brief or rebuts with evidence.

3. Fact-check, when it is on: check, without an agent fan-out, every fact the design
   rests on (line references, sizes, diagnoses, measured numbers) against the fetched base's
   code and live state, and list the corrections with file:line. For a memory, runtime or I/O
   diagnosis, name the measurement that would prove it wrong. Checked or not, when a fact the
   design rests on proves wrong later, stop and say so instead of building on it.
4. Choose the branch: an existing branch or PR for this work is used as it is; else the repo's
   convention; else the name Linear gives the issue; else your prefix on the repo's other
   branches, then a slug.
5. An open issue, here or upstream, that would change this issue's inputs or its reason to
   exist is a decision: build now, wait, or narrow.
6. Write the brief: corrections; the design as interfaces and contracts, with code only where
   it is subtle; the test list (name, what it asserts, why it fails today); verification
   commands; size, flags, base and the agents you will use; split-outs; and the decisions only
   the user can make (scope, spend, an interface others use), each with a recommended default.
   For anything else, take the default and list it at the ship stop. For `scale` or `science`,
   name the **scale or validation run**: dataset (chosen for power, not convenience), what it
   is compared against, pass bars (runtime, peak memory, output equality), rough cost, and who
   submits it. For `infra`, name the real dry run that replaces red/green, and for a migration
   the expand/contract steps and the rollback.
7. If the brief shows a size or flag the start stop did not, ask and wait before another
   agent runs. Then run the design review if the Agents table calls for one. Fix or rebut each
   finding; what stays contested is a decision.

**Plan stop.** Stop and wait again only when something is open: a decision (step 5, 6 or 7),
a correction that changes scope, a scope cut or addition, a contested design finding, the brief
of an L issue, or a reviewer the table does not list. Ask in prose, one recommended default per
item, in at most 30 lines, and link the brief instead of pasting it. With nothing open, say
what the brief settled and any criteria derived since, in a few lines of chat, and carry on.

Either way, then: create the branch off the fresh base unless it exists (in a new worktree
unless the checkout is clean and on the base), settle the gate key, and move a Backlog or Todo
issue to In Progress. No other Linear write happens before the ship stop.

## Before any push

1. Tests come first, from the test list. Each new test is seen failing before its code
   exists, for the reason the brief gave; the fail and pass counts go in the record.
2. The suite's result equals the base commit's result plus the new tests passing. Run the
   whole suite where it can run, because a targeted subset can miss repo-wide checks. A
   failing test is re-run on the base commit; if it fails there too it is listed, not fixed.
   A suite, dry run or check that cannot run on this machine is listed at the stop as not run,
   with the command for the user.
3. One writer: the main session for S; one implementer agent for M and L, given the brief and
   the test command; it returns red and green counts, deviations and defaults taken. Review
   fixes and later rework: the main session when it wrote the code or the fix is a few lines at
   the cited line, else a fresh agent given the findings, the diff and the test command.
4. A cleanup pass the repo requires (for example simplify) runs once, on the finished diff,
   before the review and not on fix commits. Its agents go in the plan, not as reviewers.
5. One review round on the committed diff, per the Agents table. Each finding is fixed (with
   a regression test when behaviour changes) or rebutted with evidence, once. What stays
   contested goes to the stop.
6. After the reviewers return, the main session runs the mutants the tests reviewer named,
   one at a time: confirm the named test passes unmutated, apply the edit, run the test,
   restore the file, record caught or survived in a file. A survivor is a finding. Finish with
   `git status --porcelain` empty.
7. Rebase on the freshly fetched base. If the base moved, an agent wrote the code or a fix
   landed since the last run, re-run the verification commands verbatim and save the output.
8. Nothing has left the machine: no push, no PR, no Linear text, and no cloud run without a
   yes that named it.

**Ship stop, every time.** Show at most 40 lines, with paths for anything longer, leaving out
what is empty: the diffstat; each criterion against its test with a verdict (strong, weak,
absent, assumed); the tail of the verification output; what could not be run; deviations from
the brief and defaults taken; findings fixed, rebutted and contested, the contested ones as
claim against counterclaim; mutants caught and survived; the scale run (passed with numbers,
not yet run with its bars and cost, or not required); docs changed, or needed and not changed;
the Linear comment and each split-out as draft files; agents used against the plan; and what a
yes publishes (branch, base, new or existing PR, any force-push, any cloud run with its cost).
End the stop by saying that after an hour or more it is cheaper to answer in a new session
than to revive this one.

On yes, in that turn and in this order: write the approved `HEAD` sha into the `.approved`
marker; push with the worktree path written out, not in a variable (the hook cannot resolve
one); open the PR with `cd <worktree path> && gh pr create --base <base> --body-file <file>`
(`--draft` while a scale run is pending; if it fails, check `gh pr view` before trying
again), or push as the repo documents where it has no PRs; post the Linear comment; file the
approved split-outs as siblings, searching first so none is filed twice; write the journal
line.

**Later pushes.** Rework after the first push (review comments, a fix after a scale run)
needs no start stop and no new brief: the comment or the failed bar is the criterion. First
settle the gate key again so the hook blocks this push too. It gets one correctness reviewer on
the new commits and a ship stop for that delta; the yes writes the marker again. A second issue
on an existing branch is a new issue: this whole contract, on that branch, reviewed on its own
commits. Any other later push (tests, fixtures, docs, a clean rebase, the PR text): show it,
ask, push.

## After the PR

- The PR body carries what and why, the tail of the verification output, and the scale run's
  numbers, or "pending" with its bars. A failed bar is rework (see Later pushes), and the run
  repeats at the new commit.
- Do not wait on CI or a scale run: record how to check it in the brief and end the turn.
  Read the result when asked or when it is in. A flake gets one re-run; a real test failure
  gets a failing test first, then the fix.
- Linear: confirm the PR is linked to the issue (the integration links by branch name) and
  add the link only if it is missing. Comments are new replies; do not edit an existing
  comment or the issue text unless asked. Do not close the issue.
- For each review comment, check the claim against the code, then fix it or draft a rebuttal
  with evidence. Replies on the PR are shown to the user before they are posted.
- Merge only when asked.
- A retro runs only after a wave or an anomaly: a defect found by an outside reviewer or a
  scale run, a failed bar, or an agent that was not in the plan. It appends
  `ESCAPE <ISSUE-ID>: what, found by whom` to the journal and, on the second occurrence,
  proposes a rule as a diff shown to the user. It never applies or commits one.

## Agents

Every agent this skill starts is a fresh Agent call with an explicit model and effort `high`:
`model: opus`, except that the correctness reviewer runs on a different model from the writer
(`fable` when the writer ran on `opus`). No agent runs at `max` or `ultra` effort.
`/code-review` does not replace a reviewer, because it runs in the main session's context.

Reviewers are the only model critics. Each gets the acceptance criteria and its input (a diff
is `<base>...HEAD`), never the writer's reasoning, and makes one pass. Each returns at most 10
ranked findings with file:line and a way to reproduce, and no style notes. Every correctness
lens lists the input variants the change must handle (layouts, types, empty input, consistency
across inputs) and names any with no test. A pre-merge gate that is still open (a scale run, a
smoke test) is not a finding.

| When | Agents | Lens | Input |
|---|---|---|---|
| `gate` at any size; `contract` or `science` at M or L; any L. Before the plan stop | 1 | Break the design; silent wrong results first | Brief and the files it cites |
| `gate`, and that pass found a blocker or a major | 1 more | A fresh second design pass | Amended brief |
| S, no `gate` | 1 | Correctness, regressions, failure handling, and a verdict on each criterion's test | Diff |
| M, no `gate` | 2 | (a) Correctness and regressions. (b) A verdict on each criterion's test, plus failure handling; names 2 or 3 mutants on the lines the issue rests on (file:line, the edit, the test that should fail) | Diff |
| L, or `gate` at any size | 3 | Correctness; a verdict on each criterion's test, naming 2 or 3 mutants; failure handling and what breaks only on the real executor | Diff |
| `gate`, after fixes | 1, once more if it finds a new blocker | The fixes only | Fix commits |
| Rework pushed to an open PR | 1 | Correctness of the new commits | New commits |

## Not used

Left out on purpose. Do not add any of these on your own judgement:

- An implementer and reviewer pair per task, and any per-task review.
- A second full review round. It needs the user's say.
- A separate review of the test list.
- A multi-agent audit of the issue, or an Explore fan-out, before or instead of the brief.
- Resuming a multi-agent run to recover one agent. Start that agent again on its own.
- Another vendor's reviewer, unless one is installed and the user asks. Offer it at the ship
  stop for `gate` code in a repo that has no human reviewer.
- Any superpowers skill other than test-driven-development and systematic-debugging.

One issue, bundle or wave per session, because every stop re-reads the whole context. If this
session already holds unrelated work, say so at the start stop and recommend a fresh one; the
user decides.

## Variants

- **No issue:** the anchor is a spec path or a description. Skip the Linear steps; split-outs
  stay in the brief and are shown at the ship stop.
- **Several issues in one PR:** one brief named after the first issue, listing the others;
  one start stop and one ship stop.
- **Several repos or bases:** one gate key per pushed worktree; one review round, given every
  worktree's diff; their ship stops are shown and answered together.
- **Wave**, only when the user asks for several issues at once: issues whose files do not
  overlap, each in its own worktree, with one agent for its fact-check and brief and a fresh
  one for its code. One start stop for the wave, all briefs, then one plan stop for the wave,
  then one ship stop per PR. Heavy or shared-resource suites run one issue at a time.
