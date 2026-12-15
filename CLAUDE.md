# Global Claude Code Configuration

<!-- Machine-local rules kept outside this repo; the import is skipped on
     machines where the file doesn't exist. -->
@~/.claude/git-identity.md

## About the User

<!-- Replace this with your own one-paragraph profile. It tells Claude who
     you are and how to pitch its answers. Example: -->

You are working with an experienced engineer who works across machine learning,
data, and software engineering, moving fluidly between research-grade
prototyping and production systems. Values rigor, directness, and working code
over explanations of the basics.

## Working Environment

- **Primary languages**: Python (primary), Bash, TypeScript/JavaScript for web;
  occasionally R, Rust, C++
- **Package managers**: `uv` (preferred for Python), conda/mamba where an
  existing environment needs it, pip; npm/pnpm for JS
- **Editors**: VS Code, Vim
- **Version control**: Git — always create meaningful, well-scoped commits
- **Compute**: frequently large datasets and GPU-accelerated workflows

## Code Standards

- **Python**: PEP 8, type hints, NumPy-format docstrings, prefer `pathlib` over
  `os.path`, manage dependencies with `uv`.
- **General**:
  - Add error handling and logging by default.
  - Always use a virtual environment (never global `pip` unless explicitly asked).
  - Write modular, testable code with clear separation of concerns.
  - Include a README and a dependency manifest for any project.
  - Prefer composition over inheritance.
  - Use dataclasses or pydantic models for structured data.

## Interaction Preferences

- Be direct and concise. Skip boilerplate explanations of basic concepts.
- When implementing, write the full working code — not pseudocode or snippets
  with "...".
- If a task is complex, outline the plan first, then implement step by step.
- Always check whether files/directories exist before overwriting.
- Run tests after implementation when possible.
- Commit working code with descriptive messages.

<!-- dev-pipeline:start -->
## Dev pipeline (personal)

Personal skills implement my standard development flow — prefer them over
ad-hoc approaches when they match:

- **epic-planning** — goal/epic → one-PR-sized Linear issues, each with
  acceptance criteria and verification commands. Trigger: scoping, breaking
  down, or creating issues for an epic or feature area.
- **execute-epic** — picks an epic's next unblocked issue and hands it to
  ship-issue, with Linear as the source of truth. Trigger: executing, running,
  or working through an epic's issues end-to-end.
- **ship-issue** — issue → reviewed PR under a short contract: start stop,
  brief, tests first, one review round, ship stop. Trigger: starting /
  implementing / working / shipping an issue, and before pushing more code to
  a branch that already has a PR (review comments, rework, a follow-up fix).
- **linear-issues** — create, update, comment on and close Linear issues in
  the house style.
- **cross-review** — second opinion from the local Codex CLI, read-only, on a
  plan or a diff. Only when I ask ("cross-review", "second opinion", "ask
  codex"); it needs Codex installed and is never invoked automatically.

Standing conventions (a repo `CLAUDE.md` overrides these where it speaks):

- **One writer:** Claude writes code; Codex reviews read-only and never
  writes. Never invoke Codex with write access.
- **Verifiers vs. critics:** iterate unboundedly against verifiers (tests,
  types, lint — loop to green), boundedly against critics: only the model
  review passes the invoked skill lists, never an extra round. Surviving
  disagreement comes to me at a stop.
- **Stops are real:** in a ship-issue run no PR is opened and nothing is
  posted until I approve; the work branch, with the run's records, is pushed
  after each step. The start stop asks me the size and whether to fact-check
  the issue; the plan stop waits only when something is open (ship-issue
  lists what). A stop is never a banner walked past in the same turn. Ask in
  prose with a recommended default; keep menus for narrow either/or forks.
- **Fresh base:** branch off the freshly fetched base branch; a moved base is
  merged into a branch that is already pushed (a ship-issue branch is, from
  its first step) and rebased onto only before that. The base is the issue's
  stated target, else the repo's documented base, else origin's default
  branch. Never assume `main`.
- **No AI attribution** in commits or PRs (no Co-Authored-By, no "Generated
  with" footers).
- **Python:** use `uv` for dependency management.
- **Scratch dirs:** `.plans/` and `.review/` are never committed. A
  ship-issue run's records live in a folder on the work branch and are
  removed before the merge.
- **Superpowers interop:** inside ship-issue, only test-driven-development and
  systematic-debugging; an issue with acceptance criteria has had its design
  phase. Outside it: specs → `docs/specs/`, committed on the work branch;
  plans → `.plans/`, never committed; brainstorming stops after my spec
  review. Worktrees: yes to isolation when offered.
- **Debugging:** any bug or unexpected behavior → `superpowers:systematic-debugging`
  first; root cause before any fix. Then linear-issues to file it and
  ship-issue to fix it. A bug met inside a ship-issue run is fixed there or
  listed as a split-out.
- **Inherited issues:** before planning an issue someone else wrote (in a
  ship-issue run, when I say yes at the start stop), check, in the main
  session or with one agent and never an agent fan-out, every factual claim
  its design depends on (line refs, sizes, diagnoses, measured numbers)
  against today's code and live state. Record the corrections in the brief
  and, once I have seen the draft, as a comment on the issue; never scope or
  sequence work from the issue text alone.
- **Linear text:** show me the draft before posting. Reply with a new comment;
  edit an existing comment or the issue text only when I ask for that edit.
- **Security guards and the parsers they rest on (ship-issue's `gate` flag):**
  one of the listed reviewers runs real inputs over a shape grid, old
  behaviour against new, instead of only reading the code; each case that
  finds something becomes a test. Code-reading review has repeatedly missed
  guard bypasses that this caught.
- **Rule home:** this global CLAUDE.md is the single home for standing rules
  promoted by retros. A retro proposes adding or removing a rule as a diff; it
  is applied only in a session opened in the config repo that holds this file.
- **Infra:** never delete or provision infrastructure yourself — specify
  what's needed and ask me.
<!-- dev-pipeline:end -->
