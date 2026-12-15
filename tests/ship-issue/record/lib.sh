#!/bin/bash
# Shared helpers for the record.sh tests. Sourced by every test_*.sh here.
#
# Works with bash 3.2. Every case builds a fresh throwaway repo under
# tests/ship-issue/.tmp/record/run-<pid>/<case>/ with a local bare repo as
# "origin". The folder is per process, so two runs at the same time do not
# share a repo; it is removed when every case passed (KEEP_TMP=1 keeps it).
# Nothing here sets an author name or email: the throwaway repos live inside
# this repo's tree so the machine's own identity rules apply to them.

set -u
LC_ALL=C
export LC_ALL

RECORD_TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
SUITE_DIR=$(cd "$RECORD_TESTS_DIR/.." && pwd -P)
REPO_ROOT=$(cd "$SUITE_DIR/../.." && pwd -P)
# RECORD_SH=<path> runs the tests against another copy of the script.
RECORD_SRC=${RECORD_SH:-$REPO_ROOT/skills/ship-issue/scripts/record.sh}
TMP_ROOT=$SUITE_DIR/.tmp/record/run-$$

# Run the script with the system bash (3.2 on macOS) when there is one.
# TEST_BASH=<path> runs it with another bash.
if [ -n "${TEST_BASH:-}" ]; then
    :
elif [ -x /bin/bash ]; then
    TEST_BASH=/bin/bash
else
    TEST_BASH=$(command -v bash)
fi

# A clean environment for git and for the script.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX
unset SHIP_RECORDS_MAX_BYTES
GIT_TERMINAL_PROMPT=0
GIT_OPTIONAL_LOCKS=0
CLAUDE_CODE_SESSION_ID=sess-demo
export GIT_TERMINAL_PROMPT GIT_OPTIONAL_LOCKS CLAUDE_CODE_SESSION_ID

CASES_RUN=0
CASES_FAILED=0
CASE_FAILS=0
CASE_NAME=
CASE=
ORIGIN=
WORK=
BIN=
OUT=
ERR=
RC=0

# ---------------------------------------------------------------- reporting

fail() {
    CASE_FAILS=$((CASE_FAILS + 1))
    printf '    FAIL [%s] %s\n' "$CASE_NAME" "$*"
}

eq() {            # eq <what> <expected> <actual>
    if [ "$2" != "$3" ]; then
        fail "$1"
        printf '         expected: %s\n         actual:   %s\n' "$2" "$3"
    fi
}

ne() {            # ne <what> <not-expected> <actual>
    if [ "$2" = "$3" ]; then
        fail "$1 (both are: $2)"
    fi
}

has() {           # has <what> <haystack> <needle>
    case "$2" in
        *"$3"*) ;;
        *)
            fail "$1"
            printf '         wanted: %s\n         in:     %s\n' "$3" "$2"
            ;;
    esac
}

hasnt() {         # hasnt <what> <haystack> <needle>
    case "$2" in
        *"$3"*) fail "$1 (found what must not be there)" ;;
    esac
}

has_line() {      # has_line <what> <text> <exact line>
    if ! printf '%s\n' "$2" | grep -Fxq -- "$3"; then
        fail "$1"
        printf '         wanted line: %s\n         in:          %s\n' "$3" "$2"
    fi
}

ok() {            # ok <what> <command…>
    local what=$1
    shift
    if ! "$@" >/dev/null 2>&1; then fail "$what"; fi
}

nok() {           # nok <what> <command…>
    local what=$1
    shift
    if "$@" >/dev/null 2>&1; then fail "$what"; fi
}

rc_is() {         # rc_is <n>
    if [ "$RC" != "$1" ]; then
        fail "exit code: expected $1, got $RC"
        printf '         stdout: %s\n         stderr: %s\n' "$OUT" "$ERR"
    fi
}

