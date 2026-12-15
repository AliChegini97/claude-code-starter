#!/bin/bash
# record.sh: a command that stopped part way is run again, as its own message
# says, and leaves one clean result: no line twice, nothing left staged, no
# pushed commit rewritten, no other branch pushed.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

rep() {           # rep <char> <n>
    local s="" i=0
    while [ "$i" -lt "$2" ]; do
        s="$s$1"
        i=$((i + 1))
    done
    printf '%s' "$s"
}

# Put together at run time, so this file holds no literal that looks like a key.
K_ANT="sk-""ant-api03-$(rep x 40)"

origin_closes() { # origin takes no push while the file "closed" is in it
    cat >"$ORIGIN/hooks/pre-receive" <<'HOOK'
#!/bin/sh
if [ -e closed ]; then
    echo "closed for now" >&2
    exit 1
fi
exit 0
HOOK
    chmod +x "$ORIGIN/hooks/pre-receive"
    : >"$ORIGIN/closed"
}

origin_opens() {
    rm -f "$ORIGIN/closed"
}

work_hook() {     # work_hook <hook name> <sh body>: a hook in the work clone
    mkdir -p "$WORK/.git/hooks"
    printf '#!/bin/sh\n%s\n' "$2" >"$WORK/.git/hooks/$1"
    chmod +x "$WORK/.git/hooks/$1"
}

no_work_hook() {  # no_work_hook <hook name>
    rm -f "$WORK/.git/hooks/$1"
}

write_counts() {
    cat >"$CASE/counts.json" <<'JSON'
{"findings":[{"role":"review","fixed_with_test":2,"fixed":1,"rebutted":0,"contested":0}],
 "mutants":{"caught":3,"survived":1}}
JSON
}

count_type() {    # count_type <type>: ledger lines of that type
    ledger | grep -c "\"type\":\"$1\""
}

lines_once() {    # the ledger holds init and one of each line of the retried step
    eq "one init line" 1 "$(count_type init)"
    eq "one step line" 1 "$(count_type step)"
    eq "one findings line" 1 "$(count_type findings)"
    eq "one mutants line" 1 "$(count_type mutants)"
    eq "one ship line" 1 "$(count_type ship)"
    eq "five lines in all" 5 "$(ledger | wc -l | tr -d ' ')"
}

t_retry_step_after_a_refused_push() {
    local init_sha
    new_case retry_push
    init_demo
    init_sha=$(g rev-parse HEAD)
    write_counts
    origin_closes
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 1
    has "the message says to run it again" "$ERR" "run the command again"
    eq "nothing pushed" "$init_sha" "$(origin_tip me/abc-1)"

    origin_opens
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 0
    lines_once
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "origin has the same ledger" "$(ledger)" "$(og show refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl)"
    eq "one record commit on top of init" "$init_sha" "$(g rev-parse HEAD^)"
}

t_retry_step_after_a_push_check_hit() {
    new_case retry_hit
    init_demo
    write_counts
    printf 'value %s end\n' "$K_ANT" >"$WORK/.ship/ABC-1/results/review.md"
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 4
    printf 'value: see conf/settings.txt:3\n' >"$WORK/.ship/ABC-1/results/review.md"
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 0
    lines_once
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "the key is in no pushed commit" 0 "$(og log -p --all | grep -cF -- "$K_ANT")"
}

t_retry_step_after_a_failed_commit() {
    local before_ledger tip
    new_case retry_commit
    init_demo
    tip=$(origin_tip me/abc-1)
    before_ledger=$(ledger)
    write_counts
    echo "finding" >"$WORK/.ship/ABC-1/results/review.md"
    work_hook pre-commit 'exit 1'
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 1
    eq "the ledger is as it was before the step" "$before_ledger" "$(ledger)"
    eq "nothing is left staged" "" "$(g diff --cached --name-only)"
    eq "no commit was made" "$tip" "$(g rev-parse HEAD)"

    # The code head moves before the step is given again: its lines are
    # still written once. An ordinary code commit, staged by path, carries no record file.
    no_work_hook pre-commit
    echo "two" >"$WORK/app.txt"
    g add app.txt
    g commit -q -m "fix: two"
    eq "the code commit holds only code" "app.txt" "$(g diff-tree --no-commit-id --name-only -r HEAD)"

    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 0
    lines_once
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    ok "the result file is pushed" og cat-file -e refs/heads/me/abc-1:.ship/ABC-1/results/review.md
}

