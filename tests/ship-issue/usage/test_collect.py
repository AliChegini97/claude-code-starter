"""Tests for collect.py against synthetic transcripts.

The fixtures under ``fixtures/projects`` reproduce the transcript shapes the
collector has to cope with. Every id, model name and number in them is made up.

Shapes covered
--------------
- one API call written on two lines (same message id)
- an agent with a meta file, one without, one with neither meta nor a call
- a workflow agent one folder deeper
- an agent transcript kept beside the session files instead of under them
- a forked session whose file repeats its parent's lines, both with the
  parent's session id and with a rewritten one
- a copy of the parent's agent transcript under the fork's folder
- a file whose last line is cut short
- a session folder with no ``subagents`` folder, and a session with no folder
- a field layout the collector does not know

Built by the tests themselves, under the scratch folder
-------------------------------------------------------
- a session that worked before and after an issue was started (lower time
  bound), with an agent that began before the bound and one that began after
- an agent continued under a forked session, which then holds more calls and
  fewer tokens than the part its parent counted
- a line nested too deep for the JSON parser
"""

from __future__ import annotations

import hashlib
import importlib.util
import json
import shutil
import sys
import unittest
from pathlib import Path
from typing import Dict, Iterable, Optional, Sequence, Union

import support

MAIN = "aaaaaaaa-0000-4000-8000-000000000001"
FORK = "aaaaaaaa-0000-4000-8000-000000000002"
TRUNC = "aaaaaaaa-0000-4000-8000-000000000003"
NOSUB = "aaaaaaaa-0000-4000-8000-000000000004"
ODD = "aaaaaaaa-0000-4000-8000-000000000005"
ELSEWHERE = "aaaaaaaa-0000-4000-8000-000000000006"
STRANGER = "aaaaaaaa-0000-4000-8000-000000000009"

AGENT_REVIEW_TESTS = "a0000000000000001"
AGENT_IMPLEMENTER = "a0000000000000002"
AGENT_PLAIN = "a0000000000000003"
AGENT_UNLINKED = "a0000000000000004"
AGENT_WORKFLOW = "a00000000000000b1"
AGENT_BESIDE = "a00000000000000c1"
AGENT_STRANGER = "a00000000000000c2"
AGENT_FORK_FIX = "a00000000000000d1"
AGENT_ELSEWHERE = "a00000000000000e1"

BIG = "demo-model-large"
SMALL = "demo-model-small"

PROJECT = "-demo-project"


def key(raw_id: str) -> str:
    """Return the usage.json key of an agent or session id."""
    return hashlib.sha256(raw_id.encode("utf-8")).hexdigest()[:12]


def entry(kind, role, model, calls, inp, out, cache_read, cache_write, peak, session) -> Dict[str, object]:
    """Build the expected usage.json entry."""
    return {
        "kind": kind,
        "role": role,
        "model": model,
        "calls": calls,
        "input": inp,
        "output": out,
        "cache_read": cache_read,
        "cache_write": cache_write,
        "peak_context": peak,
        "session": key(session),
    }


MAIN_ENTRIES = {
    key(MAIN): entry("session", "main", BIG, 7, 37, 150, 8100, 210, 1636, MAIN),
    key(AGENT_REVIEW_TESTS): entry("agent", "review-tests", SMALL, 3, 128, 90, 1060, 600, 608, MAIN),
    key(AGENT_IMPLEMENTER): entry("agent", "implementer", BIG, 2, 59, 75, 700, 725, 750, MAIN),
    key(AGENT_PLAIN): entry("agent", "other", SMALL, 1, 30, 6, 0, 200, 230, MAIN),
    key(AGENT_UNLINKED): entry("agent", "other", SMALL, 1, 11, 4, 0, 90, 101, MAIN),
    key(AGENT_WORKFLOW): entry("agent", "review-correctness", BIG, 2, 52, 42, 300, 345, 357, MAIN),
    key(AGENT_BESIDE): entry("agent", "brief", BIG, 1, 25, 14, 0, 150, 175, MAIN),
}

FORK_ENTRIES = {
    key(FORK): entry("session", "main", BIG, 2, 7, 30, 4100, 150, 2154, FORK),
    key(AGENT_FORK_FIX): entry("agent", "fix", BIG, 1, 60, 22, 0, 800, 860, FORK),
}


WAVE = "aaaaaaaa-0000-4000-8000-00000000000a"
PARENT = "aaaaaaaa-0000-4000-8000-00000000000b"
CHILD = "aaaaaaaa-0000-4000-8000-00000000000c"
DEEP = "aaaaaaaa-0000-4000-8000-00000000000d"

AGENT_EARLY = "a00000000000000f1"
AGENT_LATE = "a00000000000000f2"
AGENT_CONTINUED = "a00000000000000f3"
AGENT_DEEP = "a00000000000000f4"
AGENT_SHALLOW = "a00000000000000f5"

DAY = "2030-01-01T"
NESTING = 200000


