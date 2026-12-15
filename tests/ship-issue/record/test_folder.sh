#!/bin/bash
# record.sh: which folder holds the records.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

t_folder_first_candidate() {
    new_case folder_first
    init_demo
    rc_is 0
    has_line "first candidate is taken" "$OUT" "folder=.ship"
    ok "issue folder exists" test -d "$WORK/.ship/ABC-1"
}

t_folder_ignored_by_repo() {
    new_case folder_ignored
    commit_file .gitignore ".ship/" "ignore the first candidate"
    init_demo
    rc_is 0
    has_line "an ignored candidate is skipped" "$OUT" "folder=ship-records"
    nok "the ignored candidate is not created" test -e "$WORK/.ship"
    ok "issue folder exists" test -f "$WORK/ship-records/ABC-1/ledger.jsonl"
}

t_folder_present_for_something_else() {
    new_case folder_present
    commit_file .ship/notes.txt "mine" "a .ship folder used for something else"
    init_demo
    rc_is 0
    has_line "a present candidate is skipped" "$OUT" "folder=ship-records"
    eq "the other folder is left alone" "notes.txt" "$(ls -A "$WORK/.ship")"
}

t_folder_present_untracked() {
    new_case folder_untracked
    mkdir "$WORK/.ship"
    echo "scratch" >"$WORK/.ship/scratch.txt"
    init_demo
    rc_is 0
    has_line "an untracked candidate counts as present" "$OUT" "folder=ship-records"
}

t_folder_third_candidate() {
    new_case folder_third
    commit_file .ship/notes.txt "mine" "a .ship folder used for something else"
    commit_file .gitignore "ship-records/" "ignore the second candidate"
    init_demo
    rc_is 0
    has_line "third candidate" "$OUT" "folder=.ship-records"
}

t_folder_none_left() {
    local before
    new_case folder_none
    commit_file .ship/notes.txt "mine" "first candidate taken"
    commit_file .gitignore "$(printf 'ship-records/\n.ship-records/')" "ignore the rest"
    before=$(snapshot)
    init_demo
    refused "folder"
    eq "nothing written" "$before" "$(snapshot)"
}

t_folder_ours_found_again() {
    local first head
    new_case folder_again
    init_demo
    rc_is 0
    first=$(ledger)
    head=$(g rev-parse HEAD)

    init_demo
    rc_is 0
    has_line "same folder on a second init" "$OUT" "folder=.ship"
    has_line "second init prints the last ledger line" "$OUT" "last=$first"
    eq "second init leaves the ledger alone" "$first" "$(ledger)"
    eq "second init makes no commit" "$head" "$(g rev-parse HEAD)"

    rec init "$WORK" XYZ-2 --base main
    rc_is 0
    has_line "another issue lands in our folder" "$OUT" "folder=.ship"
    has_line "another issue gets its own dir" "$OUT" "dir=.ship/XYZ-2"
    nok "no second folder appears" test -e "$WORK/ship-records"
}

t_folder_info_exclude_does_not_count() {
    new_case folder_exclude
    printf '.ship/\n' >>"$(exclude_file)"
    init_demo
    rc_is 0
    has_line "the clone's own exclude file is not an ignore rule" "$OUT" "folder=.ship"
}

t_folder_global_ignore_counts() {
    new_case folder_global
    printf '.ship/\n' >"$CASE/user-ignore"
    g config core.excludesFile "$CASE/user-ignore"
    init_demo
    rc_is 0
    has_line "the user's ignore file counts" "$OUT" "folder=ship-records"
}

t_folder_repo_ignores_results_and_logs() {
    local tree
    new_case folder_patterns
    commit_file .gitignore "$(printf 'results*\n*.log')" "patterns that reach into the folder"
    init_demo
    rc_is 0
    has_line "folder" "$OUT" "folder=.ship"
    echo "finding 1" >"$WORK/.ship/ABC-1/results/review.md"
    echo "a log kept as a record" >"$WORK/.ship/ABC-1/run.log"
    echo "full command output" >"$WORK/.ship/ABC-1/out/full.txt"

    rec step "$WORK" ABC-1 review --size M
    rc_is 0
    tree=$(og ls-tree -r --name-only refs/heads/me/abc-1)
    has_line "result file is pushed" "$tree" ".ship/ABC-1/results/review.md"
    has_line ".log record is pushed" "$tree" ".ship/ABC-1/run.log"
    hasnt "out/ is never committed" "$tree" "/out/"
    ok "out/ file is still on disk" test -f "$WORK/.ship/ABC-1/out/full.txt"
    eq "the nested ignore file" "$(printf '!*\nout/')" "$(cat "$WORK/.ship/.gitignore")"
}

t_folder_file_pattern_does_not_ignore_the_folder() {
    new_case folder_file_pattern
    commit_file .gitignore "*.jsonl" "a file pattern that matches the ledger's name"
    init_demo
    rc_is 0
    has_line "a file pattern leaves the folder free" "$OUT" "folder=.ship"
    ok "the ledger is pushed all the same" og cat-file -e refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    eq "the step line reaches origin" 2 \
        "$(og show refs/heads/me/abc-1:.ship/ABC-1/ledger.jsonl | wc -l | tr -d ' ')"
}

t_folder_whose_contents_are_ignored() {
    new_case folder_contents
    commit_file .gitignore ".ship/*" "ignore everything in the first candidate"
    init_demo
    rc_is 0
    has_line "a folder whose contents are ignored is skipped" "$OUT" "folder=ship-records"
}

run_cases