t_retry_step_given_three_times() {
    local init_sha
    new_case retry_twice
    init_demo
    init_sha=$(g rev-parse HEAD)
    write_counts
    echo "finding" >"$WORK/.ship/ABC-1/results/review.md"
    origin_closes
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 1
    eq "the record commit stays local" "$init_sha" "$(g rev-parse HEAD^)"
    origin_opens
    # The commit exists already: a hook that would fail a new one is not run.
    work_hook pre-commit 'exit 1'
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 0
    has "it says the step is already recorded" "$ERR" "already in the ledger"
    no_work_hook pre-commit
    lines_once
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 0
    lines_once
    eq "one record commit on top of init" "$init_sha" "$(g rev-parse HEAD^)"
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    ok "the result file is pushed" og cat-file -e refs/heads/me/abc-1:.ship/ABC-1/results/review.md
}

t_retry_finish_after_a_stopped_step_keeps_its_lines_once() {
    local backup
    new_case retry_step_finish
    init_demo
    write_counts
    origin_closes
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json"
    rc_is 1
    origin_opens
    rec finish "$WORK" ABC-1
    rc_is 0
    backup=$(origin_tip records/me/abc-1)
    eq "the backup's ledger has the step once" 1 \
        "$(og show "$backup:.ship/ABC-1/ledger.jsonl" | grep -c '"type":"step"')"
    eq "and its findings once" 1 \
        "$(og show "$backup:.ship/ABC-1/ledger.jsonl" | grep -c '"type":"findings"')"
}

t_retry_another_step_keeps_the_lines_of_the_stopped_one() {
    new_case retry_other_step
    init_demo
    write_counts
    origin_closes
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json"
    rc_is 1
    origin_opens
    rec step "$WORK" ABC-1 fixes --size M
    rc_is 0
    eq "both steps are in the ledger" 2 "$(count_type step)"
    eq "the review step is kept" 1 "$(ledger | grep -c '"step":"review"')"
    eq "its findings line is kept once" 1 "$(count_type findings)"
    eq "its mutants line is kept once" 1 "$(count_type mutants)"
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "origin has the same ledger" "$(ledger)" "$(og show refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl)"
}

t_retry_keeps_an_escape_written_in_between() {
    new_case retry_escape
    init_demo
    write_counts
    origin_closes
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json"
    rc_is 1
    rec escape "$WORK" ABC-1 --lens review --found-by ci --origin ABC-0
    rc_is 0
    origin_opens
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json"
    rc_is 0
    eq "the escape line is kept" 1 "$(count_type escape)"
    eq "one step line" 1 "$(count_type step)"
    eq "one findings line" 1 "$(count_type findings)"
    eq "one mutants line" 1 "$(count_type mutants)"
    eq "origin has the same ledger" "$(ledger)" "$(og show refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl)"
}

t_retry_init_after_a_refused_push() {
    local base
    new_case retry_init_push
    base=$(g rev-parse HEAD)
    origin_closes
    init_demo
    rc_is 1
    has "the message says to run it again" "$ERR" "run the command again"
    eq "the branch is not on origin" "" "$(origin_tip me/abc-1)"

    origin_opens
    init_demo
    rc_is 0
    eq "the second run pushes the init commit" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "it is the init commit" "records(ABC-1): init" "$(g log -1 --format=%s)"
    eq "one init commit" "$base" "$(g rev-parse HEAD^)"
    eq "one init line" 1 "$(ledger | wc -l | tr -d ' ')"
    has_line "the folder is printed" "$OUT" "folder=.ship"
}

t_retry_init_after_a_failed_commit() {
    local base
    new_case retry_init_commit
    base=$(g rev-parse HEAD)
    work_hook commit-msg 'exit 1'
    init_demo
    rc_is 1
    eq "nothing is left staged" "" "$(g diff --cached --name-only)"
    eq "no commit was made" "$base" "$(g rev-parse HEAD)"

    init_demo
    rc_is 1
    eq "a second run that cannot commit either does not report success" "" "$OUT"
    eq "nothing is left staged after it" "" "$(g diff --cached --name-only)"

    no_work_hook commit-msg
    init_demo
    rc_is 0
    eq "the init commit is made" "records(ABC-1): init" "$(g log -1 --format=%s)"
    eq "one init commit" "$base" "$(g rev-parse HEAD^)"
    eq "and pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "one init line" 1 "$(ledger | wc -l | tr -d ' ')"
    has_line "the folder is the first candidate" "$OUT" "folder=.ship"
    nok "no second folder appears" test -e "$WORK/ship-records"
}

finish_ready() {  # a short run with something for the finish commit to hold
    init_demo
    rec step "$WORK" ABC-1 brief --size S
    printf '## a decision\n- Who: session\n' >>"$WORK/.ship/ABC-1/decisions.md"
}

fail_removal_once() { # the first commit whose subject ends in ": remove" fails
    work_hook commit-msg 'd=$(dirname "$0")
if grep -q ": remove\$" "$1" && [ ! -e "$d/removal-failed-once" ]; then
    : >"$d/removal-failed-once"
    exit 1
fi
exit 0'
}