def call_line(
    session: str, message_id: str, at: Optional[str], tokens: Sequence[int] = (10, 5, 100, 20), model: str = BIG
) -> Dict[str, object]:
    """Build one assistant line carrying one API call.

    Parameters
    ----------
    session : str
        The session the line names.
    message_id : str
        The call's message id.
    at : str or None
        The line's ``timestamp``; None leaves the field out.
    tokens : sequence of int
        Input, output, cache-read and cache-write counts.
    model : str
        The model the call names.

    Returns
    -------
    dict
        The line, ready to be dumped as JSON.
    """
    usage = {
        "input_tokens": tokens[0],
        "output_tokens": tokens[1],
        "cache_read_input_tokens": tokens[2],
        "cache_creation_input_tokens": tokens[3],
    }
    line: Dict[str, object] = {
        "type": "assistant",
        "sessionId": session,
        "message": {"id": message_id, "model": model, "role": "assistant", "content": [], "usage": usage},
    }
    if at is not None:
        line["timestamp"] = at
    return line


def write_lines(path: Path, lines: Iterable[Union[str, Dict[str, object]]]) -> None:
    """Write a transcript: one line per item, a string as it is, a mapping as JSON."""
    path.parent.mkdir(parents=True, exist_ok=True)
    rendered = [line if isinstance(line, str) else json.dumps(line) for line in lines]
    path.write_text("".join(item + "\n" for item in rendered), encoding="utf-8")


def agent_file(projects: Path, session: str, agent: str) -> Path:
    """Return where an agent's transcript goes under a session's folder."""
    return projects / "-demo" / session / "subagents" / ("agent-%s.jsonl" % agent)


def init_ledger(directory: Path, at: str) -> None:
    """Write a ledger whose ``init`` line carries the given time, then a step line."""
    common = '"issue":"ABC-1","branch":"me/abc-1"'
    lines = [
        '{"v":1,"type":"init","ts":"%s",%s,"base":"main","folder":"ship","session":"demo","skill":"demo"}'
        % (at, common),
        '{"v":1,"type":"step","ts":"2030-01-02T00:00:00Z",%s,"step":"start","state":"answered","size":"M",'
        '"flags":[],"code_head":"%s","session":"demo","skill":"demo"}' % (common, "0" * 40),
    ]
    (directory / "ledger.jsonl").write_text("\n".join(lines) + "\n", encoding="utf-8")


class CollectCase(unittest.TestCase):
    """Base class: one scratch folder per test, holding the issue folder."""

    def setUp(self) -> None:
        self.tmp = support.scratch("collect-")
        self.addCleanup(support.remove, self.tmp)
        self.dir = self.tmp / "ship" / "ABC-1"
        self.dir.mkdir(parents=True)
        self.usage = self.dir / "usage.json"

    def collect(self, session=MAIN, projects: Path = support.FIXTURE_PROJECTS, env=None, directory=None) -> support.Run:
        """Run the collector for one session."""
        args = ["--dir", str(directory or self.dir)]
        if session is not None:
            args += ["--session", session]
        if projects is not None:
            args += ["--projects", str(projects)]
        return support.run_script("collect.py", args, env=env)

    def entries(self) -> Dict[str, Dict[str, object]]:
        """Read back the entries of usage.json, checking the envelope."""
        data = json.loads(self.usage.read_text(encoding="utf-8"))
        self.assertEqual(sorted(data), ["entries", "v"])
        self.assertEqual(data["v"], 1)
        return data["entries"]

    def copy_projects(self) -> Path:
        """Copy the fixture tree so a test can damage it."""
        target = self.tmp / "projects"
        shutil.copytree(str(support.FIXTURE_PROJECTS), str(target))
        return target


