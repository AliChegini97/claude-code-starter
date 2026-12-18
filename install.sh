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
#   1. Start from settings.local.json in this repo (gitignored): the complete
#      file the last install wrote. Absent on a first install.
#   2. Merge the machine's ~/.claude/settings.json over it. The machine wins, so
#      whatever changed there since the last install (model, effort level,
#      plugins, anything /config wrote) is what is used.
#   3. Add this machine's ~/.claude access grant, and theme, tui, voiceEnabled
#      and agentPushNotifEnabled — defaults only where the key is absent.
#   4. Merge settings.template.json (tracked) over that. The template wins on a
#      key both set.
#   5. Save the result as settings.local.json and copy it over
#      ~/.claude/settings.json (the old one is backed up first).
# Merging is ADDITIVE everywhere: objects merge key by key, and lists are
# joined without duplicates. Nothing the machine already has is removed — a
# permission rule or hook dropped from the template stays on a machine that
# has it until it is deleted there by hand. Hooks are joined per event; a
# machine hook whose command the template registers for the same event gives
# way to the template's entry, so no script is registered twice.
# The one removal: extraKnownMarketplaces.claude-code-config, a registration
# earlier versions of this installer wrote for a marketplace no longer shipped.
# Machine-absolute paths are written literally because settings files do not
# expand $HOME or ~ (anthropics/claude-code#4276). Idempotent on re-run.
LOCAL_SETTINGS="$SCRIPT_DIR/settings.local.json"
LEGACY_LOCAL="$CLAUDE_DIR/settings.local.json"
MERGED_SETTINGS="$CLAUDE_DIR/settings.json"
TEMPLATE_SETTINGS="$SCRIPT_DIR/settings.template.json"
if [ ! -f "$LOCAL_SETTINGS" ] && [ -f "$LEGACY_LOCAL" ]; then
    cp "$LEGACY_LOCAL" "$LOCAL_SETTINGS"
    echo "  ↪ Migrated legacy $LEGACY_LOCAL → $LOCAL_SETTINGS (the old location is not read by Claude Code)"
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

build_settings() {
    local tmp last live
    command -v jq > /dev/null 2>&1 || command -v python3 > /dev/null 2>&1 || {
        echo "  ⚠ Neither jq nor python3 found — cannot build the settings file." >&2
        return 1
    }
    tmp="$(mktemp)"; last="$(mktemp)"; live="$(mktemp)"
    json_object_or_empty "$LOCAL_SETTINGS" "$last"
    if [ "$JSON_BAD" = 1 ]; then backup_if_exists "$LOCAL_SETTINGS"; fi
    # The machine's file counts only when it is a real file: a symlink is the
    # tracked template itself, from an older install or the fallback below.
    if [ -L "$MERGED_SETTINGS" ]; then
        echo '{}' > "$live"
    else
        json_object_or_empty "$MERGED_SETTINGS" "$live"
    fi
    if command -v jq > /dev/null 2>&1; then
        jq -n --arg home "$CLAUDE_DIR" --slurpfile last "$last" --slurpfile live "$live" --slurpfile tpl "$TEMPLATE_SETTINGS" '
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
            # so is each lo hook whose command hi registers for that event.
            def hookmerge($lo; $hi):
                reduce ($hi | keys_unsorted[]) as $ev ($lo;
                    $hi[$ev] as $new
                    | [$new[] | objects | (.hooks // [])[] | objects | .command | strings] as $cmds
                    | .[$ev] = $new + [
                        ($lo[$ev] | arrays | .[])
                        | select(. as $e | any($new[]; . == $e) | not)
                        | if type == "object" and ((.hooks? | type) == "array") then
                              .hooks |= map(select((type == "object" and (.command as $c | any($cmds[]; . == $c))) | not))
                              | select(.hooks | length > 0)
                          else . end
                    ]);
            def seed($k; $v): if has($k) then . else . + {($k): $v} end;
            def obj: if type == "object" then . else {} end;
            $tpl[0] as $t
            | merge($last[0]; $live[0])
            | merge(.; {permissions: {additionalDirectories: [$home]}})
            | if (.extraKnownMarketplaces | type) == "object"
              then del(.extraKnownMarketplaces["claude-code-config"]) else . end
            | seed("theme"; "dark")
            | seed("tui"; "fullscreen")
            | seed("voiceEnabled"; true)
            | seed("agentPushNotifEnabled"; true)
            | . as $base
            | merge($base | del(.hooks); $t | del(.hooks))
            | hookmerge($base.hooks | obj; $t.hooks | obj) as $h
            | if ($h | length) > 0 then .hooks = $h else . end
        ' > "$tmp" 2> /dev/null || { rm -f "$tmp" "$last" "$live"; return 1; }
    else
        HOME_DIR="$CLAUDE_DIR" LAST="$last" LIVE="$live" TEMPLATE="$TEMPLATE_SETTINGS" OUT="$tmp" python3 - <<'PY' || { rm -f "$tmp" "$last" "$live"; return 1; }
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
    # is each lo hook whose command hi registers for that event.
    out = dict(lo)
    for ev, new in hi.items():
        cmds = [
            h["command"]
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
                         if not (isinstance(h, dict) and h.get("command") in cmds)]
                if not hooks:
                    continue
                e = {**e, "hooks": hooks}
            kept.append(e)
        out[ev] = new + kept
    return out


def obj(x):
    return x if isinstance(x, dict) else {}


tpl = load("TEMPLATE")
base = merge(load("LAST"), load("LIVE"))
base = merge(base, {"permissions": {"additionalDirectories": [os.environ["HOME_DIR"]]}})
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
    fi
    rm -f "$last" "$live"
    mv "$tmp" "$LOCAL_SETTINGS"
    # Replace whatever is at ~/.claude/settings.json: a symlink from older
    # installs is dropped; a real file is backed up first.
    if [ -L "$MERGED_SETTINGS" ]; then
        rm -f "$MERGED_SETTINGS"
    else
        backup_if_exists "$MERGED_SETTINGS"
    fi
    cp "$LOCAL_SETTINGS" "$MERGED_SETTINGS"
    return 0
}
echo "📋 Building settings (this machine's ~/.claude/settings.json + settings.template.json)..."
if build_settings; then
    echo "  ✓ Wrote: $LOCAL_SETTINGS (the complete file; gitignored)"
    echo "  ✓ Copied to: $MERGED_SETTINGS"
else
    echo "  ⚠ Could not build the settings file — falling back to a symlink of the tracked settings.template.json (nothing from this machine is included)." >&2
    link_file "$TEMPLATE_SETTINGS" "$MERGED_SETTINGS"
fi

# --- Plugins -------------------------------------------------------------------
# Runs after the settings file is written, on every install: the plugin command
# downloads the plugin when needed and writes its enabledPlugins entry into
# ~/.claude/settings.json. A failed install is reported and writes no entry; an
# entry that was already in the live file is kept by the merge above, so a
# plugin installed earlier stays on when a re-run has no network.
PLUGINS_OK=""
PLUGINS_FAILED=""
PLUGINS_SKIPPED=""
install_plugins() {
    local p out
    if [ -L "$MERGED_SETTINGS" ]; then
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
        if out="$(claude plugin install "$p" 2>&1 < /dev/null)"; then
            echo "  ✓ Installed and enabled: $p"
            PLUGINS_OK="$PLUGINS_OK $p"
        else
            if grep -Fq "\"$p\": true" "$MERGED_SETTINGS" 2> /dev/null; then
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
# failed is not tried again here.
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
if [ -f "$MERGED_SETTINGS" ] && [ ! -L "$MERGED_SETTINGS" ]; then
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
