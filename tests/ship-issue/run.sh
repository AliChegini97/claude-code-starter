#!/bin/bash
# Runs every ship-issue test: the record.sh tests in record/ and the
# collect.py tests in usage/. Exit 0 only if all pass.
#
# A suite folder is run through its own run.sh when it has one, else through
# unittest discovery when it holds test_*.py files. A folder that does not
# exist, or holds no tests yet, is skipped and does not fail the run.

set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)

status=0
ran=""
skipped=""
failed=""

run_suite() {     # run_suite <folder name>
    local name=$1 dir=$here/$1 rc
    if [ ! -d "$dir" ]; then
        printf '### %s: no folder, skipped\n' "$name"
        skipped="$skipped $name"
        return 0
    fi
    if [ -f "$dir/run.sh" ]; then
        printf '### %s: run.sh\n' "$name"
        bash "$dir/run.sh"
        rc=$?
    elif ls "$dir"/test_*.py >/dev/null 2>&1; then
        printf '### %s: unittest discovery\n' "$name"
        (cd "$dir" && python3 -m unittest discover -s . -p 'test_*.py')
        rc=$?
    else
        printf '### %s: no runner and no tests, skipped\n' "$name"
        skipped="$skipped $name"
        return 0
    fi
    ran="$ran $name"
    if [ "$rc" -ne 0 ]; then
        printf '### %s: FAILED (exit %s)\n' "$name" "$rc"
        failed="$failed $name"
        status=1
    else
        printf '### %s: passed\n' "$name"
    fi
}

run_suite record
run_suite usage

printf 'ship-issue tests: ran:%s; skipped:%s; failed:%s\n' \
    "${ran:- none}" "${skipped:- none}" "${failed:- none}"
exit "$status"