class TestKnownShapes(CollectCase):
    """What the collector counts for each shape of the layout."""

    def test_session_and_its_agents(self) -> None:
        run = self.collect(MAIN)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(run.err_lines, [])
        self.assertEqual(self.entries(), MAIN_ENTRIES)

    def test_call_on_two_lines_counts_once(self) -> None:
        self.collect(MAIN)
        got = self.entries()
        self.assertEqual(got[key(MAIN)]["calls"], 7)
        self.assertEqual(got[key(AGENT_REVIEW_TESTS)]["calls"], 3)
        self.assertEqual(got[key(AGENT_REVIEW_TESTS)]["input"], 128)

    def test_role_from_meta_file_or_from_the_call(self) -> None:
        self.collect(MAIN)
        got = self.entries()
        self.assertEqual(got[key(AGENT_REVIEW_TESTS)]["role"], "review-tests")  # meta file and call
        self.assertEqual(got[key(AGENT_IMPLEMENTER)]["role"], "implementer")  # call only, no meta file
        self.assertEqual(got[key(AGENT_WORKFLOW)]["role"], "review-correctness")  # workflow: meta file only
        self.assertEqual(got[key(AGENT_BESIDE)]["role"], "brief")  # transcript beside the session
        self.assertEqual(got[key(AGENT_PLAIN)]["role"], "other")  # description without a role prefix
        self.assertEqual(got[key(AGENT_UNLINKED)]["role"], "other")  # neither meta file nor call

    def test_placeholder_lines_are_not_calls(self) -> None:
        session_text = (support.FIXTURE_PROJECTS / PROJECT / (MAIN + ".jsonl")).read_text(encoding="utf-8")
        self.assertEqual(session_text.count('"model":"<synthetic>"'), 2)
        self.collect(MAIN)
        self.assertEqual(self.entries()[key(MAIN)]["calls"], 7)
        self.assertEqual(self.entries()[key(MAIN)]["model"], BIG)
        self.assertNotIn("synthetic", self.usage.read_text(encoding="utf-8"))

    def test_message_id_seen_in_two_threads_counts_once(self) -> None:
        projects = self.copy_projects()
        session_lines = (projects / PROJECT / (MAIN + ".jsonl")).read_text(encoding="utf-8").splitlines()
        repeated = [json.loads(line) for line in session_lines if '"msg_demo_main_07"' in line]
        self.assertEqual(len(repeated), 1)
        repeated[0]["agentId"] = AGENT_PLAIN
        repeated[0]["isSidechain"] = True
        agent_file = projects / PROJECT / MAIN / "subagents" / ("agent-%s.jsonl" % AGENT_PLAIN)
        with agent_file.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(repeated[0]) + "\n")
        run = self.collect(MAIN, projects=projects)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.entries(), MAIN_ENTRIES)

    def test_agent_lines_inside_the_session_file_go_to_the_agent(self) -> None:
        projects = self.copy_projects()
        sub = projects / PROJECT / MAIN / "subagents"
        agent_file = sub / ("agent-%s.jsonl" % AGENT_IMPLEMENTER)
        with (projects / PROJECT / (MAIN + ".jsonl")).open("a", encoding="utf-8") as handle:
            handle.write(agent_file.read_text(encoding="utf-8"))
        agent_file.unlink()
        run = self.collect(MAIN, projects=projects)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.entries(), MAIN_ENTRIES)

    def test_agent_of_another_session_is_left_out(self) -> None:
        self.collect(MAIN)
        self.assertNotIn(key(AGENT_STRANGER), self.entries())
        self.assertNotIn(key(AGENT_FORK_FIX), self.entries())

    def test_fork_counts_only_its_own_calls(self) -> None:
        run = self.collect(FORK)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(run.err_lines, [])
        self.assertEqual(self.entries(), FORK_ENTRIES)

    def test_fork_after_parent_keeps_the_parents_agent_once(self) -> None:
        self.collect(MAIN)
        self.collect(FORK)
        expected = dict(MAIN_ENTRIES)
        expected.update(FORK_ENTRIES)
        self.assertEqual(self.entries(), expected)

    def test_truncated_last_line(self) -> None:
        run = self.collect(TRUNC)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertTrue(run.err_lines[0].startswith("collect.py: skipped"), run.err)
        self.assertEqual(self.entries(), {key(TRUNC): entry("session", "main", BIG, 2, 6, 8, 10, 12, 20, TRUNC)})

    def test_missing_subagents_folder(self) -> None:
        run = self.collect(NOSUB)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(run.err_lines, [])
        self.assertEqual(self.entries(), {key(NOSUB): entry("session", "main", SMALL, 1, 9, 9, 9, 9, 27, NOSUB)})

    def test_unknown_field_layout_writes_nothing(self) -> None:
        run = self.collect(ODD)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertTrue(run.err_lines[0].startswith("collect.py: skipped"), run.err)
        self.assertFalse(self.usage.exists())

    def test_session_found_in_any_project(self) -> None:
        run = self.collect(ELSEWHERE)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(
            self.entries(),
            {
                key(ELSEWHERE): entry("session", "main", BIG, 1, 13, 17, 19, 23, 55, ELSEWHERE),
                key(AGENT_ELSEWHERE): entry("agent", "other", BIG, 1, 29, 31, 37, 41, 107, ELSEWHERE),
            },
        )

    def test_same_session_under_two_projects_counts_once(self) -> None:
        projects = self.copy_projects()
        moved = projects / "-demo-moved"
        moved.mkdir()
        shutil.copy(str(projects / PROJECT / (MAIN + ".jsonl")), str(moved / (MAIN + ".jsonl")))
        shutil.copytree(str(projects / PROJECT / MAIN), str(moved / MAIN))
        run = self.collect(MAIN, projects=projects)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.entries(), MAIN_ENTRIES)


class TestRoleOf(unittest.TestCase):
    """The role is the description's prefix, when it is a known role."""

    @classmethod
    def setUpClass(cls) -> None:
        spec = importlib.util.spec_from_file_location("ship_issue_collect", str(support.SCRIPTS / "collect.py"))
        module = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = module
        cls.addClassCleanup(sys.modules.pop, spec.name, None)
        spec.loader.exec_module(module)
        cls.collect = module

    def test_known_prefixes(self) -> None:
        for role in ("brief", "design-review", "implementer", "review", "review-correctness", "review-tests",
                     "review-failure", "fix", "rework-review", "cleanup"):
            self.assertEqual(self.collect.role_of(role + ": do the thing"), role)
        self.assertEqual(self.collect.role_of("review:no space"), "review")
        self.assertEqual(self.collect.role_of(" review : padded"), "review")
        self.assertEqual(self.collect.role_of("fix: a: b"), "fix")

    def test_anything_else_is_other(self) -> None:
        for description in ("Explore the repo", "explore: the repo", "Review: capitalised", "review", "review tests: x",
                            "reviewer: x", ": x", "", None, 7, "main: x", "other: x"):
            self.assertEqual(self.collect.role_of(description), "other", description)

    def test_key_is_twelve_hex_of_sha256(self) -> None:
        self.assertEqual(self.collect.short_key("demo"), hashlib.sha256(b"demo").hexdigest()[:12])


