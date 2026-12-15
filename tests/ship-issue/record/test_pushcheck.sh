#!/bin/bash
# record.sh push check: on a hit nothing is pushed and the matched text is not shown.
#
# Every key-shaped string below is put together at run time from pieces, so
# this file holds no literal that looks like a key.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

rep() {           # rep <char> <n>
    local s="" i=0
    while [ "$i" -lt "$2" ]; do
        s="$s$1"
        i=$((i + 1))
    done
    printf '%s' "$s"
}

D5=$(rep - 5)
K_PEM="${D5}BEGIN RSA PRIVATE"" KEY${D5}"
K_SSH="${D5}BEGIN OPENSSH PRIVATE"" KEY${D5}"
K_PGP="${D5}BEGIN PGP PRIVATE"" KEY BLOCK${D5}"
K_AWS="AKIA""$(rep Q 4)$(rep 7 4)$(rep Z 8)"
K_AWS_TEMP="ASIA""$(rep Q 4)$(rep 7 4)$(rep Z 8)"
K_GH="ghp""_$(rep a 20)$(rep 9 16)"
K_GH_OAUTH="gho""_$(rep a 20)$(rep 9 16)"
K_GH_FINE="github""_pat_$(rep B 22)_$(rep c 40)"
K_SLACK="xoxb""-$(rep 1 12)-$(rep a 14)"
K_ANT="sk-""ant-api03-$(rep x 40)"

record_hit() {    # record_hit <case> <key>: a key in a record file stops the push
    local tip
    new_case "$1"
    init_demo
    tip=$(origin_tip me/abc-1)
    printf 'first line\nvalue %s end\n' "$2" >"$WORK/.ship/ABC-1/results/review.md"
    rec step "$WORK" ABC-1 review --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    hasnt "matched text is not printed" "$OUT$ERR" "$2"
    has "file and line are printed" "$ERR" ".ship/ABC-1/results/review.md:2"
    eq "the record commit of the stopped run is undone" "$tip" "$(g rev-parse HEAD)"
    eq "nothing is left staged" "" "$(g diff --cached --name-only)"
    eq "the ledger has no line of the stopped run" 1 "$(ledger | wc -l | tr -d ' ')"
    ok "the record file is still in the work tree" test -f "$WORK/.ship/ABC-1/results/review.md"
}

t_pc_private_key_header() { record_hit pc_pem "$K_PEM"; }
t_pc_openssh_key_header() { record_hit pc_ssh "$K_SSH"; }
t_pc_pgp_key_header() { record_hit pc_pgp "$K_PGP"; }
t_pc_aws_key_id() { record_hit pc_aws "$K_AWS"; }
t_pc_aws_temp_key_id() { record_hit pc_aws_temp "$K_AWS_TEMP"; }
t_pc_github_classic_token() { record_hit pc_gh "$K_GH"; }
t_pc_github_oauth_token() { record_hit pc_gh_oauth "$K_GH_OAUTH"; }
t_pc_github_fine_grained_token() { record_hit pc_gh_fine "$K_GH_FINE"; }
t_pc_slack_token() { record_hit pc_slack "$K_SLACK"; }
t_pc_anthropic_key() { record_hit pc_ant "$K_ANT"; }

