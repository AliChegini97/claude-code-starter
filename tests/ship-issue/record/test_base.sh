#!/bin/bash
# record.sh base: the base branch is merged in, never rebased onto.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

base_advances() { # base_advances <branch> <file> <content>: a commit lands on origin's <branch>
    if [ ! -d "$CASE/other" ]; then make_clone "$CASE/other"; fi
    git -C "$CASE/other" fetch -q origin
    git -C "$CASE/other" checkout -q -B "$1" "origin/$1"
    mkdir -p "$(dirname "$CASE/other/$2")"
    printf '%s\n' "$3" >"$CASE/other/$2"
    git -C "$CASE/other" add -f -- "$2"
    git -C "$CASE/other" commit -q -m "base: $2"
    git -C "$CASE/other" push -q origin "refs/heads/$1:refs/heads/$1"
}

t_base_clean_merge() {
    local tip main_tip mine
    new_case base_clean
    init_demo
    base_advances main base.txt "from the base"
    commit_file mine.txt "mine" "feat: my change"
    mine=$(g rev-parse HEAD)
    tip=$(origin_tip me/abc-1)
    main_tip=$(origin_tip main)

    rec base "$WORK" ABC-1
    rc_is 0
    eq "a merge commit with two parents" 3 "$(g rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')"
    eq "first parent is our work" "$mine" "$(g rev-parse HEAD^1)"
    eq "second parent is the base tip" "$main_tip" "$(g rev-parse HEAD^2)"
    eq "the base's file arrived" "from the base" "$(cat "$WORK/base.txt")"
    eq "base itself pushes nothing" "$tip" "$(origin_tip me/abc-1)"

    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    eq "the next step pushes the merge" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "main untouched" "$main_tip" "$(origin_tip main)"
}

t_base_already_up_to_date() {
    local head
    new_case base_same
    init_demo
    head=$(g rev-parse HEAD)
    rec base "$WORK" ABC-1
    rc_is 0
    eq "no commit when there is nothing to merge" "$head" "$(g rev-parse HEAD)"
}

t_base_conflict_is_left_for_the_caller() {
    local tip
    new_case base_conflict
    init_demo
    base_advances main app.txt "main side"
    commit_file app.txt "branch side" "feat: branch changes app.txt"
    tip=$(origin_tip me/abc-1)

    rec base "$WORK" ABC-1
    rc_is 5
    ok "the merge is left in progress" g rev-parse -q --verify MERGE_HEAD
    has "the conflicted file is named" "$OUT$ERR" "app.txt"
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"

    rec step "$WORK" ABC-1 implementation --size M
    refused "merge"

    echo "both sides" >"$WORK/app.txt"
    g add app.txt
    g commit -q --no-edit
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    eq "pushed after the caller resolved it" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_base_uses_the_recorded_base() {
    new_case base_recorded
    g branch develop main
    g push -q origin refs/heads/develop:refs/heads/develop
    rec init "$WORK" ABC-1 --base develop
    rc_is 0
    base_advances main only-main.txt "main"
    base_advances develop only-develop.txt "develop"
    rec base "$WORK" ABC-1
    rc_is 0
    ok "the recorded base was merged" test -f "$WORK/only-develop.txt"
    nok "the default branch was not" test -e "$WORK/only-main.txt"
    eq "second parent is develop" "$(origin_tip develop)" "$(g rev-parse HEAD^2)"
}

t_base_merge_bringing_records_is_not_a_mixed_commit() {
    new_case base_records
    init_demo
    # One commit on the base that touches the folder and code, as a squash
    # merge of a branch that still had its records would.
    make_clone "$CASE/other"
    mkdir -p "$CASE/other/.ship/OLD-7"
    echo '{"v":1,"type":"init","ts":"2000-01-01T00:00:00Z","issue":"OLD-7","branch":"me/old-7","base":"main","folder":".ship","session":"unknown","skill":"unknown"}' >"$CASE/other/.ship/OLD-7/ledger.jsonl"
    echo "squashed" >"$CASE/other/squashed.txt"
    git -C "$CASE/other" add -f .ship/OLD-7/ledger.jsonl squashed.txt
    git -C "$CASE/other" commit -q -m "an early merge that kept its records"
    git -C "$CASE/other" push -q origin refs/heads/main:refs/heads/main
    commit_file mine.txt "mine" "feat: my change"

    rec base "$WORK" ABC-1
    rc_is 0
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_base_never_fast_forwards() {
    local mine
    new_case base_no_ff
    init_demo
    mine=$(g rev-parse HEAD)
    # The base already holds our branch (a merge commit made on origin), so a
    # plain merge would fast-forward the work branch onto the base.
    make_clone "$CASE/other"
    git -C "$CASE/other" merge -q --no-ff --no-edit origin/me/abc-1
    git -C "$CASE/other" push -q origin refs/heads/main:refs/heads/main

    rec base "$WORK" ABC-1
    rc_is 0
    eq "still a merge commit" 3 "$(g rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')"
    eq "first parent is our work" "$mine" "$(g rev-parse HEAD^1)"
    eq "second parent is the base tip" "$(origin_tip main)" "$(g rev-parse HEAD^2)"
    rec step "$WORK" ABC-1 rework --size S
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

run_cases