class TestDefaults(CollectCase):
    """Where the session id and the transcripts come from when not given."""

    def test_session_from_environment(self) -> None:
        run = self.collect(session=None, env={"CLAUDE_CODE_SESSION_ID": NOSUB})
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(list(self.entries()), [key(NOSUB)])

    def test_projects_from_config_dir(self) -> None:
        config = self.tmp / "config"
        shutil.copytree(str(support.FIXTURE_PROJECTS / "-demo-other"), str(config / "projects" / "-demo-other"))
        run = self.collect(ELSEWHERE, projects=None, env={"CLAUDE_CONFIG_DIR": str(config)})
        self.assertEqual(run.code, 0, run.err)
        self.assertIn(key(ELSEWHERE), self.entries())

    def test_projects_from_home(self) -> None:
        home = self.tmp / "home"
        target = home / ".claude" / "projects" / "-demo-other"
        shutil.copytree(str(support.FIXTURE_PROJECTS / "-demo-other"), str(target))
        run = self.collect(ELSEWHERE, projects=None, env={"HOME": str(home)})
        self.assertEqual(run.code, 0, run.err)
        self.assertIn(key(ELSEWHERE), self.entries())

    def test_no_session_id_at_all(self) -> None:
        run = self.collect(session=None)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertFalse(self.usage.exists())


class TestMerge(CollectCase):
    """usage.json only ever grows."""

    def poorer_projects(self) -> Path:
        """A copy of the transcripts with fewer calls and one agent gone."""
        projects = self.copy_projects()
        session_file = projects / PROJECT / (MAIN + ".jsonl")
        lines = session_file.read_text(encoding="utf-8").splitlines(keepends=True)
        session_file.write_text("".join(lines[:6]), encoding="utf-8")
        (projects / PROJECT / MAIN / "subagents" / ("agent-%s.jsonl" % AGENT_IMPLEMENTER)).unlink()
        review = projects / PROJECT / MAIN / "subagents" / ("agent-%s.jsonl" % AGENT_REVIEW_TESTS)
        lines = review.read_text(encoding="utf-8").splitlines(keepends=True)
        review.write_text("".join(lines[:3]), encoding="utf-8")
        return projects

    def test_repeat_run_is_byte_identical(self) -> None:
        self.collect(MAIN)
        first = self.usage.read_bytes()
        self.collect(MAIN)
        self.assertEqual(self.usage.read_bytes(), first)
        self.collect(MAIN)
        self.assertEqual(self.usage.read_bytes(), first)

    def test_repeat_run_does_not_rewrite_the_file(self) -> None:
        self.collect(MAIN)
        before = self.usage.stat()
        self.collect(MAIN)
        after = self.usage.stat()
        self.assertEqual((after.st_ino, after.st_mtime_ns), (before.st_ino, before.st_mtime_ns))

    def test_poorer_run_does_not_lower_anything(self) -> None:
        self.collect(MAIN)
        first = self.usage.read_bytes()
        run = self.collect(MAIN, projects=self.poorer_projects())
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.usage.read_bytes(), first)

    def test_poorer_run_alone_is_really_poorer(self) -> None:
        self.collect(MAIN, projects=self.poorer_projects())
        got = self.entries()
        self.assertEqual(got[key(MAIN)]["calls"], 2)
        self.assertEqual(got[key(AGENT_REVIEW_TESTS)]["calls"], 1)
        self.assertNotIn(key(AGENT_IMPLEMENTER), got)

    def test_richer_run_raises_the_entry(self) -> None:
        self.collect(MAIN, projects=self.poorer_projects())
        self.collect(MAIN)
        self.assertEqual(self.entries(), MAIN_ENTRIES)

    def test_role_learned_later_replaces_other_at_equal_calls(self) -> None:
        projects = self.copy_projects()
        session_file = projects / PROJECT / (MAIN + ".jsonl")
        lines = session_file.read_text(encoding="utf-8").splitlines(keepends=True)
        # Drop the result line that ties the implementer to its call; it has no meta file.
        kept = [line for line in lines if AGENT_IMPLEMENTER not in line]
        self.assertEqual(len(kept), len(lines) - 1)
        session_file.write_text("".join(kept), encoding="utf-8")
        self.collect(MAIN, projects=projects)
        self.assertEqual(self.entries()[key(AGENT_IMPLEMENTER)]["role"], "other")
        self.collect(MAIN)
        self.assertEqual(self.entries(), MAIN_ENTRIES)
        settled = self.usage.read_bytes()
        self.collect(MAIN, projects=projects)
        self.assertEqual(self.usage.read_bytes(), settled)

    def test_entries_of_other_sessions_are_kept(self) -> None:
        self.collect(NOSUB)
        self.collect(MAIN)
        got = self.entries()
        self.assertEqual(got[key(NOSUB)]["calls"], 1)
        self.assertEqual(got[key(MAIN)]["calls"], 7)
        self.assertEqual(len(got), len(MAIN_ENTRIES) + 1)

    def test_file_with_another_schema_version_is_left_alone(self) -> None:
        before = '{"v": 2, "entries": {"x": 1}}\n'
        self.usage.write_text(before, encoding="utf-8")
        run = self.collect(MAIN)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertEqual(self.usage.read_text(encoding="utf-8"), before)

    def test_unreadable_existing_file_is_left_alone(self) -> None:
        before = '{"v": 1, "entries": {'
        self.usage.write_text(before, encoding="utf-8")
        run = self.collect(MAIN)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertEqual(self.usage.read_text(encoding="utf-8"), before)

    def test_entry_it_does_not_understand_is_kept(self) -> None:
        odd = {"v": 1, "entries": {"0123456789ab": {"kind": "agent", "note": "kept"}}}
        self.usage.write_text(json.dumps(odd), encoding="utf-8")
        run = self.collect(NOSUB)
        self.assertEqual(run.code, 0, run.err)
        got = self.entries()
        self.assertEqual(got["0123456789ab"], {"kind": "agent", "note": "kept"})
        self.assertIn(key(NOSUB), got)