t_retry_finish_after_a_failed_removal_commit() {
    local backup
    new_case retry_finish_commit
    finish_ready
    fail_removal_once
    rec finish "$WORK" ABC-1
    rc_is 1
    backup=$(origin_tip records/me/abc-1)
    ne "the backup went through first" "" "$backup"
    eq "the backup is the finish commit" "records(ABC-1): finish" "$(og log -1 --format=%s "$backup")"
    ok "the records are back in the work tree" test -f "$WORK/.ship/ABC-1/ledger.jsonl"
    eq "nothing is left staged" "" "$(g diff --cached --name-only)"
    eq "no tracked file is changed" "" "$(g status --porcelain --untracked-files=no)"

    rec finish "$WORK" ABC-1
    rc_is 0
    eq "the pushed backup was not rewritten" "$backup" "$(origin_tip records/me/abc-1)"
    eq "the removal sits on the backup" "$backup" "$(g rev-parse HEAD^)"
    eq "the branch is pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    hasnt "the branch holds no record file" "$(og ls-tree -r --name-only refs/heads/me/abc-1)" ".ship/"
}

t_retry_finish_never_rewrites_the_pushed_backup() {
    local backup
    new_case retry_finish_backup
    finish_ready
    fail_removal_once
    rec finish "$WORK" ABC-1
    rc_is 1
    backup=$(origin_tip records/me/abc-1)
    # Put the folder back by hand, whatever the failed run left.
    g reset -q
    g checkout -q HEAD -- .ship
    rec finish "$WORK" ABC-1
    rc_is 0
    eq "the pushed backup was not rewritten" "$backup" "$(origin_tip records/me/abc-1)"
    eq "the removal sits on the backup" "$backup" "$(g rev-parse HEAD^)"
}

t_retry_step_after_a_code_commit_was_rewritten() {
    local init_sha
    new_case retry_rewrite
    init_demo
    init_sha=$(g rev-parse HEAD)
    write_counts
    commit_file conf/settings.txt "token=$K_ANT" "feat: settings"
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 4
    eq "no record commit is left on top of the code commit" "feat: settings" "$(g log -1 --format=%s)"
    eq "the ledger has no line of the stopped run" 1 "$(ledger | wc -l | tr -d ' ')"
    # The remedy the message gives: rewrite the unpushed code commit.
    printf 'token=from-the-environment\n' >"$WORK/conf/settings.txt"
    g add conf/settings.txt
    g commit -q --amend -m "feat: settings"
    rec step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json" --pr 12
    rc_is 0
    lines_once
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "the key is in no pushed commit" 0 "$(og log -p --all | grep -cF -- "$K_ANT")"
    eq "code commit, then one record commit" "$init_sha" "$(g rev-parse HEAD~2)"
}

t_retry_a_commit_origin_already_holds_is_not_checked_again() {
    new_case retry_onorigin
    init_demo
    # A commit that is on origin under another branch, merged in here.
    g checkout -q -b other main
    commit_file conf/old.txt "token=$K_ANT" "feat: an old file"
    g push -q origin refs/heads/other:refs/heads/other
    g checkout -q me/abc-1
    g merge -q --no-edit other
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_retry_finish_pushes_the_removal_only_on_its_own_branch() {
    local tip removal before
    new_case retry_finish_branch
    finish_ready
    tip=$(origin_tip me/abc-1)
    # origin takes the backup and refuses the work branch while "closed" exists.
    cat >"$ORIGIN/hooks/pre-receive" <<'HOOK'
#!/bin/sh
while read -r old new ref; do
    if [ "$ref" = "refs/heads/me/abc-1" ] && [ -e closed ]; then
        echo "closed for now" >&2
        exit 1
    fi
done
exit 0
HOOK
    chmod +x "$ORIGIN/hooks/pre-receive"
    : >"$ORIGIN/closed"
    rec finish "$WORK" ABC-1
    rc_is 1
    removal=$(g rev-parse HEAD)
    eq "the removal commit is local" "records(ABC-1): remove" "$(g log -1 --format=%s)"
    rm "$ORIGIN/closed"

    g checkout -q -b me/abc-2
    before=$(snapshot)
    rec finish "$WORK" ABC-1
    rc_is 0
    has_line "on another branch there is nothing to do" "$OUT" "nothing to do"
    eq "nothing written" "$before" "$(snapshot)"
    eq "no new branch on origin" "" "$(origin_tip me/abc-2)"
    eq "the issue's branch did not move" "$tip" "$(origin_tip me/abc-1)"

    g checkout -q me/abc-1
    rec finish "$WORK" ABC-1
    rc_is 0
    eq "on its own branch the removal is pushed" "$removal" "$(origin_tip me/abc-1)"
    has_line "and reported" "$OUT" "pushed=$removal"
}

run_cases
