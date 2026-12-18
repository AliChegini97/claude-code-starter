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

# ~/.claude/settings.json is written LAST (see "Per-machine settings" below): it is a real
# file merged from the tracked settings.template.json and the gitignored settings.local.json.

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

# --- Per-machine settings + the merged ~/.claude/settings.json ----------------
# settings.template.json (tracked) is the portable contract: permissions, hooks, env,
# attribution. It sets no model, effort level, output style or plugin list.
# Anything machine-specific lives in settings.local.json NEXT TO IT in this
# repo — gitignored, never committed:
#   • machine-absolute paths (settings files do NOT expand $HOME/~ — env-var
#     expansion is unsupported, anthropics/claude-code#4276):
#       - the home-dir access grant — this machine's ~/.claude ($CLAUDE_DIR)
#     (This repo no longer ships a plugin marketplace; the registration that
#     earlier installs wrote, extraKnownMarketplaces.claude-code-config, is
#     removed from settings.local.json below.)
#   • machine taste — theme, tui, voiceEnabled, agentPushNotifEnabled — seeded
#     with defaults ONLY where the key is absent; an existing local value
#     always wins. A key you put there yourself is written on every install.
# Claude Code reads exactly five settings levels: managed, --settings,
# <project>/.claude/settings.local.json, <project>/.claude/settings.json, and
# ~/.claude/settings.json. A user-level ~/.claude/settings.local.json is NOT one
# of them (earlier versions of this installer wrote taste keys there, and they
# never took effect). So ~/.claude/settings.json is a REAL FILE, rewritten on
# every install in two steps:
#   1. repo side = deepmerge(settings.template.json, settings.local.json): objects merge
#      recursively, ARRAYS UNION (concat + unique), and local scalars win.
#   2. The file already at ~/.claude/settings.json is then folded in: every key
#      it holds that the repo side does not set is KEPT (model, effortLevel,
#      modelSettings, enabledPlugins, an env var set on this machine, anything
#      /config wrote). Where both set a key the repo side wins. Lists (the
#      permission rules) and the whole hooks block come from the repo side
#      only, so a rule or hook removed from this repo is removed on install.
# A key this repo used to set and no longer does therefore stays in the live
# file until you delete it there. Idempotent on re-run.
echo "🔧 Writing per-machine settings.local.json (in this repo, gitignored)..."
LOCAL_SETTINGS="$SCRIPT_DIR/settings.local.json"
LEGACY_LOCAL="$CLAUDE_DIR/settings.local.json"
if [ ! -f "$LOCAL_SETTINGS" ] && [ -f "$LEGACY_LOCAL" ]; then
    cp "$LEGACY_LOCAL" "$LOCAL_SETTINGS"
    echo "  ↪ Migrated legacy $LEGACY_LOCAL → $LOCAL_SETTINGS (the old location is not read by Claude Code)"
fi
MERGED_SETTINGS="$CLAUDE_DIR/settings.json"
write_local_settings() {
    if command -v jq > /dev/null 2>&1; then
        local fragment tmp existing
        fragment="$(jq -n --arg home "$CLAUDE_DIR" '{
            permissions: { additionalDirectories: [$home] }
        }')"
        existing='{}'
        if [ -f "$LOCAL_SETTINGS" ]; then
            existing="$(cat "$LOCAL_SETTINGS")"
        fi
        tmp="$(mktemp)"
        if jq -n --argjson a "$existing" --argjson b "$fragment" '
            def deepmerge(x; y):
                if (x | type) == "object" and (y | type) == "object" then
                    reduce (y | keys_unsorted[]) as $k (x; .[$k] = deepmerge(x[$k]; y[$k]))
                elif (x | type) == "array" and (y | type) == "array" then
                    (x + y) | unique
                else y end;
            def seed($k; $v): if has($k) then . else . + {($k): $v} end;
            deepmerge($a; $b)
            | if (.extraKnownMarketplaces | type) == "object" then
                  del(.extraKnownMarketplaces["claude-code-config"])
                  | if .extraKnownMarketplaces == {} then del(.extraKnownMarketplaces) else . end
              else . end
            | seed("theme"; "dark")
            | seed("tui"; "fullscreen")
            | seed("voiceEnabled"; true)
            | seed("agentPushNotifEnabled"; true)
        ' > "$tmp" 2> /dev/null; then
            mv "$tmp" "$LOCAL_SETTINGS"
        else
            rm -f "$tmp"
            echo "  ⚠ $LOCAL_SETTINGS is not valid JSON — left untouched. Fix it and re-run." >&2
            return 1
        fi
        return 0
    fi
    if command -v python3 > /dev/null 2>&1; then
        HOME_DIR="$CLAUDE_DIR" LOCAL="$LOCAL_SETTINGS" python3 - <<'PY'