class TestFileFormat(CollectCase):
    """What lands in usage.json and how it is laid out."""

    def test_layout_is_stable(self) -> None:
        self.collect(MAIN)
        text = self.usage.read_text(encoding="utf-8")
        self.assertTrue(text.endswith("}\n"))
        self.assertFalse(text.endswith("\n\n"))
        self.assertTrue(text.startswith('{\n  "v": 1,\n  "entries": {\n    "'))
        keys = list(self.entries())
        self.assertEqual(keys, sorted(keys))
        for line in text.splitlines():
            self.assertEqual(line, line.rstrip())
        first = next(iter(self.entries().values()))
        self.assertEqual(
            list(first),
            ["kind", "role", "model", "calls", "input", "output", "cache_read", "cache_write", "peak_context"]
            + ["session"],
        )

    def test_no_raw_id_path_or_prompt_text(self) -> None:
        self.collect(MAIN)
        self.collect(FORK)
        text = self.usage.read_text(encoding="utf-8")
        for raw in (MAIN, FORK, AGENT_REVIEW_TESTS, AGENT_WORKFLOW, AGENT_BESIDE, AGENT_FORK_FIX):
            self.assertNotIn(raw, text)
        for leak in ("/", "\\", "demo prompt", "retry", "toolu_", "msg_", str(self.tmp.name)):
            self.assertNotIn(leak, text)
        for name in self.entries():
            self.assertRegex(name, r"^[0-9a-f]{12}$")

    def test_nothing_else_is_written_beside_usage_json(self) -> None:
        self.collect(MAIN)
        self.assertEqual([p.name for p in self.dir.iterdir()], ["usage.json"])


class TestBadInput(CollectCase):
    """Nothing the collector reads can make it fail."""

    def assert_quiet_failure(self, run: support.Run, lines: int = 1) -> None:
        """Exit 0, no traceback, the given number of stderr lines."""
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("Traceback", run.err)
        self.assertEqual(len(run.err_lines), lines, run.err)
        for line in run.err_lines:
            self.assertTrue(line.startswith("collect.py: "), line)

    def test_unknown_session(self) -> None:
        run = self.collect("aaaaaaaa-0000-4000-8000-0000000000ff")
        self.assert_quiet_failure(run)
        self.assertFalse(self.usage.exists())

    def test_session_with_no_call_of_its_own(self) -> None:
        projects = self.copy_projects()
        fresh = "aaaaaaaa-0000-4000-8000-000000000007"
        parent_lines = (projects / PROJECT / (MAIN + ".jsonl")).read_text(encoding="utf-8").splitlines(keepends=True)
        (projects / PROJECT / (fresh + ".jsonl")).write_text("".join(parent_lines[:6]), encoding="utf-8")
        run = self.collect(fresh, projects=projects)
        self.assert_quiet_failure(run)
        self.assertIn("no call", run.err)
        self.assertFalse(self.usage.exists())

    def test_session_id_that_is_not_a_file_name(self) -> None:
        for bad in ("../" + MAIN, "a/b", "", "..", "*", NOSUB + "/../" + MAIN):
            run = self.collect(bad)
            self.assert_quiet_failure(run)
            self.assertFalse(self.usage.exists())

    def test_missing_projects_folder(self) -> None:
        run = self.collect(MAIN, projects=self.tmp / "nowhere")
        self.assert_quiet_failure(run)
        self.assertFalse(self.usage.exists())

    def test_missing_issue_folder(self) -> None:
        gone = self.tmp / "ship" / "ABC-2"
        run = self.collect(MAIN, directory=gone)
        self.assert_quiet_failure(run)
        self.assertFalse(gone.exists())

    def test_binary_session_file(self) -> None:
        projects = self.copy_projects()
        (projects / PROJECT / (MAIN + ".jsonl")).write_bytes(bytes(range(256)) * 64)
        run = self.collect(MAIN, projects=projects)
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("Traceback", run.err)
        got = self.entries()
        self.assertNotIn(key(MAIN), got)
        self.assertEqual(got[key(AGENT_WORKFLOW)]["calls"], 2)

    def test_session_file_is_a_folder(self) -> None:
        projects = self.copy_projects()
        target = projects / PROJECT / (MAIN + ".jsonl")
        target.unlink()
        target.mkdir()
        run = self.collect(MAIN, projects=projects)
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("Traceback", run.err)
        self.assertNotIn(key(MAIN), self.entries())

    def test_agent_file_is_a_folder_and_meta_is_broken(self) -> None:
        projects = self.copy_projects()
        sub = projects / PROJECT / MAIN / "subagents"
        implementer = sub / ("agent-%s.jsonl" % AGENT_IMPLEMENTER)
        implementer.unlink()
        implementer.mkdir()
        (sub / ("agent-%s.meta.json" % AGENT_PLAIN)).write_text("{not json", encoding="utf-8")
        workflow_meta = sub / "workflows" / "wf_demo-001" / ("agent-%s.meta.json" % AGENT_WORKFLOW)
        workflow_meta.write_text("[1, 2]", encoding="utf-8")
        run = self.collect(MAIN, projects=projects)
        self.assert_quiet_failure(run, lines=3)
        got = self.entries()
        self.assertNotIn(key(AGENT_IMPLEMENTER), got)
        self.assertEqual(got[key(AGENT_PLAIN)]["role"], "other")
        self.assertEqual(got[key(AGENT_WORKFLOW)]["role"], "other")
        self.assertEqual(got[key(AGENT_WORKFLOW)]["calls"], 2)
        self.assertEqual(got[key(MAIN)], MAIN_ENTRIES[key(MAIN)])

    def test_lines_of_the_wrong_shape(self) -> None:
        projects = self.copy_projects()
        session_file = projects / PROJECT / (NOSUB + ".jsonl")
        with session_file.open("a", encoding="utf-8") as handle:
            for junk in (
                "[1, 2, 3]",
                '"text"',
                "null",
                "12",
                '{"type": "assistant"}',
                '{"type": "assistant", "message": []}',
                '{"type": "assistant", "message": {"id": 5, "model": "m", "usage": {"input_tokens": 1, "output_tokens": 1}}}',
                '{"type": "assistant", "message": {"id": "x", "model": "m", "usage": {"input_tokens": -1, "output_tokens": 1}}}',
                '{"type": "assistant", "message": {"id": "y", "model": "m", "usage": {"input_tokens": true, "output_tokens": 1}}}',
                '{"type": "assistant", "message": {"id": "z", "usage": {"input_tokens": 1, "output_tokens": 1}}}',
                '{"type": "assistant", "isSidechain": true, "message": {"id": "w", "model": "m", "usage": {}}}',
                '{"type": "user", "toolUseResult": {"agentId": 7}, "message": {"content": [3, {"type": "tool_result"}]}}',
                "",
            ):
                handle.write(junk + "\n")
        run = self.collect(NOSUB, projects=projects)
        self.assert_quiet_failure(run)
        self.assertEqual(self.entries(), {key(NOSUB): entry("session", "main", SMALL, 1, 9, 9, 9, 9, 27, NOSUB)})

    def test_call_without_cache_counts_is_a_call(self) -> None:
        projects = self.copy_projects()
        line = {"type": "assistant", "sessionId": NOSUB,
                "message": {"id": "msg_demo_plain", "model": SMALL, "usage": {"input_tokens": 100, "output_tokens": 1}}}
        with (projects / PROJECT / (NOSUB + ".jsonl")).open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(line) + "\n")
        run = self.collect(NOSUB, projects=projects)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(run.err_lines, [])
        self.assertEqual(self.entries(), {key(NOSUB): entry("session", "main", SMALL, 2, 109, 10, 9, 9, 100, NOSUB)})

    def test_usage_json_is_a_folder(self) -> None:
        self.usage.mkdir()
        run = self.collect(MAIN)
        self.assert_quiet_failure(run)
        self.assertTrue(self.usage.is_dir())


