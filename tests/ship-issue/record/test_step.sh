#!/bin/bash
# record.sh step: ledger lines, the record commit, the fetch rules, the collector.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TS_RE='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
SHA_RE='[0-9a-f]{40}'

line_matches() {  # line_matches <what> <line> <extended regex>
    if ! printf '%s\n' "$2" | grep -Eq -- "$3"; then
        fail "$1"
        printf '         line:  %s\n         regex: %s\n' "$2" "$3"
    fi
}

other_clone_pushes() { # a second clone adds a commit to the issue's branch
    make_clone "$CASE/other"
    git -C "$CASE/other" checkout -q me/abc-1
    echo "theirs" >"$CASE/other/theirs.txt"
    git -C "$CASE/other" add theirs.txt
    git -C "$CASE/other" commit -q -m "their commit"
    git -C "$CASE/other" push -q origin refs/heads/me/abc-1:refs/heads/me/abc-1
}

t_step_ledger_lines_in_spec_order() {
    local n
    new_case step_ledger
    init_demo
    commit_file app.txt "two" "feat: change the app"
    cat >"$CASE/counts.json" <<'JSON'
{
  "findings": [
    {"role": "review-tests", "fixed_with_test": 2, "fixed": 1, "rebutted": 0, "contested": 3},
    {"contested": 0, "rebutted": 4, "fixed": 0, "fixed_with_test": 0, "role": "review-failure"}
  ],
  "mutants": {"caught": 7, "survived": 1}
}
JSON
    rec step "$WORK" ABC-1 review --size M --flags db,api --counts "$CASE/counts.json"
    rc_is 0
    rec step "$WORK" ABC-1 ship answered --size M --pr 12
    rc_is 0
    rec escape "$WORK" ABC-1 --lens review-tests --found-by ci --origin ABC-0
    rc_is 0

    eq "line count" 8 "$(ledger | wc -l | tr -d ' ')"
    line_matches "step line" "$(ledger | sed -n 2p)" \
        "^\{\"v\":1,\"type\":\"step\",\"ts\":\"$TS_RE\",\"issue\":\"ABC-1\",\"step\":\"review\",\"state\":\"done\",\"size\":\"M\",\"flags\":\[\"db\",\"api\"\],\"branch\":\"me/abc-1\",\"code_head\":\"$SHA_RE\",\"session\":\"sess-demo\",\"skill\":\"[^\"]+\"\}\$"
    line_matches "findings line" "$(ledger | sed -n 3p)" \
        "^\{\"v\":1,\"type\":\"findings\",\"ts\":\"$TS_RE\",\"issue\":\"ABC-1\",\"role\":\"review-tests\",\"fixed_with_test\":2,\"fixed\":1,\"rebutted\":0,\"contested\":3\}\$"
    line_matches "second findings line" "$(ledger | sed -n 4p)" \
        "^\{\"v\":1,\"type\":\"findings\",\"ts\":\"$TS_RE\",\"issue\":\"ABC-1\",\"role\":\"review-failure\",\"fixed_with_test\":0,\"fixed\":0,\"rebutted\":4,\"contested\":0\}\$"
    line_matches "mutants line" "$(ledger | sed -n 5p)" \
        "^\{\"v\":1,\"type\":\"mutants\",\"ts\":\"$TS_RE\",\"issue\":\"ABC-1\",\"caught\":7,\"survived\":1\}\$"
    line_matches "gate step line" "$(ledger | sed -n 6p)" \
        "^\{\"v\":1,\"type\":\"step\",\"ts\":\"$TS_RE\",\"issue\":\"ABC-1\",\"step\":\"ship\",\"state\":\"answered\",\"size\":\"M\",\"flags\":\[\],\"branch\":\"me/abc-1\",\"code_head\":\"$SHA_RE\",\"session\":\"sess-demo\",\"skill\":\"[^\"]+\"\}\$"
    line_matches "ship line" "$(ledger | sed -n 7p)" \
        "^\{\"v\":1,\"type\":\"ship\",\"ts\":\"$TS_RE\",\"issue\":\"ABC-1\",\"pr\":\"12\",\"code_head\":\"$SHA_RE\"\}\$"
    line_matches "escape line" "$(ledger | sed -n 8p)" \
        "^\{\"v\":1,\"type\":\"escape\",\"ts\":\"$TS_RE\",\"issue\":\"ABC-1\",\"lens\":\"review-tests\",\"found_by\":\"ci\",\"origin\":\"ABC-0\"\}\$"
    n=$(ledger | grep -c ' $')
    eq "no trailing spaces" 0 "$n"
    ok "every line is JSON" python3 -c '
import json, sys
for line in open(sys.argv[1]):
    json.loads(line)
' "$WORK/.ship/ABC-1/ledger.jsonl"
}

