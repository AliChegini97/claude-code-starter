#!/bin/bash
# record.sh - the one writer of ship-issue run records.
#
#   record.sh init   <worktree> <id> --base <branch>
#   record.sh step   <worktree> <id> <step> [<state>] --size S|M|L [--flags a,b]
#                    [--counts <file>] [--pr <number-or-url>]
#   record.sh base   <worktree> <id>
#   record.sh finish <worktree> <id>
#   record.sh escape <worktree> <id> --lens <role> --found-by <word> --origin <id>
#
# Exit codes: 0 done; 1 a command it ran failed (git, the file system, the
# network); 2 usage or refusal before any write; 3 the remote branch diverged;
# 4 the push check hit; 5 a merge conflict is left for the caller (base).
#
# On stdout, one "key=value" per line, and nothing else:
#   init    folder= dir= code_pathspec= code_head= last= [base_has_records=]
#   step    code_head= pushed=
#   base    base_tip= code_head=
#   finish  backup= removed= code_head= pushed=   or the line "nothing to do"
#   escape  last=
# Everything else goes to stderr. A refusal is one line that starts with
# "record.sh: refused:" and says why and what to do.
#
# Only the main session runs this script. It is the only thing that commits
# record files and pushes during a run, and no hook looks inside it, so:
#   - it takes a work tree path, an issue id and fixed keywords, never prose;
#   - every git call names the work tree, so the caller's cwd does not matter;
#   - it pushes to "origin" with one fixed refspec per push and passes no
#     argument of its caller through to git;
#   - it never forces a push, never rewrites a pushed commit and never sets
#     an author.
#
# A command that stopped with exit 1 or 4 is run again as it was, once what
# stopped it is fixed: a step then has its ledger lines once, an init ends
# what it began, a finish goes on from the backup it pushed. A commit that
# did not happen leaves nothing of the folder staged. The one commit this
# script ever undoes is the record commit the same run has just made, when
# the push check stops that run. A record commit that origin did not take
# stays local and goes out with the next push. The same step given again at
# the same code head adds nothing to the ledger.
#
# Needs git and the usual POSIX tools. Written for bash 3.2 and BSD userland
# (macOS): no associative arrays, no mapfile, no GNU-only flags. JSON is
# written with printf. python3 is used only to run collect.py, and a missing
# or failing collector never fails a command.

set -u
LC_ALL=C
export LC_ALL
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
# The push check reads git's diff output: nothing from the caller's
# environment may change its shape.
unset GIT_DIFF_OPTS
GIT_OPTIONAL_LOCKS=0
export GIT_OPTIONAL_LOCKS

PROG=record.sh
CANDIDATES=".ship ship-records .ship-records"
STEPS="start brief design-review plan implementation review fixes ship rework"
GATE_STEPS="start plan ship"
GATE_STATES="shown answered passed"
ROLES="brief design-review implementer review review-correctness review-tests review-failure fix rework-review cleanup"
ID_RE='^[A-Za-z0-9][A-Za-z0-9.-]*$'
WORD_RE='^[A-Za-z0-9][A-Za-z0-9._-]*$'
PR_RE='^(0|[1-9][0-9]*|https?://[A-Za-z0-9._~/-]+)$'
DEFAULT_MAX_BYTES=5000000

CMD=""
WT=""
ID_ARG=""
ID=""
BRANCH=""
BASE=""
BASE_TIP=""
FOLDER=""
LEDGER=""
INIT_BRANCH=""
INIT_BASE=""
REMOTE_TIP=""
LS_SHA=""
TMP_DIR=""
MADE=""          # a record commit this run made and has not pushed yet
LEDGER_BACK=""   # the ledger as it was before this run added lines to it
DEFAULT_BRANCH=""

# ------------------------------------------------------------------ output

note() {
    printf '%s: %s\n' "$PROG" "$*" >&2
}

refuse() {        # exit 2: nothing has been written
    printf '%s: refused: %s\n' "$PROG" "$*" >&2
    exit 2
}

die() {           # exit 1: something this script ran has failed
    # Ledger lines this run added and did not get into a commit are taken
    # out again, so that running the command again writes them once.
    if [ -n "$LEDGER_BACK" ] && [ -z "$MADE" ] && [ -f "$LEDGER_BACK" ] && [ -n "$LEDGER" ]; then
        cat "$LEDGER_BACK" >"$LEDGER" 2>/dev/null
    fi
    LEDGER_BACK=""
    printf '%s: failed: %s\n' "$PROG" "$*" >&2
    exit 1
}

usage() {
    refuse "usage: $PROG init|step|base|finish|escape <worktree> <id> [...]: ${1:-see the top of the script for each command}"
}

cleanup() {
    if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then rm -rf "$TMP_DIR"; fi
    TMP_DIR=""
}
trap cleanup EXIT

make_tmp() {      # sets TMP_DIR to a folder of this run, removed on exit
    if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then return 0; fi
    TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/record-sh.XXXXXX") || die "cannot create a temporary folder"
}

# ------------------------------------------------------------------ small tools

gw() {            # git in the work tree, whatever the caller's cwd is
    git -C "$WT" "$@"
}

lower() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

in_list() {       # in_list <word> <space separated list>
    local w
    for w in $2; do
        if [ "$w" = "$1" ]; then return 0; fi
    done
    return 1
}

