#!/bin/bash
# record.sh: every refusal exits 2, prints one "refused" line and writes nothing.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

refuse_one() {    # refuse_one <reason> <record.sh args…>: refused, nothing written
    local reason=$1 before
    shift
    before=$(snapshot)
    rec "$@"
    refused "$reason"
    eq "nothing written by: $*" "$before" "$(snapshot)"
}

refuse_all() {    # refuse_all <reason>: all five commands refuse in this state
    refuse_one "$1" init "$WORK" ABC-1 --base "${2:-main}"
    refuse_one "$1" step "$WORK" ABC-1 brief --size S
    refuse_one "$1" base "$WORK" ABC-1
    refuse_one "$1" finish "$WORK" ABC-1
    refuse_one "$1" escape "$WORK" ABC-1 --lens review --found-by ci --origin ABC-0
}

conflict_setup() { # main and the branch both change app.txt; origin/main is fetched
    init_demo
    make_clone "$CASE/other"
    echo "main side" >"$CASE/other/app.txt"
    git -C "$CASE/other" commit -q -am "main changes app.txt"
    git -C "$CASE/other" push -q origin refs/heads/main:refs/heads/main
    commit_file app.txt "branch side" "branch changes app.txt"
    g fetch -q origin
}

t_refuse_detached_head() {
    new_case refuse_detached
    init_demo
    g checkout -q --detach
    refuse_all "detached"
}

t_refuse_default_branch() {
    new_case refuse_default
    init_demo
    g checkout -q main
    g merge -q --ff-only me/abc-1
    refuse_all "default branch"
}

t_refuse_base_branch() {
    new_case refuse_base
    g branch develop main
    g push -q origin refs/heads/develop:refs/heads/develop
    rec init "$WORK" ABC-1 --base develop
    rc_is 0
    g checkout -q develop
    g merge -q --ff-only me/abc-1
    refuse_all "base branch" develop
}

t_refuse_merge_in_progress() {
    new_case refuse_merge
    conflict_setup
    g merge origin/main >/dev/null 2>&1
    ok "a merge is in progress" g rev-parse -q --verify MERGE_HEAD
    refuse_all "merge"
}

t_refuse_rebase_in_progress() {
    new_case refuse_rebase
    conflict_setup
    g rebase origin/main >/dev/null 2>&1
    ok "a rebase is in progress" test -d "$WORK/.git/rebase-merge" -o -d "$WORK/.git/rebase-apply"
    refuse_all "rebase"
}

t_refuse_cherry_pick_in_progress() {
    new_case refuse_pick
    conflict_setup
    g cherry-pick origin/main >/dev/null 2>&1
    ok "a cherry-pick is in progress" g rev-parse -q --verify CHERRY_PICK_HEAD
    refuse_all "cherry-pick"
}

t_refuse_wrong_branch() {
    new_case refuse_branch
    init_demo
    g checkout -q -b me/other
    refuse_all "me/abc-1"
}

t_refuse_bad_id() {
    local id
    new_case refuse_id
    init_demo
    for id in "../x" "a b" "-x" "" "a/b" ".hidden" 'a"b' "a;b" "out" "OUT"; do
        refuse_one "issue id" init "$WORK" "$id" --base main
        refuse_one "issue id" step "$WORK" "$id" brief --size S
        refuse_one "issue id" base "$WORK" "$id"
        refuse_one "issue id" finish "$WORK" "$id"
        refuse_one "issue id" escape "$WORK" "$id" --lens review --found-by ci --origin ABC-0
    done
    refuse_one "issue id" escape "$WORK" ABC-1 --lens review --found-by ci --origin "../x"
}

t_refuse_unknown_step() {
    new_case refuse_step
    init_demo
    refuse_one "step" step "$WORK" ABC-1 deploy --size S
    refuse_one "step" step "$WORK" ABC-1 init --size S
    refuse_one "step" step "$WORK" ABC-1 --size S
}

t_refuse_unknown_state() {
    new_case refuse_state
    init_demo
    refuse_one "state" step "$WORK" ABC-1 plan maybe --size M
    refuse_one "state" step "$WORK" ABC-1 plan done --size M
    refuse_one "state" step "$WORK" ABC-1 plan --size M
    refuse_one "state" step "$WORK" ABC-1 ship --size M
    refuse_one "state" step "$WORK" ABC-1 start --size M
    refuse_one "state" step "$WORK" ABC-1 brief shown --size M
    refuse_one "state" step "$WORK" ABC-1 review passed --size M
}

t_refuse_bad_size_flags_pr() {
    new_case refuse_size
    init_demo
    refuse_one "size" step "$WORK" ABC-1 brief
    refuse_one "size" step "$WORK" ABC-1 brief --size XL
    refuse_one "size" step "$WORK" ABC-1 brief --size
    refuse_one "flag" step "$WORK" ABC-1 brief --size S --flags "a b"
    refuse_one "flag" step "$WORK" ABC-1 brief --size S --flags 'a"b'
    refuse_one "flag" step "$WORK" ABC-1 brief --size S --flags "a,,b"
    refuse_one "--pr" step "$WORK" ABC-1 ship answered --size S --pr "12; true"
    refuse_one "--pr" step "$WORK" ABC-1 ship answered --size S --pr 'http://x/"y'
}