t_step_counts_with_one_key() {
    new_case step_counts_one
    init_demo
    printf '{"mutants":{"caught":0,"survived":0}}\n' >"$CASE/counts.json"
    rec step "$WORK" ABC-1 fixes --size L --counts "$CASE/counts.json"
    rc_is 0
    eq "step and mutants lines" "init step mutants" \
        "$(ledger | sed 's/.*"type":"\([a-z]*\)".*/\1/' | tr '\n' ' ' | sed 's/ $//')"
    printf '{}\n' >"$CASE/counts.json"
    rec step "$WORK" ABC-1 fixes --size L --counts "$CASE/counts.json"
    rc_is 0
    eq "the same step at the same code head adds nothing" 3 "$(ledger | wc -l | tr -d ' ')"
    commit_file app.txt "two" "fix: two"
    rec step "$WORK" ABC-1 fixes --size L --counts "$CASE/counts.json"
    rc_is 0
    eq "after a code commit an empty counts file adds only the step line" 4 "$(ledger | wc -l | tr -d ' ')"
}

t_step_output_and_code_head() {
    local code
    new_case step_output
    init_demo
    commit_file app.txt "two" "feat: change the app"
    code=$(g rev-parse HEAD)
    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    eq "step stdout" "$(printf 'code_head=%s\npushed=%s' "$code" "$(g rev-parse HEAD)")" "$OUT"
    eq "pushed is the origin tip" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    has "ledger names the code head" "$(ledger | tail -1)" "\"code_head\":\"$code\""
    ne "the record commit is not the code head" "$code" "$(g rev-parse HEAD)"
    eq "commit subject" "records(ABC-1): brief" "$(g log -1 --format=%s)"

    rec step "$WORK" ABC-1 plan answered --size S
    rc_is 0
    eq "gate step subject carries the state" "records(ABC-1): plan answered" "$(g log -1 --format=%s)"
    has_line "code head unchanged by record commits" "$OUT" "code_head=$code"
}

t_step_id_without_case() {
    new_case step_idcase
    init_demo
    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    rec step "$WORK" abc-1 brief --size S
    rc_is 0
    eq "one issue folder, first spelling" "ABC-1" "$(g ls-tree --name-only HEAD .ship/ | sed 's|^.ship/||' | grep -v '^\.gitignore$')"
    has "ledger keeps the first spelling" "$(ledger | tail -1)" '"issue":"ABC-1"'
    eq "subject keeps the first spelling" "records(ABC-1): brief" "$(g log -1 --format=%s)"
    rec init "$WORK" Abc-1 --base main
    rc_is 0
    has_line "init finds the same issue" "$OUT" "dir=.ship/ABC-1"
    eq "no second init line" 1 "$(ledger | grep -c '"type":"init"')"
}

t_step_code_staged_stays_staged() {
    new_case step_staged
    init_demo
    echo "two" >"$WORK/app.txt"
    echo "new" >"$WORK/new.txt"
    g add app.txt new.txt
    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    eq "code is still staged" "$(printf 'app.txt\nnew.txt')" "$(g diff --cached --name-only | sort)"
    eq "code is not committed" "one" "$(g show HEAD:app.txt)"
    nok "new code file is not committed" g cat-file -e HEAD:new.txt
    eq "record commit holds only folder files" "" \
        "$(g diff-tree --no-commit-id --name-only -r HEAD | grep -v '^\.ship/')"
    has_line "record commit holds the brief" "$(g diff-tree --no-commit-id --name-only -r HEAD)" ".ship/ABC-1/brief.md"
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "origin has no code change" "one" "$(og show refs/heads/me/abc-1:app.txt)"
}

t_step_blind_add_all_misses_records() {
    new_case step_blind
    init_demo
    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    echo "finding" >"$WORK/.ship/ABC-1/results/review.md"
    echo "output" >"$WORK/.ship/ABC-1/out/full.txt"
    g add -A
    eq "git add -A stages no record file" "" "$(g diff --cached --name-only)"
    eq "git status lists no record file" "" "$(g status --porcelain)"
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    ok "step commits the brief" g cat-file -e HEAD:.ship/ABC-1/brief.md
    ok "step commits the result" g cat-file -e HEAD:.ship/ABC-1/results/review.md
    nok "step leaves out/ alone" g cat-file -e HEAD:.ship/ABC-1/out/full.txt
}

