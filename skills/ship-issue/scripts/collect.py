#!/usr/bin/env python3
"""Collect the token usage of one session and its agents into ``usage.json``.

Usage::

    collect.py --dir <folder>/<ID> [--session <id>] [--projects <path>] [--since <time>]

The collector reads the local transcripts of one session, counts every API
call once, and merges the totals into ``<dir>/usage.json``. It is best-effort
by design: the transcript layout is not documented, so anything it cannot read
is left out, named in one line on standard error, and the exit status stays 0.

Which part of the session is counted
------------------------------------
A session may work on more than one issue, or on something else before the
issue was started, so only the calls made at or after a lower time bound go
into the issue's file. The bound is ``--since`` when given, else the ``ts`` of
the ``init`` line of ``<dir>/ledger.jsonl``; with neither a ledger nor
``--since`` the whole session is counted. A ledger that is there but has no
readable ``init`` time, or a ``--since`` that is not a time, gives no bound to
trust, so nothing is written. Under a bound:

- a call of the main thread counts when its line's ``timestamp`` is at or
  after the bound (the earliest line, for a call written on several);
- an agent counts in full when its first call is at or after the bound and
  not at all when it began earlier;
- a call line without a readable ``timestamp`` cannot be placed and is
  reported as a line not understood.

There is no upper bound: what the session does for a later issue before this
issue's last collection still lands here, so one entry can show up under
several issues; anything that adds the files up has to count it once.

Transcript layout this file knows
---------------------------------
``<projects>/<project>/<session-id>.jsonl``
    One JSON object per line. Lines of ``type`` ``assistant`` carry one API
    call in ``message``: the call's id in ``message.id``, the model in
    ``message.model`` and the token counts in ``message.usage``
    (``input_tokens``, ``output_tokens``, ``cache_read_input_tokens``,
    ``cache_creation_input_tokens``). A call is written once per content
    block, so the same ``message.id`` shows up on several lines with the same
    counts. A line whose model is ``<synthetic>`` is a placeholder the client
    wrote itself (an API error, for instance), not a call.
``<projects>/<project>/<session-id>/subagents/agent-<agent-id>.jsonl``
    The transcript of an agent the session started, in the same line format.
    Some have ``agent-<agent-id>.meta.json`` beside them, holding the
    ``description`` of the call that started the agent and its ``toolUseId``.
``<projects>/<project>/<session-id>/subagents/workflows/<run>/agent-<agent-id>.jsonl``
    Agents started by a workflow run; these always have a meta file.
``<projects>/<project>/agent-<agent-id>.jsonl``
    Agent transcripts are also found beside the session files.

Who owns a line
---------------
Every line names its session in ``sessionId``. A forked or resumed session's
file starts with its parent's lines: either unchanged, still naming the
parent, or with ``sessionId`` rewritten and the parent kept in
``requestSessionId`` (those lines have their counts zeroed). A fork's folder
also holds copies of the parent's agent transcripts, whose lines still name
the parent. So a line belongs to ``requestSessionId`` when present, else to
``sessionId``, and only the lines of the session being collected are counted.

Agent roles
-----------
An agent is tied to the call that started it by the ``user`` line holding the
call's result: ``toolUseResult.agentId`` names the agent and the
``tool_result`` block names the ``tool_use`` id, whose ``input.description``
is the description. The meta file gives the same two facts. The role is the
description's prefix before ``:`` when it is one of the known roles, else
``other``.

Merging
-------
Per key the entry with more calls is kept, and no number of an entry ever
goes down: where the two entries of one key each hold a larger number than
the other (an agent continued under a forked session is counted in two
parts), the larger of each number is kept and one line says so.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import logging
import os
import re
import sys
import tempfile
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, Iterator, List, Optional, Sequence, Set, Tuple

SCHEMA_VERSION = 1
ROLES: Tuple[str, ...] = (
    "brief",
    "design-review",
    "implementer",
    "review",
    "review-correctness",
    "review-tests",
    "review-failure",
    "fix",
    "rework-review",
    "cleanup",
)
OTHER_ROLE = "other"
SESSION_ROLE = "main"
ENTRY_FIELDS: Tuple[str, ...] = (
    "kind",
    "role",
    "model",
    "calls",
    "input",
    "output",
    "cache_read",
    "cache_write",
    "peak_context",
    "session",
)
NUMBER_FIELDS: Tuple[str, ...] = ("calls", "input", "output", "cache_read", "cache_write", "peak_context")
PLACEHOLDER_MODEL = "<synthetic>"
SESSION_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
MAIN_THREAD = ""
LEDGER_NAME = "ledger.jsonl"
TIME_RE = re.compile(r"^(\d{4})-(\d\d)-(\d\d)[Tt](\d\d):(\d\d):(\d\d)(?:\.(\d{1,9}))?([Zz]|[+-]\d\d:?\d\d)$")
# What the JSON parser raises for text it cannot take: not JSON, nested too deep, too large.
UNPARSEABLE = (ValueError, RecursionError, MemoryError)

LOG = logging.getLogger("collect")


@dataclass(frozen=True)
class Call:
    """One API call.

    Attributes
    ----------
    model : str
        Model id of the call.
    input : int
        Uncached input tokens.
    output : int
        Output tokens.
    cache_read : int
        Input tokens read from the cache.
    cache_write : int
        Input tokens written to the cache.
    at : float or None
        When the call was made, in seconds since the epoch: the ``timestamp``
        of its earliest line. None when no line carries a readable one.
    """

    model: str
    input: int
    output: int
    cache_read: int
    cache_write: int
    at: Optional[float] = None

    @property
    def context(self) -> int:
        """Size of the context the call was sent with.

        Returns
        -------
        int
            Uncached input, cache-read and cache-write tokens added up.
        """
        return self.input + self.cache_read + self.cache_write

    def merged(self, other: "Call") -> "Call":
        """Combine two lines of the same call, keeping the larger counts.

        Parameters
        ----------
        other : Call
            Another line carrying the same message id.

        Returns
        -------
        Call
            The field-wise maximum of the counts and the earlier of the two
            times, so the result does not depend on line order.
        """
        times = [moment for moment in (self.at, other.at) if moment is not None]
        return Call(
            model=min(self.model, other.model),
            input=max(self.input, other.input),
            output=max(self.output, other.output),
            cache_read=max(self.cache_read, other.cache_read),
            cache_write=max(self.cache_write, other.cache_write),
            at=min(times) if times else None,
        )


@dataclass(frozen=True)
class Entry:
    """One ``usage.json`` entry: a session's main thread or one agent.

    Attributes
    ----------
    kind : str
        ``session`` or ``agent``.
    role : str
        ``main`` for a session; for an agent one of the known roles or
        ``other``.
    model : str
        The model most of the calls used.
    calls : int
        Number of API calls.
    input, output, cache_read, cache_write : int
        Token totals over the calls.
    peak_context : int
        Largest ``input + cache_read + cache_write`` of one call.
    session : str
        Key of the session the entry belongs to.
    """

    kind: str
    role: str
    model: str
    calls: int
    input: int
    output: int
    cache_read: int
    cache_write: int
    peak_context: int
    session: str

    def as_dict(self) -> Dict[str, object]:
        """Return the entry as a mapping.

        Returns
        -------
        dict of str to object
            Field name to value, in the file's field order.
        """
        return {name: getattr(self, name) for name in ENTRY_FIELDS}


@dataclass
class Links:
    """What ties an agent to the call that started it.

    Attributes
    ----------
    call_descriptions : dict of str to str
        ``tool_use`` id to the description given in the call.
    agent_calls : dict of str to str
        Agent id to the ``tool_use`` id of its call, from the result line or
        the meta file.
    agent_descriptions : dict of str to str
        Agent id to a description stated directly, in the result line or the
        meta file.
    """

    call_descriptions: Dict[str, str] = field(default_factory=dict)
    agent_calls: Dict[str, str] = field(default_factory=dict)
    agent_descriptions: Dict[str, str] = field(default_factory=dict)

    def description_of(self, agent_id: str) -> Optional[str]:
        """Return the description of the call that started an agent.

        Parameters
        ----------
        agent_id : str
            The agent's id.

        Returns
        -------
        str or None
            The description in the call itself when the call is known, else
            the one stated for the agent, else None.
        """
        call_id = self.agent_calls.get(agent_id)
        if call_id is not None and call_id in self.call_descriptions:
            return self.call_descriptions[call_id]
        return self.agent_descriptions.get(agent_id)


@dataclass
class Tally:
    """Calls gathered so far, by thread and message id.

    Attributes
    ----------
    session_id : str
        The session being collected.
    threads : dict of str to dict of str to Call
        Thread (``""`` for the main thread, else the agent id) to message id
        to call.
    links : Links
        Agent-to-call links found on the way.
    since : float or None
        Lower time bound in seconds since the epoch; None counts the whole
        session.
    """

    session_id: str
    threads: Dict[str, Dict[str, Call]] = field(default_factory=dict)
    links: Links = field(default_factory=Links)
    since: Optional[float] = None

    def add(self, thread: str, message_id: str, call: Call) -> None:
        """Record one line of a call, merging repeats of the same message id.

        Parameters
        ----------
        thread : str
            ``""`` for the main thread, else the agent id.
        message_id : str
            The call's message id.
        call : Call
            The call as read from one line.
        """
        calls = self.threads.setdefault(thread, {})
        known = calls.get(message_id)
        calls[message_id] = call if known is None else known.merged(call)


def short_key(raw_id: str) -> str:
    """Return the ``usage.json`` key of an agent or session id.

    Parameters
    ----------
    raw_id : str
        The id as it appears in the transcripts.

    Returns
    -------
    str
        The first 12 hex characters of the id's SHA-256.
    """
    return hashlib.sha256(raw_id.encode("utf-8")).hexdigest()[:12]


def role_of(description: Optional[str]) -> str:
    """Return the role named by an Agent call's description.

    Parameters
    ----------
    description : str or None
        The description, expected to start with ``<role>:``.

    Returns
    -------
    str
        The role when the prefix is a known one, else ``other``.
    """
    if not isinstance(description, str) or ":" not in description:
        return OTHER_ROLE
    prefix = description.split(":", 1)[0].strip()
    return prefix if prefix in ROLES else OTHER_ROLE


def _text(value: object) -> Optional[str]:
    """Return a value when it is a non-empty string.

    Parameters
    ----------
    value : object
        Anything read from a transcript.

    Returns
    -------
    str or None
        The value itself, or None when it is not a non-empty string.
    """
    return value if isinstance(value, str) and value else None


def _count(value: object) -> Optional[int]:
    """Return a value when it is a non-negative integer.

    Parameters
    ----------
    value : object
        Anything read from a transcript or a usage file.

    Returns
    -------
    int or None
        The value itself, or None when it is not a non-negative integer (a
        boolean is not one).
    """
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        return None
    return value


def parse_time(value: object) -> Optional[float]:
    """Read a point in time written as ``YYYY-MM-DDTHH:MM:SS[.fff]`` plus a zone.

    Parameters
    ----------
    value : object
        A transcript line's ``timestamp``, a ledger line's ``ts`` or the
        ``--since`` argument. The zone is ``Z`` or an offset such as
        ``+01:00``; a time without a zone is not accepted.

    Returns
    -------
    float or None
        Seconds since the epoch, or None when the value is not such a time.
    """
    match = TIME_RE.match(value.strip()) if isinstance(value, str) else None
    if match is None:
        return None
    year, month, day, hour, minute, second = (int(part) for part in match.groups()[:6])
    try:
        moment = datetime(year, month, day, hour, minute, second, tzinfo=timezone.utc).timestamp()
    except (ValueError, OverflowError):
        return None
    fraction = float("0." + match.group(7)) if match.group(7) else 0.0
    zone = match.group(8)
    offset = 0
    if zone not in ("Z", "z"):
        digits = zone[1:].replace(":", "")
        offset = (int(digits[:2]) * 3600 + int(digits[2:]) * 60) * (-1 if zone[0] == "-" else 1)
    return moment + fraction - offset


def parse_call(message: object, at: Optional[float] = None) -> Optional[Tuple[str, Call]]:
    """Read one API call out of an assistant line's ``message``.

    Parameters
    ----------
    message : object
        The value of the line's ``message`` field.
    at : float, optional
        When the line was written, in seconds since the epoch.

    Returns
    -------
    tuple of (str, Call) or None
        The message id and the call, or None when the fields are not where
        this file expects them. Nothing is guessed.
    """
    if not isinstance(message, dict):
        return None
    message_id = _text(message.get("id"))
    model = _text(message.get("model"))
    usage = message.get("usage")
    if message_id is None or model is None or not isinstance(usage, dict):
        return None
    counts: List[int] = []
    for name, required in (
        ("input_tokens", True),
        ("output_tokens", True),
        ("cache_read_input_tokens", False),
        ("cache_creation_input_tokens", False),
    ):
        raw = usage.get(name)
        if raw is None and not required:
            raw = 0
        count = _count(raw)
        if count is None:
            return None
        counts.append(count)
    return message_id, Call(model, counts[0], counts[1], counts[2], counts[3], at)


def iter_lines(path: Path) -> Iterator[Optional[Dict[str, object]]]:
    """Yield the JSON objects of a transcript, one per line.

    Parameters
    ----------
    path : Path
        A ``.jsonl`` transcript.

    Yields
    ------
    dict or None
        The parsed object, or None for a line that is not a JSON object (a
        line cut short, or one nested deeper than the parser goes, for
        instance). Blank lines are passed over.

    Raises
    ------
    OSError
        When the file cannot be opened or read.
    """
    with path.open("rb") as handle:
        for raw in handle:
            if not raw.strip():
                continue
            try:
                parsed = json.loads(raw.decode("utf-8", errors="replace"))
            except UNPARSEABLE:
                yield None
                continue
            yield parsed if isinstance(parsed, dict) else None


def note_links(line: Dict[str, object], links: Links) -> None:
    """Remember what a line says about which call started which agent.

    Parameters
    ----------
    line : dict
        One transcript line.
    links : Links
        Updated in place.
    """
    message = line.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    blocks = [block for block in content if isinstance(block, dict)] if isinstance(content, list) else []
    kind = line.get("type")
    if kind == "assistant":
        for block in blocks:
            call_id = _text(block.get("id"))
            call_input = block.get("input")
            if block.get("type") == "tool_use" and call_id and isinstance(call_input, dict):
                description = _text(call_input.get("description"))
                if description:
                    links.call_descriptions[call_id] = description
    elif kind == "user":
        result = line.get("toolUseResult")
        agent_id = _text(result.get("agentId")) if isinstance(result, dict) else None
        if agent_id is None:
            return
        for block in blocks:
            call_id = _text(block.get("tool_use_id"))
            if block.get("type") == "tool_result" and call_id:
                links.agent_calls.setdefault(agent_id, call_id)
        description = _text(result.get("description"))
        if description:
            links.agent_descriptions.setdefault(agent_id, description)


def scan_transcript(
    path: Path, tally: Tally, agent_id: Optional[str], default_owner: Optional[str]
) -> Tuple[int, int]:
    """Add the calls of one transcript file to the tally.

    Parameters
    ----------
    path : Path
        The transcript.
    tally : Tally
        Updated in place.
    agent_id : str or None
        The agent the file belongs to, or None for a session's own file.
    default_owner : str or None
        Session to assume for a line that names none.

    Returns
    -------
    tuple of (int, int)
        Call lines of this session taken in, and lines that could not be
        understood. Under a lower time bound a call line without a readable
        ``timestamp`` is one of the latter.

    Raises
    ------
    OSError
        When the file cannot be opened or read.
    """
    counted = 0
    unreadable = 0
    for line in iter_lines(path):
        if line is None:
            unreadable += 1
            continue
        note_links(line, tally.links)
        if line.get("type") != "assistant":
            continue
        message = line.get("message")
        if isinstance(message, dict) and message.get("model") == PLACEHOLDER_MODEL:
            continue
        owner = _text(line.get("requestSessionId")) or _text(line.get("sessionId")) or default_owner
        if owner != tally.session_id:
            continue
        thread = agent_id
        if thread is None:
            inline_agent = _text(line.get("agentId"))
            if inline_agent is None and line.get("isSidechain") is True:
                unreadable += 1
                continue
            thread = inline_agent or MAIN_THREAD
        at = parse_time(line.get("timestamp"))
        parsed = parse_call(message, at)
        if parsed is None or (tally.since is not None and at is None):
            unreadable += 1
            continue
        tally.add(thread, parsed[0], parsed[1])
        counted += 1
    return counted, unreadable


def scan_reported(
    path: Path, tally: Tally, agent_id: Optional[str], default_owner: Optional[str], always_report: bool
) -> bool:
    """Scan one transcript and say on standard error what was skipped.

    Parameters
    ----------
    path : Path
        The transcript.
    tally : Tally
        Updated in place.
    agent_id : str or None
        The agent the file belongs to, or None for a session's own file.
    default_owner : str or None
        Session to assume for a line that names none.
    always_report : bool
        False for a file that may belong to another session: its problems are
        then reported only when it also held calls of this session.

    Returns
    -------
    bool
        True when the file was read without complaint and held no call line
        of this session.
    """
    if agent_id:
        label = "agent transcript %s" % short_key(agent_id)
    else:
        label = "session transcript %s" % short_key(tally.session_id)
    try:
        counted, unreadable = scan_transcript(path, tally, agent_id, default_owner)
    except OSError as exc:
        if always_report:
            LOG.warning("skipped: %s cannot be read (%s)", label, type(exc).__name__)
        return False
    if unreadable and (always_report or counted):
        suffix = "" if counted else ", nothing counted from it"
        LOG.warning("skipped: %s: %d line(s) not understood%s", label, unreadable, suffix)
    return not counted and not unreadable


def read_meta(path: Path, agent_id: str, links: Links) -> None:
    """Read an agent's meta file into the links, if there is one.

    Parameters
    ----------
    path : Path
        ``agent-<id>.meta.json`` beside the agent's transcript.
    agent_id : str
        The agent's id.
    links : Links
        Updated in place.
    """
    try:
        if not path.exists():
            return
        meta = json.loads(path.read_text(encoding="utf-8", errors="replace"))
    except (OSError,) + UNPARSEABLE as exc:
        LOG.warning("skipped: agent meta %s cannot be read (%s)", short_key(agent_id), type(exc).__name__)
        return
    if not isinstance(meta, dict):
        LOG.warning("skipped: agent meta %s is not understood", short_key(agent_id))
        return
    call_id = _text(meta.get("toolUseId"))
    if call_id:
        links.agent_calls.setdefault(agent_id, call_id)
    description = _text(meta.get("description"))
    if description:
        links.agent_descriptions[agent_id] = description


def agent_id_of(path: Path) -> Optional[str]:
    """Read the agent id out of a transcript's file name.

    Parameters
    ----------
    path : Path
        A file found beside or under a session.

    Returns
    -------
    str or None
        The ``<id>`` of ``agent-<id>.jsonl``, or None for any other name.
    """
    name = path.name
    if not (name.startswith("agent-") and name.endswith(".jsonl")):
        return None
    return name[len("agent-") : -len(".jsonl")] or None


def sorted_glob(folder: Path, pattern: str) -> List[Path]:
    """List the matches of a glob.

    Parameters
    ----------
    folder : Path
        Where to look; it need not exist.
    pattern : str
        The glob pattern, relative to the folder.

    Returns
    -------
    list of Path
        The matches in name order; empty when the folder cannot be read.
    """
    try:
        return sorted(folder.glob(pattern))
    except OSError:
        return []


def collect_session(projects: Path, session_id: str, since: Optional[float] = None) -> Optional[Tally]:
    """Read every transcript of one session.

    Parameters
    ----------
    projects : Path
        The folder holding one sub-folder per project.
    session_id : str
        The session to collect.
    since : float, optional
        Lower time bound in seconds since the epoch, kept on the tally.

    Returns
    -------
    Tally or None
        The calls found, or None when the session has no transcript at all.
    """
    try:
        homes = sorted(p for p in projects.iterdir() if p.is_dir())
    except OSError as exc:
        LOG.warning("skipped: the transcripts folder cannot be read (%s)", type(exc).__name__)
        return None
    homes = [p for p in homes if (p / (session_id + ".jsonl")).exists() or (p / session_id).is_dir()]
    if not homes:
        LOG.warning("skipped: no transcript found for session %s", short_key(session_id))
        return None

    tally = Tally(session_id, since=since)
    session_files = [p / (session_id + ".jsonl") for p in homes if (p / (session_id + ".jsonl")).exists()]
    if not session_files:
        LOG.warning("skipped: session transcript %s is missing, agents only", short_key(session_id))
    empty = [scan_reported(path, tally, None, session_id, always_report=True) for path in session_files]
    if empty and all(empty):
        # A fork that has not made a call yet looks like this; so would a layout this file does not know.
        LOG.warning("skipped: session transcript %s holds no call of this session", short_key(session_id))

    for home in homes:
        subagents = home / session_id / "subagents"
        inside = sorted_glob(subagents, "agent-*.jsonl") + sorted_glob(subagents, "workflows/*/agent-*.jsonl")
        for path in inside:
            agent_id = agent_id_of(path)
            if agent_id is None:
                continue
            read_meta(path.with_name("agent-%s.meta.json" % agent_id), agent_id, tally.links)
            scan_reported(path, tally, agent_id, session_id, always_report=True)
        for path in sorted_glob(home, "agent-*.jsonl"):
            agent_id = agent_id_of(path)
            if agent_id is None:
                continue
            scan_reported(path, tally, agent_id, None, always_report=False)
    return tally


def summarise(calls: Sequence[Call], kind: str, role: str, session_key: str) -> Entry:
    """Total a thread's calls into one entry.

    Parameters
    ----------
    calls : sequence of Call
        The thread's calls, each counted once. Must not be empty.
    kind : str
        ``session`` or ``agent``.
    role : str
        The entry's role.
    session_key : str
        Key of the owning session.

    Returns
    -------
    Entry
        The totals. The model is the one with the most calls; a tie goes to
        the name that sorts first.
    """
    by_model: Dict[str, int] = {}
    for call in calls:
        by_model[call.model] = by_model.get(call.model, 0) + 1
    model = sorted(by_model, key=lambda name: (-by_model[name], name))[0]
    return Entry(
        kind=kind,
        role=role,
        model=model,
        calls=len(calls),
        input=sum(c.input for c in calls),
        output=sum(c.output for c in calls),
        cache_read=sum(c.cache_read for c in calls),
        cache_write=sum(c.cache_write for c in calls),
        peak_context=max(c.context for c in calls),
        session=session_key,
    )


def threads_in_window(tally: Tally) -> Dict[str, Dict[str, Call]]:
    """Leave out what the session did before the tally's lower time bound.

    Parameters
    ----------
    tally : Tally
        The calls of one session.

    Returns
    -------
    dict of str to dict of str to Call
        Thread to message id to call. Without a bound, every thread as it is.
        With one, the main thread's calls made at or after it, and each agent
        whose first call is at or after it, in full; an agent that began
        earlier is left out.
    """
    since = tally.since
    if since is None:
        return tally.threads
    kept: Dict[str, Dict[str, Call]] = {}
    for thread, calls in tally.threads.items():
        inside = {message_id: call for message_id, call in calls.items() if call.at is not None and call.at >= since}
        if inside and (thread == MAIN_THREAD or len(inside) == len(calls)):
            kept[thread] = inside
    return kept


def build_entries(tally: Tally) -> Dict[str, Entry]:
    """Turn a tally into ``usage.json`` entries.

    A message id is credited to one thread only: the main thread first, then
    the agents in id order.

    Parameters
    ----------
    tally : Tally
        The calls of one session.

    Returns
    -------
    dict of str to Entry
        Key to entry, for every thread with at least one call inside the
        tally's time bound.
    """
    session_key = short_key(tally.session_id)
    entries: Dict[str, Entry] = {}
    credited: Set[str] = set()
    threads = threads_in_window(tally)
    order = [MAIN_THREAD] if MAIN_THREAD in threads else []
    order += sorted(thread for thread in threads if thread != MAIN_THREAD)
    for thread in order:
        calls = [call for message_id, call in sorted(threads[thread].items()) if message_id not in credited]
        credited.update(threads[thread])
        if not calls:
            continue
        if thread == MAIN_THREAD:
            entries[session_key] = summarise(calls, "session", SESSION_ROLE, session_key)
        else:
            role = role_of(tally.links.description_of(thread))
            entries[short_key(thread)] = summarise(calls, "agent", role, session_key)
    return entries


def load_existing(path: Path) -> Optional[Dict[str, object]]:
    """Read the entries already in ``usage.json``.

    Parameters
    ----------
    path : Path
        The file, which may not exist yet.

    Returns
    -------
    dict or None
        The entries (empty when there is no file), or None when the file is
        there but is not a version-1 usage file; it is then left alone.
    """
    if not path.exists() and not path.is_symlink():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError,) + UNPARSEABLE as exc:
        LOG.warning("skipped: the existing usage.json cannot be read (%s), left as it is", type(exc).__name__)
        return None
    version = data.get("v") if isinstance(data, dict) else None
    entries = data.get("entries") if isinstance(data, dict) else None
    if isinstance(version, bool) or version != SCHEMA_VERSION or not isinstance(entries, dict):
        LOG.warning("skipped: the existing usage.json is not schema version %d, left as it is", SCHEMA_VERSION)
        return None
    return entries


def _calls_of(entry: object) -> int:
    """Read an existing entry's call count.

    Parameters
    ----------
    entry : object
        An entry as found in the file.

    Returns
    -------
    int
        The count, or -1 when the entry has no readable one.
    """
    count = _count(entry.get("calls")) if isinstance(entry, dict) else None
    return -1 if count is None else count


def _canonical(entry: object) -> object:
    """Put an existing entry's fields in the file's order.

    Parameters
    ----------
    entry : object
        An entry as found in the file.

    Returns
    -------
    object
        The same fields, the known ones first and the others by name; an
        entry that is not a mapping is returned as it is.
    """
    if not isinstance(entry, dict):
        return entry
    ordered = {name: entry[name] for name in ENTRY_FIELDS if name in entry}
    ordered.update({name: entry[name] for name in sorted(entry) if name not in ordered})
    return ordered


def _names_role(entry: object) -> bool:
    """Tell whether an existing entry already names a role.

    Parameters
    ----------
    entry : object
        An entry as found in the file.

    Returns
    -------
    bool
        True when its role is a string other than ``other``.
    """
    role = entry.get("role") if isinstance(entry, dict) else None
    return isinstance(role, str) and role not in ("", OTHER_ROLE)


def _with_larger_numbers(kept: Dict[str, object], other: object) -> Dict[str, object]:
    """Raise the numbers of the entry being kept to those of the other entry.

    Parameters
    ----------
    kept : dict
        The entry that stays under the key.
    other : object
        The entry it was chosen over.

    Returns
    -------
    dict
        ``kept`` with each number replaced by the other entry's where that
        one is larger. A number either side cannot read is left alone.
    """
    if not isinstance(other, dict):
        return kept
    raised = dict(kept)
    for name in NUMBER_FIELDS:
        mine, theirs = _count(kept.get(name)), _count(other.get(name))
        if mine is not None and theirs is not None and theirs > mine:
            raised[name] = theirs
    return raised


def merge(existing: Dict[str, object], fresh: Dict[str, Entry]) -> Dict[str, object]:
    """Merge fresh entries into the existing ones.

    Parameters
    ----------
    existing : dict
        Entries already in the file.
    fresh : dict of str to Entry
        Entries from this run.

    Returns
    -------
    dict
        Per key the entry with more calls. On a tie the existing entry stays,
        unless it names no role and the fresh one does: an agent collected
        before its call's result line was written is ``other`` at first.
        No number goes down either way: when the entry that loses holds a
        larger number than the one kept, that number is carried over and one
        line on standard error names the key. This happens for an agent
        continued under a forked session, whose two parts are counted by two
        sessions under one key.
    """
    merged: Dict[str, object] = {key: _canonical(value) for key, value in existing.items()}
    for key, entry in fresh.items():
        known = merged.get(key)
        known_calls = _calls_of(known)
        learned_role = entry.calls == known_calls and entry.role != OTHER_ROLE and not _names_role(known)
        new = entry.as_dict()
        if entry.calls > known_calls or learned_role:
            kept, other = new, known
        else:
            kept, other = known, new
        if not isinstance(kept, dict):
            continue
        result = _with_larger_numbers(kept, other)
        if result != kept:
            LOG.warning("note: entry %s and the one on file each hold a larger number; the larger of each is kept", key)
        merged[key] = result
    return {key: merged[key] for key in sorted(merged)}


def render(entries: Dict[str, object]) -> str:
    """Lay out ``usage.json``.

    Parameters
    ----------
    entries : dict
        Key to entry, already in key order.

    Returns
    -------
    str
        The file's text: two-space indent, ASCII only, one trailing newline.
    """
    return json.dumps({"v": SCHEMA_VERSION, "entries": entries}, indent=2, ensure_ascii=True) + "\n"


def write_if_changed(path: Path, text: str) -> None:
    """Write the file through a temporary one, unless it already holds ``text``.

    Parameters
    ----------
    path : Path
        The file to write.
    text : str
        Its full content.

    Raises
    ------
    OSError
        When the file cannot be written.
    """
    data = text.encode("utf-8")
    if path.is_file() and path.read_bytes() == data:
        return
    handle, temp_name = tempfile.mkstemp(prefix=".usage-", suffix=".tmp", dir=str(path.parent))
    temp = Path(temp_name)
    try:
        with os.fdopen(handle, "wb") as out:
            out.write(data)
        temp.chmod(0o644)
        temp.replace(path)
    finally:
        if temp.exists():
            temp.unlink()


def default_projects() -> Path:
    """Find the transcripts folder when none is given.

    Returns
    -------
    Path
        ``$CLAUDE_CONFIG_DIR/projects`` when the variable is set, else
        ``~/.claude/projects``.
    """
    config = os.environ.get("CLAUDE_CONFIG_DIR")
    return (Path(config) if config else Path.home() / ".claude") / "projects"


def ledger_start(ledger: Path) -> Optional[float]:
    """Read when an issue was started from its ledger.

    Parameters
    ----------
    ledger : Path
        The issue's ``ledger.jsonl``.

    Returns
    -------
    float or None
        The ``ts`` of the first ``init`` line of this schema version, in
        seconds since the epoch; None when the file cannot be read, has no
        such line, or the line's time is not understood.
    """
    try:
        lines = list(iter_lines(ledger))
    except OSError:
        return None
    for line in lines:
        if line is None or line.get("type") != "init":
            continue
        version = line.get("v")
        if isinstance(version, bool) or version != SCHEMA_VERSION:
            return None
        return parse_time(line.get("ts"))
    return None


def lower_bound(directory: Path, since: Optional[str]) -> Tuple[bool, Optional[float]]:
    """Work out the lower time bound of what is counted.

    Parameters
    ----------
    directory : Path
        The issue's records folder.
    since : str or None
        The ``--since`` argument.

    Returns
    -------
    tuple of (bool, float or None)
        Whether to go on, and the bound in seconds since the epoch. The bound
        is ``since`` when given, else the issue's ``init`` time from its
        ledger, else None (no ledger: count the whole session). When a bound
        was asked for but cannot be read, one line is logged and the first
        item is False.
    """
    if since is not None:
        bound = parse_time(since)
        if bound is None:
            LOG.warning("skipped: --since is not a time like 2030-01-01T00:00:00Z, nothing written")
        return bound is not None, bound
    ledger = directory / LEDGER_NAME
    if not ledger.exists() and not ledger.is_symlink():
        return True, None
    bound = ledger_start(ledger)
    if bound is None:
        LOG.warning("skipped: the ledger beside usage.json has no readable init time, nothing written")
    return bound is not None, bound


def run(directory: Path, session_id: Optional[str], projects: Path, since: Optional[str] = None) -> None:
    """Collect one session into ``<directory>/usage.json``.

    Parameters
    ----------
    directory : Path
        The issue's records folder.
    session_id : str or None
        The session to collect.
    projects : Path
        The folder holding one sub-folder per project.
    since : str, optional
        Count only calls at or after this time; the default is the issue's
        ``init`` time from ``<directory>/ledger.jsonl`` when there is one.
    """
    if not session_id:
        LOG.warning("skipped: no session id given and CLAUDE_CODE_SESSION_ID is not set")
        return
    if not SESSION_ID_RE.match(session_id):
        LOG.warning("skipped: the session id is not a plain file name")
        return
    if not directory.is_dir():
        LOG.warning("skipped: the folder given with --dir does not exist")
        return
    go_on, bound = lower_bound(directory, since)
    if not go_on:
        return
    tally = collect_session(projects, session_id, bound)
    if tally is None:
        return
    fresh = build_entries(tally)
    if not fresh:
        if bound is not None and tally.threads:
            LOG.warning(
                "skipped: session %s made no call at or after the lower time bound", short_key(session_id)
            )
        return
    target = directory / "usage.json"
    existing = load_existing(target)
    if existing is None:
        return
    try:
        write_if_changed(target, render(merge(existing, fresh)))
    except OSError as exc:
        LOG.warning("skipped: usage.json cannot be written (%s)", type(exc).__name__)


def parse_args(argv: Optional[Sequence[str]]) -> argparse.Namespace:
    """Parse the command line.

    Parameters
    ----------
    argv : sequence of str or None
        The arguments; ``sys.argv[1:]`` when None.

    Returns
    -------
    argparse.Namespace
        ``dir``, ``session``, ``projects`` and ``since``.
    """
    parser = argparse.ArgumentParser(
        prog="collect.py",
        description="Merge one session's token usage into <dir>/usage.json. Best-effort: always exits 0 once it runs.",
    )
    parser.add_argument("--dir", required=True, type=Path, help="the issue's records folder, <folder>/<ID>")
    parser.add_argument("--session", default=None, help="session id (default: $CLAUDE_CODE_SESSION_ID)")
    parser.add_argument(
        "--projects",
        default=None,
        type=Path,
        help="transcripts folder (default: $CLAUDE_CONFIG_DIR/projects, else ~/.claude/projects)",
    )
    parser.add_argument(
        "--since",
        default=None,
        help="count only calls at or after this time, e.g. 2030-01-01T00:00:00Z "
        "(default: the ts of the init line of <dir>/ledger.jsonl, when there is one)",
    )
    return parser.parse_args(argv)


def main(argv: Optional[Sequence[str]] = None) -> int:
    """Run the collector.

    Parameters
    ----------
    argv : sequence of str, optional
        Command-line arguments; ``sys.argv[1:]`` when omitted.

    Returns
    -------
    int
        Always 0: a collector that cannot read something must not fail the
        step that called it. (A malformed command line exits 2 before this.)
    """
    handler = logging.StreamHandler(sys.stderr)
    handler.setFormatter(logging.Formatter("collect.py: %(message)s"))
    LOG.addHandler(handler)
    LOG.setLevel(logging.INFO)
    LOG.propagate = False
    args = parse_args(argv)
    try:
        session_id = args.session if args.session is not None else os.environ.get("CLAUDE_CODE_SESSION_ID")
        projects = args.projects if args.projects is not None else default_projects()
        run(args.dir, session_id, projects, args.since)
    except Exception as exc:  # noqa: BLE001 - nothing read here may fail the caller
        LOG.warning("skipped: unexpected %s, nothing written", type(exc).__name__)
    return 0


if __name__ == "__main__":
    sys.exit(main())
