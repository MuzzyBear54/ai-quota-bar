#!/usr/bin/env bash
set -euo pipefail

# Prepare the Claude Code profiles for AI Quota Bar (Claude 1, Claude 2, Claude Work):
#   1. install the shared status-line script under Application Support
#   2. add (or refresh) the `statusLine` setting in each profile's settings.json
#   3. copy the primary global CLAUDE.md into the secondary profile if it is
#      missing (never the reverse, and never over a differing file)
#
# It never reads or writes credentials, OAuth material, .claude.json,
# session history, transcripts or Keychain items.
#
# Usage: Scripts/install-claude-profiles.sh [--dry-run]

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

APP_SUPPORT="$HOME/Library/Application Support/AIQuotaBar"
STATUSLINE="$APP_SUPPORT/claude-statusline.py"
PRIMARY="$HOME/.claude"
SECONDARY="$HOME/.claude-secondary"
WORK="$HOME/.claude-work"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUP="$APP_SUPPORT/backups/profile-config-$STAMP"

mkdir -p "$APP_SUPPORT" "$BACKUP"
chmod 700 "$APP_SUPPORT" 2>/dev/null || true

echo "==> installing status-line script"
if (( DRY_RUN )); then
    echo "    would install $ROOT/Scripts/claude-statusline.py -> $STATUSLINE"
else
    install -m 0755 "$ROOT/Scripts/claude-statusline.py" "$STATUSLINE"
fi

merge_statusline() {
    local profile_dir="$1" profile_key="$2"
    local settings="$profile_dir/settings.json"
    if [[ ! -f "$settings" ]]; then
        echo "    skip $profile_key: $settings not found"
        return 0
    fi
    cp -p "$settings" "$BACKUP/$(basename "$profile_dir")-settings.json"
    local command="'$STATUSLINE' $profile_key"
    if (( DRY_RUN )); then
        echo "    would set statusLine.command in $settings -> $command"
        return 0
    fi
    python3 - "$settings" "$command" <<'PY'
import json, os, sys, tempfile

path, command = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as stream:
    settings = json.load(stream)
if not isinstance(settings, dict):
    raise SystemExit("settings.json is not a JSON object: " + path)
existing = settings.get("statusLine")
if isinstance(existing, dict):
    old = existing.get("command")
    if isinstance(old, str) and "AIQuotaBar/claude-statusline.py" not in old:
        print("    preserved existing statusLine: " + old)
        raise SystemExit(0)
settings["statusLine"] = {
    "type": "command",
    "command": command,
    "padding": 0,
}
directory = os.path.dirname(path)
handle, temp = tempfile.mkstemp(prefix=".settings-", dir=directory)
with os.fdopen(handle, "w", encoding="utf-8") as stream:
    json.dump(settings, stream, indent=2, sort_keys=False)
    stream.write("\n")
os.chmod(temp, 0o644)
os.replace(temp, path)
PY
    echo "    updated $settings"
}

echo "==> configuring status line (primary, secondary, work)"
merge_statusline "$PRIMARY" primary
merge_statusline "$SECONDARY" secondary
# The work profile keeps its own CLAUDE.md; only its status line is set here.
merge_statusline "$WORK" work

echo "==> global instructions"
if [[ -f "$PRIMARY/CLAUDE.md" ]]; then
    if [[ ! -e "$SECONDARY/CLAUDE.md" ]]; then
        if (( DRY_RUN )); then
            echo "    would copy CLAUDE.md into the secondary profile"
        else
            cp -p "$PRIMARY/CLAUDE.md" "$SECONDARY/CLAUDE.md"
            echo "    copied CLAUDE.md into $SECONDARY"
        fi
    elif cmp -s "$PRIMARY/CLAUDE.md" "$SECONDARY/CLAUDE.md"; then
        echo "    CLAUDE.md already identical"
    else
        echo "    NOTE: $SECONDARY/CLAUDE.md differs from the primary; left untouched."
        echo "          Review it manually; this script does not overwrite."
    fi
else
    echo "    primary CLAUDE.md not found; nothing to copy"
fi

echo "==> verifying JSON"
for settings in "$PRIMARY/settings.json" "$SECONDARY/settings.json" "$WORK/settings.json"; do
    [[ -f "$settings" ]] || continue
    python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$settings"
    echo "    ok $settings"
done

echo ""
echo "Backups of settings.json: $BACKUP"
echo "Status line script:       $STATUSLINE"
echo "Restart Claude Code sessions (or launch new ones) to pick up the change."
