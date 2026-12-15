#!/bin/bash
# record.sh pushes one fixed refspec to origin, whatever the cwd, the push
# settings, the other remotes or the arguments are.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

origin_refs() {   # names of every ref on origin, on one line
    og for-each-ref --format='%(refname)' | tr '\n' ' ' | sed 's/ $//'
}

t_refspec_only_the_issue_branch_moves() {
    local main_before
    new_case refspec_settings
    git init -q --bare "$CASE/second.git"
    g remote add upstream "$CASE/second.git"
    # Settings that would send a bare "git push" somewhere else.
    g config remote.pushDefault upstream
    g config push.default matching
    g config push.followTags true
    g branch -q --set-upstream-to=origin/main me/abc-1
    # A second local branch with an unpushed commit, and an annotated tag.
    g checkout -q -b me/other
    commit_file other.txt "other" "work on something else"
    g checkout -q me/abc-1
    commit_file app.txt "two" "feat: change the app"
    g tag --no-sign -a v-demo -m "a tag on the work branch"
    mkdir "$WORK/sub"
    main_before=$(origin_tip main)

    rec_in "$CASE/bin" init "$WORK" ABC-1 --base main
    rc_is 0
    eq "after init" "refs/heads/main refs/heads/me/abc-1" "$(origin_refs)"

    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    rec_in "$WORK/sub" step "$WORK" ABC-1 brief --size S
    rc_is 0
    eq "after step" "refs/heads/main refs/heads/me/abc-1" "$(origin_refs)"
    eq "step pushed the issue's branch" "$(g rev-parse refs/heads/me/abc-1)" "$(origin_tip me/abc-1)"

    rec_in "$ORIGIN" base "$WORK" ABC-1
    rc_is 0
    rec_in "$CASE/second.git" escape "$WORK" ABC-1 --lens review --found-by ci --origin ABC-0
    rc_is 0
    rec_in "$CASE/second.git" step "$WORK" ABC-1 rework --size S
    rc_is 0
    eq "after base, escape and step" "refs/heads/main refs/heads/me/abc-1" "$(origin_refs)"

    rec_in "$ORIGIN" finish "$WORK" ABC-1
    rc_is 0
    eq "after finish" "refs/heads/main refs/heads/me/abc-1 refs/heads/records/me/abc-1" "$(origin_refs)"
    eq "the issue's branch is at our head" "$(g rev-parse refs/heads/me/abc-1)" "$(origin_tip me/abc-1)"
    eq "main never moved" "$main_before" "$(origin_tip main)"
    eq "the second remote got nothing" "" "$(git -C "$CASE/second.git" for-each-ref)"
}

t_refspec_linked_worktree_from_the_main_checkout() {
    local wt other_head
    new_case refspec_worktree
    g checkout -q -b me/other
    commit_file other.txt "other" "work on something else"
    other_head=$(g rev-parse HEAD)
    wt=$CASE/wt
    g worktree add -q "$wt" -b me/abc-9 main >/dev/null 2>&1

    rec_in "$WORK" init "$wt" ABC-9 --base main
    rc_is 0
    eq "gate key is in the linked worktree" "brief: .ship/ABC-9/brief.md" "$(cat "$wt/.plans/abc-9.md")"
    nok "main checkout gets no key" test -e "$WORK/.plans"
    nok "main checkout gets no folder" test -e "$WORK/.ship"
    eq "exclude is in the common git dir" 1 "$(grep -Fxc '.ship/' "$WORK/.git/info/exclude")"

    echo "the plan" >"$wt/.ship/ABC-9/brief.md"
    rec_in "$WORK" step "$wt" ABC-9 brief --size S
    rc_is 0
    rec_in "$WORK" base "$wt" ABC-9
    rc_is 0
    rec_in "$WORK" escape "$wt" ABC-9 --lens review --found-by ci --origin ABC-0
    rc_is 0
    rec_in "$WORK" step "$wt" ABC-9 rework --size S
    rc_is 0
    eq "only the issue's branch was pushed" "refs/heads/main refs/heads/me/abc-9" "$(origin_refs)"
    eq "it is the linked worktree's head" "$(git -C "$wt" rev-parse HEAD)" "$(origin_tip me/abc-9)"

    rec_in "$WORK" step "$WORK" ABC-9 rework --size S
    refused
    rec_in "$WORK" finish "$wt" ABC-9
    rc_is 0
    eq "after finish" "refs/heads/main refs/heads/me/abc-9 refs/heads/records/me/abc-9" "$(origin_refs)"
    eq "main checkout: same commit" "$other_head" "$(g rev-parse HEAD)"
    eq "main checkout: same branch" "refs/heads/me/other" "$(g symbolic-ref HEAD)"
    eq "main checkout: clean" "" "$(g status --porcelain)"
}

t_refspec_no_pass_through_arguments() {
    local refs
    new_case refspec_args
    init_demo
    refs=$(all_refs)
    rec step "$WORK" ABC-1 brief --size S --force
    refused
    rec step "$WORK" ABC-1 brief --size S -- --force
    refused
    rec step "$WORK" ABC-1 brief --size S --all
    refused
    rec step "$WORK" ABC-1 brief --size S --push-option=ci.skip
    refused
    rec step "$WORK" ABC-1 brief done +refs/heads/me/abc-1:refs/heads/main --size S
    refused
    rec step "$WORK" ABC-1 brief --size S upstream
    refused
    rec init "$WORK" ABC-1 --base main --mirror
    refused
    rec base "$WORK" ABC-1 --force
    refused
    rec finish "$WORK" ABC-1 +refs/heads/me/abc-1:refs/heads/main
    refused
    rec escape "$WORK" ABC-1 --lens review --found-by ci --origin ABC-0 --force
    refused
    eq "no ref moved anywhere" "$refs" "$(all_refs)"
}

run_cases
