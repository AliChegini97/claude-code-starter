#!/bin/bash
# record.sh finish, the restore on a later init, and escape.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

run_to_finish() { # a short run, ready for finish
    init_demo
    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    rec step "$WORK" ABC-1 brief --size S
    commit_file app.txt "two" "feat: change the app"
    echo "finding" >"$WORK/.ship/ABC-1/results/review.md"
    echo "output" >"$WORK/.ship/ABC-1/out/full.txt"
    rec step "$WORK" ABC-1 ship answered --size S --pr 7
}

t_finish_backup_before_removal() {
    local before_ledger backup tree
    new_case finish_backup
    run_to_finish
    rc_is 0
    before_ledger=$(ledger)

    rec finish "$WORK" ABC-1
    rc_is 0
    backup=$(origin_tip records/me/abc-1)
    ne "backup ref exists on origin" "" "$backup"
    eq "backup holds the ledger" "$before_ledger" "$(og show "$backup:.ship/ABC-1/ledger.jsonl")"
    ok "backup holds the brief" og cat-file -e "$backup:.ship/ABC-1/brief.md"
    eq "backup holds the code too" "two" "$(og show "$backup:app.txt")"
    eq "backup is the commit just before the removal" "$backup" "$(og rev-parse refs/heads/me/abc-1^)"
    eq "removal subject" "records(ABC-1): remove" "$(og log -1 --format=%s refs/heads/me/abc-1)"
    tree=$(og ls-tree -r --name-only refs/heads/me/abc-1)
    hasnt "the branch holds no record file" "$tree" ".ship/"
    has_line "the branch keeps the code" "$tree" "app.txt"
    eq "branch pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "no local backup branch" "" "$(g for-each-ref refs/heads/records)"
    nok "the folder is gone from the work tree" test -e "$WORK/.ship"
    eq "removal touches only the folder" "" \
        "$(g diff-tree --no-commit-id --name-only -r HEAD | grep -v '^\.ship/')"
    has_line "finish reports the pushed head" "$OUT" "pushed=$(g rev-parse HEAD)"
    has_line "finish reports the backup" "$OUT" "backup=$backup"
}

t_finish_second_run_does_nothing() {
    local refs head
    new_case finish_twice
    run_to_finish
    rec finish "$WORK" ABC-1
    rc_is 0
    refs=$(all_refs)
    head=$(g rev-parse HEAD)
    rec finish "$WORK" ABC-1
    rc_is 0
    eq "second run says so" "nothing to do" "$OUT"
    eq "no ref moved" "$refs" "$(all_refs)"
    eq "no commit made" "$head" "$(g rev-parse HEAD)"
}

t_finish_before_any_init_does_nothing() {
    local refs
    new_case finish_never
    refs=$(all_refs)
    rec finish "$WORK" ABC-1
    rc_is 0
    eq "says so" "nothing to do" "$OUT"
    eq "no ref moved" "$refs" "$(all_refs)"
}

t_finish_removes_records_the_base_also_holds() {
    local tree backup
    new_case finish_base_records
    g checkout -q main
    commit_file .ship/.gitignore "$(printf '!*\nout/')" "records left by an early merge"
    commit_file .ship/OLD-7/ledger.jsonl '{"v":1,"type":"init","ts":"2000-01-01T00:00:00Z","issue":"OLD-7","branch":"me/old-7","base":"main","folder":".ship","session":"unknown","skill":"unknown"}' "more of them"
    g push -q origin refs/heads/main:refs/heads/main
    g checkout -q me/abc-1
    g merge -q --ff-only main
    run_to_finish
    rc_is 0

    rec finish "$WORK" ABC-1
    rc_is 0
    tree=$(og ls-tree -r --name-only refs/heads/me/abc-1)
    hasnt "the other issue's records are removed too" "$tree" ".ship/"
    backup=$(origin_tip records/me/abc-1)
    ok "backup still holds them" og cat-file -e "$backup:.ship/OLD-7/ledger.jsonl"
    eq "one removal commit" "$backup" "$(og rev-parse refs/heads/me/abc-1^)"
    has "finish names what it removed" "$OUT" "OLD-7"
}

t_finish_keeps_ignore_file_while_an_issue_is_left() {
    local tree
    new_case finish_other_issue
    run_to_finish
    rec init "$WORK" XYZ-2 --base main
    rc_is 0

    rec finish "$WORK" ABC-1
    rc_is 0
    tree=$(og ls-tree -r --name-only refs/heads/me/abc-1)
    hasnt "our issue folder is gone" "$tree" ".ship/ABC-1/"
    has_line "the other issue stays" "$tree" ".ship/XYZ-2/ledger.jsonl"
    has_line "so the ignore file stays" "$tree" ".ship/.gitignore"

    rec finish "$WORK" XYZ-2
    rc_is 0
    tree=$(og ls-tree -r --name-only refs/heads/me/abc-1)
    hasnt "with no issue left the ignore file goes" "$tree" ".ship/"
}