refused() {       # the last run was a refusal: exit 2, one refusal line, no stdout
    local n
    rc_is 2
    n=$(printf '%s\n' "$ERR" | grep -c '^record\.sh: refused: ')
    eq "one refusal line on stderr" 1 "$n"
    eq "a refusal prints nothing on stdout" "" "$OUT"
    if [ $# -gt 0 ]; then has "refusal names the reason" "$ERR" "$1"; fi
}

# ---------------------------------------------------------------- running

rec() {           # rec <record.sh args…>: run from a cwd that is not the repo
    rec_in "$CASE" "$@"
}

rec_in() {        # rec_in <cwd> <record.sh args…>
    local dir=$1
    shift
    (cd "$dir" && "$TEST_BASH" "$BIN/record.sh" "$@") >"$CASE/stdout" 2>"$CASE/stderr"
    RC=$?
    OUT=$(cat "$CASE/stdout")
    ERR=$(cat "$CASE/stderr")
}

g() {             # g <git args…> in the work clone
    git -C "$WORK" "$@"
}

og() {            # og <git args…> in the bare origin
    git -C "$ORIGIN" "$@"
}

# ---------------------------------------------------------------- fixtures

write_stub_collector() {   # a stand-in for collect.py that records its calls
    cat >"$1/collect.py" <<'PY'
import os
import sys

here = os.path.dirname(os.path.abspath(__file__))
args = sys.argv[1:]
with open(os.path.join(here, "collect.calls"), "a") as fh:
    fh.write(" ".join(args) + "\n")
if os.path.exists(os.path.join(here, "collect.fail")):
    sys.stderr.write("stub collector: failing on purpose\n")
    sys.exit(3)
if "--dir" in args:
    target = args[args.index("--dir") + 1]
    with open(os.path.join(target, "usage.json"), "w") as fh:
        fh.write('{\n  "v": 1,\n  "entries": {}\n}\n')
PY
}

make_clone() {    # make_clone <dir>: a clone of $ORIGIN that can commit
    git clone -q "$ORIGIN" "$1" 2>/dev/null
    git -C "$1" config commit.gpgsign false
}

new_case() {      # new_case <name>: origin with main, clone on me/abc-1
    CASE_NAME=$1
    CASE=$TMP_ROOT/$1
    case "$CASE" in
        "$SUITE_DIR"/.tmp/record/run-*/?*) ;;
        *) echo "lib.sh: refusing to use case dir $CASE" >&2; exit 99 ;;
    esac
    rm -rf "$CASE"
    mkdir -p "$CASE/bin"
    ORIGIN=$CASE/origin.git
    WORK=$CASE/${WORK_DIRNAME:-work}
    BIN=$CASE/bin
    OUT=
    ERR=
    RC=0
    if [ -f "$RECORD_SRC" ]; then cp "$RECORD_SRC" "$BIN/record.sh"; fi
    write_stub_collector "$BIN"

    git init -q --bare "$ORIGIN"
    git -C "$ORIGIN" symbolic-ref HEAD refs/heads/main
    make_clone "$WORK"
    g checkout -q -b main
    echo "demo" >"$WORK/README.md"
    echo "one" >"$WORK/app.txt"
    g add README.md app.txt
    g commit -q -m "first commit"
    g push -q origin refs/heads/main:refs/heads/main
    g remote set-head origin main >/dev/null
    g checkout -q -b me/abc-1
}

commit_file() {   # commit_file <path> <content> <message> in the work clone
    mkdir -p "$(dirname "$WORK/$1")"
    printf '%s\n' "$2" >"$WORK/$1"
    g add -- "$1"
    g commit -q -m "$3"
}

init_demo() {     # the usual first command of a run
    rec init "$WORK" ABC-1 --base main
}

exclude_file() {  # path of the clone's info/exclude
    local d
    d=$(g rev-parse --git-common-dir)
    case "$d" in /*) ;; *) d=$WORK/$d ;; esac
    printf '%s/info/exclude' "$d"
}

snapshot() {      # a digest of everything a refusal must leave alone
    {
        g rev-parse HEAD
        g symbolic-ref -q HEAD || echo detached
        g for-each-ref --format='%(refname) %(objectname)' refs/heads refs/tags
        g ls-files -s
        g status --porcelain --untracked-files=all --ignored
        og for-each-ref --format='%(refname) %(objectname)'
        (cd "$WORK" && find . -path ./.git -prune -o -type f -print0 | sort -z | xargs -0 cksum)
        cat "$(exclude_file)" 2>/dev/null
    } 2>&1 | cksum
}

all_refs() {      # every ref of the clone and of origin
    {
        g for-each-ref --format='%(refname) %(objectname)'
        og for-each-ref --format='%(refname) %(objectname)'
    } 2>&1
}

origin_tip() {    # origin_tip <branch>: sha on origin, or empty
    og rev-parse -q --verify "refs/heads/$1" 2>/dev/null || true
}

expected_skill() { # what the ledger's "skill" field must hold in these tests
    git -C "$REPO_ROOT" describe --always --dirty 2>/dev/null || printf 'unknown\n'
}

ledger() {        # the demo issue's ledger in the work clone
    cat "$WORK/${1:-.ship}/ABC-1/ledger.jsonl"
}

# ---------------------------------------------------------------- runner

run_cases() {     # run every function named t_* in the sourcing file
    local name before
    for name in $(declare -F | awk '{print $3}' | grep '^t_'); do
        if [ -n "${ONLY:-}" ]; then
            case "$name" in *"$ONLY"*) ;; *) continue ;; esac
        fi
        CASES_RUN=$((CASES_RUN + 1))
        CASE_FAILS=0
        CASE_NAME=$name
        "$name"
        if [ "$CASE_FAILS" -eq 0 ]; then
            printf '  ok    %s\n' "$name"
        else
            CASES_FAILED=$((CASES_FAILED + 1))
            printf '  FAIL  %s (%d checks)\n' "$name" "$CASE_FAILS"
        fi
    done
    if [ "$CASES_FAILED" -eq 0 ] && [ -z "${KEEP_TMP:-}" ]; then
        case "$TMP_ROOT" in
            "$SUITE_DIR"/.tmp/record/run-*) rm -rf "$TMP_ROOT" ;;
        esac
    else
        printf 'throwaway repos kept in %s\n' "$TMP_ROOT"
    fi
    printf 'cases=%d failed=%d\n' "$CASES_RUN" "$CASES_FAILED"
    [ "$CASES_FAILED" -eq 0 ]
}