t_pc_clean_text_passes() {
    new_case pc_clean
    init_demo
    printf 'AKIA is a prefix\nghp_short\nsk-ant-short\nBEGIN PUBLIC KEY\nxoxb-1\n' >"$WORK/.ship/ABC-1/results/review.md"
    rec step "$WORK" ABC-1 review --size M
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_pc_key_in_a_code_commit() {
    local tip
    new_case pc_code
    init_demo
    tip=$(origin_tip me/abc-1)
    commit_file conf/settings.txt "$(printf 'a=1\nb=2\ntoken=%s' "$K_GH")" "feat: settings"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    hasnt "matched text is not printed" "$OUT$ERR" "$K_GH"
    has "file and line are printed" "$ERR" "conf/settings.txt:3"
}

t_pc_fix_the_record_and_run_again() {
    local tip
    new_case pc_fix
    init_demo
    tip=$(origin_tip me/abc-1)
    printf 'value %s end\n' "$K_ANT" >"$WORK/.ship/ABC-1/results/review.md"
    rec step "$WORK" ABC-1 review --size M
    rc_is 4
    printf 'value: see conf/settings.txt:3\n' >"$WORK/.ship/ABC-1/results/review.md"
    echo "two" >"$WORK/app.txt"
    g add app.txt
    rec step "$WORK" ABC-1 review --size M
    rc_is 0
    eq "staged code is still staged" "app.txt" "$(g diff --cached --name-only)"
    eq "staged code is not committed" "one" "$(g show HEAD:app.txt)"
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "the key is in no pushed commit" 0 "$(og log -p --all | grep -cF -- "$K_ANT")"
    eq "one record commit replaced the stopped one" "$tip" "$(g rev-parse HEAD^)"
    eq "the step that was run again is in the ledger once" 1 "$(ledger | grep -c '"type":"step"')"
}

t_pc_key_removed_by_a_later_commit_still_stops() {
    local tip
    new_case pc_later
    init_demo
    tip=$(origin_tip me/abc-1)
    commit_file conf/settings.txt "token=$K_SLACK" "feat: settings"
    commit_file conf/settings.txt "token=from-the-environment" "fix: drop the token"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    has "the commit that added it is named" "$ERR" "$(g rev-parse --short HEAD~1)"
}

t_pc_env_file() {
    local tip
    new_case pc_env
    init_demo
    tip=$(origin_tip me/abc-1)
    mkdir -p "$WORK/conf"
    echo "A=1" >"$WORK/conf/.env"
    g add -f conf/.env
    g commit -q -m "feat: add settings"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    has "the file is named" "$ERR" "conf/.env"
}

t_pc_env_file_with_suffix() {
    local tip
    new_case pc_env_suffix
    init_demo
    tip=$(origin_tip me/abc-1)
    echo "A=1" >"$WORK/.env.production"
    g add -f .env.production
    g commit -q -m "feat: add settings"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    has "the file is named" "$ERR" ".env.production"
}

t_pc_env_example_names_pass() {
    local name
    new_case pc_env_ok
    init_demo
    for name in .env.example .env.sample .env.template .env.dist; do
        echo "A=" >"$WORK/$name"
        g add -f "$name"
    done
    echo "not an env file" >"$WORK/my.env"
    echo "not an env file" >"$WORK/.envrc.md"
    g add -f my.env .envrc.md
    g commit -q -m "docs: example settings"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    ok "the example file is on origin" og cat-file -e refs/heads/me/abc-1:.env.example
}

t_pc_large_blob() {
    local tip
    new_case pc_large
    init_demo
    tip=$(origin_tip me/abc-1)
    head -c 4000 /dev/zero | tr '\0' x >"$WORK/at-limit.bin"
    g add at-limit.bin
    g commit -q -m "feat: a file at the limit"
    SHIP_RECORDS_MAX_BYTES=4000
    export SHIP_RECORDS_MAX_BYTES
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    tip=$(origin_tip me/abc-1)

    head -c 4001 /dev/zero | tr '\0' x >"$WORK/big.bin"
    g add big.bin
    g commit -q -m "feat: a file over the limit"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    has "the file is named" "$ERR" "big.bin"
    unset SHIP_RECORDS_MAX_BYTES

    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    eq "under the default limit it goes" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_pc_base_content_is_not_checked_again() {
    new_case pc_base
    init_demo
    make_clone "$CASE/other"
    printf 'fixture %s\n' "$K_AWS" >"$CASE/other/fixture.txt"
    git -C "$CASE/other" add fixture.txt
    git -C "$CASE/other" commit -q -m "a fixture already on the base"
    git -C "$CASE/other" push -q origin refs/heads/main:refs/heads/main
    commit_file mine.txt "mine" "feat: my change"
    rec base "$WORK" ABC-1
    rc_is 0
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    eq "pushed" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
}

t_pc_key_added_while_resolving_a_merge() {
    local tip
    new_case pc_merge
    init_demo
    make_clone "$CASE/other"
    echo "main side" >"$CASE/other/app.txt"
    git -C "$CASE/other" commit -q -am "main changes app.txt"
    git -C "$CASE/other" push -q origin refs/heads/main:refs/heads/main
    commit_file app.txt "branch side" "branch changes app.txt"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    tip=$(origin_tip me/abc-1)
    rec base "$WORK" ABC-1
    rc_is 5
    printf 'both sides\ntoken=%s\n' "$K_GH" >"$WORK/app.txt"
    g add app.txt
    g commit -q --no-edit
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    has "file and line are printed" "$ERR" "app.txt:2"
    hasnt "matched text is not printed" "$OUT$ERR" "$K_GH"
}

t_pc_init_is_checked_too() {
    new_case pc_init
    commit_file conf/settings.txt "token=$K_ANT" "feat: settings"
    init_demo
    rc_is 4
    eq "the branch is not on origin" "" "$(origin_tip me/abc-1)"
    hasnt "matched text is not printed" "$OUT$ERR" "$K_ANT"
}

t_pc_finish_is_checked_before_the_backup() {
    local tip
    new_case pc_finish
    init_demo
    tip=$(origin_tip me/abc-1)
    commit_file conf/settings.txt "token=$K_ANT" "feat: settings"
    rec finish "$WORK" ABC-1
    rc_is 4
    eq "the branch did not move" "$tip" "$(origin_tip me/abc-1)"
    eq "no backup was pushed" "" "$(origin_tip records/me/abc-1)"
    ok "the records are still there" g cat-file -e HEAD:.ship/ABC-1/ledger.jsonl
    hasnt "matched text is not printed" "$OUT$ERR" "$K_ANT"
}

t_pc_a_stopped_run_leaves_no_commit_under_later_work() {
    local tip
    new_case pc_on_top
    init_demo
    tip=$(origin_tip me/abc-1)
    printf 'value %s end\n' "$K_ANT" >"$WORK/.ship/ABC-1/results/review.md"
    rec step "$WORK" ABC-1 review --size M
    rc_is 4
    commit_file app.txt "two" "feat: a commit on top of the stopped one"
    printf 'value: removed\n' >"$WORK/.ship/ABC-1/results/review.md"
    rec step "$WORK" ABC-1 review --size M
    rc_is 0
    eq "pushed once the line is gone" "$(g rev-parse HEAD)" "$(origin_tip me/abc-1)"
    eq "the key is in no pushed commit" 0 "$(og log -p --all | grep -cF -- "$K_ANT")"
    eq "one step line" 1 "$(ledger | grep -c '"type":"step"')"
    hasnt "matched text is not printed" "$OUT$ERR" "$K_ANT"
}

t_pc_file_with_the_no_diff_attribute() {
    local tip
    new_case pc_nodiff
    g checkout -q main
    commit_file .gitattributes "$(printf '*.ipynb -diff\n*.dat binary')" "files git does not diff"
    g push -q origin refs/heads/main:refs/heads/main
    g checkout -q me/abc-1
    g merge -q --ff-only main
    init_demo
    tip=$(origin_tip me/abc-1)
    commit_file nb.ipynb "$(printf '{"cells": []}\n{"token": "%s"}' "$K_GH")" "feat: a notebook"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    has "file and line are printed" "$ERR" "nb.ipynb:2"
    hasnt "matched text is not printed" "$OUT$ERR" "$K_GH"

    g reset -q --hard "$tip"
    commit_file blob.dat "$(printf 'token=%s' "$K_SLACK")" "feat: a data file"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed for the binary attribute either" "$tip" "$(origin_tip me/abc-1)"
    has "file and line are printed" "$ERR" "blob.dat:1"
}

t_pc_diff_options_from_the_environment() {
    local tip
    new_case pc_diff_opts
    init_demo
    commit_file conf.txt "$(printf 'a\nb\nc\nd')" "feat: settings"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    tip=$(origin_tip me/abc-1)
    commit_file conf.txt "$(printf 'a\nb\ntoken=%s\nc\nd' "$K_GH")" "feat: more settings"
    GIT_DIFF_OPTS=-u3
    export GIT_DIFF_OPTS
    rec step "$WORK" ABC-1 implementation --size M
    unset GIT_DIFF_OPTS
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    has "file and line are printed" "$ERR" "conf.txt:3"
}

t_pc_hunk_the_scan_cannot_follow_stops_the_push() {
    local tip
    new_case pc_hunk
    init_demo
    commit_file conf.txt "$(printf 'a\nb\nc\nd')" "feat: settings"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 0
    tip=$(origin_tip me/abc-1)
    commit_file conf.txt "$(printf 'a\nb\ntoken=%s\nc\nd' "$K_GH")" "feat: more settings"
    # A copy of the script that does not clear the variable, to reach the scan
    # with context lines in the diff.
    eq "the script clears the variable in one line of its own" 1 "$(grep -c '^unset GIT_DIFF_OPTS$' "$BIN/record.sh")"
    grep -v '^unset GIT_DIFF_OPTS$' "$BIN/record.sh" >"$BIN/record.sh.tmp"
    mv "$BIN/record.sh.tmp" "$BIN/record.sh"
    GIT_DIFF_OPTS=-u3
    export GIT_DIFF_OPTS
    rec step "$WORK" ABC-1 implementation --size M
    unset GIT_DIFF_OPTS
    if [ "$RC" -eq 0 ]; then fail "a diff the scan cannot follow must stop the push"; fi
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    hasnt "matched text is not printed" "$OUT$ERR" "$K_GH"
}

t_pc_two_byte_text_file() {
    local tip
    new_case pc_utf16
    init_demo
    tip=$(origin_tip me/abc-1)
    printf 'a=1\ntoken=%s\n' "$K_GH" | iconv -f UTF-8 -t UTF-16LE >"$WORK/wide.txt"
    ne "the file is written with two bytes a character" "" "$(LC_ALL=C tr -d '\000' <"$WORK/wide.txt" | grep -F -- "$K_GH")"
    eq "so the key is not in it as plain bytes" 0 "$(grep -acF -- "$K_GH" "$WORK/wide.txt")"
    g add wide.txt
    g commit -q -m "feat: a file from another editor"
    rec step "$WORK" ABC-1 implementation --size M
    rc_is 4
    eq "nothing pushed" "$tip" "$(origin_tip me/abc-1)"
    has "file and line are printed" "$ERR" "wide.txt:2"
}

run_cases