t_finish_stops_when_the_backup_is_rejected() {
    local tip
    new_case finish_rejected
    run_to_finish
    tip=$(origin_tip me/abc-1)
    # Someone else's unrelated history already sits on the backup ref.
    make_clone "$CASE/other"
    git -C "$CASE/other" checkout -q --orphan elsewhere
    echo "unrelated" >"$CASE/other/unrelated.txt"
    git -C "$CASE/other" add unrelated.txt
    git -C "$CASE/other" commit -q -m "unrelated history"
    git -C "$CASE/other" push -q origin refs/heads/elsewhere:refs/heads/records/me/abc-1

    rec finish "$WORK" ABC-1
    if [ "$RC" -eq 0 ]; then fail "a rejected backup push must stop finish"; fi
    ok "the records are still at HEAD" g cat-file -e HEAD:.ship/ABC-1/ledger.jsonl
    ok "the records are still on origin's branch" og cat-file -e refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl
    eq "the backup ref was not overwritten" "unrelated history" "$(og log -1 --format=%s refs/heads/records/me/abc-1)"
}

t_finish_leaves_staged_code_alone() {
    new_case finish_staged
    run_to_finish
    echo "three" >"$WORK/app.txt"
    g add app.txt
    rec finish "$WORK" ABC-1
    rc_is 0
    eq "code is still staged" "app.txt" "$(g diff --cached --name-only)"
    eq "code is not on origin" "two" "$(og show refs/heads/me/abc-1:app.txt)"
}

t_init_restores_from_the_backup_after_finish() {
    local before_ledger last backup
    new_case finish_restore
    run_to_finish
    before_ledger=$(ledger)
    last=$(ledger | tail -1)
    rec finish "$WORK" ABC-1
    rc_is 0
    backup=$(origin_tip records/me/abc-1)
    commit_file app.txt "three" "fix: rework after review"

    init_demo
    rc_is 0
    eq "the ledger is back, unchanged" "$before_ledger" "$(ledger)"
    eq "the brief is back" "the plan" "$(cat "$WORK/.ship/ABC-1/brief.md")"
    eq "the nested ignore file is back" "$(printf '!*\nout/')" "$(cat "$WORK/.ship/.gitignore")"
    ok "results/ exists" test -d "$WORK/.ship/ABC-1/results"
    ok "stops/ exists" test -d "$WORK/.ship/ABC-1/stops"
    ok "out/ exists" test -d "$WORK/.ship/ABC-1/out"
    eq "restore subject" "records(ABC-1): restore" "$(g log -1 --format=%s)"
    eq "restore commit holds only the folder" "" \
        "$(g diff-tree --no-commit-id --name-only -r HEAD | grep -v '^\.ship/')"
    has_line "init prints the last ledger line" "$OUT" "last=$last"
    has_line "init prints the folder" "$OUT" "folder=.ship"
    eq "restore is pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "the backup ref is untouched" "$backup" "$(origin_tip records/me/abc-1)"

    rec step "$WORK" ABC-1 rework --size S
    rc_is 0
    rec finish "$WORK" ABC-1
    rc_is 0
    ok "the backup moved forward" og merge-base --is-ancestor "$backup" refs/heads/records/me/abc-1
    eq "the new backup holds the rework step" 1 \
        "$(og show refs/heads/records/me/abc-1:.ship/ABC-1/ledger.jsonl | grep -c '"step":"rework"')"
    hasnt "the branch is clean again" "$(og ls-tree -r --name-only refs/heads/me/abc-1)" ".ship/"
}

t_escape_appends_one_line() {
    local head tip n
    new_case escape_line
    init_demo
    head=$(g rev-parse HEAD)
    tip=$(origin_tip me/abc-1)
    n=$(ledger | wc -l | tr -d ' ')
    rec escape "$WORK" abc-1 --lens review-correctness --found-by user --origin XYZ-2
    rc_is 0
    eq "one line more" $((n + 1)) "$(ledger | wc -l | tr -d ' ')"
    has "the line" "$(ledger | tail -1)" '"type":"escape"'
    has "lens" "$(ledger | tail -1)" '"lens":"review-correctness","found_by":"user","origin":"XYZ-2"'
    eq "escape makes no commit" "$head" "$(g rev-parse HEAD)"
    eq "escape pushes nothing" "$tip" "$(origin_tip me/abc-1)"

    rec step "$WORK" ABC-1 rework --size S
    rc_is 0
    eq "the next step pushes the escape line" 1 \
        "$(og show refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl | grep -c '"type":"escape"')"
}

