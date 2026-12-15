"""Shared helpers for the usage tests: paths, scratch folders, subprocess runs."""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Optional, Sequence

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[2]
SCRIPTS = REPO_ROOT / "skills" / "ship-issue" / "scripts"
FIXTURE_PROJECTS = HERE / "fixtures" / "projects"
TMP_ROOT = HERE.parent / ".tmp"


@dataclass(frozen=True)
class Run:
    """Outcome of one script run.

    Attributes
    ----------
    code : int
        Exit status.
    out : str
        Standard output.
    err : str
        Standard error.
    """

    code: int
    out: str
    err: str

    @property
    def err_lines(self) -> list:
        """Non-empty lines of standard error."""
        return [line for line in self.err.splitlines() if line.strip()]


def scratch(prefix: str) -> Path:
    """Create a fresh folder under the git-ignored scratch root.

    Parameters
    ----------
    prefix : str
        Leading part of the folder name.

    Returns
    -------
    Path
        The new, empty folder.
    """
    TMP_ROOT.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix=prefix, dir=str(TMP_ROOT)))


def remove(path: Path) -> None:
    """Delete a scratch folder, ignoring what is already gone."""
    shutil.rmtree(str(path), ignore_errors=True)


def clean_env(extra: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    """Return the environment for a script run.

    The variables the scripts read are dropped so a test never picks up the
    session or the transcript folder of whoever runs the suite.

    Parameters
    ----------
    extra : dict of str to str, optional
        Variables to set on top.

    Returns
    -------
    dict of str to str
        The environment to pass to the child process.
    """
    env = dict(os.environ)
    for name in ("CLAUDE_CODE_SESSION_ID", "CLAUDE_CONFIG_DIR"):
        env.pop(name, None)
    if extra:
        env.update(extra)
    return env


def run_script(
    name: str,
    args: Sequence[str],
    env: Optional[Dict[str, str]] = None,
    cwd: Optional[Path] = None,
) -> Run:
    """Run one of the skill's Python scripts in isolated mode.

    Parameters
    ----------
    name : str
        File name under the skill's ``scripts`` folder.
    args : sequence of str
        Command-line arguments.
    env : dict of str to str, optional
        Extra environment variables.
    cwd : Path, optional
        Working directory of the child process.

    Returns
    -------
    Run
        Exit status and captured output.
    """
    done = subprocess.run(
        [sys.executable, "-I", "-B", str(SCRIPTS / name), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        universal_newlines=True,
        env=clean_env(env),
        cwd=str(cwd) if cwd else None,
        check=False,
    )
    return Run(done.returncode, done.stdout, done.stderr)