json_escape() {   # the text of a JSON string, without the quotes
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    s=${s//$'\t'/\\t}
    printf '%s' "$s" | tr -d '\000-\037\177'
}

now_utc() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

plain_ref_name() { # a branch name this script can write into JSON and a refspec
    case "$1" in
        "" | -* | *[\"\\]* | *[[:cntrl:]]* | *[[:space:]]*) return 1 ;;
    esac
    git check-ref-format "refs/heads/$1" >/dev/null 2>&1
}

script_dir() {    # the folder that really holds this script (symlinks resolved)
    local src=${BASH_SOURCE[0]} dir
    while [ -L "$src" ]; do
        dir=$(cd -P "$(dirname "$src")" && pwd -P) || return 1
        src=$(readlink "$src")
        case "$src" in /*) ;; *) src=$dir/$src ;; esac
    done
    (cd -P "$(dirname "$src")" && pwd -P)
}

skill_version() {
    local dir v
    dir=$(script_dir) || { printf 'unknown'; return 0; }
    v=$(git -C "$dir" describe --always --dirty 2>/dev/null) || v=""
    printf '%s' "${v:-unknown}"
}

session_id() {
    printf '%s' "${CLAUDE_CODE_SESSION_ID:-unknown}"
}

code_head() {     # the last commit that touches anything outside the folder
    local sha
    sha=$(gw log -1 --format=%H HEAD -- . ":(exclude)$FOLDER" 2>/dev/null) || sha=""
    if [ -z "$sha" ]; then sha=$(gw rev-parse HEAD); fi
    printf '%s' "$sha"
}

tree_clean() {    # no staged or unstaged change to a tracked file
    [ -z "$(gw status --porcelain --untracked-files=no 2>/dev/null)" ]
}

# ------------------------------------------------------------------ the work tree and its state

resolve_worktree() { # <path given>: it must be the top of a git work tree
    local given=$1 phys top
    if [ -z "$given" ] || [ ! -d "$given" ]; then
        refuse "the path given is not the top of a git work tree: pass the work tree's root folder"
    fi
    phys=$(cd "$given" 2>/dev/null && pwd -P) || refuse "the path given is not the top of a git work tree: pass the work tree's root folder"
    top=$(git -C "$phys" rev-parse --show-toplevel 2>/dev/null) || top=""
    if [ -n "$top" ]; then top=$(cd "$top" 2>/dev/null && pwd -P) || top=""; fi
    if [ -z "$top" ] || [ "$top" != "$phys" ]; then
        refuse "the path given is not the top of a git work tree: pass the work tree's root folder"
    fi
    WT=$phys
    gw rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1 ||
        refuse "this work tree has no commit yet: commit something first"
}

git_path() {      # absolute path of a file in this work tree's git dir
    local p
    p=$(gw rev-parse --git-path "$1") || return 1
    case "$p" in /*) ;; *) p=$WT/$p ;; esac
    printf '%s' "$p"
}

same_name() {     # two branch names that are equal, or differ only in case
    [ "$(lower "$1")" = "$(lower "$2")" ]
}

check_repo_state() { # refusals that need no ledger; sets BRANCH
    local ref default twin
    if [ -e "$(git_path rebase-merge)" ] || [ -e "$(git_path rebase-apply)" ]; then
        refuse "a rebase is in progress: finish or abort it, then run this again"
    fi
    if [ -e "$(git_path MERGE_HEAD)" ]; then
        refuse "a merge is in progress: commit or abort it, then run this again"
    fi
    if [ -e "$(git_path CHERRY_PICK_HEAD)" ]; then
        refuse "a cherry-pick is in progress: finish or abort it, then run this again"
    fi
    if [ -e "$(git_path REVERT_HEAD)" ]; then
        refuse "a revert is in progress: finish or abort it, then run this again"
    fi
    ref=$(gw symbolic-ref -q HEAD) || ref=""
    case "$ref" in
        refs/heads/?*) BRANCH=${ref#refs/heads/} ;;
        *) refuse "HEAD is detached: switch to the issue's branch, then run this again" ;;
    esac
    plain_ref_name "$BRANCH" ||
        refuse "the branch name has a character this script does not write (quote, backslash, space): rename the branch"
    case "$(lower "$BRANCH")" in
        records/*) refuse "$BRANCH is a backup branch: records go on the issue's own branch, switch to it" ;;
    esac
    # Names are compared without case: on a file system that does not tell
    # Main from main, HEAD can name the default branch in another spelling,
    # and a commit made there lands on the default branch.
    default=$(gw symbolic-ref -q refs/remotes/origin/HEAD) || default=""
    if [ -n "$default" ]; then
        if same_name "$BRANCH" "${default#refs/remotes/origin/}"; then
            refuse "$BRANCH is the default branch: records go on the issue's own branch, switch to it"
        fi
    else
        # origin/HEAD is not set in this clone: treat the usual names as the
        # default. init also asks origin (check_default_on_origin).
        case "$(lower "$BRANCH")" in
            main | master) refuse "$BRANCH is the default branch: records go on the issue's own branch, switch to it" ;;
        esac
    fi
    twin=$(gw for-each-ref --format='%(objectname) %(refname)' refs/heads 2>/dev/null |
        awk -v b="refs/heads/$BRANCH" -v sha="$(gw rev-parse -q --verify HEAD)" \
            '$1 == sha && $2 != b && tolower($2) == tolower(b) { print substr($2, 12); exit }')
    if [ -n "$twin" ]; then
        refuse "HEAD names this branch $BRANCH and the local branch $twin, at the same commit, differs from it only in case (a file system that does not tell the two names apart keeps them as one branch): switch to $twin by its exact name, then run this again"
    fi
}

origin_default() { # sets DEFAULT_BRANCH from this clone's origin/HEAD, else by asking origin; 1 when origin cannot be read
    local ref out
    DEFAULT_BRANCH=""
    ref=$(gw symbolic-ref -q refs/remotes/origin/HEAD) || ref=""
    if [ -n "$ref" ]; then
        DEFAULT_BRANCH=${ref#refs/remotes/origin/}
        return 0
    fi
    out=$(gw ls-remote --symref origin HEAD 2>/dev/null) || return 1
    DEFAULT_BRANCH=$(printf '%s\n' "$out" |
        awk '$1 == "ref:" && $3 == "HEAD" && index($2, "refs/heads/") == 1 { print substr($2, 12); exit }')
    return 0
}

check_default_on_origin() { # for init: the default branch as origin itself names it
    origin_default || die "cannot read origin (git ls-remote)"
    if [ -n "$DEFAULT_BRANCH" ] && same_name "$BRANCH" "$DEFAULT_BRANCH"; then
        refuse "$BRANCH is the default branch on origin: records go on the issue's own branch, switch to it"
    fi
}

require_origin() {
    gw config --get remote.origin.url >/dev/null 2>&1 ||
        refuse "this clone has no remote named origin: add it, then run this again"
}

# ------------------------------------------------------------------ the folder, the issue, the ledger

folder_at_head() { # sets FOLDER to the candidate that holds */ledger.jsonl at HEAD
    local c
    for c in $CANDIDATES; do
        if gw ls-tree -r --name-only HEAD -- "$c" 2>/dev/null |
            awk -F/ -v c="$c" 'NF == 3 && $1 == c && $3 == "ledger.jsonl" { found = 1 } END { exit !found }'; then
            FOLDER=$c
            return 0
        fi
    done
    return 1
}

folder_on_disk() { # an init whose commit failed: the ledger is on disk only
    local c f
    for c in $CANDIDATES; do
        for f in "$WT/$c"/*/ledger.jsonl; do
            if [ -f "$f" ] && head -n 1 "$f" | grep -q '^{"v":1,"type":"init",'; then
                FOLDER=$c
                return 0
            fi
        done
    done
    return 1
}

find_folder() {
    FOLDER=""
    folder_at_head || folder_on_disk
}

resolve_id() {    # sets ID: an existing issue folder that equals ID_ARG without case, else ID_ARG
    local want name
    want=$(lower "$ID_ARG")
    ID=$ID_ARG
    while IFS= read -r name; do
        [[ "$name" =~ $ID_RE ]] || continue
        if [ "$(lower "$name")" = "$want" ]; then
            ID=$name
            return 0
        fi
    done <<EOF
$(gw ls-tree --name-only HEAD -- "$FOLDER/" 2>/dev/null | sed 's|^.*/||')
$(ls -A "$WT/$FOLDER" 2>/dev/null)
EOF
    return 0
}

parse_init_line() { # <line>: sets INIT_BRANCH and INIT_BASE, or returns 1
    local line=$1 re
    re='^{"v":1,"type":"init","ts":"[^"]*","issue":"[^"]*","branch":"\([^"]*\)","base":"\([^"]*\)","folder":"[^"]*",.*$'
    INIT_BRANCH=$(printf '%s\n' "$line" | sed -n "s/$re/\\1/p")
    INIT_BASE=$(printf '%s\n' "$line" | sed -n "s/$re/\\2/p")
    [ -n "$INIT_BRANCH" ] && [ -n "$INIT_BASE" ] && plain_ref_name "$INIT_BRANCH" && plain_ref_name "$INIT_BASE"
}

ledger_has_init() {
    [ -f "$LEDGER" ] && head -n 1 "$LEDGER" | grep -q '^{"v":1,"type":"init",'
}

check_no_links() { # the folder, the issue folder and the ledger must be real
    local path rel
    for path in "$WT/$FOLDER" "$WT/$FOLDER/$ID" "$WT/$FOLDER/$ID/ledger.jsonl"; do
        if [ -L "$path" ]; then
            rel=${path#"$WT"/}
            refuse "$rel is a symbolic link: records are written to real files only, replace it"
        fi
    done
}

check_issue_branch() { # the branch rules that come from the issue's init line
    if same_name "$BRANCH" "$INIT_BASE"; then
        refuse "$BRANCH is the base branch of $ID: records go on the issue's own branch, switch to it"
    fi
    if [ "$BRANCH" != "$INIT_BRANCH" ]; then
        refuse "$ID was started on branch $INIT_BRANCH and this is $BRANCH: switch to $INIT_BRANCH, then run this again"
    fi
}

check_ledger_present() { # a ledger that HEAD holds must be in the work tree too
    if [ ! -f "$LEDGER" ] && gw cat-file -e "HEAD:$FOLDER/$ID/ledger.jsonl" 2>/dev/null; then
        refuse "$FOLDER/$ID/ledger.jsonl is committed but missing from the work tree: restore it with git (git checkout HEAD -- $FOLDER/$ID), then run this again"
    fi
}

check_out_not_committed() { # out/ is never committed: refuse while HEAD holds a file under one
    local first q
    first=$(gw ls-tree -r --name-only HEAD -- "$FOLDER" 2>/dev/null |
        awk '{ n = split($0, p, "/"); for (i = 2; i < n; i++) if (p[i] == "out") { print; exit } }')
    if [ -z "$first" ]; then return 0; fi
    q=$(printf '%q' "$WT")
    printf '%s: refused: %s is committed, and a file under out/ is never committed (a record commit would carry its new content to origin): take the out/ files out of the branch with the commands below, with nothing else staged, then run this again\n' \
        "$PROG" "$first" >&2
    printf "    git -C %s rm -r -q --cached -- ':(glob)%s/**/out/**'\n" "$q" "$FOLDER" >&2
    printf "    git -C %s commit -q -m 'records: take out/ files out of the branch'\n" "$q" >&2
    exit 2
}

load_issue() {    # for step, base, escape: the issue must have been started here
    find_folder || refuse "no records folder here: run '$PROG init <worktree> <id> --base <branch>' first"
    resolve_id
    LEDGER=$WT/$FOLDER/$ID/ledger.jsonl
    check_no_links
    check_ledger_present
    ledger_has_init || refuse "no ledger for $ID in $FOLDER/: run '$PROG init <worktree> $ID --base <branch>' first"
    parse_init_line "$(head -n 1 "$LEDGER")" ||
        refuse "the first line of $FOLDER/$ID/ledger.jsonl is not an init line this script wrote: restore the file from git"
    check_issue_branch
    BASE=$INIT_BASE
}

ledger_append() { # <one JSON line>
    if [ -s "$LEDGER" ] && [ -n "$(tail -c 1 "$LEDGER")" ]; then
        printf '\n' >>"$LEDGER" || die "cannot write $LEDGER"
    fi
    printf '%s\n' "$1" >>"$LEDGER" || die "cannot write $LEDGER"
}

# ------------------------------------------------------------------ gate key, marker, local exclude

key_path() {
    printf '%s/.plans/%s.md' "$WT" "${BRANCH##*/}"
}

marker_path() {
    printf '%s/.plans/%s.approved' "$WT" "${BRANCH##*/}"
}

check_key_is_ours() { # refuse to overwrite a key file that holds something else
    local key lines
    key=$(key_path)
    if [ ! -e "$key" ] && [ ! -L "$key" ]; then return 0; fi
    if [ ! -f "$key" ] || [ -L "$key" ]; then
        refuse ".plans/${BRANCH##*/}.md is not a plain file: move it away, then run this again"
    fi
    if [ ! -s "$key" ]; then return 0; fi
    lines=$(wc -l <"$key" | tr -d ' ')
    if [ "$lines" -le 1 ] && head -n 1 "$key" | grep -q '^brief: '; then return 0; fi
    refuse ".plans/${BRANCH##*/}.md holds something other than the one-line gate key: move its text into the issue's brief.md and delete it, then run this again"
}

write_key_and_drop_marker() {
    mkdir -p "$WT/.plans" || die "cannot create $WT/.plans"
    printf 'brief: %s/%s/brief.md\n' "$FOLDER" "$ID" >"$(key_path)" || die "cannot write the gate key"
    rm -f -- "$(marker_path)"
}

ensure_exclude() { # list the folder and .plans/ in the clone's info/exclude
    local common file line
    common=$(gw rev-parse --git-common-dir) || die "cannot find the git dir"
    case "$common" in /*) ;; *) common=$WT/$common ;; esac
    file=$common/info/exclude
    mkdir -p "$common/info" || die "cannot create $common/info"
    for line in "$FOLDER/" ".plans/"; do
        if [ -f "$file" ] && grep -Fxq -- "$line" "$file"; then continue; fi
        if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then printf '\n' >>"$file"; fi
        printf '%s\n' "$line" >>"$file" || die "cannot write $file"
    done
}

# ------------------------------------------------------------------ picking a folder

pick_folder() {   # sets FOLDER to the first candidate neither present nor ignored
    local c probe xf rc name
    make_tmp
    probe=$TMP_DIR/probe
    # A path under the candidate that only a rule for the folder itself (or
    # for everything in it) can match. A file pattern of the repo, such as
    # one for the ledger's own extension, does not make the folder ignored:
    # the nested ignore file and "git add -f" take care of those.
    name=rsprobe/rsprobe
    git init -q "$probe" >/dev/null 2>&1 || die "cannot create a temporary git dir"
    xf=$(gw config --path --get core.excludesFile 2>/dev/null) || xf=""
    FOLDER=""
    for c in $CANDIDATES; do
        if [ -e "$WT/$c" ] || [ -L "$WT/$c" ]; then continue; fi
        if [ -n "$(gw ls-files -- "$c" | head -n 1)" ]; then continue; fi
        if [ -n "$(gw ls-tree --name-only HEAD -- "$c" | head -n 1)" ]; then continue; fi
        # Ask a git dir of its own, so that the clone's info/exclude (where
        # init lists the folder) is not read: only the repo's ignore files
        # and the user's own ignore file count.
        if [ -n "$xf" ]; then
            git -C "$WT" -c "core.excludesFile=$xf" --git-dir="$probe/.git" --work-tree="$WT" \
                check-ignore -q -- "$c/$name" >/dev/null 2>&1
            rc=$?
        else
            git -C "$WT" --git-dir="$probe/.git" --work-tree="$WT" \
                check-ignore -q -- "$c/$name" >/dev/null 2>&1
            rc=$?
        fi
        if [ "$rc" -eq 0 ]; then continue; fi
        if [ "$rc" -ne 1 ]; then die "git check-ignore failed for $c"; fi
        FOLDER=$c
        break
    done
    rm -rf "$probe"
    [ -n "$FOLDER" ]
}

# ------------------------------------------------------------------ origin

ls_remote() {     # <full ref name>: sets LS_SHA to origin's sha for it, or to ""
    local out rc
    LS_SHA=""
    out=$(gw ls-remote --exit-code origin "$1" 2>/dev/null)
    rc=$?
    if [ "$rc" -eq 2 ]; then return 0; fi
    if [ "$rc" -ne 0 ]; then die "cannot read origin (git ls-remote exit $rc)"; fi
    LS_SHA=$(printf '%s\n' "$out" | awk -v r="$1" '$2 == r { print $1; exit }')
    return 0
}

sync_branch() {   # fetch the branch; fast-forward when strictly behind and clean; else exit 3
    local head
    REMOTE_TIP=""
    ls_remote "refs/heads/$BRANCH"
    if [ -z "$LS_SHA" ]; then return 0; fi
    gw fetch -q --no-tags origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" >/dev/null 2>&1 ||
        die "cannot fetch $BRANCH from origin"
    REMOTE_TIP=$(gw rev-parse -q --verify "refs/remotes/origin/$BRANCH^{commit}") ||
        die "cannot read origin's $BRANCH after the fetch"
    head=$(gw rev-parse HEAD)
    if gw merge-base --is-ancestor "$REMOTE_TIP" "$head"; then return 0; fi
    if gw merge-base --is-ancestor "$head" "$REMOTE_TIP" && tree_clean; then
        if gw merge -q --ff-only "$REMOTE_TIP" >/dev/null 2>&1; then return 0; fi
    fi
    printf '%s: remote diverged: local %s, origin %s\n' "$PROG" "$head" "$REMOTE_TIP" >&2
    printf '%s: nothing was written. Bring the two together (commit or stash local changes, then merge origin/%s), then run this again\n' \
        "$PROG" "$BRANCH" >&2
    exit 3
}

fetch_base() {    # sets BASE_TIP; returns 1 when origin has no such branch
    BASE_TIP=""
    ls_remote "refs/heads/$BASE"
    if [ -z "$LS_SHA" ]; then return 1; fi
    gw fetch -q --no-tags origin "+refs/heads/$BASE:refs/remotes/origin/$BASE" >/dev/null 2>&1 ||
        die "cannot fetch $BASE from origin"
    BASE_TIP=$(gw rev-parse -q --verify "refs/remotes/origin/$BASE^{commit}") ||
        die "cannot read origin's $BASE after the fetch"
    return 0
}

push_branch() {   # the one refspec this script pushes for the work branch
    gw push -q --no-follow-tags --no-recurse-submodules origin "refs/heads/$BRANCH:refs/heads/$BRANCH" >&2 ||
        die "origin did not take the push of $BRANCH: the commit stays local; run the command again once origin accepts it"
}

# ------------------------------------------------------------------ the collector

run_collector() { # best effort: nothing here can fail a command
    local dir py
    dir=$(script_dir) || return 0
    py=$dir/collect.py
    if [ ! -f "$py" ]; then
        note "collect.py is not beside $PROG: usage not collected"
        return 0
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        note "python3 not found: usage not collected"
        return 0
    fi
    # -I: standard library only, nothing from the caller's Python environment.
    # -B: leave no __pycache__ beside the scripts.
    python3 -I -B "$py" --dir "$WT/$FOLDER/$ID" </dev/null >&2 ||
        note "collect.py failed: usage not collected this time"
    return 0
}

# ------------------------------------------------------------------ record commits

head_on_origin() { # true when origin's copy of the work branch, as last fetched, holds HEAD
    local tip
    tip=$(gw rev-parse -q --verify "refs/remotes/origin/$BRANCH^{commit}" 2>/dev/null) || return 1
    gw merge-base --is-ancestor HEAD "$tip"
}

undo_made_commit() {
    # The push check stopped this run. The record commit this same run made
    # a moment ago is undone, so that a line taken out of a record file is in
    # no commit, and the ledger lines this run added are taken out. Nothing
    # else is ever undone: not a commit of an earlier run, not a commit that
    # is no longer HEAD. The record files stay in the work tree.
    if [ -n "$MADE" ] && [ "$(gw rev-parse HEAD)" = "$MADE" ]; then
        if gw reset -q --soft "$MADE^" >/dev/null 2>&1; then unstage_folder; fi
    fi
    MADE=""
    if [ -n "$LEDGER_BACK" ] && [ -f "$LEDGER_BACK" ] && [ -n "$LEDGER" ]; then
        cat "$LEDGER_BACK" >"$LEDGER" 2>/dev/null
    fi
    LEDGER_BACK=""
}

unstage_folder() { # after a commit that did not happen: leave nothing of the folder staged
    gw reset -q -- "$FOLDER" >/dev/null 2>&1 || true
}

commit_folder() { # <subject>: commit the folder and nothing else; 1 when there is nothing to commit
    local subject=$1 left
    # A commit that does not happen leaves nothing of the folder staged: the
    # next code commit, even one staged by path, would carry the record files.
    if [ -d "$WT/$FOLDER" ]; then
        if ! gw add -f -- "$FOLDER" ":(exclude,glob)$FOLDER/**/out/**" >&2; then
            unstage_folder
            die "git add failed for $FOLDER/: nothing was committed"
        fi
    fi
    # out/ is never committed, even when something staged it by force. (A
    # file under out/ that HEAD already holds is refused before any write,
    # see check_out_not_committed.)
    if ! gw rm -r -q --cached --ignore-unmatch -- ":(glob)$FOLDER/**/out/**" >/dev/null 2>&1; then
        unstage_folder
        die "cannot unstage the out/ folders under $FOLDER/"
    fi
    left=$(gw ls-files -o -- "$FOLDER" |
        awk '{ n = split($0, p, "/"); skip = 0; for (i = 2; i < n; i++) if (p[i] == "out") skip = 1; if (!skip) print }')
    if [ -n "$left" ]; then
        printf '%s: these files under %s/ could not be staged:\n%s\n' "$PROG" "$FOLDER" "$left" >&2
        unstage_folder
        die "a record file is still untracked: nothing was committed"
    fi
    if gw diff --cached --quiet HEAD -- "$FOLDER"; then return 1; fi
    if ! gw commit -q -m "$subject" -- "$FOLDER" >&2; then
        unstage_folder
        die "git commit failed for $FOLDER/: nothing was committed or pushed, and nothing under $FOLDER/ is left staged; run the command again once git commit works"
    fi
    MADE=$(gw rev-parse HEAD)
    return 0
}

# ------------------------------------------------------------------ a commit that mixes records and code

check_mixed_commits() { # refuse when a local non-merge commit touches the folder and code
    local last c set_not later merges q commits
    set_not=""
    if [ -n "$REMOTE_TIP" ]; then set_not="$set_not $REMOTE_TIP"; fi
    if gw rev-parse -q --verify "refs/remotes/origin/$BASE" >/dev/null 2>&1; then
        set_not="$set_not refs/remotes/origin/$BASE"
    fi
    # shellcheck disable=SC2086
    last=$(gw log --format='%H %s' HEAD --not $set_not 2>/dev/null |
        awk '{ if (substr($2, 1, 8) == "records(") { print $1; exit } }')
    if [ -n "$last" ]; then set_not="$set_not $last"; fi
    # shellcheck disable=SC2086
    commits=$(gw rev-list --no-merges HEAD --not $set_not) || die "cannot list the local commits"
    for c in $commits; do
        if [ -z "$(gw diff-tree --root --no-commit-id --name-only -r "$c" -- "$FOLDER" | head -n 1)" ]; then continue; fi
        if [ -z "$(gw diff-tree --root --no-commit-id --name-only -r "$c" -- . ":(exclude)$FOLDER" | head -n 1)" ]; then continue; fi
        q=$(printf '%q' "$WT")
        later=$(gw rev-list --count "$c..HEAD")
        merges=$(gw rev-list --count --merges "$c..HEAD")
        if [ "$merges" -ne 0 ] || [ -z "$(gw rev-list --parents -n 1 "$c" | awk '{ print $2 }')" ]; then
            printf '%s: refused: commit %s touches both %s/ and code, and it cannot be split with a reset: it is still local, so rewrite it by hand into a code commit that leaves %s/ out, then run this again\n' \
                "$PROG" "$c" "$FOLDER" "$FOLDER" >&2
            exit 2
        fi
        if [ "$later" -eq 0 ]; then
            printf '%s: refused: commit %s touches both %s/ and code: it is still local, split it with the commands below, then run this again\n' \
                "$PROG" "$c" "$FOLDER" >&2
        else
            printf '%s: refused: commit %s touches both %s/ and code: it is still local, split it with the commands below (they fold the %s later local commits into the one code commit), then run this again\n' \
                "$PROG" "$c" "$FOLDER" "$later" >&2
        fi
        printf '    git -C %s reset -q --soft %s^\n' "$q" "$c" >&2
        printf '    git -C %s reset -q -- %s\n' "$q" "$FOLDER" >&2
        printf '    git -C %s commit -q --reuse-message=%s\n' "$q" "$c" >&2
        exit 2
    done
}

# ------------------------------------------------------------------ the push check

# Reads a unified diff made with -U0 and prints "kind<TAB>path<TAB>line" for
# every added line that holds one of the key formats. The matched text is
# never printed. The patterns are built from pieces so that this file does
# not match them itself. A hunk that holds anything but its added and removed
# lines (a context line: the diff was not made with -U0) cannot be followed,
# and prints the scan-error line instead of being skipped.
SCAN_AWK='
function rep(s, n,   r) { r = ""; while (n-- > 0) r = r s; return r }
BEGIN {
    an = "[A-Za-z0-9]"
    d5 = rep("-", 5)
    re[1] = d5 "BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?" d5
    kind[1] = "private-key"
    re[2] = "(^|[^A-Za-z0-9])(AKIA|ASIA)" rep("[A-Z0-9]", 16) "([^A-Za-z0-9]|$)"
    kind[2] = "aws-key-id"
    re[3] = "gh[pousr]_" rep(an, 36)
    kind[3] = "github-token"
    re[4] = "github_pat_" rep("[A-Za-z0-9_]", 22)
    kind[4] = "github-token"
    re[5] = "xox[abeoprs]-" rep("[A-Za-z0-9-]", 10)
    kind[5] = "slack-token"
    re[6] = "sk-ant-" rep("[A-Za-z0-9_-]", 20)
    kind[6] = "anthropic-key"
    nre = 6
    oldleft = 0
    newleft = 0
    file = "?"
}
{
    if (oldleft > 0 || newleft > 0) {
        c = substr($0, 1, 1)
        if (c == "+" && newleft > 0) {
            text = substr($0, 2)
            for (i = 1; i <= nre; i++) if (text ~ re[i]) print kind[i] "\t" file "\t" line
            newleft--
            line++
            next
        }
        if (c == "-" && oldleft > 0) { oldleft--; next }
        if (c == "\\") next
        print "scan-error\t-\t0"
        oldleft = 0
        newleft = 0
    }
    if (substr($0, 1, 3) == "@@ ") {
        split($0, f, " ")
        o = substr(f[2], 2)
        w = substr(f[3], 2)
        if (split(o, t, ",") == 2) oldleft = t[2] + 0; else oldleft = 1
        if (split(w, t, ",") == 2) { line = t[1] + 0; newleft = t[2] + 0 } else { line = w + 0; newleft = 1 }
        next
    }
    if (substr($0, 1, 4) == "+++ ") {
        file = substr($0, 5)
        sub(/\t$/, "", file)
        if (substr(file, 1, 2) == "b/") file = substr(file, 3)
        else if (substr(file, 1, 3) == "\"b/") file = "\"" substr(file, 4)
        next
    }
}
'

# Reads "git diff --raw" lines and prints the added files whose name is an
# environment file.
ENV_AWK='
{
    split($1, m, " ")
    if (m[5] != "A") next
    p = $2
    if (p ~ /^".*"$/) p = substr(p, 2, length(p) - 2)
    n = split(p, parts, "/")
    b = parts[n]
    if (b == ".env" || (b ~ /^\.env\./ && b != ".env.example" && b != ".env.sample" && b != ".env.template" && b != ".env.dist"))
        print "env-file\t" $2 "\t0"
}
'

# A scan that could not run prints this line, and the push check then stops:
# a check that cannot read a commit must never let it through.
SCAN_ERROR="scan-error	-	0"

scan_diff() {     # <from> <to>: hits in what <to> adds over <from>
    local from=$1 to=$2 raw max
    max=${SHIP_RECORDS_MAX_BYTES:-$DEFAULT_MAX_BYTES}
    case "$max" in
        "" | *[!0-9]*) max=$DEFAULT_MAX_BYTES ;;
    esac
    if ! raw=$(gw diff --raw --no-abbrev --no-renames "$from" "$to" --); then
        printf '%s\n' "$SCAN_ERROR"
        return 0
    fi
    if [ -n "$raw" ]; then
        printf '%s\n' "$raw" | awk -F'\t' "$ENV_AWK"
        case "${PIPESTATUS[*]}" in "0 0") ;; *) printf '%s\n' "$SCAN_ERROR" ;; esac
        printf '%s\n' "$raw" |
            awk -F'\t' '{ split($1, m, " "); if ((m[5] == "A" || m[5] == "M" || m[5] == "T") && m[2] != "160000") print m[4] " " $2 }' |
            gw cat-file --batch-check='%(objecttype) %(objectsize) %(rest)' |
            awk -v max="$max" '$1 == "blob" && ($2 + 0) > (max + 0) { sub(/^[^ ]+ [^ ]+ /, ""); print "large-file\t" $0 "\t0" }'
        case "${PIPESTATUS[*]}" in "0 0 0 0") ;; *) printf '%s\n' "$SCAN_ERROR" ;; esac
    fi
    # --text: a file that git would call binary (by its content, or by a
    # "-diff" or "binary" attribute) is printed line by line like any other.
    # The NUL bytes are dropped, so text stored with two bytes a character is
    # read as well, and no line is cut short at a NUL.
    gw diff --no-ext-diff --no-textconv --no-color --no-renames --no-relative --text \
        --src-prefix=a/ --dst-prefix=b/ --submodule=short --inter-hunk-context=0 -U0 \
        "$from" "$to" -- | tr -d '\000' | awk "$SCAN_AWK"
    case "${PIPESTATUS[*]}" in "0 0 0") ;; *) printf '%s\n' "$SCAN_ERROR" ;; esac
    return 0
}

scan_commit() {   # <sha>: hits in what this commit adds over every one of its parents
    local c=$1 parents p hits keep next empty
    if ! parents=$(gw rev-list --parents -n 1 "$c"); then
        printf '%s\n' "$SCAN_ERROR"
        return 0
    fi
    parents=$(printf '%s' "$parents" | cut -d' ' -f2-)
    if [ "$parents" = "$c" ] || [ -z "$parents" ]; then
        empty=$(gw hash-object -t tree /dev/null)
        scan_diff "$empty" "$c"
        return 0
    fi
    hits=""
    next=first
    for p in $parents; do
        keep=$(scan_diff "$p" "$c" | sort -u)
        case "$keep" in
            *scan-error*)
                printf '%s\n' "$SCAN_ERROR"
                return 0
                ;;
        esac
        if [ "$next" = first ]; then
            hits=$keep
            next=more
        else
            # A merge: keep only what is new against this parent as well.
            if ! printf '%s\n' "$keep" >"$TMP_DIR/keep"; then
                printf '%s\n' "$SCAN_ERROR"
                return 0
            fi
            hits=$(printf '%s\n' "$hits" | awk 'NR == FNR { keep[$0] = 1; next } $0 != "" && ($0 in keep)' "$TMP_DIR/keep" -)
        fi
        if [ -z "$hits" ]; then break; fi
    done
    if [ -n "$hits" ]; then printf '%s\n' "$hits"; fi
    return 0
}

push_check() {    # exit 4 when a commit that would be pushed adds a key, an env file or a large file
    local c hits found short commits
    make_tmp
    found=0
    # Every commit origin does not hold yet, under any branch, as last fetched.
    commits=$(gw rev-list --reverse HEAD --not --remotes=origin) ||
        die "the push check could not list the commits to push: nothing was pushed"
    for c in $commits; do
        hits=$(scan_commit "$c") || die "the push check could not read commit $c: nothing was pushed"
        case "$hits" in
            *scan-error*) die "the push check could not read commit $c: nothing was pushed" ;;
        esac
        if [ -z "$hits" ]; then continue; fi
        found=1
        short=$(gw rev-parse --short "$c")
        printf '%s\n' "$hits" | awk -F'\t' -v prog="$PROG" -v sha="$short" '
            $1 != "" {
                where = $2
                if ($3 + 0 > 0) where = where ":" $3
                printf "%s: push check: %s at %s (commit %s)\n", prog, $1, where, sha
            }' >&2
    done
    if [ "$found" -eq 0 ]; then return 0; fi
    undo_made_commit
    note "push check: nothing was pushed, and the record commit and ledger lines of this run were undone (the record files are as you left them). In a record file: replace the line with a file and line reference and run this again. In a code commit: rewrite that unpushed commit (do not add a commit on top), tell the owner, and run this again"
    exit 4
}

# ------------------------------------------------------------------ the counts file

# Strict reader for the --counts file. Prints "findings <role> <n> <n> <n> <n>"
# and "mutants <n> <n>" lines, or one "error <why>" line.
COUNTS_AWK='
function fail(msg) { print "error " msg; failed = 1; exit 1 }
function ws() { while (p <= n && index(" \t\r\n", substr(s, p, 1)) > 0) p++ }
function peek() { ws(); return substr(s, p, 1) }
function expect(c) { ws(); if (substr(s, p, 1) != c) fail("expected " c " at character " p); p++ }
function str(   q, c, r) {
    ws()
    if (substr(s, p, 1) != "\"") fail("expected a string at character " p)
    r = ""
    for (q = p + 1; q <= n; q++) {
        c = substr(s, q, 1)
        if (c == "\\") fail("a backslash in a string at character " q)
        if (c == "\"") { p = q + 1; return r }
        r = r c
    }
    fail("a string is not closed")
}
function num(   m, c) {
    ws()
    if (match(substr(s, p, 12), /^(0|[1-9][0-9]*)/) == 0) fail("expected a whole number, zero or more, at character " p)
    m = substr(s, p, RLENGTH)
    if (RLENGTH > 9) fail("a number is too large at character " p)
    p += RLENGTH
    c = substr(s, p, 1)
    if (c != "" && index(",}] \t\r\n", c) == 0) fail("expected a whole number at character " p)
    return m
}
function findings(   k, c, role, have, v, key) {
    expect("[")
    if (peek() == "]") { p++; return }
    while (1) {
        expect("{")
        role = ""
        split("", have)
        split("", v)
        if (peek() != "}") {
            while (1) {
                k = str()
                expect(":")
                if (k in have) fail("a key is given twice in a findings entry")
                have[k] = 1
                if (k == "role") role = str()
                else if (k == "fixed_with_test" || k == "fixed" || k == "rebutted" || k == "contested") v[k] = num()
                else fail("unknown key in a findings entry")
                c = peek()
                if (c == ",") { p++; continue }
                break
            }
        }
        expect("}")
        if (!("role" in have)) fail("a findings entry has no role")
        if (!(role in known)) fail("unknown role in a findings entry (use one of: " roles ")")
        split("fixed_with_test fixed rebutted contested", key, " ")
        for (c = 1; c <= 4; c++) if (!(key[c] in have)) fail("a findings entry has no " key[c])
        out[++nout] = "findings " role " " v["fixed_with_test"] " " v["fixed"] " " v["rebutted"] " " v["contested"]
        c = peek()
        if (c == ",") { p++; continue }
        break
    }
    expect("]")
}
function mutants(   k, c, have, v) {
    expect("{")
    split("", have)
    split("", v)
    if (peek() != "}") {
        while (1) {
            k = str()
            expect(":")
            if (k in have) fail("a key is given twice in mutants")
            have[k] = 1
            if (k == "caught" || k == "survived") v[k] = num()
            else fail("unknown key in mutants")
            c = peek()
            if (c == ",") { p++; continue }
            break
        }
    }
    expect("}")
    if (!("caught" in have)) fail("mutants has no caught")
    if (!("survived" in have)) fail("mutants has no survived")
    mline = "mutants " v["caught"] " " v["survived"]
}
BEGIN {
    nr = split(roles, r, " ")
    for (i = 1; i <= nr; i++) known[r[i]] = 1
    s = ""
    nout = 0
    mline = ""
}
{ s = s $0 "\n" }
END {
    if (failed) exit 1
    n = length(s)
    p = 1
    expect("{")
    if (peek() != "}") {
        while (1) {
            k = str()
            expect(":")
            if (k in top) fail("a key is given twice")
            top[k] = 1
            if (k == "findings") findings()
            else if (k == "mutants") mutants()
            else fail("unknown key (only findings and mutants are read)")
            c = peek()
            if (c == ",") { p++; continue }
            break
        }
    }
    expect("}")
    ws()
    if (p <= n) fail("text after the closing brace")
    for (i = 1; i <= nout; i++) print out[i]
    if (mline != "") print mline
}
'

read_counts() {   # <file>: prints the parsed lines; refuses on anything unexpected
    local file=$1 size parsed rc
    if [ ! -f "$file" ] || [ ! -r "$file" ]; then
        refuse "the --counts file cannot be read: write it first, then run this again"
    fi
    size=$(wc -c <"$file" | tr -d ' ')
    if [ "$size" -gt 65536 ]; then
        refuse "the --counts file is larger than 64 kB: it holds only counts, write it again"
    fi
    parsed=$(awk -v roles="$ROLES" "$COUNTS_AWK" "$file" 2>/dev/null)
    rc=$?
    case "$parsed" in
        "error "*) refuse "the --counts file is not as expected: ${parsed#error }: fix the file, then run this again" ;;
    esac
    if [ "$rc" -ne 0 ]; then
        refuse "the --counts file could not be read as JSON counts: fix the file, then run this again"
    fi
    printf '%s' "$parsed"
}

# ------------------------------------------------------------------ arguments

OPT_BASE=""
OPT_SIZE=""
OPT_FLAGS=""
OPT_COUNTS=""
OPT_PR=""
OPT_LENS=""
OPT_FOUND_BY=""
OPT_ORIGIN=""
SEEN_OPTS=" "
POS1=""
POS2=""
NPOS=0

parse_rest() {    # <allowed options> <max positionals> <args…>
    local allowed=$1 maxpos=$2 opt
    shift 2
    while [ $# -gt 0 ]; do
        case "$1" in
            --base | --size | --flags | --counts | --pr | --lens | --found-by | --origin)
                opt=$1
                in_list "$opt" "$allowed" || refuse "option $opt is not an option of '$CMD': it takes only:${allowed:- no option}"
                case "$SEEN_OPTS" in *" $opt "*) refuse "option $opt is given twice: give it once" ;; esac
                SEEN_OPTS="$SEEN_OPTS$opt "
                if [ $# -lt 2 ]; then refuse "option $opt needs a value: give one after it"; fi
                case "$opt" in
                    --base) OPT_BASE=$2 ;;
                    --size) OPT_SIZE=$2 ;;
                    --flags) OPT_FLAGS=$2 ;;
                    --counts) OPT_COUNTS=$2 ;;
                    --pr) OPT_PR=$2 ;;
                    --lens) OPT_LENS=$2 ;;
                    --found-by) OPT_FOUND_BY=$2 ;;
                    --origin) OPT_ORIGIN=$2 ;;
                esac
                shift 2
                ;;
            -*)
                refuse "unknown option for '$CMD': it takes only:${allowed:- no option}; nothing is passed on to git"
                ;;
            *)
                NPOS=$((NPOS + 1))
                if [ "$NPOS" -gt "$maxpos" ]; then
                    refuse "usage: one argument too many for '$CMD': see the top of the script; nothing is passed on to git"
                fi
                if [ "$NPOS" -eq 1 ]; then POS1=$1; else POS2=$1; fi
                shift
                ;;
        esac
    done
}

has_opt() {
    case "$SEEN_OPTS" in *" $1 "*) return 0 ;; esac
    return 1
}

check_id_arg() {
    [[ "$ID_ARG" =~ $ID_RE ]] ||
        refuse "that is not an issue id: use letters, digits, dash and dot, starting with a letter or digit (for example ABC-1)"
    # A folder named out/ is never committed, so it cannot be an issue's folder.
    if [ "$(lower "$ID_ARG")" = out ]; then
        refuse "that is not an issue id this script can use: out/ is the name of the folder that is never committed"
    fi
}

# ------------------------------------------------------------------ init

print_init() {    # <last ledger line or empty>
    local ids
    printf 'folder=%s\n' "$FOLDER"
    printf 'dir=%s/%s\n' "$FOLDER" "$ID"
    printf 'code_pathspec=. :(exclude)%s\n' "$FOLDER"
    printf 'code_head=%s\n' "$(code_head)"
    printf 'last=%s\n' "$1"
    if gw rev-parse -q --verify "refs/remotes/origin/$BASE" >/dev/null 2>&1; then
        ids=$(gw ls-tree -r --name-only "refs/remotes/origin/$BASE" -- "$FOLDER" 2>/dev/null |
            awk -F/ 'NF == 3 && $3 == "ledger.jsonl" { printf "%s%s", sep, $2; sep = "," }')
        if [ -n "$ids" ]; then printf 'base_has_records=%s\n' "$ids"; fi
    fi
}

find_in_backup() { # <sha>: sets B_FOLDER and B_ID when the backup holds this issue
    local sha=$1 c want name
    B_FOLDER=""
    B_ID=""
    want=$(lower "$ID_ARG")
    for c in $CANDIDATES; do
        while IFS= read -r name; do
            [[ "$name" =~ $ID_RE ]] || continue
            if [ "$(lower "$name")" = "$want" ] &&
                gw cat-file -e "$sha:$c/$name/ledger.jsonl" 2>/dev/null; then
                B_FOLDER=$c
                B_ID=$name
                return 0
            fi
        done <<EOF
$(gw ls-tree --name-only "$sha" -- "$c/" 2>/dev/null | sed 's|^.*/||')
EOF
    done
    return 1
}

issue_exists_here() { # sets FOLDER, ID, LEDGER; true when the issue has its init line
    if find_folder; then
        resolve_id
        LEDGER=$WT/$FOLDER/$ID/ledger.jsonl
        check_no_links
        check_ledger_present
        if ledger_has_init; then return 0; fi
    fi
    return 1
}

init_left_undone() { # prints "commit" or "push" when an earlier init of this issue stopped before its end
    if ! gw cat-file -e "HEAD:$FOLDER/$ID/ledger.jsonl" 2>/dev/null; then
        printf 'commit'   # its commit failed: the ledger is in the work tree only
        return 0
    fi
    case "$(gw log -1 --format=%s HEAD)" in
        "records($ID): init" | "records($ID): restore")
            if ! head_on_origin; then printf 'push'; fi   # origin did not take it
            ;;
    esac
    return 0
}

init_existing() { # <sync|nosync>: refresh the local files, change nothing in the ledger
    local undone
    parse_init_line "$(head -n 1 "$LEDGER")" ||
        refuse "the first line of $FOLDER/$ID/ledger.jsonl is not an init line this script wrote: restore the file from git"
    check_issue_branch
    BASE=$INIT_BASE
    if [ "$BASE" != "$OPT_BASE" ]; then
        note "note: $ID was started with base $BASE; --base $OPT_BASE is ignored"
    fi
    ensure_exclude
    write_key_and_drop_marker
    if [ "$1" = sync ]; then sync_branch; fi
    mkdir -p "$WT/$FOLDER/$ID/results" "$WT/$FOLDER/$ID/stops" "$WT/$FOLDER/$ID/out"
    # An init whose commit or push failed said "run the command again": this
    # is that run, and it ends what the first one began. Nothing is added to
    # the ledger.
    undone=$(init_left_undone)
    if [ -n "$undone" ]; then
        check_out_not_committed
        fetch_base || die "origin has no branch $BASE (the base on the init line of $ID): nothing was committed or pushed; check that branch on origin"
        if [ "$undone" = commit ]; then
            commit_folder "records($ID): init" || die "the init commit is empty"
        fi
        push_check
        push_branch
    fi
    print_init "$(tail -n 1 "$LEDGER")"
    exit 0
}

cmd_init() {
    local backup restore line head_before
    parse_rest "--base" 0 "$@"
    check_id_arg
    has_opt --base || refuse "init needs --base <branch>: name the branch the work was cut from"
    plain_ref_name "$OPT_BASE" || refuse "the --base value is not a branch name this script accepts: give the plain branch name, for example main"
    resolve_worktree "$WT_ARG"
    check_repo_state
    if same_name "$BRANCH" "$OPT_BASE"; then
        refuse "$BRANCH is the base branch: records go on the issue's own branch, switch to it"
    fi
    require_origin
    check_default_on_origin
    check_key_is_ours

    if issue_exists_here; then init_existing sync; fi

    # A first init, or a restore after finish.
    BASE=$OPT_BASE
    head_before=$(gw rev-parse HEAD)
    sync_branch
    if [ "$(gw rev-parse HEAD)" != "$head_before" ] && issue_exists_here; then
        # The fast-forward brought the run in: it was started somewhere else.
        init_existing nosync
    fi
    fetch_base || refuse "origin has no branch $BASE: check the --base value"
    restore=0
    ls_remote "refs/heads/records/$BRANCH"
    backup=$LS_SHA
    if [ -n "$backup" ]; then
        gw fetch -q --no-tags origin "refs/heads/records/$BRANCH" >/dev/null 2>&1 ||
            die "cannot fetch the backup branch records/$BRANCH from origin"
        # finish pushes HEAD to the backup branch and never forces: that only
        # works while the backup is part of this branch's history. A branch
        # cut again under a name used before (after a squash merge) is not,
        # and its finish could never complete. Say so now, not at merge time.
        if ! gw merge-base --is-ancestor "$backup" HEAD; then
            refuse "origin's backup branch records/$BRANCH is not part of this branch's history ($BRANCH was cut again under a name used before): finish could never push the backup. Use another branch name for this work, or have the owner rename or delete records/$BRANCH on origin, then run this again"
        fi
        if find_in_backup "$backup"; then
            if [ -z "$FOLDER" ] || [ "$FOLDER" = "$B_FOLDER" ]; then
                line=$(gw show "$backup:$B_FOLDER/$B_ID/ledger.jsonl" | head -n 1)
                parse_init_line "$line" ||
                    refuse "the backup branch records/$BRANCH holds a ledger for $B_ID that this script did not write: look at it by hand"
                FOLDER=$B_FOLDER
                ID=$B_ID
                check_issue_branch
                BASE=$INIT_BASE
                restore=1
            else
                note "note: the backup keeps $B_ID under $B_FOLDER/ and this branch uses $FOLDER/: nothing restored"
            fi
        fi
    fi
    if [ -z "$FOLDER" ]; then
        pick_folder || refuse "no free records folder: each of $CANDIDATES is present or ignored here: free one of them"
        ID=$ID_ARG
    fi
    LEDGER=$WT/$FOLDER/$ID/ledger.jsonl
    check_out_not_committed

    # Writes start here.
    if [ "$restore" -eq 1 ]; then
        gw checkout -q "$backup" -- "$FOLDER/$ID" >&2 || die "cannot restore $FOLDER/$ID from the backup"
    fi
    mkdir -p "$WT/$FOLDER/$ID/results" "$WT/$FOLDER/$ID/stops" "$WT/$FOLDER/$ID/out" ||
        die "cannot create $WT/$FOLDER/$ID"
    if [ "$(cat "$WT/$FOLDER/.gitignore" 2>/dev/null)" != "$(printf '!*\nout/')" ]; then
        printf '!*\nout/\n' >"$WT/$FOLDER/.gitignore" || die "cannot write $FOLDER/.gitignore"
    fi
    ensure_exclude
    write_key_and_drop_marker
    if [ "$restore" -eq 1 ]; then
        commit_folder "records($ID): restore" || note "note: nothing to restore, $FOLDER/$ID is already as the backup has it"
        line=$(tail -n 1 "$LEDGER")
    else
        ledger_append "$(printf '{"v":1,"type":"init","ts":"%s","issue":"%s","branch":"%s","base":"%s","folder":"%s","session":"%s","skill":"%s"}' \
            "$(now_utc)" "$ID" "$BRANCH" "$BASE" "$FOLDER" \
            "$(json_escape "$(session_id)")" "$(json_escape "$(skill_version)")")"
        commit_folder "records($ID): init" || die "the init commit is empty"
        line=""
    fi
    push_check
    push_branch
    print_init "$line"
}

# ------------------------------------------------------------------ step

cmd_step() {
    local step state size flags_json rest f counts code ts subject again kind a b c d e
    parse_rest "--size --flags --counts --pr" 2 "$@"
    check_id_arg
    step=$POS1
    state=$POS2
    if [ "$NPOS" -lt 1 ]; then refuse "step needs a step name: one of: $STEPS"; fi
    in_list "$step" "$STEPS" || refuse "unknown step: use one of: $STEPS"
    if in_list "$step" "$GATE_STEPS"; then
        if [ "$NPOS" -lt 2 ]; then refuse "step $step needs a state: one of: $GATE_STATES"; fi
        in_list "$state" "$GATE_STATES" || refuse "unknown state for step $step: use one of: $GATE_STATES"
    else
        if [ "$NPOS" -lt 2 ]; then state=done; fi
        if [ "$state" != done ]; then refuse "unknown state for step $step: it takes no state (it is recorded as done)"; fi
    fi
    has_opt --size || refuse "step needs --size S, M or L: give the issue's size"
    size=$OPT_SIZE
    case "$size" in
        S | M | L) ;;
        *) refuse "unknown size: use --size S, M or L" ;;
    esac
    flags_json=""
    case "$OPT_FLAGS" in
        ,* | *, | *,,*) refuse "bad flag list in --flags: give words separated by single commas" ;;
    esac
    rest=$OPT_FLAGS
    while [ -n "$rest" ]; do
        f=${rest%%,*}
        case "$rest" in
            *,*) rest=${rest#*,} ;;
            *) rest="" ;;
        esac
        [[ "$f" =~ $WORD_RE ]] || refuse "bad flag in --flags: a flag is one word of letters, digits, dot, dash or underscore"
        flags_json="$flags_json${flags_json:+,}\"$f\""
    done
    if has_opt --pr; then
        [[ "$OPT_PR" =~ $PR_RE ]] || refuse "the --pr value is not a number or a plain http(s) url: give the pull request number or its url"
    fi
    counts=""
    if has_opt --counts; then counts=$(read_counts "$OPT_COUNTS") || exit $?; fi

    resolve_worktree "$WT_ARG"
    check_repo_state
    load_issue
    require_origin
    sync_branch
    check_mixed_commits
    check_out_not_committed

    # Writes start here.
    code=$(code_head)
    ts=$(now_utc)
    if [ "$step" = ship ] && [ "$state" = shown ]; then rm -f -- "$(marker_path)"; fi
    if [ "$state" = done ]; then subject="records($ID): $step"; else subject="records($ID): $step $state"; fi
    # The same step run again at the same code head (its commit or its push
    # did not go through, or it was typed twice): its lines are in the
    # ledger already and nothing is added to it.
    again=0
    case "$(grep '"type":"step"' "$LEDGER" | tail -n 1)" in
        *"\"step\":\"$step\",\"state\":\"$state\","*"\"code_head\":\"$code\","*) again=1 ;;
    esac
    if [ "$again" -eq 1 ]; then
        note "note: $subject at this code head is already in the ledger: nothing is added to it"
    else
    make_tmp
    cp "$LEDGER" "$TMP_DIR/ledger.before" || die "cannot copy the ledger"
    LEDGER_BACK=$TMP_DIR/ledger.before
    ledger_append "$(printf '{"v":1,"type":"step","ts":"%s","issue":"%s","step":"%s","state":"%s","size":"%s","flags":[%s],"branch":"%s","code_head":"%s","session":"%s","skill":"%s"}' \
        "$ts" "$ID" "$step" "$state" "$size" "$flags_json" "$BRANCH" "$code" \
        "$(json_escape "$(session_id)")" "$(json_escape "$(skill_version)")")"
    if [ -n "$counts" ]; then
        while read -r kind a b c d e; do
            case "$kind" in
                findings)
                    ledger_append "$(printf '{"v":1,"type":"findings","ts":"%s","issue":"%s","role":"%s","fixed_with_test":%s,"fixed":%s,"rebutted":%s,"contested":%s}' \
                        "$ts" "$ID" "$a" "$b" "$c" "$d" "$e")"
                    ;;
                mutants)
                    ledger_append "$(printf '{"v":1,"type":"mutants","ts":"%s","issue":"%s","caught":%s,"survived":%s}' \
                        "$ts" "$ID" "$a" "$b")"
                    ;;
            esac
        done <<EOF