class TestSince(CollectCase):
    """A lower time bound keeps what the session did before the issue out of the issue."""

    WAVE_ALL = {
        key(WAVE): entry("session", "main", BIG, 3, 60, 15, 600, 60, 350, WAVE),
        key(AGENT_EARLY): entry("agent", "review", SMALL, 2, 2, 2, 2, 2, 3, WAVE),
        key(AGENT_LATE): entry("agent", "implementer", BIG, 2, 15, 7, 110, 20, 78, WAVE),
    }
    WAVE_FROM_TEN = {
        key(WAVE): entry("session", "main", BIG, 2, 50, 10, 500, 40, 350, WAVE),
        key(AGENT_LATE): entry("agent", "implementer", BIG, 2, 15, 7, 110, 20, 78, WAVE),
    }

    def setUp(self) -> None:
        super().setUp()
        self.projects = self.tmp / "projects"
        write_lines(
            self.projects / "-demo" / (WAVE + ".jsonl"),
            [
                call_line(WAVE, "msg_demo_wave_01", DAY + "09:00:00.000Z", (10, 5, 100, 20)),
                call_line(WAVE, "msg_demo_wave_02", DAY + "10:00:00.000Z", (20, 5, 200, 20)),
                call_line(WAVE, "msg_demo_wave_03", DAY + "11:00:00.000Z", (30, 5, 300, 20)),
            ],
        )
        early = agent_file(self.projects, WAVE, AGENT_EARLY)
        write_lines(
            early,
            [
                call_line(WAVE, "msg_demo_early_01", DAY + "09:30:00.000Z", (1, 1, 1, 1), SMALL),
                call_line(WAVE, "msg_demo_early_02", DAY + "10:30:00.000Z", (1, 1, 1, 1), SMALL),
            ],
        )
        early.with_name("agent-%s.meta.json" % AGENT_EARLY).write_text('{"description": "review: demo"}')
        late = agent_file(self.projects, WAVE, AGENT_LATE)
        write_lines(
            late,
            [
                call_line(WAVE, "msg_demo_late_01", DAY + "10:10:00.000Z", (7, 3, 50, 10)),
                call_line(WAVE, "msg_demo_late_02", DAY + "10:20:00.000Z", (8, 4, 60, 10)),
            ],
        )
        late.with_name("agent-%s.meta.json" % AGENT_LATE).write_text('{"description": "implementer: demo"}')

    def collect_since(self, since: Optional[str], directory: Optional[Path] = None) -> support.Run:
        """Run the collector on the wave session, with ``--since`` when given."""
        args = ["--dir", str(directory or self.dir), "--session", WAVE, "--projects", str(self.projects)]
        if since is not None:
            args += ["--since", since]
        return support.run_script("collect.py", args)

    def test_no_bound_and_no_ledger_counts_the_whole_session(self) -> None:
        run = self.collect_since(None)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(run.err_lines, [])
        self.assertEqual(self.entries(), self.WAVE_ALL)

    def test_since_drops_earlier_calls_and_agents_that_began_earlier(self) -> None:
        run = self.collect_since(DAY + "10:00:00Z")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(run.err_lines, [])
        self.assertEqual(self.entries(), self.WAVE_FROM_TEN)

    def test_since_with_an_offset_is_the_same_moment(self) -> None:
        run = self.collect_since(DAY + "11:00:00+01:00")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.entries(), self.WAVE_FROM_TEN)

    def test_bound_defaults_to_the_init_line_of_the_ledger(self) -> None:
        init_ledger(self.dir, DAY + "10:00:00Z")
        run = self.collect_since(None)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(run.err_lines, [])
        self.assertEqual(self.entries(), self.WAVE_FROM_TEN)

    def test_since_option_wins_over_the_ledger(self) -> None:
        init_ledger(self.dir, DAY + "10:00:00Z")
        run = self.collect_since(DAY + "08:00:00Z")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.entries(), self.WAVE_ALL)

    def test_two_issues_of_one_session_do_not_get_the_same_file(self) -> None:
        second = self.tmp / "ship" / "ABC-2"
        second.mkdir()
        init_ledger(self.dir, DAY + "09:00:00Z")
        init_ledger(second, DAY + "10:00:00Z")
        self.assertEqual(self.collect_since(None).err_lines, [])
        self.assertEqual(self.collect_since(None, directory=second).err_lines, [])
        self.assertEqual(self.entries(), self.WAVE_ALL)
        later = json.loads((second / "usage.json").read_text(encoding="utf-8"))["entries"]
        self.assertEqual(later, self.WAVE_FROM_TEN)

    def test_nothing_at_or_after_the_bound_writes_nothing(self) -> None:
        run = self.collect_since(DAY + "12:00:00Z")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertTrue(run.err_lines[0].startswith("collect.py: skipped"), run.err)
        self.assertFalse(self.usage.exists())

    def test_since_that_is_not_a_time_writes_nothing(self) -> None:
        for bad in ("yesterday", "2030-01-01", "2030-01-01T10:00:00", "2030-13-01T10:00:00Z", ""):
            run = self.collect_since(bad)
            self.assertEqual(run.code, 0, run.err)
            self.assertNotIn("Traceback", run.err)
            self.assertEqual(len(run.err_lines), 1, run.err)
            self.assertFalse(self.usage.exists(), bad)

    def test_ledger_without_a_readable_init_time_writes_nothing(self) -> None:
        for text in (
            "not json\n",
            '{"v":1,"type":"step","ts":"2030-01-01T10:00:00Z"}\n',
            '{"v":1,"type":"init","ts":"soon"}\n',
            '{"v":2,"type":"init","ts":"2030-01-01T10:00:00Z"}\n',
            "",
        ):
            (self.dir / "ledger.jsonl").write_text(text, encoding="utf-8")
            run = self.collect_since(None)
            self.assertEqual(run.code, 0, run.err)
            self.assertNotIn("Traceback", run.err)
            self.assertEqual(len(run.err_lines), 1, run.err)
            self.assertFalse(self.usage.exists(), text)

    def test_line_without_a_time_is_not_counted_under_a_bound(self) -> None:
        with (self.projects / "-demo" / (WAVE + ".jsonl")).open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(call_line(WAVE, "msg_demo_wave_04", None, (40, 5, 400, 20))) + "\n")
            handle.write(json.dumps(call_line(WAVE, "msg_demo_wave_05", "noon", (40, 5, 400, 20))) + "\n")
        run = self.collect_since(DAY + "10:00:00Z")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertIn("2 line(s) not understood", run.err)
        self.assertEqual(self.entries(), self.WAVE_FROM_TEN)
        self.usage.unlink()
        run = self.collect_since(None)
        self.assertEqual(run.err_lines, [])
        self.assertEqual(self.entries()[key(WAVE)]["calls"], 5)

    def test_call_on_two_lines_is_placed_at_its_first_line(self) -> None:
        with (self.projects / "-demo" / (WAVE + ".jsonl")).open("a", encoding="utf-8") as handle:
            for at in ("10:00:00.100Z", "09:59:59.900Z"):
                handle.write(json.dumps(call_line(WAVE, "msg_demo_wave_06", DAY + at, (40, 5, 400, 20))) + "\n")
        run = self.collect_since(DAY + "10:00:00Z")
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(self.entries(), self.WAVE_FROM_TEN)


