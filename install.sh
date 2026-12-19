#!/usr/bin/env bash
set -euo pipefail

# ============================================================================
# Claude Code Config Installer
# Symlinks CLAUDE.md and skills/ from this repo into ~/.claude/ and writes the
# merged ~/.claude/settings.json. Hook scripts are NOT in this repo: settings.template.json
# registers them and ~/phd/agent-hooks/install.sh links them in (checked below).
# Safe to re-run — backs up existing non-symlink files before replacing.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$HOME/.claude"
BACKUP_DIR="$CLAUDE_DIR/backups/$(date +%Y%m%d_%H%M%S)"

# Plugins this config relies on. They are installed with the plugin command
# after the settings file is written (see "Plugins" below); that command adds
# each plugin's enabledPlugins entry itself, so settings.template.json lists none.
PLUGINS=(
    "superpowers@claude-plugins-official"
    "pr-review-toolkit@claude-plugins-official"
    "pyright-lsp@claude-plugins-official"
)

echo "╔══════════════════════════════════════════════╗"
echo "║   Claude Code Config Installer               ║"
echo "╚══════════════════════════════════════════════╝"
echo ""
echo "Repo:   $SCRIPT_DIR"
echo "Target: $CLAUDE_DIR"
echo ""

mkdir -p "$CLAUDE_DIR" "$CLAUDE_DIR/skills"

backup_if_exists() {
    local target="$1"
    if [ -e "$target" ] && [ ! -L "$target" ]; then
        mkdir -p "$BACKUP_DIR"
        echo "  ⚠ Backing up existing: $target → $BACKUP_DIR/"
        cp -r "$target" "$BACKUP_DIR/"
    fi
}

link_file() {
    local source="$1" target="$2"
    backup_if_exists "$target"
    if [ -e "$target" ] || [ -L "$target" ]; then
        rm -rf "$target"
    fi
    ln -sf "$source" "$target"
    echo "  ✓ Linked: $target → $source"
}

# --- Prune dangling symlinks left by previously-installed, now-removed items ---
prune_dangling() {
    local dir="$1"
    [ -d "$dir" ] || return 0
    find "$dir" -maxdepth 1 -type l ! -exec test -e {} \; -exec sh -c '
        for l; do echo "  ✂ Pruned dangling: $l"; rm -f "$l"; done
    ' sh {} +
}

# ~/.claude/settings.json is written LAST (see "Settings" below): it is a real file
# built from this machine's own settings and the tracked settings.template.json.

echo "📄 Installing global CLAUDE.md..."
link_file "$SCRIPT_DIR/CLAUDE.md" "$CLAUDE_DIR/CLAUDE.md"