$counts
EOF
    fi
    if has_opt --pr; then
        ledger_append "$(printf '{"v":1,"type":"ship","ts":"%s","issue":"%s","pr":"%s","code_head":"%s"}' \
            "$ts" "$ID" "$OPT_PR" "$code")"
    fi
    fi
    run_collector
    if ! commit_folder "$subject" && [ "$again" -eq 0 ]; then die "there was nothing to commit under $FOLDER/"; fi
    push_check
    push_branch
    printf 'code_head=%s\n' "$code"
    printf 'pushed=%s\n' "$(gw rev-parse HEAD)"
}

# ------------------------------------------------------------------ base

cmd_base() {
    parse_rest "" 0 "$@"
    check_id_arg
    resolve_worktree "$WT_ARG"
    check_repo_state
    load_issue
    require_origin
    fetch_base || refuse "origin has no branch $BASE (the base on the init line of $ID): create it or fix the ledger by hand"
    if ! gw merge-base --is-ancestor "$BASE_TIP" HEAD; then
        if ! gw merge -q --no-ff --no-edit "refs/remotes/origin/$BASE" >&2; then
            if [ -e "$(git_path MERGE_HEAD)" ]; then
                note "merge conflict with origin/$BASE in:"
                gw diff --name-only --diff-filter=U >&2
                note "the merge is left in progress: resolve the files, commit, then run step"
                exit 5
            fi
            die "git merge of origin/$BASE did not start (are there uncommitted changes in the way?)"
        fi
    fi
    printf 'base_tip=%s\n' "$BASE_TIP"
    printf 'code_head=%s\n' "$(code_head)"
}