counts_refused() { # counts_refused <reason> <file content>
    printf '%s\n' "$2" >"$CASE/counts.json"
    refuse_one "$1" step "$WORK" ABC-1 review --size M --counts "$CASE/counts.json"
}

t_refuse_bad_counts_file() {
    new_case refuse_counts
    init_demo
    refuse_one "counts" step "$WORK" ABC-1 review --size M --counts "$CASE/missing.json"
    counts_refused "counts" 'not json'
    counts_refused "counts" '{"findings":[{"role":"review","fixed_with_test":1,"fixed":1.5,"rebutted":0,"contested":0}]}'
    counts_refused "counts" '{"findings":[{"role":"review","fixed_with_test":1,"fixed":"2","rebutted":0,"contested":0}]}'
    counts_refused "counts" '{"findings":[{"role":"review","fixed_with_test":1,"fixed":-2,"rebutted":0,"contested":0}]}'
    counts_refused "counts" '{"findings":[{"role":"review","fixed_with_test":1,"fixed":2,"rebutted":0}]}'
    counts_refused "counts" '{"findings":[{"role":"review","fixed_with_test":1,"fixed":2,"rebutted":0,"contested":0,"extra":1}]}'
    counts_refused "counts" '{"findings":{"role":"review"}}'
    counts_refused "counts" '{"mutants":{"caught":true,"survived":0}}'
    counts_refused "counts" '{"mutants":{"caught":1}}'
    counts_refused "counts" '{"mutants":{"caught":1,"survived":0},"other":1}'
    counts_refused "counts" '{"mutants":{"caught":1,"survived":0}} trailing'
    counts_refused "counts" '{"mutants":{"caught":1,"survived":0}'
    counts_refused "counts" '[]'
}

t_refuse_unknown_role() {
    new_case refuse_role
    init_demo
    counts_refused "role" '{"findings":[{"role":"stranger","fixed_with_test":1,"fixed":2,"rebutted":0,"contested":0}]}'
    counts_refused "role" '{"findings":[{"role":"other","fixed_with_test":1,"fixed":2,"rebutted":0,"contested":0}]}'
    refuse_one "role" escape "$WORK" ABC-1 --lens stranger --found-by ci --origin ABC-0
    refuse_one "lens" escape "$WORK" ABC-1 --found-by ci --origin ABC-0
    refuse_one "found-by" escape "$WORK" ABC-1 --lens review --found-by "two words" --origin ABC-0
    refuse_one "found-by" escape "$WORK" ABC-1 --lens review --origin ABC-0
    refuse_one "origin" escape "$WORK" ABC-1 --lens review --found-by ci
}

t_refuse_usage() {
    new_case refuse_usage
    init_demo
    refuse_one "usage" publish "$WORK" ABC-1
    refuse_one "usage"
    refuse_one "usage" step
    refuse_one "usage" step "$WORK"
    refuse_one "work tree" step "$CASE/nowhere" ABC-1 brief --size S
    refuse_one "work tree" step "$CASE/bin" ABC-1 brief --size S
    refuse_one "--base" init "$WORK" ABC-1
    refuse_one "--base" init "$WORK" ABC-1 --base "-x"
    refuse_one "--base" init "$WORK" ABC-1 --base 'ma"in'
    refuse_one "option" base "$WORK" ABC-1 --force
    refuse_one "option" finish "$WORK" ABC-1 --no-verify
}

t_refuse_step_before_init() {
    new_case refuse_no_init
    refuse_one "init" step "$WORK" ABC-1 brief --size S
    refuse_one "init" base "$WORK" ABC-1
    refuse_one "init" escape "$WORK" ABC-1 --lens review --found-by ci --origin ABC-0
    init_demo
    refuse_one "init" step "$WORK" XYZ-2 brief --size S
}

t_refuse_backup_branch() {
    new_case refuse_backup
    init_demo
    g checkout -q -b records/me/abc-1
    refuse_all "backup branch"
}

t_refuse_symlinked_ledger() {
    local before
    new_case refuse_symlink
    init_demo
    mv "$WORK/.ship/ABC-1/ledger.jsonl" "$CASE/elsewhere.jsonl"
    ln -s "$CASE/elsewhere.jsonl" "$WORK/.ship/ABC-1/ledger.jsonl"
    before=$(cat "$CASE/elsewhere.jsonl")
    refuse_one "symbolic link" step "$WORK" ABC-1 brief --size S
    refuse_one "symbolic link" escape "$WORK" ABC-1 --lens review --found-by ci --origin ABC-0
    refuse_one "symbolic link" finish "$WORK" ABC-1
    eq "the link's target is untouched" "$before" "$(cat "$CASE/elsewhere.jsonl")"
}

