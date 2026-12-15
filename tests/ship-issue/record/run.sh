#!/bin/bash
# Runs every record.sh test file in this folder.
# Exit 0 only if every case in every file passes.
#
#   run.sh            all files
#   run.sh step base  only test_step.sh and test_base.sh
#   ONLY=diverged run.sh step   only the cases whose name contains "diverged"

set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
if [ -x /bin/bash ]; then sh=/bin/bash; else sh=$(command -v bash); fi

logdir=$here/../.tmp
mkdir -p "$logdir/record"
log=$logdir/record-run.$$.log
# Throwaway repos of runs that were killed, once they are a day old.
find "$logdir/record" -maxdepth 1 -name 'run-*' -type d -mtime +1 -exec rm -rf {} + 2>/dev/null

if [ $# -gt 0 ]; then
    files=""
    for name in "$@"; do files="$files $here/test_$name.sh"; done
else
    files=$(ls "$here"/test_*.sh)
fi

cases=0
failed=0
for f in $files; do
    printf '== %s\n' "$(basename "$f")"
    "$sh" "$f" 2>&1 | tee "$log"
    rc=${PIPESTATUS[0]}
    summary=$(grep '^cases=[0-9]* failed=[0-9]*$' "$log" | tail -1)
    if [ -n "$summary" ]; then
        c=${summary#cases=}
        c=${c%% *}
        x=${summary##*failed=}
        cases=$((cases + c))
        failed=$((failed + x))
        if [ "$rc" -ne 0 ] && [ "$x" -eq 0 ]; then
            failed=$((failed + 1))
            cases=$((cases + 1))
            printf '  FAIL  %s exited %s\n' "$(basename "$f")" "$rc"
        fi
    else
        cases=$((cases + 1))
        failed=$((failed + 1))
        printf '  FAIL  %s did not finish (exit %s)\n' "$(basename "$f")" "$rc"
    fi
done
rm -f "$log"

printf 'record.sh tests: cases=%d passed=%d failed=%d\n' "$cases" "$((cases - failed))" "$failed"
[ "$failed" -eq 0 ]