# ------------------------------------------------------------------ finish

finish_nothing() { # the issue folder is not here
    local head subject
    head=$(gw rev-parse HEAD)
    subject=$(lower "$(gw log -1 --format=%s HEAD)")
    if [ "$subject" = "$(lower "records($ID_ARG): remove")" ]; then
        # An earlier finish made the removal commit and origin did not take
        # the push. It is this branch's removal when its parent is what
        # origin holds as this branch's backup: then it is pushed now.
        require_origin
        ls_remote "refs/heads/records/$BRANCH"
        if [ -n "$LS_SHA" ] && [ "$LS_SHA" = "$(gw rev-parse -q --verify 'HEAD^' 2>/dev/null)" ]; then
            sync_branch
            if [ "$REMOTE_TIP" != "$head" ]; then
                push_check
                push_branch
                printf 'pushed=%s\n' "$head"
                exit 0
            fi
        fi
    fi
    if gw rev-parse -q --verify "refs/remotes/origin/$BRANCH" >/dev/null 2>&1 && ! head_on_origin; then
        note "note: $BRANCH holds commits that origin, as last fetched, does not: nothing was pushed here"
    fi
    printf 'nothing to do\n'
    exit 0
}

cmd_finish() {
    local backup removed x others remaining kept base_is_default
    parse_rest "" 0 "$@"
    check_id_arg
    resolve_worktree "$WT_ARG"
    check_repo_state
    find_folder || finish_nothing
    resolve_id
    LEDGER=$WT/$FOLDER/$ID/ledger.jsonl
    check_no_links
    check_ledger_present
    if [ ! -f "$LEDGER" ]; then finish_nothing; fi
    ledger_has_init && parse_init_line "$(head -n 1 "$LEDGER")" ||
        refuse "the first line of $FOLDER/$ID/ledger.jsonl is not an init line this script wrote: restore the file from git"
    check_issue_branch
    BASE=$INIT_BASE
    require_origin
    sync_branch
    fetch_base || note "note: origin has no branch $BASE: records an early merge left there are not looked for"
    check_mixed_commits
    check_out_not_committed
    base_is_default=0
    origin_default || DEFAULT_BRANCH=""
    if [ -n "$DEFAULT_BRANCH" ]; then
        if same_name "$BASE" "$DEFAULT_BRANCH"; then base_is_default=1; fi
    else
        case "$(lower "$BASE")" in main | master) base_is_default=1 ;; esac
    fi

    # Writes start here.
    run_collector
    commit_folder "records($ID): finish" || true
    gw cat-file -e "HEAD:$FOLDER/$ID/ledger.jsonl" 2>/dev/null ||
        die "$FOLDER/$ID/ledger.jsonl is not in the last commit: nothing was removed"
    push_check
    gw push -q --no-follow-tags --no-recurse-submodules origin "HEAD:refs/heads/records/$BRANCH" >&2 ||
        die "origin did not take the backup branch records/$BRANCH: nothing was removed; look at that branch on origin, then run this again"
    backup=$(gw rev-parse HEAD)
    MADE=""   # HEAD is on origin now, under the backup branch: it is never undone

    removed=$ID
    gw rm -r -q -- "$FOLDER/$ID" >&2 || die "git rm failed for $FOLDER/$ID"
    # Records of other issues that the base also holds were left there by a
    # merge made before its finish: they go too. That holds only for the
    # default branch. A base that is another issue's branch (a stacked
    # branch) holds the records of a run that is still open, and those stay.
    if [ -n "$BASE_TIP" ]; then
        others=$(gw ls-files -- "$FOLDER" | awk -F/ 'NF == 3 && $3 == "ledger.jsonl" { print $2 }')
        kept=""
        for x in $others; do
            [[ "$x" =~ $ID_RE ]] || continue
            if gw cat-file -e "$BASE_TIP:$FOLDER/$x/ledger.jsonl" 2>/dev/null; then
                if [ "$base_is_default" -eq 1 ]; then
                    gw rm -r -q -- "$FOLDER/$x" >&2 || die "git rm failed for $FOLDER/$x"
                    removed="$removed,$x"
                else
                    kept="$kept${kept:+,}$x"
                fi
            fi
        done
        if [ -n "$kept" ]; then
            note "note: $BASE is not the default branch: the records it also holds ($kept) are left in place"
        fi
    fi
    remaining=$(gw ls-files -- "$FOLDER" | grep -Fxv -- "$FOLDER/.gitignore" | head -n 1)
    if [ -z "$remaining" ]; then
        gw rm -q --ignore-unmatch -- "$FOLDER/.gitignore" >&2 || die "git rm failed for $FOLDER/.gitignore"
    fi
    if ! gw commit -q -m "records($ID): remove" -- "$FOLDER" >&2; then
        # Put the folder back, in the index and in the work tree, so that
        # this command can be run again as it is.
        gw reset -q -- "$FOLDER" >/dev/null 2>&1
        gw checkout -q HEAD -- "$FOLDER" >/dev/null 2>&1
        die "the removal commit failed: nothing was removed, and the backup is on origin as records/$BRANCH; run this again once git commit works"
    fi
    MADE=""   # the removal commit is never undone: the backup holds what it removes
    # What git rm leaves behind: the never-committed out/ folders and empty folders.
    for x in $(printf '%s' "$removed" | tr ',' ' '); do
        if [ -d "$WT/$FOLDER/$x" ]; then
            rm -rf -- "$WT/$FOLDER/$x/out"
            find "$WT/$FOLDER/$x" -depth -type d -empty -exec rmdir {} \; 2>/dev/null
        fi
    done
    rmdir "$WT/$FOLDER" 2>/dev/null
    push_check
    push_branch
    printf 'backup=%s\n' "$backup"
    printf 'removed=%s\n' "$removed"
    printf 'code_head=%s\n' "$(code_head)"
    printf 'pushed=%s\n' "$(gw rev-parse HEAD)"
}