t_refuse_committed_issue_folder_missing() {
    local tip
    new_case refuse_missing
    init_demo
    rec step "$WORK" ABC-1 brief --size M
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    tip=$(origin_tip me/abc-1)
    rm -rf "$WORK/.ship/ABC-1"
    refuse_all "missing from the work tree"
    eq "origin's branch did not move" "$tip" "$(origin_tip me/abc-1)"
    eq "origin's ledger keeps its three lines" 3 \
        "$(og show refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl | wc -l | tr -d ' ')"

    # The whole folder gone is the same case.
    rm -rf "$WORK/.ship"
    refuse_one "missing from the work tree" init "$WORK" ABC-1 --base main
    refuse_one "missing from the work tree" step "$WORK" ABC-1 review --size M

    # What the refusal says to do works.
    g checkout -q HEAD -- .ship
    rec step "$WORK" ABC-1 review --size M
    rc_is 0
    eq "the ledger went on from where it was" 4 \
        "$(og show refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl | wc -l | tr -d ' ')"
}

on_branch_spelled() { # on_branch_spelled <name> <existing branch>: HEAD names the branch in another case
    # A file system that tells the two names apart needs a branch of its own;
    # one that does not finds the existing branch under the other spelling.
    g branch -q "$1" "$2" >/dev/null 2>&1
    g checkout -q "$1" >/dev/null 2>&1
    eq "HEAD names the branch as it was typed" "refs/heads/$1" "$(g symbolic-ref -q HEAD)"
}

t_refuse_default_branch_in_another_case() {
    local main_sha
    new_case refuse_default_case
    main_sha=$(g rev-parse refs/heads/main)
    on_branch_spelled Main main
    refuse_one "default branch" init "$WORK" ABC-1 --base main
    eq "the local default branch did not move" "$main_sha" "$(g rev-parse refs/heads/main)"
    eq "origin has no branch Main" 0 "$(og for-each-ref --format='%(refname)' refs/heads | grep -c '^refs/heads/Main$')"
}

t_refuse_base_branch_in_another_case() {
    local sha
    new_case refuse_base_case
    g branch develop main
    g push -q origin refs/heads/develop:refs/heads/develop
    sha=$(g rev-parse refs/heads/develop)
    on_branch_spelled Develop develop
    # Named as the base branch, or as a second spelling of a local branch:
    # which of the two rules speaks first depends on the file system.
    refuse_one "Develop" init "$WORK" ABC-1 --base develop
    eq "the local base branch did not move" "$sha" "$(g rev-parse refs/heads/develop)"
}

t_refuse_issue_branch_in_another_case() {
    local sha
    new_case refuse_branch_case
    sha=$(g rev-parse refs/heads/me/abc-1)
    on_branch_spelled ME/abc-1 me/abc-1
    refuse_one "only in case" init "$WORK" ABC-1 --base main
    eq "the branch did not move" "$sha" "$(g rev-parse refs/heads/me/abc-1)"
}

t_refuse_default_branch_known_only_to_origin() {
    local tip
    new_case refuse_default_remote
    g checkout -q -b develop main
    g push -q origin refs/heads/develop:refs/heads/develop
    og symbolic-ref HEAD refs/heads/develop
    g remote set-head origin -d >/dev/null
    nok "this clone does not know origin's default branch" g symbolic-ref -q refs/remotes/origin/HEAD
    tip=$(origin_tip develop)
    refuse_one "default branch" init "$WORK" ABC-1 --base main
    eq "origin's default branch did not move" "$tip" "$(origin_tip develop)"

    # Another branch still starts a run in such a clone.
    g checkout -q me/abc-1
    init_demo
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_refuse_out_file_committed_by_hand() {
    local tip cmds line
    new_case refuse_out_committed
    init_demo
    echo "one" >"$WORK/.ship/ABC-1/out/full.txt"
    g add -f .ship/ABC-1/out/full.txt
    g commit -q -m "records(ABC-1): by hand"
    echo "two" >"$WORK/.ship/ABC-1/out/full.txt"
    tip=$(origin_tip me/abc-1)
    refuse_one ".ship/ABC-1/out/full.txt" step "$WORK" ABC-1 implementation --size M
    refuse_one ".ship/ABC-1/out/full.txt" finish "$WORK" ABC-1
    refuse_one ".ship/ABC-1/out/full.txt" init "$WORK" XYZ-2 --base main
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"

    # The commands the refusal prints take the file out of the branch.
    cmds=$(printf '%s\n' "$ERR" | sed -n 's/^    \(git .*\)$/\1/p')
    ne "the refusal prints commands" "" "$cmds"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        eval "$line" >/dev/null 2>&1 || fail "printed command failed: $line"
    done <<EOF
$cmds
EOF
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    hasnt "origin's branch holds no out/ file" "$(og ls-tree -r --name-only refs/heads/me/abc-1)" "/out/"
    eq "the file is still on disk, as it was" "two" "$(cat "$WORK/.ship/ABC-1/out/full.txt")"
}

run_cases
