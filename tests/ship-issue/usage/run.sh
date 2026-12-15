#!/usr/bin/env bash
# Runs the tests for collect.py. Exit 0 only when every test passes.
# Standard library only, no network. Throwaway git repos go under ../.tmp/.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
python_bin="${PYTHON:-python3}"

if ! command -v "$python_bin" >/dev/null 2>&1; then
  echo "run.sh: $python_bin not found" >&2
  exit 1
fi

# -I: isolated from the caller's Python environment. -B: leave no __pycache__ in the repo.
exec "$python_bin" -I -B -m unittest discover -s "$here" -t "$here" -p 'test_*.py' "$@"