t_step_out_never_committed_even_if_staged() {
    new_case step_out
    init_demo
    echo "output" >"$WORK/.ship/ABC-1/out/full.txt"
    mkdir -p "$WORK/.ship/ABC-1/results/out"
    echo "nested output" >"$WORK/.ship/ABC-1/results/out/deep.txt"
    g add -f .ship/ABC-1/out/full.txt
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    hasnt "no out/ path in the commit" "$(g ls-tree -r --name-only HEAD)" "/out/"
    ok "out/ file still on disk" test -f "$WORK/.ship/ABC-1/out/full.txt"
}

t_step_unaddable_file_fails() {
    local tip
    new_case step_unaddable
    init_demo
    tip=$(origin_tip me/abc-1)
    git init -q "$WORK/.ship/ABC-1/results/nested"
    echo "x" >"$WORK/.ship/ABC-1/results/nested/file.txt"
    rec step "$WORK" ABC-1 review --size M
    if [ "$RC" -eq 0 ]; then fail "a file that cannot be committed must fail the step"; fi
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
}

t_step_mixed_commit_refused_and_split() {
    local sha tip before_ledger cmds line
    new_case step_mixed
    init_demo
    echo "two" >"$WORK/app.txt"
    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    g add app.txt
    g add -f .ship/ABC-1/brief.md
    g commit -q -m "feat: code and records in one commit"
    sha=$(g rev-parse HEAD)
    tip=$(origin_tip me/abc-1)
    before_ledger=$(ledger)

    rec step "$WORK" ABC-1 implementation --size M
    refused "$sha"
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    eq "ledger untouched" "$before_ledger" "$(ledger)"
    eq "the commit is still there" "$sha" "$(g rev-parse HEAD)"

    cmds=$(printf '%s\n' "$ERR" | sed -n 's/^    \(git .*\)$/\1/p')
    ne "the refusal prints commands" "" "$cmds"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        eval "$line" >/dev/null 2>&1 || fail "printed command failed: $line"
    done <<EOF
$cmds
EOF
    eq "the code commit keeps its subject" "feat: code and records in one commit" "$(g log -1 --format=%s)"
    eq "the code commit now holds only code" "app.txt" "$(g diff-tree --no-commit-id --name-only -r HEAD)"
    eq "the brief is still on disk" "the plan" "$(cat "$WORK/.ship/ABC-1/brief.md")"

    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    has_line "the record commit holds the brief" "$(g diff-tree --no-commit-id --name-only -r HEAD)" ".ship/ABC-1/brief.md"
    eq "the record commit holds no code" "" "$(g diff-tree --no-commit-id --name-only -r HEAD | grep -v '^\.ship/')"
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_step_remote_ahead_fast_forwards() {
    local theirs
    new_case step_ff
    init_demo
    other_clone_pushes
    theirs=$(origin_tip me/abc-1)
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    ok "their commit is under ours" g merge-base --is-ancestor "$theirs" HEAD
    eq "their file arrived" "theirs" "$(cat "$WORK/theirs.txt")"
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "history is a straight line" "" "$(g rev-list --merges "origin/main..HEAD")"
}

t_step_remote_ahead_dirty_tree_stops() {
    local before theirs
    new_case step_ff_dirty
    init_demo
    other_clone_pushes
    theirs=$(origin_tip me/abc-1)
    echo "half done" >"$WORK/app.txt"
    before=$(snapshot)
    rec step "$WORK" ABC-1 brief --size S
    rc_is 3
    eq "nothing written" "$before" "$(snapshot)"
    eq "origin untouched" "$theirs" "$(origin_tip me/abc-1)"
}

t_step_diverged_stops() {
    local before theirs mine
    new_case step_diverged
    init_demo
    other_clone_pushes
    theirs=$(origin_tip me/abc-1)
    commit_file mine.txt "mine" "my commit"
    mine=$(g rev-parse HEAD)
    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    before=$(snapshot)
    rec step "$WORK" ABC-1 brief --size S
    rc_is 3
    has "local tip printed" "$OUT$ERR" "$mine"
    has "remote tip printed" "$OUT$ERR" "$theirs"
    eq "nothing written" "$before" "$(snapshot)"
    eq "origin untouched" "$theirs" "$(origin_tip me/abc-1)"
}

t_step_runs_the_collector() {
    new_case step_collector
    init_demo
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    eq "collector called with the issue dir" "--dir $WORK/.ship/ABC-1" "$(cat "$BIN/collect.calls")"
    ok "its output is committed" g cat-file -e HEAD:.ship/ABC-1/usage.json
    eq "step stdout stays two lines" 2 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
}

t_step_collector_failure_is_not_fatal() {
    new_case step_collector_fail
    init_demo
    : >"$BIN/collect.fail"
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "step stdout stays two lines" 2 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
}

t_step_collector_missing_is_not_fatal() {
    new_case step_collector_missing
    init_demo
    rm "$BIN/collect.py"
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_step_through_a_symlink() {
    new_case step_symlink
    mkdir "$CASE/linked"
    ln -s "$BIN/record.sh" "$CASE/linked/record.sh"
    (cd "$CASE" && "$TEST_BASH" "$CASE/linked/record.sh" init "$WORK" ABC-1 --base main) >/dev/null 2>&1
    (cd "$CASE" && "$TEST_BASH" "$CASE/linked/record.sh" step "$WORK" ABC-1 brief --size S) >/dev/null 2>&1
    eq "exit code through the symlink" 0 "$?"
    ok "the collector beside the real script ran" test -s "$BIN/collect.calls"
    has "skill version resolved through the symlink" "$(ledger | tail -1)" \
        "\"skill\":\"$(expected_skill)\""
}

t_step_ship_shown_deletes_marker() {
    new_case step_marker
    init_demo
    echo "yes" >"$WORK/.plans/abc-1.approved"
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    ok "other steps keep the marker" test -f "$WORK/.plans/abc-1.approved"
    rec step "$WORK" ABC-1 ship answered --size S
    rc_is 0
    ok "ship answered keeps the marker" test -f "$WORK/.plans/abc-1.approved"
    rec step "$WORK" ABC-1 ship shown --size S
    rc_is 0
    nok "ship shown deletes the marker" test -e "$WORK/.plans/abc-1.approved"
    eq "gate key is still there" "brief: .ship/ABC-1/brief.md" "$(cat "$WORK/.plans/abc-1.md")"
}

t_step_pr_url() {
    new_case step_pr
    init_demo
    rec step "$WORK" ABC-1 ship answered --size S --pr https://example.com/demo/pull/3
    rc_is 0
    has "ship line holds the url" "$(ledger | tail -1)" '"pr":"https://example.com/demo/pull/3"'
}

t_step_keeps_pushed_record_commits() {
    local before
    new_case step_no_fold
    init_demo
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    # origin loses the branch (merged and deleted) and the clone prunes it:
    # the record commits were pushed once and must not be rewritten.
    og update-ref -d refs/heads/me/abc-1
    g update-ref -d refs/remotes/origin/me/abc-1
    before=$(g rev-parse HEAD)
    rec step "$WORK" ABC-1 rework --size S
    rc_is 0
    eq "the earlier record commit is the parent" "$before" "$(g rev-parse HEAD^)"
    eq "the branch is back on origin" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_step_paths_with_spaces() {
    local sha cmds line
    WORK_DIRNAME="my work"
    new_case "step with spaces"
    WORK_DIRNAME=
    init_demo
    rc_is 0
    echo "two" >"$WORK/app.txt"
    echo "the plan" >"$WORK/.ship/ABC-1/brief.md"
    g add app.txt
    g add -f .ship/ABC-1/brief.md
    g commit -q -m "feat: code and records in one commit"
    sha=$(g rev-parse HEAD)
    rec step "$WORK" ABC-1 implementation --size M
    refused "$sha"
    cmds=$(printf '%s\n' "$ERR" | sed -n 's/^    \(git .*\)$/\1/p')
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        eval "$line" >/dev/null 2>&1 || fail "printed command failed: $line"
    done <<EOF
$cmds
EOF
    eq "the split commit holds only code" "app.txt" "$(g diff-tree --no-commit-id --name-only -r HEAD)"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    eq "collector called with the issue dir" "--dir $WORK/.ship/ABC-1" "$(cat "$BIN/collect.calls")"
    rec base "$WORK" ABC-1
    rc_is 0
    rec finish "$WORK" ABC-1
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    hasnt "records removed" "$(og ls-tree -r --name-only refs/heads/me/abc-1)" ".ship/"
    ne "backup pushed" "" "$(origin_tip records/me/abc-1)"
}

run_cases