# ------------------------------------------------------------------ escape

cmd_escape() {
    local line
    parse_rest "--lens --found-by --origin" 0 "$@"
    check_id_arg
    has_opt --lens || refuse "escape needs --lens <role>: the reviewer role that should have caught it, one of: $ROLES"
    in_list "$OPT_LENS" "$ROLES" || refuse "unknown role for --lens: use one of: $ROLES"
    has_opt --found-by || refuse "escape needs --found-by <word>: who or what found it, as one word (for example ci, user)"
    [[ "$OPT_FOUND_BY" =~ $WORD_RE ]] || refuse "the --found-by value must be one word of letters, digits, dot, dash or underscore"
    has_opt --origin || refuse "escape needs --origin <id>: the issue whose review let the defect through"
    [[ "$OPT_ORIGIN" =~ $ID_RE ]] || refuse "the --origin value is not an issue id: use letters, digits, dash and dot (for example ABC-1)"
    resolve_worktree "$WT_ARG"
    check_repo_state
    load_issue

    line=$(printf '{"v":1,"type":"escape","ts":"%s","issue":"%s","lens":"%s","found_by":"%s","origin":"%s"}' \
        "$(now_utc)" "$ID" "$OPT_LENS" "$OPT_FOUND_BY" "$OPT_ORIGIN")
    ledger_append "$line"
    printf 'last=%s\n' "$line"
}

# ------------------------------------------------------------------ main

if [ $# -lt 1 ]; then usage; fi
CMD=$1
shift
case "$CMD" in
    init | step | base | finish | escape) ;;
    *) usage "the first word must be one of the five commands" ;;
esac
if [ $# -lt 2 ]; then usage "'$CMD' needs a work tree path and an issue id"; fi
WT_ARG=$1
ID_ARG=$2
shift 2

case "$CMD" in
    init) cmd_init "$@" ;;
    step) cmd_step "$@" ;;
    base) cmd_base "$@" ;;
    finish) cmd_finish "$@" ;;
    escape) cmd_escape "$@" ;;
esac