t_finish_retries_a_removal_origin_did_not_take() {
    local tip removal
    new_case finish_retry
    run_to_finish
    tip=$(origin_tip me/abc-1)
    # origin refuses updates to the work branch while the file "closed" exists.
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
    if [ "$RC" -eq 0 ]; then fail "finish must fail when origin does not take the branch"; fi
    ne "the backup went through first" "" "$(origin_tip records/me/abc-1)"
    eq "the branch did not move on origin" "$tip" "$(origin_tip me/abc-1)"
    eq "the removal commit is local" "records(ABC-1): remove" "$(g log -1 --format=%s)"
    removal=$(g rev-parse HEAD)

    rm "$ORIGIN/closed"
    rec finish "$WORK" ABC-1
    rc_is 0
    eq "the second run pushes the same removal commit" "$removal" "$(origin_tip me/abc-1)"
    has_line "and says so" "$OUT" "pushed=$removal"

    rec finish "$WORK" ABC-1
    rc_is 0
    eq "a third run has nothing to do" "nothing to do" "$OUT"
}

t_init_refuses_a_branch_cut_again_over_an_old_backup() {
    local before backup
    new_case finish_recut
    run_to_finish
    rec finish "$WORK" ABC-1
    rc_is 0
    backup=$(origin_tip records/me/abc-1)
    # Squash merge, delete the branch, cut it again under the same name.
    g checkout -q main
    g merge -q --squash me/abc-1 >/dev/null
    g commit -q -m "feat: change the app"
    g push -q origin refs/heads/main:refs/heads/main
    g push -q origin :refs/heads/me/abc-1
    g branch -q -D me/abc-1
    g checkout -q -b me/abc-1 main

    before=$(snapshot)
    init_demo
    refused "records/me/abc-1"
    eq "nothing written" "$before" "$(snapshot)"
    eq "the old backup is untouched" "$backup" "$(origin_tip records/me/abc-1)"

    # Under a name of its own the new work runs to the end.
    g checkout -q -b me/abc-1-again
    init_demo
    rc_is 0
    has_line "it is a new run" "$OUT" "last="
    commit_file app.txt "three" "fix: rework after the merge"
    rec step "$WORK" ABC-1 rework --size S
    rc_is 0
    rec finish "$WORK" ABC-1
    rc_is 0
    ne "it has its own backup" "" "$(origin_tip records/me/abc-1-again)"
    eq "the old backup is still untouched" "$backup" "$(origin_tip records/me/abc-1)"
}

t_finish_refuses_a_mixed_commit() {
    local sha tip before
    new_case finish_mixed
    init_demo
    echo "two" >"$WORK/app.txt"
    echo "a decision" >>"$WORK/.ship/ABC-1/decisions.md"
    g add app.txt
    g add -f .ship/ABC-1/decisions.md
    g commit -q -m "feat: two"
    sha=$(g rev-parse HEAD)
    tip=$(origin_tip me/abc-1)
    rec step "$WORK" ABC-1 implementation --size M
    refused "$sha"

    before=$(snapshot)
    rec finish "$WORK" ABC-1
    refused "$sha"
    eq "nothing written" "$before" "$(snapshot)"
    eq "the branch did not move on origin" "$tip" "$(origin_tip me/abc-1)"
    eq "no backup was pushed" "" "$(origin_tip records/me/abc-1)"
}

t_finish_on_a_stacked_branch_keeps_the_records_of_its_base() {
    local tree
    new_case finish_stacked
    init_demo
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    g checkout -q -b me/abc-2
    rec init "$WORK" ABC-2 --base me/abc-1
    rc_is 0
    has_line "the base's records are reported" "$OUT" "base_has_records=ABC-1"

    rec finish "$WORK" ABC-2
    rc_is 0
    has_line "only its own records are removed" "$OUT" "removed=ABC-2"
    tree=$(og ls-tree -r --name-only refs/heads/me/abc-2)
    hasnt "its own folder is gone" "$tree" ".ship/ABC-2/"
    has_line "the open run of the base keeps its ledger" "$tree" ".ship/ABC-1/ledger.jsonl"
    has_line "so the ignore file stays" "$tree" ".ship/.gitignore"
    ok "and it is still in the work tree" test -f "$WORK/.ship/ABC-1/ledger.jsonl"
    ok "the base branch on origin still has it" og cat-file -e refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl
}

run_cases