class TestContinuedAgent(CollectCase):
    """An agent continued under a fork: more calls there, fewer tokens."""

    BIG_CALL = (1000, 5000, 900000, 40000)

    def setUp(self) -> None:
        super().setUp()
        self.projects = self.tmp / "projects"
        parent_part = [
            call_line(PARENT, "msg_demo_cont_01", DAY + "09:00:00.000Z", self.BIG_CALL),
            call_line(PARENT, "msg_demo_cont_02", DAY + "09:01:00.000Z", self.BIG_CALL),
        ]
        child_part = [
            call_line(CHILD, "msg_demo_cont_%02d" % number, DAY + "10:0%d:00.000Z" % number, (1, 1, 1, 1))
            for number in (3, 4, 5)
        ]
        write_lines(self.projects / "-demo" / (PARENT + ".jsonl"), [call_line(PARENT, "msg_demo_par_01", None)])
        write_lines(self.projects / "-demo" / (CHILD + ".jsonl"), [call_line(CHILD, "msg_demo_chi_01", None)])
        write_lines(agent_file(self.projects, PARENT, AGENT_CONTINUED), parent_part)
        write_lines(agent_file(self.projects, CHILD, AGENT_CONTINUED), parent_part + child_part)

    def numbers(self) -> Dict[str, object]:
        """Return the numbers of the continued agent's entry."""
        got = self.entries()[key(AGENT_CONTINUED)]
        return {name: got[name] for name in ("calls", "input", "output", "cache_read", "cache_write", "peak_context")}

    def test_later_part_with_more_calls_lowers_nothing(self) -> None:
        first = self.collect(PARENT, projects=self.projects)
        self.assertEqual(first.err_lines, [])
        before = self.numbers()
        self.assertEqual(
            before,
            {"calls": 2, "input": 2000, "output": 10000, "cache_read": 1800000, "cache_write": 80000,
             "peak_context": 941000},
        )
        second = self.collect(CHILD, projects=self.projects)
        self.assertEqual(second.code, 0, second.err)
        after = self.numbers()
        for name, value in before.items():
            self.assertGreaterEqual(after[name], value, name)
        self.assertEqual(after["calls"], 3)
        self.assertEqual(len(second.err_lines), 1, second.err)
        self.assertIn(key(AGENT_CONTINUED), second.err_lines[0])

    def test_order_of_the_two_runs_does_not_matter(self) -> None:
        self.collect(PARENT, projects=self.projects)
        self.collect(CHILD, projects=self.projects)
        one_way = self.usage.read_bytes()
        self.usage.unlink()
        self.collect(CHILD, projects=self.projects)
        self.collect(PARENT, projects=self.projects)
        self.assertEqual(self.usage.read_bytes(), one_way)

    def test_repeat_runs_settle(self) -> None:
        self.collect(PARENT, projects=self.projects)
        self.collect(CHILD, projects=self.projects)
        settled = self.usage.read_bytes()
        for session in (PARENT, CHILD, PARENT):
            run = self.collect(session, projects=self.projects)
            self.assertEqual(run.err_lines, [])
            self.assertEqual(self.usage.read_bytes(), settled)