import json, os
local = os.environ["LOCAL"]
frag = {
    "permissions": {"additionalDirectories": [os.environ["HOME_DIR"]]},
}
data = {}
if os.path.exists(local):
    try:
        with open(local) as f:
            data = json.load(f)
    except Exception:
        data = {}
def deep_merge(a, b):
    for k, v in b.items():
        if isinstance(v, dict) and isinstance(a.get(k), dict):
            deep_merge(a[k], v)
        elif isinstance(v, list) and isinstance(a.get(k), list):
            # Arrays union: extend + dedupe, preserving existing order.
            for item in v:
                if item not in a[k]:
                    a[k].append(item)
        else:
            a[k] = v
    return a
deep_merge(data, frag)
# Drop the marketplace registration earlier installs wrote (no longer shipped).
markets = data.get("extraKnownMarketplaces")
if isinstance(markets, dict):
    markets.pop("claude-code-config", None)
    if not markets:
        del data["extraKnownMarketplaces"]
taste = {
    "theme": "dark",
    "tui": "fullscreen",
    "voiceEnabled": True,
    "agentPushNotifEnabled": True,
}
for k, v in taste.items():
    data.setdefault(k, v)
with open(local, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PY
        return 0
    fi
    echo "  ⚠ Neither jq nor python3 found — skipping settings.local.json." >&2
    return 1
}
# Merge tracked + local, fold in the keys only the live file holds, and write
# the real ~/.claude/settings.json.
write_merged_settings() {
    local tmp live
    tmp="$(mktemp)"
    live="$(mktemp)"
    # The live file counts only when it is a real file (a symlink is the tracked
    # file itself, from an older install or the fallback below).
    echo '{}' > "$live"
    if [ -f "$MERGED_SETTINGS" ] && [ ! -L "$MERGED_SETTINGS" ]; then
        cat "$MERGED_SETTINGS" > "$live"
    fi
    if command -v jq > /dev/null 2>&1; then
        if ! jq -e 'type == "object"' "$live" > /dev/null 2>&1; then
            echo "  ⚠ $MERGED_SETTINGS is not a JSON object — nothing is kept from it (a backup is made)." >&2
            echo '{}' > "$live"
        fi
        jq -s '
            def deepmerge(x; y):
                if (x | type) == "object" and (y | type) == "object" then
                    reduce (y | keys_unsorted[]) as $k (x; .[$k] = deepmerge(x[$k]; y[$k]))
                elif (x | type) == "array" and (y | type) == "array" then
                    (x + y) | unique
                else y end;
            # Keep what only the live file holds: objects are walked key by key,
            # anything else (a list, a scalar) is taken from the repo side.
            def keep(old; new):
                if (old | type) == "object" and (new | type) == "object" then
                    reduce (old | keys_unsorted[]) as $k (new;
                        if has($k) then .[$k] = keep(old[$k]; new[$k]) else .[$k] = old[$k] end)
                else new end;
            .[0] as $a | .[1] as $b | .[2] as $old
            | deepmerge($a; $b) as $new
            | keep($old; $new)
            | if ($new | has("hooks")) then .hooks = $new.hooks else . end
        ' "$SCRIPT_DIR/settings.template.json" "$LOCAL_SETTINGS" "$live" > "$tmp" 2> /dev/null || { rm -f "$tmp" "$live"; return 1; }
    elif command -v python3 > /dev/null 2>&1; then
        TRACKED="$SCRIPT_DIR/settings.template.json" LOCAL="$LOCAL_SETTINGS" LIVE="$live" LIVE_NAME="$MERGED_SETTINGS" OUT="$tmp" python3 - <<'PY' || { rm -f "$tmp" "$live"; return 1; }
import json, os, sys
with open(os.environ["TRACKED"]) as f:
    data = json.load(f)
with open(os.environ["LOCAL"]) as f:
    local = json.load(f)
try:
    with open(os.environ["LIVE"]) as f:
        old = json.load(f)
    if not isinstance(old, dict):
        raise ValueError("not an object")
except ValueError:
    print(f"  ⚠ {os.environ['LIVE_NAME']} is not a JSON object — nothing is kept from it (a backup is made).", file=sys.stderr)
    old = {}
def deep_merge(a, b):
    for k, v in b.items():
        if isinstance(v, dict) and isinstance(a.get(k), dict):
            deep_merge(a[k], v)
        elif isinstance(v, list) and isinstance(a.get(k), list):
            for item in v:
                if item not in a[k]:
                    a[k].append(item)
        else:
            a[k] = v
    return a
def keep(old, new):
    # Keep what only the live file holds: objects are walked key by key,
    # anything else (a list, a scalar) is taken from the repo side.
    if isinstance(old, dict) and isinstance(new, dict):
        out = dict(new)
        for k, v in old.items():
            out[k] = keep(v, new[k]) if k in new else v
        return out
    return new
new = deep_merge(data, local)
merged = keep(old, new)
if "hooks" in new:
    merged["hooks"] = new["hooks"]
with open(os.environ["OUT"], "w") as f:
    json.dump(merged, f, indent=2)
    f.write("\n")
PY
    else
        rm -f "$tmp" "$live"; return 1
    fi
    rm -f "$live"
    # Replace whatever is at ~/.claude/settings.json: a symlink from older
    # installs is dropped; a real file is backed up first.
    if [ -L "$MERGED_SETTINGS" ]; then
        rm -f "$MERGED_SETTINGS"
    else
        backup_if_exists "$MERGED_SETTINGS"
    fi
    mv "$tmp" "$MERGED_SETTINGS"
    return 0
}
if write_local_settings; then
    echo "  ✓ Wrote: $LOCAL_SETTINGS (home-dir access + taste-key seeds)"
    echo "📋 Writing ~/.claude/settings.json (tracked settings.template.json + settings.local.json; keys set only on this machine are kept)..."
    if write_merged_settings; then
        echo "  ✓ Wrote: $MERGED_SETTINGS"
    else
        echo "  ⚠ Could not merge settings — falling back to a symlink of the tracked settings.template.json (machine-local keys inactive)." >&2
        link_file "$SCRIPT_DIR/settings.template.json" "$MERGED_SETTINGS"
    fi
else
    echo "  ⚠ Falling back to a symlink of the tracked settings.template.json (machine-local keys inactive)." >&2
    link_file "$SCRIPT_DIR/settings.template.json" "$MERGED_SETTINGS"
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

echo ""
echo "════════════════════════════════════════════════"
if [ -n "$PLUGINS_FAILED$PLUGINS_SKIPPED" ]; then
    echo "⚠ Installation finished, but not every plugin was installed (see Plugins below)."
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
echo ""
echo "Skills activate automatically when Claude detects a relevant task."
echo "Quick reference:"
echo "  • scope out <epic>            → epic-planning"
echo "  • start <ISSUE-ID>            → ship-issue (stops for approval before any push)"
echo "  • cross-review this diff      → cross-review (second opinion; needs Codex)"
echo ""
echo "To verify: claude --debug  then ask 'What skills are available?'"
echo "════════════════════════════════════════════════"
