#!/usr/bin/env bash
set -euo pipefail

# ============================================================================
# Claude Code Config Uninstaller
# Removes only the symlinks this repo created; leaves backups untouched.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$HOME/.claude"

echo "🗑  Removing Claude Code config symlinks..."

remove_if_symlink() {
    local target="$1"
    if [ -L "$target" ]; then
        rm "$target"
        echo "  ✓ Removed: $target"
    fi
}

# ~/.claude/settings.json is normally a real file that install.sh built, and it
# stays. It is removed only when it is install.sh's own link: one that ends in
# this checkout at settings.template.json (the fallback when the build failed)
# or settings.json (the same, from before the rename). A link to the user's own
# file, such as one in a dotfiles repo, is theirs: install.sh writes through it
# and this script leaves it.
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
remove_settings_link_if_ours() {
    local link="$1" target target_dir
    [ -L "$link" ] || return 0
    target="$(resolve_link "$link")"
    target_dir="$(physical_dir "$(dirname "$target")" || true)"
    case "$(basename "$target")" in
        settings.template.json | settings.json)
            if [ -n "$target_dir" ] && [ "$target_dir" = "$(physical_dir "$SCRIPT_DIR")" ]; then
                remove_if_symlink "$link"
                return 0
            fi
            ;;
    esac
    echo "  ↪ Left: $link (a link to your own file: $target)"
}

remove_settings_link_if_ours "$CLAUDE_DIR/settings.json"
remove_if_symlink "$CLAUDE_DIR/CLAUDE.md"

# Remove a symlink for every skill this repo ships.
for skill_dir in "$SCRIPT_DIR/skills"/*/; do
    [ -d "$skill_dir" ] || continue
    remove_if_symlink "$CLAUDE_DIR/skills/$(basename "$skill_dir")"
done

# Hook symlinks under ~/.claude/hooks are not ours: settings.template.json only registers
# them; ~/phd/agent-hooks/install.sh creates them and its uninstall.sh removes them.

# Remove a symlink for every agent this repo ships (if any).
if compgen -G "$SCRIPT_DIR/agents/*.md" > /dev/null; then
    for agent_file in "$SCRIPT_DIR/agents"/*.md; do
        remove_if_symlink "$CLAUDE_DIR/agents/$(basename "$agent_file")"
    done
fi

echo ""
echo "✅ Uninstall complete. Backups (if any) remain in $CLAUDE_DIR/backups/"
