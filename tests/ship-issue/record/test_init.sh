#!/bin/bash
# record.sh init: what it writes, prints, commits and pushes.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TS_RE='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'

t_init_output_lines() {
    local code expected
    new_case init_output
    code=$(g rev-parse HEAD)
    init_demo
    rc_is 0
    expected=$(printf 'folder=.ship\ndir=.ship/ABC-1\ncode_pathspec=. :(exclude).ship\ncode_head=%s\nlast=' "$code")
    eq "init stdout" "$expected" "$OUT"
}

t_init_layout_and_ledger_line() {
    local line
    new_case init_layout
    init_demo
    rc_is 0
    eq "nested ignore file" "$(printf '!*\nout/')" "$(cat "$WORK/.ship/.gitignore")"
    ok "results/" test -d "$WORK/.ship/ABC-1/results"
    ok "stops/" test -d "$WORK/.ship/ABC-1/stops"
    ok "out/" test -d "$WORK/.ship/ABC-1/out"
    eq "one ledger line" 1 "$(ledger | wc -l | tr -d ' ')"
    line=$(ledger)
    if ! printf '%s\n' "$line" | grep -Eq "^\{\"v\":1,\"type\":\"init\",\"ts\":\"$TS_RE\",\"issue\":\"ABC-1\",\"branch\":\"me/abc-1\",\"base\":\"main\",\"folder\":\"\.ship\",\"session\":\"sess-demo\",\"skill\":\"[^\"]+\"\}\$"; then
        fail "init ledger line has the spec's keys in order: $line"
    fi
    eq "skill version comes from the repo holding the script" \
        "$(expected_skill)" \
        "$(printf '%s' "$line" | sed 's/.*"skill":"\([^"]*\)".*/\1/')"
}

t_init_gate_key_and_marker() {
    new_case init_gate
    mkdir -p "$WORK/.plans"
    echo "old approval" >"$WORK/.plans/abc-1.approved"
    init_demo
    rc_is 0
    eq "gate key" "brief: .ship/ABC-1/brief.md" "$(cat "$WORK/.plans/abc-1.md")"
    eq "gate key is one line" 1 "$(wc -l <"$WORK/.plans/abc-1.md" | tr -d ' ')"
    nok "marker deleted" test -e "$WORK/.plans/abc-1.approved"

    echo "approved again" >"$WORK/.plans/abc-1.approved"
    rm "$WORK/.plans/abc-1.md"
    init_demo
    rc_is 0
    eq "gate key written again on a later init" "brief: .ship/ABC-1/brief.md" "$(cat "$WORK/.plans/abc-1.md")"
    nok "marker deleted on a later init" test -e "$WORK/.plans/abc-1.approved"
}

t_init_key_holding_something_else() {
    local before
    new_case init_key_taken
    mkdir -p "$WORK/.plans"
    printf '# An older plan\n\nKeep me.\n' >"$WORK/.plans/abc-1.md"
    before=$(snapshot)
    init_demo
    refused ".plans/abc-1.md"
    eq "nothing written" "$before" "$(snapshot)"
    has "the older file is intact" "$(cat "$WORK/.plans/abc-1.md")" "Keep me."
}

t_init_local_exclude() {
    local ex
    new_case init_exclude
    init_demo
    rc_is 0
    ex=$(exclude_file)
    eq "folder listed once" 1 "$(grep -Fxc '.ship/' "$ex")"
    eq ".plans listed once" 1 "$(grep -Fxc '.plans/' "$ex")"
    init_demo
    eq "folder still listed once" 1 "$(grep -Fxc '.ship/' "$ex")"
    eq ".plans still listed once" 1 "$(grep -Fxc '.plans/' "$ex")"
    eq "work tree looks clean" "" "$(g status --porcelain)"
}

t_init_commit_and_push() {
    local base
    new_case init_commit
    base=$(g rev-parse HEAD)
    init_demo
    rc_is 0
    eq "commit subject" "records(ABC-1): init" "$(g log -1 --format=%s)"
    eq "one commit" "$base" "$(g rev-parse HEAD^)"
    eq "commit holds only the folder" \
        "$(printf '.ship/.gitignore\n.ship/ABC-1/ledger.jsonl')" \
        "$(g diff-tree --no-commit-id --name-only -r HEAD | sort)"
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "main untouched" "$base" "$(origin_tip main)"
}

t_init_existing_run_prints_last_line() {
    local head last
    new_case init_existing
    init_demo
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    head=$(g rev-parse HEAD)
    last=$(ledger | tail -1)
    init_demo
    rc_is 0
    has_line "last ledger line" "$OUT" "last=$last"
    eq "no new commit" "$head" "$(g rev-parse HEAD)"
    eq "ledger untouched" 2 "$(ledger | wc -l | tr -d ' ')"
}

t_init_base_has_records() {
    new_case init_base_records
    g checkout -q main
    commit_file .ship/.gitignore "$(printf '!*\nout/')" "records left by an early merge"
    commit_file .ship/OLD-7/ledger.jsonl '{"v":1,"type":"init","ts":"2000-01-01T00:00:00Z","issue":"OLD-7","branch":"me/old-7","base":"main","folder":".ship","session":"unknown","skill":"unknown"}' "more of them"
    g push -q origin refs/heads/main:refs/heads/main
    g checkout -q me/abc-1
    g merge -q --ff-only main
    init_demo
    rc_is 0
    has_line "our folder is found on the base" "$OUT" "folder=.ship"
    has_line "base records are reported" "$OUT" "base_has_records=OLD-7"
}

t_init_base_not_on_origin() {
    local before
    new_case init_no_base
    before=$(snapshot)
    rec init "$WORK" ABC-1 --base nope
    refused "nope"
    eq "nothing written" "$before" "$(snapshot)"
}

t_init_session_unknown_and_escaped() {
    new_case init_session
    unset CLAUDE_CODE_SESSION_ID
    init_demo
    rc_is 0
    has "no session id means unknown" "$(ledger)" '"session":"unknown"'

    CLAUDE_CODE_SESSION_ID='a"b\c'
    export CLAUDE_CODE_SESSION_ID
    rec init "$WORK" XYZ-2 --base main
    rc_is 0
    has "odd characters are escaped" "$(cat "$WORK/.ship/XYZ-2/ledger.jsonl")" '"session":"a\"b\\c"'
    ok "the line is JSON" python3 -c 'import json,sys; json.loads(open(sys.argv[1]).read())' "$WORK/.ship/XYZ-2/ledger.jsonl"
    CLAUDE_CODE_SESSION_ID=sess-demo
    export CLAUDE_CODE_SESSION_ID
}

t_init_remote_diverged() {
    local before
    new_case init_diverged
    make_clone "$CASE/other"
    git -C "$CASE/other" checkout -q -b me/abc-1
    echo "theirs" >"$CASE/other/theirs.txt"
    git -C "$CASE/other" add theirs.txt
    git -C "$CASE/other" commit -q -m "their commit"
    git -C "$CASE/other" push -q origin refs/heads/me/abc-1:refs/heads/me/abc-1
    commit_file mine.txt "mine" "my commit"
    before=$(snapshot)
    init_demo
    rc_is 3
    has "local tip printed" "$OUT$ERR" "$(g rev-parse HEAD)"
    has "remote tip printed" "$OUT$ERR" "$(origin_tip me/abc-1)"
    eq "nothing written" "$before" "$(snapshot)"
}

t_init_fast_forward_brings_the_run_in() {
    local last
    new_case init_resume
    # A second clone has the branch from before the run started.
    make_clone "$CASE/other"
    git -C "$CASE/other" checkout -q -b me/abc-1
    init_demo
    rec step "$WORK" ABC-1 brief --size S
    rc_is 0
    last=$(ledger | tail -1)

    rec init "$CASE/other" ABC-1 --base main
    rc_is 0
    has_line "the run's last line is printed" "$OUT" "last=$last"
    eq "the other clone is at origin's tip" "$(origin_tip me/abc-1)" "$(git -C "$CASE/other" rev-parse HEAD)"
    eq "still one init line" 1 "$(grep -c '"type":"init"' "$CASE/other/.ship/ABC-1/ledger.jsonl")"
    eq "gate key in the other clone" "brief: .ship/ABC-1/brief.md" "$(cat "$CASE/other/.plans/abc-1.md")"
    eq "nothing new was pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

run_cases