echo "🧠 Installing skills..."
prune_dangling "$CLAUDE_DIR/skills"
DISABLED_FILE="$SCRIPT_DIR/skills.disabled"
is_disabled() {
    [ -f "$DISABLED_FILE" ] || return 1
    # Strip comments and surrounding whitespace, then match the whole line.
    sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$DISABLED_FILE" \
        | grep -Fxq -- "$1"
}
for skill_dir in "$SCRIPT_DIR/skills"/*/; do
    [ -d "$skill_dir" ] || continue
    skill_name="$(basename "$skill_dir")"
    # skills.disabled lists skills kept in the repo but not activated: skip
    # them, and drop a link left by an earlier install (only if it is a symlink
    # — a real directory of the same name is someone else's and stays).
    if is_disabled "$skill_name"; then
        if [ -L "$CLAUDE_DIR/skills/$skill_name" ]; then
            rm -f "$CLAUDE_DIR/skills/$skill_name"
            echo "  ⊘ Disabled (link removed): $skill_name"
        else
            echo "  ⊘ Disabled (skipped): $skill_name"
        fi
        continue
    fi
    link_file "$skill_dir" "$CLAUDE_DIR/skills/$skill_name"
done

echo "🪝 Hooks: registration lives in settings.template.json; scripts come from agent-hooks"
# The hook SCRIPTS are not in this repo: settings.template.json registers
# $HOME/.claude/hooks/<name>.sh, which ~/phd/agent-hooks/install.sh symlinks in
# (one core per rule, shared with Cursor, parity-tested). Warn when one is missing.
mkdir -p "$CLAUDE_DIR/hooks"
prune_dangling "$CLAUDE_DIR/hooks"
missing=0
if command -v jq > /dev/null 2>&1; then
    for cmd in $(jq -r '.hooks[][].hooks[].command' "$SCRIPT_DIR/settings.template.json" 2>/dev/null); do
        path="${cmd/\$HOME/$HOME}"
        if [ ! -e "$path" ]; then
            echo "  ⚠ registered but not installed: $path"
            missing=1
        fi
    done
fi
if [ "$missing" = 0 ]; then
    echo "  ✓ every registered hook script is installed"
else
    echo "  ➜ install them: ~/phd/agent-hooks/install.sh"
fi

# --- Agents (optional — only if the repo ships any) ---
if compgen -G "$SCRIPT_DIR/agents/*.md" > /dev/null; then
    echo "🤖 Installing agents..."
    mkdir -p "$CLAUDE_DIR/agents"
    prune_dangling "$CLAUDE_DIR/agents"
    for agent_file in "$SCRIPT_DIR/agents"/*.md; do
        link_file "$agent_file" "$CLAUDE_DIR/agents/$(basename "$agent_file")"
    done
fi

# --- Settings: one complete file, built additively ------------------------------
# Claude Code reads exactly five settings levels: managed, --settings,
# <project>/.claude/settings.local.json, <project>/.claude/settings.json, and
# ~/.claude/settings.json. Neither file in this repo is one of them, so the
# installer builds ~/.claude/settings.json as a REAL FILE on every run:
#   1. Start from the machine's own ~/.claude/settings.json: whatever is there
#      now (model, effort level, plugins, anything /config wrote, and anything
#      deleted since the last install stays deleted). Only when that file is
#      missing or is not valid JSON does settings.local.json in this repo — the
#      copy of the complete file the last install wrote — stand in for it.
#   2. Add this machine's ~/.claude access grant, and theme, tui, voiceEnabled
#      and agentPushNotifEnabled — defaults only where the key is absent.
#   3. Merge settings.template.json (tracked) over that. The template wins on a
#      key both set.
#   4. Write the result over the machine's file (the old one is backed up
#      first) and keep a copy as settings.local.json (gitignored).
# Merging is ADDITIVE everywhere: objects merge key by key, and lists are
# joined without duplicates. Nothing the machine already has is removed — a
# permission rule or hook dropped from the template stays on a machine that
# has it until it is deleted there by hand. Hooks are joined per event; a
# machine hook gives way only when the template registers the same command
# with the same matcher for that event, so that pair is never registered twice.
# The one removal: extraKnownMarketplaces.claude-code-config, a registration
# earlier versions of this installer wrote for a marketplace no longer shipped.
# Machine-absolute paths are written literally because settings files do not
# expand $HOME or ~ (anthropics/claude-code#4276). Idempotent on re-run.
# ~/.claude/settings.local.json is never read here: that path is the
# project-local settings file of sessions started in the home folder.
LOCAL_SETTINGS="$SCRIPT_DIR/settings.local.json"
MERGED_SETTINGS="$CLAUDE_DIR/settings.json"
TEMPLATE_SETTINGS="$SCRIPT_DIR/settings.template.json"

# Follow a chain of symlinks and print where it ends (the end need not exist).
resolve_link() {
    local p="$1" t n=0
    while [ -L "$p" ] && [ "$n" -lt 40 ]; do
        t="$(readlink "$p")"
        case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
        n=$((n + 1))
    done
    printf '%s\n' "$p"
}
physical_dir() { (cd -P "$1" 2> /dev/null && pwd -P); }

# Where the machine's settings really are. ~/.claude/settings.json can be:
#   • a real file, or absent — read and written in place;
#   • a link this installer made to the tracked template (the fallback below,
#     or settings.json from before the rename) — it holds nothing of the
#     machine's own, so it is dropped and a real file takes its place;
#   • a link to the user's own file, such as one in a dotfiles repo — read and
#     written THROUGH the link, which stays. Every other link is the user's:
#     only one that ends in this checkout, under one of the two names above,
#     is the installer's. When the folder a user's link points into does not
#     exist (dotfiles not cloned yet, a volume not mounted), nothing can be
#     written through it, so the installer stops and leaves the link alone.
LIVE_TARGET="$MERGED_SETTINGS"
LIVE_IS_OUR_LINK=0
LIVE_LINK_NO_DIR=0
if [ -L "$MERGED_SETTINGS" ]; then
    LIVE_TARGET="$(resolve_link "$MERGED_SETTINGS")"
    link_dir="$(physical_dir "$(dirname "$LIVE_TARGET")" || true)"
    case "$(basename "$LIVE_TARGET")" in
        settings.template.json | settings.json) link_name_ours=1 ;;
        *) link_name_ours=0 ;;
    esac
    if [ -z "$link_dir" ]; then
        LIVE_LINK_NO_DIR=1
    elif [ "$link_name_ours" = 1 ] && [ "$link_dir" = "$(physical_dir "$SCRIPT_DIR")" ]; then
        LIVE_IS_OUR_LINK=1
        LIVE_TARGET="$MERGED_SETTINGS"
    fi
fi

# Copy $1 to $2 when it is a JSON object; otherwise write {} and, when the file
# exists, warn that nothing is taken from it and set JSON_BAD=1.
json_object_or_empty() {
    local src="$1" dst="$2" ok=1
    JSON_BAD=0
    echo '{}' > "$dst"
    [ -f "$src" ] || return 0
    if command -v jq > /dev/null 2>&1; then
        jq -e 'type == "object"' "$src" > /dev/null 2>&1 || ok=0
    else
        SRC="$src" python3 -c 'import json, os, sys
try:
    sys.exit(0 if isinstance(json.load(open(os.environ["SRC"])), dict) else 1)
except Exception:
    sys.exit(1)' || ok=0
    fi
    if [ "$ok" = 1 ]; then
        cat "$src" > "$dst"
    else
        echo "  ⚠ $src is not a JSON object — nothing is taken from it (a backup is made)." >&2
        JSON_BAD=1
    fi
}

# True when $1 is a copy this installer wrote: a JSON object with a hooks block
# (every file built here has the template's). The earlier installer read
# settings.local.json as a SOURCE of machine values, and that file had none.
is_our_copy() {
    if command -v jq > /dev/null 2>&1; then
        jq -e 'type == "object" and has("hooks")' "$1" > /dev/null 2>&1
    else
        SRC="$1" python3 -c 'import json, os, sys
try:
    d = json.load(open(os.environ["SRC"]))
except Exception:
    sys.exit(1)
sys.exit(0 if isinstance(d, dict) and "hooks" in d else 1)' 2> /dev/null
    fi
}

LOCAL_WRITTEN=0
build_settings() {
    local tmp base err out from_live=0
    command -v jq > /dev/null 2>&1 || command -v python3 > /dev/null 2>&1 || {
        echo "  ⚠ Neither jq nor python3 found — cannot build the settings file." >&2
        return 1
    }
    tmp="$(mktemp)"; base="$(mktemp)"; err="$(mktemp)"
    # Start from the machine's own file. Only when it is missing or unusable
    # does the copy the last install wrote stand in for it.
    if [ "$LIVE_IS_OUR_LINK" = 0 ] && [ -f "$LIVE_TARGET" ]; then
        json_object_or_empty "$LIVE_TARGET" "$base"
        if [ "$JSON_BAD" = 0 ]; then from_live=1; fi
    fi
    if [ "$from_live" = 0 ]; then
        json_object_or_empty "$LOCAL_SETTINGS" "$base"
        if [ "$JSON_BAD" = 1 ]; then
            backup_if_exists "$LOCAL_SETTINGS"
        elif [ -f "$LOCAL_SETTINGS" ]; then
            echo "  ↪ No usable $MERGED_SETTINGS — starting from the copy the last install wrote: $LOCAL_SETTINGS"
        fi
    fi
    if command -v jq > /dev/null 2>&1; then
        jq -n --arg home "$CLAUDE_DIR" --slurpfile base "$base" --slurpfile tpl "$TEMPLATE_SETTINGS" '
            # Lists join without duplicates: hi first, then what only lo has.
            def union($lo; $hi):
                reduce $lo[] as $x ($hi; if any(.[]; . == $x) then . else . + [$x] end);
            # Additive merge; hi wins where both hold a non-container value.
            def merge($lo; $hi):
                if ($lo | type) == "object" and ($hi | type) == "object" then
                    reduce ($hi | keys_unsorted[]) as $k ($lo;
                        .[$k] = (if has($k) then merge($lo[$k]; $hi[$k]) else $hi[$k] end))
                elif ($lo | type) == "array" and ($hi | type) == "array" then union($lo; $hi)
                else $hi end;
            # Hooks join per event. A lo entry equal to a hi entry is dropped, and
            # so is each lo hook that hi registers for that event with the same
            # matcher and the same command. A lo hook under another matcher stays.
            def hookmerge($lo; $hi):
                reduce ($hi | keys_unsorted[]) as $ev ($lo;
                    $hi[$ev] as $new
                    | [$new[] | objects | .matcher as $m | (.hooks // [])[] | objects
                       | select(.command | type == "string") | [$m, .command]] as $pairs
                    | .[$ev] = $new + [
                        ($lo[$ev] | arrays | .[])
                        | select(. as $e | any($new[]; . == $e) | not)
                        | if type == "object" and ((.hooks? | type) == "array") then
                              .matcher as $m
                              | .hooks |= map(select((type == "object" and ([$m, .command] as $pc | any($pairs[]; . == $pc))) | not))
                              | select(.hooks | length > 0)
                          else . end
                    ]);
            def seed($k; $v): if has($k) then . else . + {($k): $v} end;
            def obj: if type == "object" then . else {} end;
            $tpl[0] as $t
            | $base[0]
            | merge(.; {permissions: {additionalDirectories: [$home]}})
            | if (.extraKnownMarketplaces | type) == "object"
              then del(.extraKnownMarketplaces["claude-code-config"]) else . end
            | seed("theme"; "dark")
            | seed("tui"; "fullscreen")
            | seed("voiceEnabled"; true)
            | seed("agentPushNotifEnabled"; true)
            | . as $b
            | merge($b | del(.hooks); $t | del(.hooks))
            | hookmerge($b.hooks | obj; $t.hooks | obj) as $h
            | if ($h | length) > 0 then .hooks = $h else . end
        ' > "$tmp" 2> "$err" || {
            echo "  ✗ jq could not build the settings:" >&2
            tail -n 5 "$err" | sed 's/^/      /' >&2
            rm -f "$tmp" "$base" "$err"; return 1
        }
    else
        HOME_DIR="$CLAUDE_DIR" BASE="$base" TEMPLATE="$TEMPLATE_SETTINGS" OUT="$tmp" python3 - 2> "$err" <<'PY' || {
import json, os


def load(name):
    with open(os.environ[name]) as f:
        return json.load(f)


def union(lo, hi):
    # Lists join without duplicates: hi first, then what only lo has.
    out = list(hi)
    for x in lo:
        if x not in out:
            out.append(x)
    return out


def merge(lo, hi):
    # Additive merge; hi wins where both hold a non-container value.
    if isinstance(lo, dict) and isinstance(hi, dict):
        out = dict(lo)
        for k, v in hi.items():
            out[k] = merge(lo[k], v) if k in lo else v
        return out
    if isinstance(lo, list) and isinstance(hi, list):
        return union(lo, hi)
    return hi


def hookmerge(lo, hi):
    # Hooks join per event. A lo entry equal to a hi entry is dropped, and so
    # is each lo hook that hi registers for that event with the same matcher
    # and the same command. A lo hook under another matcher stays.
    out = dict(lo)
    for ev, new in hi.items():
        pairs = [
            (e.get("matcher"), h["command"])
            for e in new if isinstance(e, dict)
            for h in (e.get("hooks") or []) if isinstance(h, dict)
            if isinstance(h.get("command"), str)
        ]
        kept = []
        old = lo.get(ev)
        for e in old if isinstance(old, list) else []:
            if e in new:
                continue
            if isinstance(e, dict) and isinstance(e.get("hooks"), list):
                hooks = [h for h in e["hooks"]
                         if not (isinstance(h, dict) and (e.get("matcher"), h.get("command")) in pairs)]
                if not hooks:
                    continue
                e = {**e, "hooks": hooks}
            kept.append(e)
        out[ev] = new + kept
    return out


def obj(x):
    return x if isinstance(x, dict) else {}


tpl = load("TEMPLATE")
base = merge(load("BASE"), {"permissions": {"additionalDirectories": [os.environ["HOME_DIR"]]}})
if isinstance(base.get("extraKnownMarketplaces"), dict):
    base["extraKnownMarketplaces"].pop("claude-code-config", None)
for k, v in {"theme": "dark", "tui": "fullscreen", "voiceEnabled": True, "agentPushNotifEnabled": True}.items():
    base.setdefault(k, v)
result = merge({k: v for k, v in base.items() if k != "hooks"},
               {k: v for k, v in tpl.items() if k != "hooks"})
hooks = hookmerge(obj(base.get("hooks")), obj(tpl.get("hooks")))
if hooks:
    result["hooks"] = hooks
with open(os.environ["OUT"], "w") as f:
    json.dump(result, f, indent=2)
    f.write("\n")
PY
            echo "  ✗ python3 could not build the settings:" >&2
            tail -n 5 "$err" | sed 's/^/      /' >&2
            rm -f "$tmp" "$base" "$err"; return 1
        }
    fi
    rm -f "$base" "$err"
    # Write the machine's file first, from the finished temp file and by a
    # rename, so a session that reloads its settings never reads half a file.
    out="$(mktemp "$(dirname "$LIVE_TARGET")/.settings.json.XXXXXX")" || { rm -f "$tmp"; return 1; }
    cp "$tmp" "$out" || { rm -f "$tmp" "$out"; return 1; }
    if [ "$LIVE_IS_OUR_LINK" = 1 ]; then
        rm -f "$MERGED_SETTINGS" || { rm -f "$tmp" "$out"; return 1; }
    else
        backup_if_exists "$LIVE_TARGET" || { rm -f "$tmp" "$out"; return 1; }
    fi
    mv "$out" "$LIVE_TARGET" || { rm -f "$tmp" "$out"; return 1; }
    LIVE_IS_OUR_LINK=0
    # Then the copy in this repo. Failing here is not fatal: the machine's file
    # is already written, and it is what the next run starts from.
    # A settings.local.json that is not such a copy was written for the earlier
    # installer, which read it as a source. The build above started from the
    # machine's file and took nothing from it, so it is backed up before it is
    # replaced; if the backup fails it is left where it is.
    if [ "$from_live" = 1 ] && [ -f "$LOCAL_SETTINGS" ] && [ ! -L "$LOCAL_SETTINGS" ] && ! is_our_copy "$LOCAL_SETTINGS"; then
        if backup_if_exists "$LOCAL_SETTINGS"; then
            echo "  ↪ $LOCAL_SETTINGS was written for the earlier installer, which read it as a source of machine values. It is now only a copy, so nothing in it was applied: a value changed there since the last install is in the backup above — set it in $MERGED_SETTINGS."
        else
            echo "  ⚠ Could not back up $LOCAL_SETTINGS (written for the earlier installer) — it is left as it is." >&2
            rm -f "$tmp"
            return 0
        fi
    fi
    if cp "$tmp" "$LOCAL_SETTINGS.tmp" 2> /dev/null && mv "$LOCAL_SETTINGS.tmp" "$LOCAL_SETTINGS" 2> /dev/null; then
        LOCAL_WRITTEN=1
    else
        rm -f "$LOCAL_SETTINGS.tmp"
    fi
    rm -f "$tmp"
    return 0
}
echo "📋 Building settings (this machine's ~/.claude/settings.json + settings.template.json)..."
if [ "$LIVE_LINK_NO_DIR" = 1 ]; then
    echo "  ✗ $MERGED_SETTINGS is a link to $LIVE_TARGET, and the folder it points into does not exist. The link is left exactly as it was; plugins were not touched. Create that folder, or remove the link, and re-run ./install.sh." >&2
    exit 1
elif build_settings; then
    if [ "$LIVE_TARGET" = "$MERGED_SETTINGS" ]; then
        echo "  ✓ Wrote: $MERGED_SETTINGS"
    else
        echo "  ✓ Wrote: $LIVE_TARGET (through the link at $MERGED_SETTINGS, which stays)"
    fi
    if [ "$LOCAL_WRITTEN" = 1 ]; then
        echo "  ✓ Copy kept: $LOCAL_SETTINGS (gitignored)"
    else
        echo "  ⚠ Could not write the copy $LOCAL_SETTINGS — the settings above are in place, but there is no copy to rebuild from." >&2
    fi
elif [ "$LIVE_IS_OUR_LINK" = 0 ] && { [ -e "$LIVE_TARGET" ] || [ -L "$MERGED_SETTINGS" ]; }; then
    # The machine has its own settings file, or its own link to one that is not
    # there yet: never trade either for the template.
    if [ -e "$LIVE_TARGET" ]; then
        echo "  ✗ Could not build the settings file. $LIVE_TARGET is left exactly as it was; plugins were not touched. Fix the error above and re-run ./install.sh." >&2
    else
        echo "  ✗ Could not build the settings file. The link at $MERGED_SETTINGS (to $LIVE_TARGET) is left exactly as it was; plugins were not touched. Fix the error above and re-run ./install.sh." >&2
    fi
    exit 1
else
    echo "  ⚠ Could not build the settings file, and this machine has none yet — linking the tracked settings.template.json so the permissions and hooks apply." >&2
    link_file "$TEMPLATE_SETTINGS" "$MERGED_SETTINGS"
    LIVE_IS_OUR_LINK=1
fi

# --- Plugins -------------------------------------------------------------------
# Runs after the settings file is written, on every install: the plugin command
# downloads the plugin when needed and writes its enabledPlugins entry into
# ~/.claude/settings.json. A failed install is reported and writes no entry; an
# entry that was already in the live file is kept by the merge above, so a
# plugin installed earlier stays on when a re-run has no network. A plugin the
# user turned off (its entry is false) is left off: the plugin command would
# turn it back on.
PLUGINS_OK=""
PLUGINS_FAILED=""
PLUGINS_SKIPPED=""
PLUGINS_OFF=""
# Print true or false, or nothing when the machine's settings have no entry.
plugin_setting() {
    if command -v jq > /dev/null 2>&1; then
        jq -r --arg p "$1" '(.enabledPlugins // {}) | if has($p) then .[$p] | tostring else empty end' "$MERGED_SETTINGS" 2> /dev/null || true
    else
        SRC="$MERGED_SETTINGS" P="$1" python3 -c 'import json, os
v = (json.load(open(os.environ["SRC"])).get("enabledPlugins") or {}).get(os.environ["P"])
if isinstance(v, bool):
    print("true" if v else "false")' 2> /dev/null || true
    fi
}
install_plugins() {
    local p out
    if [ "$LIVE_IS_OUR_LINK" = 1 ]; then
        # The plugin command would write its entries into the tracked file.
        PLUGINS_SKIPPED="~/.claude/settings.json is a link to the tracked settings.template.json"
    elif ! command -v claude > /dev/null 2>&1; then
        PLUGINS_SKIPPED="the claude command is not on PATH"
    fi
    if [ -n "$PLUGINS_SKIPPED" ]; then
        echo "  ⚠ Skipped — $PLUGINS_SKIPPED. Fix that and re-run ./install.sh." >&2
        return 0
    fi
    for p in "${PLUGINS[@]}"; do
        if [ "$(plugin_setting "$p")" = "false" ]; then
            echo "  ⊘ Left off: $p — disabled on this machine (turn it on with: claude plugin enable $p)"
            PLUGINS_OFF="$PLUGINS_OFF $p"
            continue
        fi
        if out="$(claude plugin install "$p" 2>&1 < /dev/null)"; then
            echo "  ✓ Installed and enabled: $p"
            PLUGINS_OK="$PLUGINS_OK $p"
        else
            if [ "$(plugin_setting "$p")" = "true" ]; then
                echo "  ⚠ FAILED: $p — still enabled from an earlier install, not refreshed" >&2
            else
                echo "  ⚠ FAILED: $p — NOT enabled" >&2
            fi
            printf '%s\n' "$out" | tail -n 3 | sed 's/^/      /' >&2
            PLUGINS_FAILED="$PLUGINS_FAILED $p"
        fi
    done
}
echo "🔌 Installing plugins (claude plugin install)..."
install_plugins

# --- Plugin updates --------------------------------------------------------------
# "plugin install" leaves a plugin that is already installed at its old version,
# so every plugin enabled in ~/.claude/settings.json is then updated: the ones
# above and any the user added on this machine. A plugin whose install just
# failed is not tried again here. A plugin that is enabled but not installed
# (settings carried over to a machine with no plugin cache) is installed.
PLUGINS_UPDATE_FAILED=""
enabled_plugins() {
    if command -v jq > /dev/null 2>&1; then
        jq -r '(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' "$MERGED_SETTINGS" 2> /dev/null
    else
        SRC="$MERGED_SETTINGS" python3 -c 'import json, os
for k, v in (json.load(open(os.environ["SRC"])).get("enabledPlugins") or {}).items():
    if v is True:
        print(k)' 2> /dev/null
    fi
}
update_plugins() {
    local p out
    if [ -n "$PLUGINS_SKIPPED" ]; then
        echo "  ⚠ Skipped — $PLUGINS_SKIPPED." >&2
        return 0
    fi
    # Refresh the marketplace catalogs first, so a newer version can be seen.
    if ! out="$(claude plugin marketplace update 2>&1 < /dev/null)"; then
        echo "  ⚠ Could not refresh the marketplace catalogs — updates may be missed" >&2
        printf '%s\n' "$out" | tail -n 3 | sed 's/^/      /' >&2
    fi
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        case " $PLUGINS_FAILED " in *" $p "*) continue ;; esac
        if out="$(claude plugin update "$p" 2>&1 < /dev/null)"; then
            echo "  $(printf '%s\n' "$out" | tail -n 1)"
        elif printf '%s\n' "$out" | grep -q 'is not installed' \
            && out="$(claude plugin install "$p" 2>&1 < /dev/null)"; then
            echo "  ✓ Installed (was enabled but not installed): $p"
        else
            echo "  ⚠ Update FAILED: $p" >&2
            printf '%s\n' "$out" | tail -n 3 | sed 's/^/      /' >&2
            PLUGINS_UPDATE_FAILED="$PLUGINS_UPDATE_FAILED $p"
        fi
    done < <(enabled_plugins)
}
echo "⬆️  Updating enabled plugins (claude plugin update)..."
update_plugins
# The plugin command wrote its entries into ~/.claude/settings.json; keep the
# complete copy in this repo equal to it.
if [ "$LIVE_IS_OUR_LINK" = 0 ] && [ "$LOCAL_WRITTEN" = 1 ] && [ -f "$MERGED_SETTINGS" ]; then
    cp "$MERGED_SETTINGS" "$LOCAL_SETTINGS"
fi

echo ""
echo "════════════════════════════════════════════════"
if [ -n "$PLUGINS_FAILED$PLUGINS_SKIPPED$PLUGINS_UPDATE_FAILED" ]; then
    echo "⚠ Installation finished, but not every plugin was installed or updated (see Plugins below)."
else
    echo "✅ Installation complete!"
fi
echo ""
echo "Installed:"
echo "  • ~/.claude/settings.json"
echo "  • ~/.claude/CLAUDE.md"
echo ""
echo "  Skills (auto-invoked by Claude based on context):"
for skill_dir in "$SCRIPT_DIR/skills"/*/; do
    [ -d "$skill_dir" ] || continue
    is_disabled "$(basename "$skill_dir")" && continue
    echo "  • $(basename "$skill_dir")"
done
echo ""
echo "  Plugins:"
for p in $PLUGINS_OK; do
    echo "  • $p"
done
for p in $PLUGINS_OFF; do
    echo "  ⊘ $p — disabled on this machine, left off"
done
for p in $PLUGINS_FAILED; do
    echo "  ⚠ $p — install FAILED (see above); re-run ./install.sh"
done
if [ -n "$PLUGINS_SKIPPED" ]; then
    echo "  ⚠ none installed — $PLUGINS_SKIPPED"
fi
for p in $PLUGINS_UPDATE_FAILED; do
    echo "  ⚠ $p — update FAILED (see above); re-run ./install.sh"
done
echo ""
echo "Skills activate automatically when Claude detects a relevant task."
echo "Quick reference:"
echo "  • scope out <epic>            → epic-planning"
echo "  • start <ISSUE-ID>            → ship-issue (stops for approval before any push)"
echo "  • cross-review this diff      → cross-review (second opinion; needs Codex)"
echo ""
echo "To verify: claude --debug  then ask 'What skills are available?'"
echo "════════════════════════════════════════════════"