class TestDeepNesting(CollectCase):
    """A line nested deeper than the JSON parser goes is one line not understood."""

    def setUp(self) -> None:
        super().setUp()
        self.projects = self.tmp / "projects"
        self.deep = "[" * NESTING + "]" * NESTING
        write_lines(
            self.projects / "-demo" / (DEEP + ".jsonl"),
            [call_line(DEEP, "msg_demo_deep_01", None), call_line(DEEP, "msg_demo_deep_02", None)],
        )
        write_lines(
            agent_file(self.projects, DEEP, AGENT_DEEP),
            [
                call_line(DEEP, "msg_demo_deep_03", None),
                '{"type":"user","sessionId":"%s","x":%s}' % (DEEP, self.deep),
                call_line(DEEP, "msg_demo_deep_04", None),
            ],
        )
        write_lines(agent_file(self.projects, DEEP, AGENT_SHALLOW), [call_line(DEEP, "msg_demo_deep_05", None)])

    def test_deep_line_costs_only_itself(self) -> None:
        run = self.collect(DEEP, projects=self.projects)
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("Traceback", run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertIn("1 line(s) not understood", run.err)
        got = self.entries()
        self.assertEqual({name: value["calls"] for name, value in got.items()},
                         {key(DEEP): 2, key(AGENT_DEEP): 2, key(AGENT_SHALLOW): 1})

    def test_deep_meta_file_costs_only_the_role(self) -> None:
        meta = agent_file(self.projects, DEEP, AGENT_SHALLOW).with_name("agent-%s.meta.json" % AGENT_SHALLOW)
        meta.write_text('{"description":%s}' % self.deep, encoding="utf-8")
        run = self.collect(DEEP, projects=self.projects)
        self.assertEqual(run.code, 0, run.err)
        self.assertEqual(len(run.err_lines), 2, run.err)
        self.assertEqual(self.entries()[key(AGENT_SHALLOW)]["role"], "other")
        self.assertEqual(self.entries()[key(DEEP)]["calls"], 2)

    def test_deep_existing_usage_file_is_left_alone(self) -> None:
        before = '{"v":1,"entries":%s}' % self.deep
        self.usage.write_text(before, encoding="utf-8")
        run = self.collect(NOSUB)
        self.assertEqual(run.code, 0, run.err)
        self.assertNotIn("Traceback", run.err)
        self.assertEqual(len(run.err_lines), 1, run.err)
        self.assertIn("left as it is", run.err)
        self.assertEqual(self.usage.read_text(encoding="utf-8"), before)


if __name__ == "__main__":
    unittest.main()
